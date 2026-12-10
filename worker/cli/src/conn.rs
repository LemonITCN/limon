//! 与服务器的长连接：登录、接收工具调用并执行、同步 MCP（docs/api.md 9）。

use crate::config::{self, Config, PendingOp};
use anyhow::{anyhow, bail, Result};
use futures::{SinkExt, StreamExt};
use limon_net::ServerAddr;
use limon_proto::api::Permission;
use limon_proto::risk;
use limon_proto::worker::*;
use parking_lot::Mutex;
use serde_json::json;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message as WsMsg;

/// 运行状态（本机控制接口读它）。
#[derive(Default, Clone, serde::Serialize)]
pub struct Status {
    pub connected: bool,
    pub server: String,
    pub worker_id: String,
    pub name: String,
    pub server_max_permission: Option<Permission>,
    pub local_max_permission: Permission,
    pub last_error: String,
    pub running_tools: usize,
    pub version: String,
    pub has_gui: bool,
}

pub struct Shared {
    pub dir: PathBuf,
    pub status: Mutex<Status>,
    pub mcp: limon_mcp::Manager,
    pub mcp_configs: Mutex<Vec<McpServerFull>>,
    pub tools: limon_tools::Ctx,
    pub tx: Mutex<Option<mpsc::UnboundedSender<WorkerToServer>>>,
    pub running: Mutex<HashMap<String, tokio::task::AbortHandle>>,
    pub update_now: tokio::sync::Notify,
    /// 界面点「检查更新」：只检查、下载，不立即换
    pub check_now: tokio::sync::Notify,
    /// 最近一次开始或结束工具调用的时间（判断空闲，自动升级用）
    pub last_busy: Mutex<std::time::Instant>,
    pub update: Mutex<crate::update::UpdateStatus>,
    pub stop: tokio::sync::Notify,
    pub browser: Arc<crate::browser::Browser>,
}

impl Shared {
    pub fn send(&self, m: WorkerToServer) -> bool {
        match self.tx.lock().as_ref() {
            Some(t) => t.send(m).is_ok(),
            None => false,
        }
    }

    pub fn config(&self) -> Option<Config> {
        Config::load(&self.dir)
    }

    /// 本机改 MCP：在线就发给服务器，不在线先存起来。
    pub fn mcp_op(&self, op: PendingOp) {
        let sent = match &op {
            PendingOp::Upsert { id, server } => self.send(WorkerToServer::McpUpsert { id: id.clone(), server: server.clone() }),
            PendingOp::Delete { id } => self.send(WorkerToServer::McpDelete { id: id.clone() }),
        };
        if !sent {
            let mut p = config::load_pending(&self.dir);
            p.push(op);
            config::save_pending(&self.dir, &p);
        }
    }

    fn report_mcp(&self) {
        let servers = self
            .mcp
            .states()
            .into_iter()
            .map(|(id, s)| McpStatusItem {
                id,
                state: s.state,
                error: s.error,
                tools: s.tools.into_iter().map(|t| limon_proto::api::McpToolInfo { name: t.name, description: t.description, input_schema: Some(t.input_schema) }).collect(),
            })
            .collect();
        self.send(WorkerToServer::McpStatus { servers });
    }
}

pub fn new_shared(dir: PathBuf) -> Arc<Shared> {
    let http = reqwest::Client::builder().user_agent(format!("Limon-Worker/{}", limon_proto::version())).build().expect("http");
    let cell: Arc<std::sync::OnceLock<std::sync::Weak<Shared>>> = Arc::new(std::sync::OnceLock::new());
    let c2 = cell.clone();
    let debounce = Arc::new(Mutex::new(None::<tokio::task::JoinHandle<()>>));
    let mcp = limon_mcp::Manager::new(http, move || {
        // MCP 状态变了：稍等合并后汇报
        if let Some(sh) = c2.get().and_then(|w| w.upgrade()) {
            let mut d = debounce.lock();
            if let Some(h) = d.take() {
                h.abort();
            }
            *d = Some(tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(300)).await;
                sh.report_mcp();
            }));
        }
    });
    let cached = config::load_mcp_cache(&dir);
    let dir_for_browser = dir.clone();
    let sh = Arc::new(Shared {
        tools: limon_tools::Ctx::new(dir.clone()),
        dir,
        status: Mutex::new(Status { version: limon_proto::version().into(), has_gui: limon_tools::has_gui(), ..Default::default() }),
        mcp,
        mcp_configs: Mutex::new(cached),
        tx: Mutex::new(None),
        running: Default::default(),
        update_now: Default::default(),
        check_now: Default::default(),
        last_busy: Mutex::new(std::time::Instant::now()),
        update: Default::default(),
        stop: Default::default(),
        browser: crate::browser::Browser::new(dir_for_browser),
    });
    let _ = cell.set(Arc::downgrade(&sh));
    let w = Arc::downgrade(&sh);
    sh.browser.set_on_change(move |b| {
        if let Some(sh) = w.upgrade() {
            sh.send(WorkerToServer::BrowserStatus { browser: b });
        }
    });
    sh
}

/// 一直保持连接（断线指数退避重连）。
pub async fn run_forever(sh: Arc<Shared>) {
    // 先用缓存的 MCP 配置启动，离线时本机命令行也能看状态
    let cached: Vec<(String, limon_proto::api::McpServerInput)> = sh.mcp_configs.lock().iter().map(|m| (m.id.clone(), m.config.clone())).collect();
    sh.mcp.apply(cached);
    let mut backoff = 1u64;
    loop {
        let Some(cfg) = sh.config() else {
            sh.status.lock().last_error = "还没有加入服务器".into();
            tokio::time::sleep(Duration::from_secs(5)).await;
            continue;
        };
        {
            let mut s = sh.status.lock();
            s.server = cfg.server.clone();
            s.worker_id = cfg.worker_id.clone();
            s.name = cfg.name.clone();
            s.local_max_permission = cfg.local_max_permission;
        }
        let started = std::time::Instant::now();
        match session(&sh, &cfg).await {
            Ok(Ended::Revoked) => {
                tracing::warn!("服务器已删除这台 worker，清除本地凭据");
                let _ = std::fs::remove_file(Config::path(&sh.dir));
                sh.status.lock().last_error = "已被服务器删除，请重新加入".into();
                sh.mcp.apply(vec![]);
                continue;
            }
            Ok(Ended::Closed) => sh.status.lock().last_error = "连接断开".into(),
            Err(e) => {
                tracing::info!("连接服务器失败：{e:#}");
                sh.status.lock().last_error = format!("{e:#}");
            }
        }
        sh.status.lock().connected = false;
        *sh.tx.lock() = None;
        if started.elapsed() > Duration::from_secs(60) {
            backoff = 1;
        }
        tokio::time::sleep(Duration::from_secs(backoff)).await;
        backoff = (backoff * 2).min(30);
    }
}

enum Ended {
    Closed,
    Revoked,
}

async fn session(sh: &Arc<Shared>, cfg: &Config) -> Result<Ended> {
    let addr = ServerAddr::parse(&cfg.server)?;
    let ws = limon_net::ws_connect(&addr, "/api/worker/ws", &[]).await?;
    let (mut sink, mut stream) = ws.split();
    let recv = |m: Option<Result<WsMsg, tokio_tungstenite::tungstenite::Error>>| -> Result<Option<ServerToWorker>> {
        match m {
            Some(Ok(WsMsg::Text(t))) => Ok(Some(serde_json::from_str(&t)?)),
            Some(Ok(_)) => Ok(None),
            _ => bail!("连接断开"),
        }
    };
    // 挑战
    let nonce = loop {
        let m = tokio::time::timeout(Duration::from_secs(20), stream.next()).await.map_err(|_| anyhow!("等服务器挑战超时"))?;
        match recv(m)? {
            Some(ServerToWorker::Challenge { nonce }) => break nonce,
            Some(ServerToWorker::Revoked {}) => return Ok(Ended::Revoked),
            _ => continue,
        }
    };
    let key = limon_crypto::SignKey::from_b64(&cfg.sign_key)?;
    let sig = key.sign(&auth_message(&cfg.worker_id, &nonce));
    let hello = WorkerHello {
        worker_id: cfg.worker_id.clone(),
        signature: limon_crypto::b64(&sig),
        version: limon_proto::version().into(),
        os: limon_proto::release::current_os().into(),
        arch: limon_proto::release::current_arch().into(),
        hostname: hostname::get().map(|h| h.to_string_lossy().to_string()).unwrap_or_default(),
        has_gui: limon_tools::has_gui(),
        local_max_permission: cfg.local_max_permission,
        browser: sh.browser.status(),
    };
    sink.send(WsMsg::Text(serde_json::to_string(&WorkerToServer::Auth(hello))?.into())).await?;

    let (tx, mut rx) = mpsc::unbounded_channel::<WorkerToServer>();
    *sh.tx.lock() = Some(tx.clone());
    let mut ping = tokio::time::interval(Duration::from_secs(30));
    let mut last_rx = std::time::Instant::now();
    loop {
        tokio::select! {
            m = rx.recv() => {
                let Some(m) = m else { return Ok(Ended::Closed) };
                sink.send(WsMsg::Text(serde_json::to_string(&m)?.into())).await?;
            }
            m = stream.next() => {
                last_rx = std::time::Instant::now();
                let Some(msg) = recv(m)? else { continue };
                match msg {
                    ServerToWorker::Welcome { worker, server_version } => {
                        tracing::info!("已连上服务器（{server_version}），本机名字 {}", worker.name);
                        {
                            let mut s = sh.status.lock();
                            s.connected = true;
                            s.name = worker.name.clone();
                            s.server_max_permission = Some(worker.max_permission);
                            s.last_error.clear();
                        }
                        if let Some(mut c) = sh.config() {
                            if c.name != worker.name {
                                c.name = worker.name.clone();
                                let _ = c.save(&sh.dir);
                            }
                        }
                        // 离线时本机改过的 MCP
                        let pending = config::load_pending(&sh.dir);
                        config::save_pending(&sh.dir, &[]);
                        for op in pending {
                            sh.mcp_op(op);
                        }
                    }
                    ServerToWorker::McpConfig { servers } => {
                        config::save_mcp_cache(&sh.dir, &servers);
                        sh.mcp.apply(servers.iter().map(|m| (m.id.clone(), m.config.clone())).collect());
                        *sh.mcp_configs.lock() = servers;
                        sh.report_mcp();
                    }
                    ServerToWorker::ToolCall(req) => {
                        let sh2 = sh.clone();
                        let call_id = req.call_id.clone();
                        // 登记完才放锁：工具很快执行完时，任务里的 remove 要等登记之后，不会留下删不掉的记录
                        let mut running = sh.running.lock();
                        let h = tokio::spawn(async move {
                            let r = execute(&sh2, *req).await;
                            sh2.running.lock().remove(&r.call_id);
                            *sh2.last_busy.lock() = std::time::Instant::now();
                            sh2.status.lock().running_tools = sh2.running.lock().len();
                            sh2.send(WorkerToServer::ToolResult(Box::new(r)));
                        });
                        running.insert(call_id, h.abort_handle());
                        let n = running.len();
                        drop(running);
                        *sh.last_busy.lock() = std::time::Instant::now();
                        sh.status.lock().running_tools = n;
                    }
                    ServerToWorker::Cancel { call_id } => {
                        // 先取出来再判断：写成 `if let Some(h) = sh.running.lock().remove(..)` 时锁要到整个块结束才放，
                        // 块里再拿同一把锁就自己锁死，连接循环和所有查状态的地方全卡住（2026-12-10 树莓派掉线）
                        let removed = sh.running.lock().remove(&call_id);
                        if let Some(h) = removed {
                            h.abort();
                            *sh.last_busy.lock() = std::time::Instant::now();
                            sh.status.lock().running_tools = sh.running.lock().len();
                            sh.send(WorkerToServer::ToolResult(Box::new(ToolResult { call_id, ok: false, text: "已取消".into(), ..Default::default() })));
                        }
                    }
                    ServerToWorker::SetMaxPermission { permission } => sh.status.lock().server_max_permission = Some(permission),
                    ServerToWorker::Upgrade {} => sh.update_now.notify_one(),
                    ServerToWorker::Revoked {} => return Ok(Ended::Revoked),
                    ServerToWorker::Ping => { let _ = tx.send(WorkerToServer::Pong); }
                    ServerToWorker::Challenge { .. } => {}
                }
            }
            _ = ping.tick() => {
                if last_rx.elapsed() > Duration::from_secs(90) {
                    bail!("服务器心跳超时");
                }
                sink.send(WsMsg::Ping(Vec::new().into())).await?;
            }
            _ = sh.stop.notified() => return Ok(Ended::Closed),
        }
    }
}

/// 执行一次工具调用：本机再做一遍档位与绝对禁止检查（最后一道闸）。
async fn execute(sh: &Shared, req: ToolCallReq) -> ToolResult {
    let local = sh.config().map(|c| c.local_max_permission).unwrap_or_default();
    let perm = req.permission.min(local);
    let call_id = req.call_id.clone();
    let mut r = if req.tool == "browser" {
        sh.browser.call(perm, &req.args).await
    } else if req.tool == "mcp" {
        if perm == Permission::Readonly {
            ToolResult { ok: false, text: "这台电脑设成了只读，不能调用插件".into(), ..Default::default() }
        } else {
            let (id, tool) = (req.mcp_id.unwrap_or_default(), req.mcp_tool.unwrap_or_default());
            match sh.mcp.call(&id, &tool, req.args, Duration::from_secs(300)).await {
                Ok(o) => ToolResult {
                    ok: !o.is_error,
                    text: o.text,
                    images: o.images.into_iter().map(|(m, d)| InlineFile { name: "image".into(), mime: m, data: d }).collect(),
                    ..Default::default()
                },
                Err(e) => ToolResult { ok: false, text: format!("插件调用失败：{e:#}"), ..Default::default() },
            }
        }
    } else {
        let rk = risk::classify_tool(&req.tool, &req.args, &sh.tools.home, &sh.tools.limon_dirs());
        match &rk {
            risk::Risk::Forbidden(why) => ToolResult { ok: false, text: format!("这台电脑拒绝执行：{why}"), ..Default::default() },
            risk::Risk::Read => limon_tools::run(&sh.tools, &req.tool, &req.args).await,
            _ if perm == Permission::Readonly => ToolResult { ok: false, text: "这台电脑设成了只读，不能执行会修改东西的操作".into(), ..Default::default() },
            _ if req.tool == "download_file" => download(sh, &req.args).await,
            _ => limon_tools::run(&sh.tools, &req.tool, &req.args).await,
        }
    };
    r.call_id = call_id;
    if r.meta.is_null() {
        r.meta = json!({});
    }
    r
}

/// 从服务器下载一个文件（附件、Skill 附件）存到本机。不写路径时存到「下载/Limon」。
async fn download(sh: &Shared, args: &serde_json::Value) -> ToolResult {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let r: anyhow::Result<(std::path::PathBuf, u64)> = async {
        let cfg = sh.config().ok_or_else(|| anyhow!("还没有加入服务器"))?;
        let addr = ServerAddr::parse(&cfg.server)?;
        let http = addr.http_client(Some(Duration::from_secs(3600)))?;
        let target = if g("path").trim().is_empty() {
            limon_tools::fs::default_download_path(&sh.tools, &g("name"))
        } else {
            let p = g("path");
            let p = p.trim();
            if p == "~" || p.starts_with("~/") || p.starts_with("~\\") {
                std::path::PathBuf::from(&sh.tools.home).join(p.trim_start_matches('~').trim_start_matches(['/', '\\']))
            } else {
                std::path::PathBuf::from(p)
            }
        };
        if let Some(d) = target.parent() {
            tokio::fs::create_dir_all(d).await?;
        }
        let hdr = crate::update::auth_header(sh)?;
        let url = format!("{}{}", addr.base_url(), g("url"));
        limon_update::download(&http, &url, &target, &g("sha256"), &[hdr], |_, _| {}).await?;
        let size = tokio::fs::metadata(&target).await.map(|m| m.len()).unwrap_or(0);
        Ok((target, size))
    }
    .await;
    match r {
        Ok((p, size)) => ToolResult { ok: true, text: format!("已保存到 {}（{} 字节）", p.display(), size), meta: json!({"path": p.display().to_string()}), ..Default::default() },
        Err(e) => ToolResult { ok: false, text: format!("保存失败：{e:#}"), ..Default::default() },
    }
}
