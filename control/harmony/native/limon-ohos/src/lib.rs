//! Limon 鸿蒙端的内核适配层（liblimon.so）。
//!
//! uniffi 不支持 ArkTS，这里把 `crates/limon-client` 当 Rust 库直接调用，用 napi-ohos 导出给 ArkTS：
//! - 异步方法返回 Promise，在内核自己的运行时里执行；
//! - 事件流回调（onEvent / onState）经线程安全函数切回 ArkTS 主线程，参数是一个字符串；
//! - 内核错误抛成 Error，message 是 JSON：`{"kind":"api|network|invalid","status":423,"code":"locked","message":"..."}`，
//!   ArkTS 侧 `core/Api.ets` 的 `apiError` 解开。
//!
//! ArkTS 侧类型见 control/harmony/entry/src/main/cpp/types/liblimon/index.d.ts。

use limon_client::{EventListener, LimonClient, LimonError};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::*;
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use std::sync::Arc;

/// ArkTS 回调：参数是一个字符串。
pub type JsCallback = ThreadsafeFunction<String, Unknown<'static>, String, Status, false>;

fn to_js_err(e: LimonError) -> Error {
    let v = match e {
        LimonError::Api { status, code, reason } => serde_json::json!({ "kind": "api", "status": status, "code": code, "message": reason }),
        LimonError::Network { reason } => serde_json::json!({ "kind": "network", "status": 0, "code": "", "message": reason }),
        LimonError::Invalid { reason } => serde_json::json!({ "kind": "invalid", "status": 0, "code": "", "message": reason }),
    };
    Error::new(Status::GenericFailure, v.to_string())
}

fn invalid(m: impl Into<String>) -> Error {
    to_js_err(LimonError::Invalid { reason: m.into() })
}

fn network(m: impl Into<String>) -> Error {
    to_js_err(LimonError::Network { reason: format!("网络错误：{}", m.into()) })
}

/// 服务器返回非 2xx 时解开 `{"error":{"code","message"}}`。
async fn finish(resp: reqwest::Response) -> Result<String> {
    let status = resp.status().as_u16();
    let ok = resp.status().is_success();
    let text = resp.text().await.map_err(|e| network(e.to_string()))?;
    if ok {
        return Ok(text);
    }
    let v: serde_json::Value = serde_json::from_str(&text).unwrap_or(serde_json::Value::Null);
    let code = v["error"]["code"].as_str().unwrap_or("http").to_string();
    let message = v["error"]["message"].as_str().map(|s| s.to_string()).unwrap_or_else(|| format!("服务器返回 {status}"));
    Err(to_js_err(LimonError::Api { status, code, reason: message }))
}

/// 解析并规范化服务器地址（`host:port#sha256-…`），格式不对抛错。
#[napi]
pub fn normalize_server_address(address: String) -> Result<String> {
    limon_client::normalize_server_address(address).map_err(to_js_err)
}

#[napi]
pub fn core_version() -> String {
    limon_client::core_version()
}

/// 生物识别解锁时要签名的内容（`limon-unlock-v1|<令牌ID>|<挑战>` 的 UTF-8 字节）。
#[napi]
pub fn unlock_message(token_id: String, nonce: String) -> Uint8Array {
    Uint8Array::new(limon_client::unlock_message(token_id, nonce))
}

struct Listener {
    on_event: JsCallback,
    on_state: JsCallback,
}

impl EventListener for Listener {
    fn on_event(&self, json: String) {
        self.on_event.call(json, ThreadsafeFunctionCallMode::NonBlocking);
    }
    fn on_state(&self, state: String) {
        self.on_state.call(state, ThreadsafeFunctionCallMode::NonBlocking);
    }
}

/// 一个服务器的客户端（换服务器就新建一个）。
#[napi]
pub struct Client {
    inner: Arc<LimonClient>,
    base: String,
    name: String,
    raw: reqwest::Client,
}

#[napi]
impl Client {
    /// `server` 形如 `host:8443#sha256-…`；`client_name` 形如 `harmony/0.1.0`（请求头 X-Limon-Client）。
    #[napi(constructor)]
    pub fn new(server: String, client_name: String) -> Result<Self> {
        let addr = limon_net::ServerAddr::parse(&server).map_err(|e| invalid(e.to_string()))?;
        let inner = LimonClient::new(server, client_name.clone()).map_err(to_js_err)?;
        let raw = addr.http_client(Some(std::time::Duration::from_secs(1800))).map_err(|e| network(e.to_string()))?;
        Ok(Self { inner, base: addr.base_url(), name: client_name, raw })
    }

    #[napi]
    pub fn server_address(&self) -> String {
        self.inner.server_address()
    }

    #[napi]
    pub fn base_url(&self) -> String {
        self.inner.base_url()
    }

    /// 设置令牌；传空串或不传即清除。
    #[napi]
    pub fn set_token(&self, token: Option<String>) {
        self.inner.set_token(token);
    }

    /// 通用请求：`body` 与返回值都是 JSON 文本。
    #[napi]
    pub async fn request(&self, method: String, path: String, body: Option<String>) -> Result<String> {
        self.inner.request(method, path, body).await.map_err(to_js_err)
    }

    /// 上传附件，返回 `{id, name, mime, size}` JSON。
    #[napi]
    pub async fn upload(&self, file_name: String, mime: String, data: Uint8Array) -> Result<String> {
        let bytes = data.to_vec();
        self.inner.upload(file_name, mime, bytes).await.map_err(to_js_err)
    }

    /// 原始字节请求（Skill 附件 PUT、导入 zip）：请求体是 `data`，返回 JSON 文本。
    #[napi]
    pub async fn request_bytes(&self, method: String, path: String, content_type: String, data: Uint8Array) -> Result<String> {
        let m = reqwest::Method::from_bytes(method.to_uppercase().as_bytes()).map_err(|_| invalid("请求方法不对"))?;
        let mut rb = self.raw.request(m, format!("{}{}", self.base, path)).header("x-limon-client", self.name.clone());
        if let Some(t) = self.inner.token() {
            rb = rb.bearer_auth(t);
        }
        let ct = if content_type.is_empty() { "application/octet-stream".to_string() } else { content_type };
        let resp = rb.header("content-type", ct).body(data.to_vec()).send().await.map_err(|e| network(e.to_string()))?;
        finish(resp).await
    }

    /// 上传附件并报进度：`on_progress` 收已发送的字节数（字符串）。返回 `{id, name, mime, size}` JSON。
    #[napi]
    pub async fn upload_with_progress(&self, file_name: String, mime: String, data: Uint8Array, on_progress: JsCallback) -> Result<String> {
        let bytes = bytes::Bytes::from(data.to_vec());
        let total = bytes.len() as u64;
        let chunks: Vec<bytes::Bytes> = (0..bytes.len()).step_by(256 * 1024).map(|i| bytes.slice(i..(i + 256 * 1024).min(bytes.len()))).collect();
        let mut sent = 0u64;
        let stream = futures::stream::iter(chunks.into_iter().map(move |c| {
            sent += c.len() as u64;
            on_progress.call(sent.to_string(), ThreadsafeFunctionCallMode::NonBlocking);
            Ok::<bytes::Bytes, std::io::Error>(c)
        }));
        let mime = if mime.is_empty() { "application/octet-stream".to_string() } else { mime };
        let part = reqwest::multipart::Part::stream_with_length(reqwest::Body::wrap_stream(stream), total)
            .file_name(file_name)
            .mime_str(&mime)
            .map_err(|_| invalid("文件类型不对"))?;
        let form = reqwest::multipart::Form::new().part("file", part);
        let mut rb = self.raw.post(format!("{}/api/attachments", self.base)).header("x-limon-client", self.name.clone()).multipart(form);
        if let Some(t) = self.inner.token() {
            rb = rb.bearer_auth(t);
        }
        let resp = rb.send().await.map_err(|e| network(e.to_string()))?;
        finish(resp).await
    }

    /// 下载（附件、缩略图），返回字节。
    #[napi]
    pub async fn download(&self, path: String) -> Result<Uint8Array> {
        let bytes = self.inner.download(path).await.map_err(to_js_err)?;
        Ok(Uint8Array::new(bytes))
    }

    /// 打开事件流（断线自动重连）。`on_event` 收服务器推来的一条 JSON；
    /// `on_state` 收 connecting / connected / disconnected / locked / unauthorized。重复调用会先关掉旧的。
    #[napi]
    pub fn connect_events(&self, on_event: JsCallback, on_state: JsCallback) {
        self.inner.connect_events(Arc::new(Listener { on_event, on_state }));
    }

    #[napi]
    pub fn disconnect_events(&self) {
        self.inner.disconnect_events();
    }

    /// 订阅会话的流式事件（重连后自动重新订阅）。
    #[napi]
    pub fn subscribe(&self, session_id: String) {
        self.inner.subscribe(session_id);
    }

    #[napi]
    pub fn unsubscribe(&self, session_id: String) {
        self.inner.unsubscribe(session_id);
    }
}
