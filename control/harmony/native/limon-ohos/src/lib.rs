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
        LimonError::Api { status, code, message } => serde_json::json!({ "kind": "api", "status": status, "code": code, "message": message }),
        LimonError::Network { message } => serde_json::json!({ "kind": "network", "status": 0, "code": "", "message": message }),
        LimonError::Invalid { message } => serde_json::json!({ "kind": "invalid", "status": 0, "code": "", "message": message }),
    };
    Error::new(Status::GenericFailure, v.to_string())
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
}

#[napi]
impl Client {
    /// `server` 形如 `host:8443#sha256-…`；`client_name` 形如 `harmony/0.1.0`（请求头 X-Limon-Client）。
    #[napi(constructor)]
    pub fn new(server: String, client_name: String) -> Result<Self> {
        let inner = LimonClient::new(server, client_name).map_err(to_js_err)?;
        Ok(Self { inner })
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
