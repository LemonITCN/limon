//! Limon 客户端公共内核（docs/spec.md 2）。
//!
//! 接口刻意做薄：通用 JSON 请求、上传下载、带自动重连的事件流。各端用自己的数据模型解析 JSON（结构见 docs/api.md），
//! 证书指纹固定、超时、重连、心跳都在这里统一处理。
//! 异步函数投递到内核自己的多线程运行时执行；回调可能在任意内核线程触发，界面层要自己切回主线程。

uniffi::setup_scaffolding!();

use futures::{SinkExt, StreamExt};
use limon_net::ServerAddr;
use parking_lot::{Mutex, RwLock};
use std::future::Future;
use std::sync::{Arc, OnceLock};
use std::time::Duration;
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message as WsMsg;

static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();

fn rt() -> &'static tokio::runtime::Runtime {
    RT.get_or_init(|| {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        tokio::runtime::Builder::new_multi_thread().worker_threads(2).thread_name("limon-core").enable_all().build().expect("tokio runtime")
    })
}

async fn run<F, T>(f: F) -> T
where
    F: Future<Output = T> + Send + 'static,
    T: Send + 'static,
{
    rt().spawn(f).await.expect("内核任务异常退出")
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum LimonError {
    /// 服务器返回的错误（reason 直接给用户看）。字段不叫 message：会和 Kotlin / C# 异常自带的 Message 冲突
    #[error("{reason}")]
    Api { status: u16, code: String, reason: String },
    #[error("{reason}")]
    Network { reason: String },
    #[error("{reason}")]
    Invalid { reason: String },
}

impl LimonError {
    fn net(e: impl Into<anyhow::Error>) -> Self {
        // 用整条错误链判断：连接被拒等真正的原因在内层，最外层只有「error sending request for url (…)」
        let s = format!("{:#}", e.into());
        let msg = if s.contains("指纹") {
            "服务器证书与地址里的指纹不一致，请核对服务器地址".to_string()
        } else if s.contains("timed out") || s.contains("超时") {
            "连接服务器超时".to_string()
        } else if s.contains("Connection refused") || s.contains("connection refused") || s.contains("actively refused") || s.contains("os error 10061") || s.contains("os error 61") || s.contains("os error 111") {
            "连不上服务器（端口没开或服务器没运行）".to_string()
        } else if s.contains("dns") || s.contains("lookup") || s.contains("No such host") || s.contains("nodename nor servname") {
            "找不到服务器（地址写错了？）".to_string()
        } else if s.contains("Network is unreachable") || s.contains("No route to host") || s.contains("os error 10051") || s.contains("os error 10065") {
            "网络不通，连不上服务器".to_string()
        } else if s.contains("connection closed") || s.contains("Connection reset") || s.contains("os error 10054") {
            "和服务器的连接断开了，请稍后再试".to_string()
        } else {
            format!("网络错误：{s}")
        };
        LimonError::Network { reason: msg }
    }
}

/// 解析并规范化服务器地址（`host:port#sha256-…`），格式不对返回错误。
#[uniffi::export]
pub fn normalize_server_address(address: String) -> Result<String, LimonError> {
    ServerAddr::parse(&address).map(|a| a.to_string_full()).map_err(|e| LimonError::Invalid { reason: e.to_string() })
}

#[uniffi::export]
pub fn core_version() -> String {
    limon_proto::version().to_string()
}

/// 生物识别解锁时要签名的内容。
#[uniffi::export]
pub fn unlock_message(token_id: String, nonce: String) -> Vec<u8> {
    format!("limon-unlock-v1|{token_id}|{nonce}").into_bytes()
}

/// 发布清单里的一个文件。
#[derive(uniffi::Record)]
pub struct ReleaseFile {
    pub name: String,
    pub sha256: String,
}

/// 校验发布签名清单（`SHA256SUMS.txt` 原文与 `.<组件>.sig` 内容），通过后返回文件清单。
/// `component` 为 server / worker / control，用编进内核的对应公钥。
#[uniffi::export]
pub fn verify_release(component: String, sums: String, signature: String) -> Result<Vec<ReleaseFile>, LimonError> {
    let c = limon_proto::release::Component::parse(&component).ok_or_else(|| LimonError::Invalid { reason: "组件不对".into() })?;
    limon_crypto::verify_release(&limon_update::public_key(c), sums.as_bytes(), &signature).map_err(|_| LimonError::Invalid { reason: "发布签名不对".into() })?;
    Ok(limon_crypto::parse_sums(&sums).into_iter().map(|(sha256, name)| ReleaseFile { name, sha256 }).collect())
}

/// 计算 SHA-256（十六进制），给下载后核对用。
#[uniffi::export]
pub fn sha256_hex(data: Vec<u8>) -> String {
    limon_crypto::sha256_hex(&data)
}

/// 上传进度回调。
#[uniffi::export(with_foreign)]
pub trait ProgressListener: Send + Sync {
    fn on_progress(&self, sent: u64, total: u64);
}

/// 事件流回调。
#[uniffi::export(with_foreign)]
pub trait EventListener: Send + Sync {
    /// 服务器推来的一条消息（JSON，结构见 docs/api.md 7）
    fn on_event(&self, json: String);
    /// 连接状态：connecting / connected / disconnected / locked / unauthorized
    fn on_state(&self, state: String);
}

struct Events {
    tx: mpsc::UnboundedSender<String>,
    stop: Arc<tokio::sync::Notify>,
    subs: Arc<Mutex<std::collections::HashSet<String>>>,
}

#[derive(uniffi::Object)]
pub struct LimonClient {
    addr: ServerAddr,
    http: reqwest::Client,
    upload_http: reqwest::Client,
    token: RwLock<Option<String>>,
    client_name: String,
    events: Mutex<Option<Events>>,
}

#[uniffi::export]
impl LimonClient {
    /// `client_name` 形如 `ios/0.1.3`，放进请求头 X-Limon-Client。
    #[uniffi::constructor]
    pub fn new(server: String, client_name: String) -> Result<Arc<Self>, LimonError> {
        let addr = ServerAddr::parse(&server).map_err(|e| LimonError::Invalid { reason: e.to_string() })?;
        let _ = rt();
        let http = addr.http_client(Some(Duration::from_secs(60))).map_err(LimonError::net)?;
        let upload_http = addr.http_client(Some(Duration::from_secs(600))).map_err(LimonError::net)?;
        Ok(Arc::new(LimonClient { addr, http, upload_http, token: RwLock::new(None), client_name, events: Mutex::new(None) }))
    }

    pub fn server_address(&self) -> String {
        self.addr.to_string_full()
    }

    pub fn base_url(&self) -> String {
        self.addr.base_url()
    }

    pub fn set_token(&self, token: Option<String>) {
        *self.token.write() = token.filter(|t| !t.is_empty());
    }

    pub fn token(&self) -> Option<String> {
        self.token.read().clone()
    }

    /// 通用请求：`body` 与返回值都是 JSON 文本。
    pub async fn request(&self, method: String, path: String, body: Option<String>) -> Result<String, LimonError> {
        let http = self.http.clone();
        let url = format!("{}{}", self.addr.base_url(), path);
        let token = self.token();
        let name = self.client_name.clone();
        run(async move {
            let m = reqwest::Method::from_bytes(method.to_uppercase().as_bytes()).map_err(|_| LimonError::Invalid { reason: "请求方法不对".into() })?;
            let mut rb = http.request(m, &url).header("x-limon-client", name);
            if let Some(t) = token {
                rb = rb.bearer_auth(t);
            }
            if let Some(b) = body {
                rb = rb.header("content-type", "application/json").body(b);
            }
            let resp = rb.send().await.map_err(LimonError::net)?;
            if !resp.status().is_success() {
                return Err(api_err(resp).await);
            }
            resp.text().await.map_err(LimonError::net)
        })
        .await
    }

    /// 上传附件，返回 `{id, name, mime, size}` JSON。
    pub async fn upload(&self, file_name: String, mime: String, data: Vec<u8>) -> Result<String, LimonError> {
        let http = self.upload_http.clone();
        let url = format!("{}/api/attachments", self.addr.base_url());
        let token = self.token();
        let name = self.client_name.clone();
        run(async move {
            let part = reqwest::multipart::Part::bytes(data).file_name(file_name).mime_str(if mime.is_empty() { "application/octet-stream" } else { &mime }).map_err(|_| LimonError::Invalid { reason: "文件类型不对".into() })?;
            let form = reqwest::multipart::Form::new().part("file", part);
            let mut rb = http.post(&url).header("x-limon-client", name).multipart(form);
            if let Some(t) = token {
                rb = rb.bearer_auth(t);
            }
            let resp = rb.send().await.map_err(LimonError::net)?;
            if !resp.status().is_success() {
                return Err(api_err(resp).await);
            }
            resp.text().await.map_err(LimonError::net)
        })
        .await
    }

    /// 原始字节请求（Skill 附件 PUT、导入 zip 等）：请求体与返回都是字节。
    pub async fn request_bytes(&self, method: String, path: String, body: Vec<u8>, content_type: String) -> Result<Vec<u8>, LimonError> {
        let http = self.upload_http.clone();
        let url = format!("{}{}", self.addr.base_url(), path);
        let token = self.token();
        let name = self.client_name.clone();
        run(async move {
            let m = reqwest::Method::from_bytes(method.to_uppercase().as_bytes()).map_err(|_| LimonError::Invalid { reason: "请求方法不对".into() })?;
            let mut rb = http.request(m, &url).header("x-limon-client", name).header("content-type", if content_type.is_empty() { "application/octet-stream".to_string() } else { content_type }).body(body);
            if let Some(t) = token {
                rb = rb.bearer_auth(t);
            }
            let resp = rb.send().await.map_err(LimonError::net)?;
            if !resp.status().is_success() {
                return Err(api_err(resp).await);
            }
            resp.bytes().await.map(|b| b.to_vec()).map_err(LimonError::net)
        })
        .await
    }

    /// 带进度的上传附件（大文件用），进度回调在内核线程触发。
    pub async fn upload_with_progress(&self, file_name: String, mime: String, data: Vec<u8>, progress: Arc<dyn ProgressListener>) -> Result<String, LimonError> {
        let http = self.upload_http.clone();
        let url = format!("{}/api/attachments", self.addr.base_url());
        let token = self.token();
        let name = self.client_name.clone();
        run(async move {
            let total = data.len() as u64;
            let chunks: Vec<Result<bytes::Bytes, std::io::Error>> = data.chunks(256 * 1024).map(|c| Ok(bytes::Bytes::copy_from_slice(c))).collect();
            let mut sent = 0u64;
            let p2 = progress.clone();
            let stream = futures::stream::iter(chunks).map(move |c| {
                if let Ok(b) = &c {
                    sent += b.len() as u64;
                    p2.on_progress(sent, total);
                }
                c
            });
            let part = reqwest::multipart::Part::stream_with_length(reqwest::Body::wrap_stream(stream), total)
                .file_name(file_name)
                .mime_str(if mime.is_empty() { "application/octet-stream" } else { &mime })
                .map_err(|_| LimonError::Invalid { reason: "文件类型不对".into() })?;
            let form = reqwest::multipart::Form::new().part("file", part);
            let mut rb = http.post(&url).header("x-limon-client", name).multipart(form);
            if let Some(t) = token {
                rb = rb.bearer_auth(t);
            }
            let resp = rb.send().await.map_err(LimonError::net)?;
            if !resp.status().is_success() {
                return Err(api_err(resp).await);
            }
            resp.text().await.map_err(LimonError::net)
        })
        .await
    }

    /// 下载（附件、缩略图），返回字节。
    pub async fn download(&self, path: String) -> Result<Vec<u8>, LimonError> {
        let http = self.upload_http.clone();
        let url = format!("{}{}", self.addr.base_url(), path);
        let token = self.token();
        run(async move {
            let mut rb = http.get(&url);
            if let Some(t) = token {
                rb = rb.bearer_auth(t);
            }
            let resp = rb.send().await.map_err(LimonError::net)?;
            if !resp.status().is_success() {
                return Err(api_err(resp).await);
            }
            resp.bytes().await.map(|b| b.to_vec()).map_err(LimonError::net)
        })
        .await
    }

    /// 打开事件流（断线自动重连，1 秒起指数退避到 30 秒）。重复调用会先关掉旧的。
    pub fn connect_events(&self, listener: Arc<dyn EventListener>) {
        self.disconnect_events();
        let (tx, rx) = mpsc::unbounded_channel::<String>();
        let stop = Arc::new(tokio::sync::Notify::new());
        let subs: Arc<Mutex<std::collections::HashSet<String>>> = Default::default();
        *self.events.lock() = Some(Events { tx, stop: stop.clone(), subs: subs.clone() });
        let addr = self.addr.clone();
        let token = self.token();
        rt().spawn(event_loop(addr, token, listener, rx, stop, subs));
    }

    pub fn disconnect_events(&self) {
        if let Some(e) = self.events.lock().take() {
            e.stop.notify_waiters();
            e.stop.notify_one();
        }
    }

    /// 订阅会话的流式事件（重连后自动重新订阅）。
    pub fn subscribe(&self, session_id: String) {
        if let Some(e) = self.events.lock().as_ref() {
            e.subs.lock().insert(session_id.clone());
            let _ = e.tx.send(serde_json::json!({"type": "subscribe", "session_id": session_id}).to_string());
        }
    }

    pub fn unsubscribe(&self, session_id: String) {
        if let Some(e) = self.events.lock().as_ref() {
            e.subs.lock().remove(&session_id);
            let _ = e.tx.send(serde_json::json!({"type": "unsubscribe", "session_id": session_id}).to_string());
        }
    }
}

async fn api_err(resp: reqwest::Response) -> LimonError {
    let status = resp.status().as_u16();
    let text = resp.text().await.unwrap_or_default();
    match serde_json::from_str::<limon_proto::api::ApiErrorBody>(&text) {
        Ok(b) => LimonError::Api { status, code: b.error.code, reason: b.error.message },
        Err(_) => LimonError::Api { status, code: "http".into(), reason: format!("服务器返回 {status}") },
    }
}

async fn event_loop(addr: ServerAddr, token: Option<String>, l: Arc<dyn EventListener>, mut rx: mpsc::UnboundedReceiver<String>, stop: Arc<tokio::sync::Notify>, subs: Arc<Mutex<std::collections::HashSet<String>>>) {
    let Some(token) = token else {
        l.on_state("unauthorized".into());
        return;
    };
    let mut backoff = 1u64;
    loop {
        l.on_state("connecting".into());
        let r = tokio::select! {
            r = once(&addr, &token, &l, &mut rx, &subs) => r,
            _ = stop.notified() => { l.on_state("disconnected".into()); return; }
        };
        match r {
            End::Stop => {
                l.on_state("disconnected".into());
                return;
            }
            End::Locked => {
                l.on_state("locked".into());
                return;
            }
            End::Unauthorized => {
                l.on_state("unauthorized".into());
                return;
            }
            End::Retry(connected) => {
                l.on_state("disconnected".into());
                if connected {
                    backoff = 1;
                }
            }
        }
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(backoff)) => {}
            _ = stop.notified() => return,
        }
        backoff = (backoff * 2).min(30);
    }
}

enum End {
    Stop,
    Locked,
    Unauthorized,
    Retry(bool),
}

async fn once(addr: &ServerAddr, token: &str, l: &Arc<dyn EventListener>, rx: &mut mpsc::UnboundedReceiver<String>, subs: &Arc<Mutex<std::collections::HashSet<String>>>) -> End {
    let ws = match limon_net::ws_connect(addr, "/api/ws", &[("authorization", format!("Bearer {token}"))]).await {
        Ok(w) => w,
        Err(e) => {
            let s = format!("{e:#}");
            if s.contains("401") {
                return End::Unauthorized;
            }
            if s.contains("423") {
                return End::Locked;
            }
            tracing::debug!("事件流连接失败：{s}");
            return End::Retry(false);
        }
    };
    let (mut sink, mut stream) = ws.split();
    l.on_state("connected".into());
    let current: Vec<String> = subs.lock().iter().cloned().collect();
    for s in current {
        let _ = sink.send(WsMsg::Text(serde_json::json!({"type": "subscribe", "session_id": s}).to_string().into())).await;
    }
    let mut ping = tokio::time::interval(Duration::from_secs(30));
    let mut last = std::time::Instant::now();
    loop {
        tokio::select! {
            m = rx.recv() => {
                let Some(m) = m else { return End::Stop };
                if sink.send(WsMsg::Text(m.into())).await.is_err() { return End::Retry(true); }
            }
            m = stream.next() => {
                last = std::time::Instant::now();
                match m {
                    Some(Ok(WsMsg::Text(t))) => {
                        if t.contains("\"type\":\"locked\"") {
                            return End::Locked;
                        }
                        if !t.contains("\"type\":\"pong\"") {
                            l.on_event(t.to_string());
                        }
                    }
                    Some(Ok(_)) => {}
                    _ => return End::Retry(true),
                }
            }
            _ = ping.tick() => {
                if last.elapsed() > Duration::from_secs(90) { return End::Retry(true); }
                if sink.send(WsMsg::Text("{\"type\":\"ping\"}".to_string().into())).await.is_err() { return End::Retry(true); }
            }
        }
    }
}

#[cfg(test)]
mod net_error_tests {
    use super::LimonError;

    #[test]
    fn refused_is_recognized() {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        // 端口 9（discard）本机一般没有监听：连接被拒
        let err = rt.block_on(async { reqwest::Client::new().get("http://127.0.0.1:9/").send().await.unwrap_err() });
        match LimonError::net(err) {
            LimonError::Network { reason } => assert_eq!(reason, "连不上服务器（端口没开或服务器没运行）"),
            other => panic!("{other:?}"),
        }
    }
}
