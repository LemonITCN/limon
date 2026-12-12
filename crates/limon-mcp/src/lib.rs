//! MCP 客户端：JSON-RPC 2.0，传输 stdio / Streamable HTTP（兼容老式 HTTP+SSE）。

mod manager;
pub use manager::{Manager, ServerState};

use anyhow::{anyhow, bail, Context, Result};
use futures::StreamExt;
use limon_proto::api::{McpServerInput, McpTransport};
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::process::Stdio;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::sync::{mpsc, oneshot};

pub const PROTOCOL_VERSION: &str = "2025-06-18";

#[derive(Debug, Clone)]
pub struct ToolDef {
    pub name: String,
    pub description: String,
    pub input_schema: Value,
}

#[derive(Debug, Clone, Default)]
pub struct CallOutput {
    pub is_error: bool,
    pub text: String,
    /// (mime, base64)
    pub images: Vec<(String, String)>,
}

/// 服务器不认这个会话号了（HTTP 404）：会话已结束，要重新 initialize
#[derive(Debug)]
struct SessionGone(String);

impl std::fmt::Display for SessionGone {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "MCP 会话已结束")
    }
}

impl std::error::Error for SessionGone {}

type Pending = Arc<Mutex<HashMap<i64, oneshot::Sender<Result<Value>>>>>;

enum Transport {
    Stdio { tx: mpsc::UnboundedSender<String>, child: Arc<tokio::sync::Mutex<tokio::process::Child>> },
    Http { url: String, headers: Vec<(String, String)>, session: Mutex<Option<String>>, reinit: tokio::sync::Mutex<()> },
    Sse { post_url: String, headers: Vec<(String, String)>, _reader: tokio::task::JoinHandle<()> },
}

pub struct Client {
    transport: Transport,
    http: reqwest::Client,
    pending: Pending,
    next: AtomicI64,
    pub server_name: String,
}

/// 把服务器返回的 JSON-RPC 消息分给等待者；服务器发来的请求回「不支持」。
fn dispatch(pending: &Pending, v: Value, reply: &dyn Fn(Value)) {
    if let Some(id) = v.get("id").and_then(|x| x.as_i64()) {
        if v.get("method").is_some() {
            // 服务器对客户端的请求（ping、roots/list 等）
            let method = v.get("method").and_then(|m| m.as_str()).unwrap_or("");
            if method == "ping" {
                reply(json!({"jsonrpc": "2.0", "id": id, "result": {}}));
            } else {
                reply(json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "not supported"}}));
            }
            return;
        }
        if let Some(tx) = pending.lock().remove(&id) {
            let r = match v.get("error") {
                Some(e) => Err(anyhow!("{}", e.get("message").and_then(|m| m.as_str()).unwrap_or(&e.to_string()))),
                None => Ok(v.get("result").cloned().unwrap_or(Value::Null)),
            };
            let _ = tx.send(r);
        }
    }
}

impl Client {
    pub async fn connect(cfg: &McpServerInput, http: reqwest::Client) -> Result<Client> {
        let pending: Pending = Default::default();
        let transport = match cfg.transport {
            McpTransport::Stdio => Self::spawn_stdio(cfg, pending.clone())?,
            McpTransport::Http => Transport::Http { url: cfg.url.clone(), headers: cfg.headers.iter().map(|kv| (kv.key.clone(), kv.value.clone())).collect(), session: Mutex::new(None), reinit: Default::default() },
        };
        let mut c = Client { transport, http, pending, next: AtomicI64::new(1), server_name: String::new() };
        match c.initialize().await {
            Ok(()) => Ok(c),
            Err(e) if cfg.transport == McpTransport::Http => {
                // Streamable HTTP 不通时试老式 SSE
                tracing::debug!("Streamable HTTP 初始化失败（{e:#}），改试 SSE");
                let headers: Vec<(String, String)> = cfg.headers.iter().map(|kv| (kv.key.clone(), kv.value.clone())).collect();
                c.transport = Self::open_sse(&c.http, &cfg.url, &headers, c.pending.clone()).await.map_err(|e2| anyhow!("{e:#}；SSE 也连不上：{e2:#}"))?;
                c.initialize().await?;
                Ok(c)
            }
            Err(e) => Err(e),
        }
    }

    fn spawn_stdio(cfg: &McpServerInput, pending: Pending) -> Result<Transport> {
        let mut cmd = if cfg!(windows) {
            // 让 npx / uvx 这类 .cmd 也能直接启动
            let mut c = tokio::process::Command::new("cmd");
            c.arg("/C").arg(&cfg.command);
            c
        } else {
            tokio::process::Command::new(&cfg.command)
        };
        cmd.args(&cfg.args).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
        for kv in &cfg.env {
            cmd.env(&kv.key, &kv.value);
        }
        if !cfg.cwd.trim().is_empty() {
            cmd.current_dir(cfg.cwd.trim());
        }
        #[cfg(windows)]
        {
            cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
        }
        let mut child = cmd.spawn().with_context(|| format!("启动 {} 失败", cfg.command))?;
        let mut stdin = child.stdin.take().ok_or_else(|| anyhow!("无法打开标准输入"))?;
        let stdout = child.stdout.take().ok_or_else(|| anyhow!("无法打开标准输出"))?;
        let stderr = child.stderr.take();
        let (tx, mut rx) = mpsc::unbounded_channel::<String>();
        tokio::spawn(async move {
            while let Some(line) = rx.recv().await {
                if stdin.write_all(line.as_bytes()).await.is_err() || stdin.write_all(b"\n").await.is_err() || stdin.flush().await.is_err() {
                    break;
                }
            }
        });
        let tx2 = tx.clone();
        let p2 = pending.clone();
        tokio::spawn(async move {
            let mut lines = BufReader::new(stdout).lines();
            while let Ok(Some(l)) = lines.next_line().await {
                if let Ok(v) = serde_json::from_str::<Value>(l.trim()) {
                    dispatch(&p2, v, &|r| {
                        let _ = tx2.send(r.to_string());
                    });
                }
            }
            // 进程退出：所有等待者报错
            for (_, s) in p2.lock().drain() {
                let _ = s.send(Err(anyhow!("MCP 进程已退出")));
            }
        });
        if let Some(e) = stderr {
            tokio::spawn(async move {
                let mut lines = BufReader::new(e).lines();
                while let Ok(Some(l)) = lines.next_line().await {
                    tracing::debug!("[mcp stderr] {l}");
                }
            });
        }
        Ok(Transport::Stdio { tx, child: Arc::new(tokio::sync::Mutex::new(child)) })
    }

    async fn open_sse(http: &reqwest::Client, url: &str, headers: &[(String, String)], pending: Pending) -> Result<Transport> {
        let mut rb = http.get(url).header("accept", "text/event-stream");
        for (k, v) in headers {
            rb = rb.header(k, v);
        }
        let resp = rb.send().await?;
        anyhow::ensure!(resp.status().is_success(), "SSE 返回 {}", resp.status());
        let (ep_tx, ep_rx) = oneshot::channel::<String>();
        let base = reqwest::Url::parse(url)?;
        let p2 = pending.clone();
        let reader = tokio::spawn(async move {
            let mut ep_tx = Some(ep_tx);
            let mut stream = resp.bytes_stream();
            let mut buf = String::new();
            let mut event = String::new();
            let mut data = String::new();
            while let Some(Ok(chunk)) = stream.next().await {
                buf.push_str(&String::from_utf8_lossy(&chunk));
                while let Some(pos) = buf.find('\n') {
                    let line = buf[..pos].trim_end_matches('\r').to_string();
                    buf.drain(..=pos);
                    if line.is_empty() {
                        if event == "endpoint" {
                            if let (Some(t), Ok(u)) = (ep_tx.take(), base.join(data.trim())) {
                                let _ = t.send(u.to_string());
                            }
                        } else if !data.is_empty() {
                            if let Ok(v) = serde_json::from_str::<Value>(&data) {
                                dispatch(&p2, v, &|_| {});
                            }
                        }
                        event.clear();
                        data.clear();
                    } else if let Some(e) = line.strip_prefix("event:") {
                        event = e.trim().to_string();
                    } else if let Some(d) = line.strip_prefix("data:") {
                        if !data.is_empty() {
                            data.push('\n');
                        }
                        data.push_str(d.trim_start());
                    }
                }
            }
            for (_, s) in p2.lock().drain() {
                let _ = s.send(Err(anyhow!("SSE 连接断开")));
            }
        });
        let post_url = tokio::time::timeout(Duration::from_secs(15), ep_rx).await.map_err(|_| anyhow!("SSE 没有给出 endpoint"))??;
        Ok(Transport::Sse { post_url, headers: headers.to_vec(), _reader: reader })
    }

    async fn initialize(&mut self) -> Result<()> {
        let r = self
            .request("initialize", json!({"protocolVersion": PROTOCOL_VERSION, "capabilities": {}, "clientInfo": {"name": "limon", "version": limon_proto::version()}}), Duration::from_secs(60))
            .await?;
        self.server_name = r.pointer("/serverInfo/name").and_then(|x| x.as_str()).unwrap_or("").to_string();
        self.notify("notifications/initialized", json!({})).await?;
        Ok(())
    }

    async fn notify(&self, method: &str, params: Value) -> Result<()> {
        let msg = json!({"jsonrpc": "2.0", "method": method, "params": params});
        match &self.transport {
            Transport::Stdio { tx, .. } => tx.send(msg.to_string()).map_err(|_| anyhow!("MCP 进程已退出")),
            Transport::Http { .. } => {
                let _ = self.http_post(msg).await?;
                Ok(())
            }
            Transport::Sse { post_url, headers, .. } => {
                let mut rb = self.http.post(post_url).json(&msg);
                for (k, v) in headers {
                    rb = rb.header(k, v);
                }
                rb.send().await?;
                Ok(())
            }
        }
    }

    /// Streamable HTTP：POST 一条消息，响应可能是 JSON 或 SSE。返回响应里 id 对应的结果消息。
    ///
    /// 服务器可以随时结束会话（如 lemuni-drive 空闲 30 分钟就收掉），之后对旧会话号回 404。
    /// 按协议此时要不带会话号重新 initialize 再重发：这里自动做一次，调用方无感。
    async fn http_post(&self, msg: Value) -> Result<Option<Value>> {
        match self.http_post_once(&msg).await {
            Err(e) if e.downcast_ref::<SessionGone>().is_some() => {
                tracing::info!("MCP 服务器{}的会话已结束，重新建立会话", if self.server_name.is_empty() { String::new() } else { format!(" {} ", self.server_name) });
                self.reinit_http(&e.downcast_ref::<SessionGone>().unwrap().0).await?;
                self.http_post_once(&msg).await
            }
            r => r,
        }
    }

    /// 旧会话失效后重新握手。并发的几个请求同时撞上 404 时只握手一次。
    async fn reinit_http(&self, stale: &str) -> Result<()> {
        let Transport::Http { session, reinit, .. } = &self.transport else { unreachable!() };
        let _g = reinit.lock().await;
        {
            let mut cur = session.lock();
            match cur.as_deref() {
                Some(s) if s != stale => return Ok(()), // 别的请求已经重建好了
                _ => *cur = None,
            }
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let init = json!({"jsonrpc": "2.0", "id": id, "method": "initialize", "params": {"protocolVersion": PROTOCOL_VERSION, "capabilities": {}, "clientInfo": {"name": "limon", "version": limon_proto::version()}}});
        let v = tokio::time::timeout(Duration::from_secs(60), self.http_post_once(&init)).await.map_err(|_| anyhow!("重新建立 MCP 会话超时"))??;
        if let Some(e) = v.as_ref().and_then(|v| v.get("error")) {
            bail!("重新建立 MCP 会话失败：{}", e.get("message").and_then(|m| m.as_str()).unwrap_or(&e.to_string()));
        }
        self.http_post_once(&json!({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})).await?;
        Ok(())
    }

    async fn http_post_once(&self, msg: &Value) -> Result<Option<Value>> {
        let Transport::Http { url, headers, session, .. } = &self.transport else { unreachable!() };
        let want_id = msg.get("id").and_then(|x| x.as_i64());
        let mut rb = self.http.post(url).header("accept", "application/json, text/event-stream").header("mcp-protocol-version", PROTOCOL_VERSION).json(msg);
        for (k, v) in headers {
            rb = rb.header(k, v);
        }
        let sent = session.lock().clone();
        if let Some(s) = &sent {
            rb = rb.header("mcp-session-id", s);
        }
        let resp = rb.send().await?;
        let status = resp.status();
        if status == reqwest::StatusCode::NOT_FOUND {
            if let Some(s) = sent {
                return Err(SessionGone(s).into());
            }
        }
        if let Some(s) = resp.headers().get("mcp-session-id").and_then(|h| h.to_str().ok()) {
            *session.lock() = Some(s.to_string());
        }
        if !status.is_success() {
            let t = resp.text().await.unwrap_or_default();
            bail!("MCP 服务器返回 {status}：{}", t.chars().take(300).collect::<String>());
        }
        let Some(want_id) = want_id else { return Ok(None) };
        let ct = resp.headers().get("content-type").and_then(|h| h.to_str().ok()).unwrap_or("").to_string();
        if ct.contains("text/event-stream") {
            let mut stream = resp.bytes_stream();
            let mut buf = String::new();
            let mut data = String::new();
            while let Some(chunk) = stream.next().await {
                buf.push_str(&String::from_utf8_lossy(&chunk?));
                while let Some(pos) = buf.find('\n') {
                    let line = buf[..pos].trim_end_matches('\r').to_string();
                    buf.drain(..=pos);
                    if line.is_empty() {
                        if let Ok(v) = serde_json::from_str::<Value>(&data) {
                            if v.get("id").and_then(|x| x.as_i64()) == Some(want_id) && v.get("method").is_none() {
                                return Ok(Some(v));
                            }
                        }
                        data.clear();
                    } else if let Some(d) = line.strip_prefix("data:") {
                        data.push_str(d.trim_start());
                    }
                }
            }
            bail!("MCP 服务器没有返回结果");
        }
        let v: Value = resp.json().await?;
        // 也可能是批量数组
        if let Some(arr) = v.as_array() {
            return Ok(arr.iter().find(|x| x.get("id").and_then(|i| i.as_i64()) == Some(want_id)).cloned());
        }
        Ok(Some(v))
    }

    pub async fn request(&self, method: &str, params: Value, timeout: Duration) -> Result<Value> {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let msg = json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params});
        match &self.transport {
            Transport::Http { .. } => {
                let v = tokio::time::timeout(timeout, self.http_post(msg)).await.map_err(|_| anyhow!("MCP 请求超时"))??.ok_or_else(|| anyhow!("MCP 服务器没有返回结果"))?;
                match v.get("error") {
                    Some(e) => Err(anyhow!("{}", e.get("message").and_then(|m| m.as_str()).unwrap_or(&e.to_string()))),
                    None => Ok(v.get("result").cloned().unwrap_or(Value::Null)),
                }
            }
            Transport::Stdio { tx, .. } => {
                let (otx, orx) = oneshot::channel();
                self.pending.lock().insert(id, otx);
                tx.send(msg.to_string()).map_err(|_| anyhow!("MCP 进程已退出"))?;
                let r = tokio::time::timeout(timeout, orx).await;
                self.pending.lock().remove(&id);
                r.map_err(|_| anyhow!("MCP 请求超时"))?.map_err(|_| anyhow!("MCP 连接已断开"))?
            }
            Transport::Sse { post_url, headers, .. } => {
                let (otx, orx) = oneshot::channel();
                self.pending.lock().insert(id, otx);
                let mut rb = self.http.post(post_url).json(&msg);
                for (k, v) in headers {
                    rb = rb.header(k, v);
                }
                rb.send().await?;
                let r = tokio::time::timeout(timeout, orx).await;
                self.pending.lock().remove(&id);
                r.map_err(|_| anyhow!("MCP 请求超时"))?.map_err(|_| anyhow!("MCP 连接已断开"))?
            }
        }
    }

    pub async fn list_tools(&self) -> Result<Vec<ToolDef>> {
        let mut out = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..20 {
            let params = match &cursor {
                Some(c) => json!({"cursor": c}),
                None => json!({}),
            };
            let r = self.request("tools/list", params, Duration::from_secs(60)).await?;
            for t in r.get("tools").and_then(|x| x.as_array()).cloned().unwrap_or_default() {
                let Some(name) = t.get("name").and_then(|x| x.as_str()) else { continue };
                out.push(ToolDef {
                    name: name.to_string(),
                    description: t.get("description").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                    input_schema: t.get("inputSchema").cloned().unwrap_or_else(|| json!({"type": "object", "properties": {}})),
                });
            }
            cursor = r.get("nextCursor").and_then(|x| x.as_str()).map(|s| s.to_string());
            if cursor.is_none() {
                break;
            }
        }
        Ok(out)
    }

    pub async fn call(&self, name: &str, args: Value, timeout: Duration) -> Result<CallOutput> {
        let args = if args.is_object() { args } else { json!({}) };
        let r = self.request("tools/call", json!({"name": name, "arguments": args}), timeout).await?;
        let mut out = CallOutput { is_error: r.get("isError").and_then(|x| x.as_bool()).unwrap_or(false), ..Default::default() };
        for c in r.get("content").and_then(|x| x.as_array()).cloned().unwrap_or_default() {
            match c.get("type").and_then(|x| x.as_str()) {
                Some("text") => {
                    if !out.text.is_empty() {
                        out.text.push('\n');
                    }
                    out.text.push_str(c.get("text").and_then(|x| x.as_str()).unwrap_or(""));
                }
                Some("image") => {
                    if let (Some(d), Some(m)) = (c.get("data").and_then(|x| x.as_str()), c.get("mimeType").and_then(|x| x.as_str())) {
                        out.images.push((m.to_string(), d.to_string()));
                    }
                }
                Some("resource") => {
                    if let Some(t) = c.pointer("/resource/text").and_then(|x| x.as_str()) {
                        out.text.push_str(t);
                    }
                }
                _ => {}
            }
        }
        if out.text.is_empty() {
            if let Some(s) = r.get("structuredContent") {
                out.text = s.to_string();
            }
        }
        Ok(out)
    }

    pub async fn close(&self) {
        if let Transport::Stdio { child, .. } = &self.transport {
            let _ = child.lock().await.kill().await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::{HeaderMap, StatusCode};
    use axum::response::{IntoResponse, Response};
    use axum::routing::post;
    use std::sync::atomic::AtomicUsize;

    /// 模拟会主动结束会话的 Streamable HTTP 服务器（同 lemuni-drive 空闲超时）
    #[derive(Default)]
    struct Fake {
        live: Mutex<Option<String>>,
        seq: AtomicUsize,
        inits: AtomicUsize,
    }

    async fn handle(fake: Arc<Fake>, h: HeaderMap, body: String) -> Response {
        let v: Value = serde_json::from_str(&body).unwrap();
        let method = v["method"].as_str().unwrap_or("");
        let sid = h.get("mcp-session-id").and_then(|x| x.to_str().ok()).map(|s| s.to_string());
        if method == "initialize" {
            assert!(sid.is_none(), "重新握手不能带旧会话号");
            fake.inits.fetch_add(1, Ordering::SeqCst);
            let s = format!("S{}", fake.seq.fetch_add(1, Ordering::SeqCst));
            *fake.live.lock() = Some(s.clone());
            let r = json!({"jsonrpc": "2.0", "id": v["id"], "result": {"protocolVersion": PROTOCOL_VERSION, "capabilities": {}, "serverInfo": {"name": "fake"}}});
            return ([("mcp-session-id", s)], axum::Json(r)).into_response();
        }
        if sid.is_none() || sid != *fake.live.lock() {
            return (StatusCode::NOT_FOUND, "session not found").into_response();
        }
        if v.get("id").is_none() {
            return StatusCode::ACCEPTED.into_response();
        }
        let r = json!({"jsonrpc": "2.0", "id": v["id"], "result": {"content": [{"type": "text", "text": "ok"}]}});
        axum::Json(r).into_response()
    }

    #[tokio::test]
    async fn session_ended_by_server_is_reestablished() {
        let fake = Arc::new(Fake::default());
        let f2 = fake.clone();
        let app = axum::Router::new().route("/mcp", post(move |h: HeaderMap, b: String| handle(f2.clone(), h, b)));
        let lis = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = lis.local_addr().unwrap();
        tokio::spawn(async move { axum::serve(lis, app).await.unwrap() });

        let cfg = McpServerInput { name: "fake".into(), enabled: true, trusted: false, transport: McpTransport::Http, command: String::new(), args: vec![], env: vec![], cwd: String::new(), url: format!("http://{addr}/mcp"), headers: vec![] };
        let c = Client::connect(&cfg, reqwest::Client::new()).await.unwrap();
        assert_eq!(c.call("t", json!({}), Duration::from_secs(5)).await.unwrap().text, "ok");

        // 服务器把会话收掉（空闲超时、重启）
        *fake.live.lock() = None;
        let (a, b) = tokio::join!(c.call("t", json!({}), Duration::from_secs(5)), c.call("t", json!({}), Duration::from_secs(5)));
        assert_eq!(a.unwrap().text, "ok");
        assert_eq!(b.unwrap().text, "ok");
        assert_eq!(fake.inits.load(Ordering::SeqCst), 2, "并发撞上 404 也只重新握手一次");
    }
}
