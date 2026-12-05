//! 给模型的工具注册表与执行（docs/spec.md 5.4）。

use crate::state::St;
use limon_proto::api::*;
use limon_proto::risk::{self, Risk};
use limon_proto::worker::{builtin_tools, ToolCallReq};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::Duration;

#[derive(Clone, Debug)]
pub enum ToolKind {
    /// 服务器自带工具
    Server(&'static str),
    /// worker 内置工具（参数里带 worker）
    Worker(&'static str),
    ServerMcp { mcp_id: String, tool: String, trusted: bool, label: String },
    WorkerMcp { worker_id: String, mcp_id: String, tool: String, trusted: bool, label: String },
}

pub struct Registry {
    pub defs: Vec<Value>,
    pub map: HashMap<String, ToolKind>,
    /// worker 标签 → worker
    pub workers: HashMap<String, WorkerInfo>,
    /// worker id → 标签
    pub labels: HashMap<String, String>,
}

fn func(name: &str, desc: &str, params: Value) -> Value {
    json!({"type": "function", "function": {"name": name, "description": desc, "parameters": params}})
}

/// 工具名只能用字母数字下划线横线、最长 64。
fn tool_name(prefix: &str, idx: usize, tool: &str) -> String {
    let clean: String = tool.chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
    let mut n = format!("{prefix}{idx}__{clean}");
    n.truncate(64);
    n
}

/// 给每台 worker 起一个不重复的标签（名字，重名时加序号）。
pub fn worker_labels(workers: &[WorkerInfo]) -> Vec<(String, WorkerInfo)> {
    let mut seen: HashMap<String, usize> = HashMap::new();
    workers
        .iter()
        .map(|w| {
            let base = if w.name.trim().is_empty() { w.hostname.clone() } else { w.name.trim().to_string() };
            let n = seen.entry(base.to_lowercase()).or_insert(0);
            *n += 1;
            let label = if *n == 1 { base } else { format!("{base} #{n}") };
            (label, w.clone())
        })
        .collect()
}

pub struct BuildInput<'a> {
    pub all_workers: &'a [(String, WorkerInfo)],
    pub referenced: &'a [String],
    pub server_mcp: &'a [crate::mcp::McpRecord],
    pub worker_mcp: &'a [crate::mcp::McpRecord],
    pub disabled: &'a [String],
    pub can_draw: bool,
}

pub fn build(st: &St, b: &BuildInput) -> Registry {
    let mut defs = Vec::new();
    let mut map = HashMap::new();
    let workers: HashMap<String, WorkerInfo> = b.all_workers.iter().map(|(l, w)| (l.clone(), w.clone())).collect();
    let labels: HashMap<String, String> = b.all_workers.iter().map(|(l, w)| (w.id.clone(), l.clone())).collect();

    defs.push(func("web_fetch", "在服务器上抓取一个公开网页，返回正文（Markdown）。", json!({"type":"object","properties":{"url":{"type":"string"}},"required":["url"]})));
    map.insert("web_fetch".into(), ToolKind::Server("web_fetch"));
    if b.can_draw {
        defs.push(func(
            "generate_image",
            "根据描述画图，图片会显示给用户。可以附参考图（用户上传过的图片 ID）。",
            json!({"type":"object","properties":{"prompt":{"type":"string","description":"画面描述，越具体越好"},"size":{"type":"string","description":"如 1024x1024、1920x1080，默认 1024x1024"},"reference_ids":{"type":"array","items":{"type":"string"}}},"required":["prompt"]}),
        ));
        map.insert("generate_image".into(), ToolKind::Server("generate_image"));
    }
    if !b.all_workers.is_empty() {
        defs.push(func("list_workers", "列出用户可用的全部电脑（worker）及在线状态、是否已在本会话引用。", json!({"type":"object","properties":{}})));
        map.insert("list_workers".into(), ToolKind::Server("list_workers"));
        let names: Vec<String> = b.all_workers.iter().map(|(l, _)| l.clone()).collect();
        defs.push(func(
            "use_worker",
            "请求在本会话引用一台还没引用的电脑（会弹给用户确认）。",
            json!({"type":"object","properties":{"worker":{"type":"string","enum":names},"reason":{"type":"string","description":"为什么需要这台电脑"}},"required":["worker","reason"]}),
        ));
        map.insert("use_worker".into(), ToolKind::Server("use_worker"));
    }
    // worker 内置工具：只有引用了 worker 时才给
    let ref_labels: Vec<String> = b.referenced.iter().filter_map(|id| labels.get(id).cloned()).collect();
    if !ref_labels.is_empty() {
        let all_labels: Vec<String> = b.all_workers.iter().map(|(l, _)| l.clone()).collect();
        for (name, desc, mut params) in builtin_tools() {
            if let Some(props) = params.get_mut("properties").and_then(|p| p.as_object_mut()) {
                props.insert("worker".into(), json!({"type": "string", "enum": all_labels, "description": "在哪台电脑上执行"}));
            }
            if let Some(req) = params.get_mut("required").and_then(|r| r.as_array_mut()) {
                req.insert(0, json!("worker"));
            } else {
                params["required"] = json!(["worker"]);
            }
            defs.push(func(name, desc, params));
            map.insert(name.to_string(), ToolKind::Worker(name));
        }
        defs.push(func(
            "upload_to_worker",
            "把用户上传的附件（或生成的图片）保存到某台电脑的指定路径。",
            json!({"type":"object","properties":{"worker":{"type":"string","enum":all_labels},"attachment_id":{"type":"string"},"path":{"type":"string","description":"保存到的完整路径"}},"required":["worker","attachment_id","path"]}),
        ));
        map.insert("upload_to_worker".into(), ToolKind::Server("upload_to_worker"));
    }
    // 服务器 MCP
    for (i, r) in b.server_mcp.iter().enumerate() {
        if !r.config.enabled || b.disabled.contains(&r.id) {
            continue;
        }
        let Some(state) = st.mcp.state(&r.id) else { continue };
        for t in state.tools {
            let n = tool_name("mcp__", i + 1, &t.name);
            defs.push(func(&n, &format!("[插件 {}] {}", r.config.name, t.description), t.input_schema.clone()));
            map.insert(n, ToolKind::ServerMcp { mcp_id: r.id.clone(), tool: t.name.clone(), trusted: r.config.trusted, label: r.config.name.clone() });
        }
    }
    // worker 的 MCP（只看引用的、在线的）
    for (i, r) in b.worker_mcp.iter().enumerate() {
        let wid = r.worker_id.clone().unwrap_or_default();
        if !r.config.enabled || b.disabled.contains(&r.id) || !b.referenced.contains(&wid) || !st.worker_online(&wid) {
            continue;
        }
        let Some(status) = crate::mcp::worker_status(st, &wid, &r.id) else { continue };
        let wl = labels.get(&wid).cloned().unwrap_or_default();
        for t in status.tools {
            let n = tool_name("wmcp__", i + 1, &t.name);
            let schema = t.input_schema.clone().unwrap_or_else(|| json!({"type":"object","properties":{}}));
            defs.push(func(&n, &format!("[{wl} 上的插件 {}] {}", r.config.name, t.description), schema));
            map.insert(n, ToolKind::WorkerMcp { worker_id: wid.clone(), mcp_id: r.id.clone(), tool: t.name.clone(), trusted: r.config.trusted, label: format!("{wl} · {}", r.config.name) });
        }
    }
    Registry { defs, map, workers, labels }
}

/// 工具的中文说明（显示在卡片上）。
pub fn tool_title(name: &str) -> &'static str {
    match name {
        "run_command" => "执行命令",
        "read_file" => "读取文件",
        "write_file" => "写入文件",
        "edit_file" => "修改文件",
        "list_dir" => "列出目录",
        "search_files" => "搜索文件",
        "move_path" => "移动文件",
        "delete_path" => "删除",
        "list_displays" => "列出显示器",
        "screenshot" => "截屏",
        "mouse" => "操作鼠标",
        "keyboard" => "键盘输入",
        "open" => "打开",
        "clipboard_read" => "读取剪贴板",
        "clipboard_write" => "写入剪贴板",
        "system_info" => "查看系统信息",
        "list_processes" => "查看进程",
        "kill_process" => "结束进程",
        "wait" => "等待",
        "web_fetch" => "抓取网页",
        "generate_image" => "画图",
        "list_workers" => "列出电脑",
        "use_worker" => "引用电脑",
        "upload_to_worker" => "发送文件到电脑",
        _ => "调用插件",
    }
}

/// 卡片上的摘要。
pub fn summarize(name: &str, args: &Value) -> String {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let s = match name {
        "run_command" => g("command"),
        "read_file" | "write_file" | "edit_file" | "list_dir" | "delete_path" => g("path"),
        "search_files" => format!("{} {}", g("path"), if g("glob").is_empty() { g("content_regex") } else { g("glob") }),
        "move_path" => format!("{} → {}", g("from"), g("to")),
        "mouse" => format!("{} {},{}", g("action"), args.get("x").map(|v| v.to_string()).unwrap_or_default(), args.get("y").map(|v| v.to_string()).unwrap_or_default()),
        "keyboard" => if g("keys").is_empty() { g("text") } else { g("keys") },
        "open" => g("target"),
        "web_fetch" => g("url"),
        "generate_image" => g("prompt"),
        "use_worker" => format!("{}：{}", g("worker"), g("reason")),
        "upload_to_worker" => g("path"),
        "kill_process" => args.get("pid").map(|v| v.to_string()).unwrap_or_default(),
        "wait" => format!("{} 秒", args.get("seconds").map(|v| v.to_string()).unwrap_or_default()),
        _ => {
            let t = args.to_string();
            if t == "{}" {
                String::new()
            } else {
                t
            }
        }
    };
    s.chars().take(300).collect()
}

/// 一次工具执行的结果。
#[derive(Default)]
pub struct Outcome {
    pub ok: bool,
    pub text: String,
    /// (文件名, MIME, 数据)
    pub images: Vec<(String, String, Vec<u8>)>,
    pub worker_id: Option<String>,
}

impl Outcome {
    pub fn err(t: impl Into<String>) -> Self {
        Outcome { ok: false, text: t.into(), ..Default::default() }
    }
    fn ok(t: impl Into<String>) -> Self {
        Outcome { ok: true, text: t.into(), ..Default::default() }
    }
}

pub struct ExecCtx<'a> {
    pub st: &'a St,
    pub session_id: &'a str,
    pub run_id: &'a str,
    pub user_id: &'a str,
    pub permission: Permission,
    pub cancel: &'a limon_llm::tokio_util_cancel::Token,
}

/// 确认一次（危险操作或引用新 worker）。
async fn confirm(ctx: &ExecCtx<'_>, kind: &str, tool: &str, worker_id: Option<String>, summary: String, reason: String) -> Result<(), String> {
    let info = ConfirmInfo { id: String::new(), kind: kind.into(), tool: tool.into(), worker_id, summary, reason, expires_at: 0 };
    let (ok, by) = crate::sessions::ask_confirm(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
    if ok {
        Ok(())
    } else if by == "超时" {
        Err("10 分钟内没有人确认，已放弃这一步".into())
    } else if by == "已停止" {
        Err("已停止".into())
    } else {
        Err("用户拒绝了这一步".into())
    }
}

/// 解析 worker 参数，必要时请求引用。
async fn resolve_worker(ctx: &ExecCtx<'_>, reg: &mut Registry, label: &str, referenced: &mut Vec<String>) -> Result<WorkerInfo, String> {
    let w = reg
        .workers
        .get(label)
        .or_else(|| reg.workers.values().find(|w| w.id == label || w.name.eq_ignore_ascii_case(label)))
        .cloned()
        .ok_or_else(|| format!("没有叫「{label}」的电脑"))?;
    if !referenced.contains(&w.id) {
        confirm(ctx, "use_worker", "use_worker", Some(w.id.clone()), format!("引用电脑 {label}"), "模型需要在这台电脑上执行操作".into()).await?;
        crate::sessions::add_worker(ctx.st, ctx.session_id, &w.id).await.map_err(|e| e.message)?;
        crate::sessions::notice(ctx.st, ctx.session_id, &format!("已引用 {label}")).await;
        referenced.push(w.id.clone());
    }
    if !ctx.st.worker_online(&w.id) {
        return Err(format!("{label} 不在线"));
    }
    Ok(w)
}

pub async fn execute(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, name: &str, args: &Value) -> Outcome {
    let Some(kind) = reg.map.get(name).cloned() else { return Outcome::err(format!("没有这个工具：{name}")) };
    match kind {
        ToolKind::Server(t) => server_tool(ctx, reg, referenced, t, args).await,
        ToolKind::Worker(t) => {
            let label = args.get("worker").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let w = match resolve_worker(ctx, reg, &label, referenced).await {
                Ok(w) => w,
                Err(e) => return Outcome::err(e),
            };
            let perm = ctx.permission.min(w.max_permission);
            let r = risk::classify_tool(t, args, "", &[]);
            match risk::decide(&r, perm) {
                Err(why) => return Outcome { worker_id: Some(w.id), ..Outcome::err(format!("不允许执行：{why}")) },
                Ok(false) => {
                    let reason = match &r {
                        Risk::High(x) | Risk::Danger(x) => x.clone(),
                        _ => String::new(),
                    };
                    if let Err(e) = confirm(ctx, "danger", tool_title(t), Some(w.id.clone()), summarize(t, args), reason).await {
                        return Outcome { worker_id: Some(w.id), ..Outcome::err(e) };
                    }
                }
                Ok(true) => {}
            }
            let mut a = args.clone();
            if let Some(o) = a.as_object_mut() {
                o.remove("worker");
            }
            // 确认过的高危操作告诉 worker 已确认，避免它再拒绝
            let effective = if matches!(r, Risk::High(_)) { Permission::Full } else { perm };
            let timeout = match t {
                "run_command" => a.get("timeout_s").and_then(|v| v.as_u64()).unwrap_or(120).clamp(1, 1800) + 30,
                "wait" => 90,
                _ => 180,
            };
            let req = ToolCallReq { call_id: String::new(), tool: t.to_string(), args: a, mcp_id: None, mcp_tool: None, permission: effective };
            worker_result(ctx, &w.id, req, timeout).await
        }
        ToolKind::ServerMcp { mcp_id, tool, trusted, label } => {
            if let Err(e) = mcp_gate(ctx, ctx.permission, trusted, &label, &tool, args, None).await {
                return Outcome::err(e);
            }
            match ctx.st.mcp.call(&mcp_id, &tool, args.clone(), Duration::from_secs(300)).await {
                Ok(o) => Outcome {
                    ok: !o.is_error,
                    text: o.text,
                    images: o.images.into_iter().filter_map(|(m, d)| limon_crypto::unb64(&d).ok().map(|b| ("image.png".to_string(), m, b))).collect(),
                    worker_id: None,
                },
                Err(e) => Outcome::err(format!("插件调用失败：{e:#}")),
            }
        }
        ToolKind::WorkerMcp { worker_id, mcp_id, tool, trusted, label } => {
            let perm = reg.labels.get(&worker_id).and_then(|l| reg.workers.get(l)).map(|w| ctx.permission.min(w.max_permission)).unwrap_or(ctx.permission);
            if let Err(e) = mcp_gate(ctx, perm, trusted, &label, &tool, args, Some(worker_id.clone())).await {
                return Outcome { worker_id: Some(worker_id), ..Outcome::err(e) };
            }
            let req = ToolCallReq { call_id: String::new(), tool: "mcp".into(), args: args.clone(), mcp_id: Some(mcp_id), mcp_tool: Some(tool), permission: Permission::Full };
            worker_result(ctx, &worker_id, req, 330).await
        }
    }
}

async fn mcp_gate(ctx: &ExecCtx<'_>, perm: Permission, trusted: bool, label: &str, tool: &str, args: &Value, worker_id: Option<String>) -> Result<(), String> {
    match perm {
        Permission::Readonly => Err("当前是只读档位，不能调用插件".into()),
        Permission::Confirm if !trusted => confirm(ctx, "danger", &format!("插件 {label}"), worker_id, format!("{tool} {}", summarize("", args)), "调用插件".into()).await,
        _ => Ok(()),
    }
}

async fn worker_result(ctx: &ExecCtx<'_>, worker_id: &str, req: ToolCallReq, timeout_s: u64) -> Outcome {
    let r = crate::workers::call_tool(ctx.st, worker_id, req, Duration::from_secs(timeout_s), ctx.cancel).await;
    let mut images = Vec::new();
    for f in r.images.into_iter().take(8) {
        if let Ok(d) = limon_crypto::unb64(&f.data) {
            if d.len() <= 16 << 20 {
                images.push((if f.name.is_empty() { "screenshot.png".into() } else { f.name }, f.mime, d));
            }
        }
    }
    let mut text = r.text;
    if !r.meta.is_null() && r.meta.as_object().map(|o| !o.is_empty()).unwrap_or(false) {
        text.push_str(&format!("\n{}", r.meta));
    }
    Outcome { ok: r.ok, text, images, worker_id: Some(worker_id.to_string()) }
}

async fn server_tool(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, t: &str, args: &Value) -> Outcome {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    match t {
        "web_fetch" => match web_fetch(ctx.st, &g("url")).await {
            Ok(s) => Outcome::ok(s),
            Err(e) => Outcome::err(e),
        },
        "list_workers" => {
            let mut s = String::new();
            for (l, w) in &reg.workers {
                s.push_str(&format!(
                    "- {l}：{} {}，{}，{}{}\n",
                    w.os,
                    w.hostname,
                    if ctx.st.worker_online(&w.id) { "在线" } else { "离线" },
                    if referenced.contains(&w.id) { "已引用" } else { "未引用" },
                    if w.has_gui { "" } else { "，无图形界面" }
                ));
            }
            Outcome::ok(if s.is_empty() { "没有可用的电脑".into() } else { s })
        }
        "use_worker" => match resolve_worker(ctx, reg, &g("worker"), referenced).await {
            Ok(w) => Outcome { ok: true, text: format!("已引用 {}，现在可以在它上面执行操作", g("worker")), worker_id: Some(w.id), ..Default::default() },
            Err(e) => Outcome::err(e),
        },
        "generate_image" => {
            let Some(m) = ctx.st.settings.read().default_image_model.clone() else { return Outcome::err("管理员还没有设置画图模型") };
            let target = match crate::providers::call_target(ctx.st, &m).await {
                Ok(t) => t,
                Err(e) => return Outcome::err(e.message),
            };
            let mut refs = Vec::new();
            for id in args.get("reference_ids").and_then(|v| v.as_array()).cloned().unwrap_or_default().iter().filter_map(|v| v.as_str()).take(4) {
                if let Some((mime, data)) = owned_attachment(ctx, id).await {
                    refs.push((mime, data));
                }
            }
            let size = if g("size").is_empty() { "1024x1024".to_string() } else { g("size") };
            match crate::providers::generate_image(ctx.st, &target, &g("prompt"), &size, &refs).await {
                Ok(imgs) => Outcome { ok: true, text: format!("已生成 {} 张图片，已显示给用户。", imgs.len()), images: imgs.into_iter().enumerate().map(|(i, (m, d))| (format!("image-{}.png", i + 1), m, d)).collect(), worker_id: None },
                Err(e) => Outcome::err(format!("{e:#}")),
            }
        }
        "upload_to_worker" => {
            let w = match resolve_worker(ctx, reg, &g("worker"), referenced).await {
                Ok(w) => w,
                Err(e) => return Outcome::err(e),
            };
            let Some((_, data)) = owned_attachment(ctx, &g("attachment_id")).await else { return Outcome::err("找不到这个附件") };
            let perm = ctx.permission.min(w.max_permission);
            let path = g("path");
            let r = risk::classify_tool("write_file", &json!({"path": path}), "", &[]);
            match risk::decide(&r, perm) {
                Err(why) => return Outcome::err(why),
                Ok(false) => {
                    if let Err(e) = confirm(ctx, "danger", "发送文件到电脑", Some(w.id.clone()), path.clone(), r.reason().to_string()).await {
                        return Outcome::err(e);
                    }
                }
                Ok(true) => {}
            }
            let req = ToolCallReq { call_id: String::new(), tool: "write_file".into(), args: json!({"path": path, "content_b64": limon_crypto::b64(&data)}), mcp_id: None, mcp_tool: None, permission: perm };
            worker_result(ctx, &w.id, req, 300).await
        }
        _ => Outcome::err("未知工具"),
    }
}

async fn owned_attachment(ctx: &ExecCtx<'_>, id: &str) -> Option<(String, Vec<u8>)> {
    let (aid, uid) = (id.to_string(), ctx.user_id.to_string());
    let mime: Option<String> = ctx
        .st
        .db
        .call(move |c| {
            use crate::db::OptionalExtension;
            c.query_row("SELECT mime FROM attachments WHERE id = ?1 AND user_id = ?2", crate::db::params![aid, uid], |r| r.get(0)).optional()
        })
        .await
        .ok()
        .flatten();
    let mime = mime?;
    Some((mime, crate::sessions::read_attachment(ctx.st, id).await?))
}

async fn web_fetch(_st: &St, url: &str) -> Result<String, String> {
    // 不自动跟随重定向：每一跳都要重新检查不是内网地址
    let client = reqwest::Client::builder()
        .use_rustls_tls()
        .redirect(reqwest::redirect::Policy::none())
        .user_agent(format!("Mozilla/5.0 (compatible; Limon/{})", limon_proto::version()))
        .timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| e.to_string())?;
    let mut url = url.to_string();
    let mut resp = None;
    for _ in 0..6 {
        crate::mcp::check_public_url(&url).await.map_err(|e| e.message)?;
        let r = client.get(&url).send().await.map_err(|e| format!("抓取失败：{e}"))?;
        if r.status().is_redirection() {
            let loc = r.headers().get("location").and_then(|h| h.to_str().ok()).ok_or("重定向没有目标地址")?;
            url = reqwest::Url::parse(&url).and_then(|b| b.join(loc)).map_err(|_| "重定向地址不对")?.to_string();
            continue;
        }
        resp = Some(r);
        break;
    }
    let resp = resp.ok_or("重定向次数太多")?;
    let status = resp.status();
    let ct = resp.headers().get("content-type").and_then(|h| h.to_str().ok()).unwrap_or("").to_string();
    let bytes = resp.bytes().await.map_err(|e| format!("读取失败：{e}"))?;
    if !status.is_success() {
        return Err(format!("网页返回 {status}"));
    }
    let body = &bytes[..bytes.len().min(5 << 20)];
    let text = String::from_utf8_lossy(body).into_owned();
    let md = if ct.contains("html") || text.trim_start().starts_with('<') { htmd::convert(&text).unwrap_or(text) } else { text };
    let mut md = md;
    if md.len() > 200 * 1024 {
        let mut cut = 200 * 1024;
        while !md.is_char_boundary(cut) {
            cut -= 1;
        }
        md.truncate(cut);
        md.push_str("\n…（已截断）");
    }
    Ok(md)
}
