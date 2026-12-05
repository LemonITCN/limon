//! 带进度的附件上传、原始字节请求体（Skill 附件、导入 zip）：用内核的 upload_with_progress / request_bytes，
//! 进度回调在内核线程触发，经通道交回 GTK 主线程。

use crate::app::{self, ApiError};
use limon_client::ProgressListener;
use serde_json::Value;
use std::sync::Arc;

fn not_logged_in() -> ApiError {
    ApiError { status: 0, code: "unauthorized".into(), message: "还没有登录".into() }
}

struct Progress(async_channel::Sender<(u64, u64)>);

impl ProgressListener for Progress {
    fn on_progress(&self, sent: u64, total: u64) {
        let _ = self.0.try_send((sent, total));
    }
}

/// 上传附件并报告进度（已发送字节, 总字节）。
pub async fn upload(name: String, mime: String, data: Vec<u8>, progress: impl Fn(u64, u64) + 'static) -> Result<Value, ApiError> {
    let c = app::client().ok_or_else(not_logged_in)?;
    let (tx, rx) = async_channel::unbounded::<(u64, u64)>();
    gtk::glib::spawn_future_local(async move {
        while let Ok((a, b)) = rx.recv().await {
            progress(a, b);
        }
    });
    match c.upload_with_progress(name, mime, data, Arc::new(Progress(tx))).await {
        Ok(t) => Ok(serde_json::from_str(&t).unwrap_or(Value::Null)),
        Err(e) => Err(app::global_error(e.into())),
    }
}

/// 请求体是原始字节（Skill 附件 PUT、导入 zip POST），返回 JSON。
pub async fn send_bytes(method: &'static str, path: String, data: Vec<u8>, content_type: &'static str) -> Result<Value, ApiError> {
    let c = app::client().ok_or_else(not_logged_in)?;
    match c.request_bytes(method.into(), path, data, content_type.into()).await {
        Ok(b) => Ok(serde_json::from_slice(&b).unwrap_or(Value::Null)),
        Err(e) => Err(app::global_error(e.into())),
    }
}

/// 把路径里的每一段做 URL 编码（Skill 附件路径可能带中文、空格）。
pub fn encode_path(p: &str) -> String {
    p.split('/').map(encode_query).collect::<Vec<_>>().join("/")
}

/// 查询参数值的 URL 编码（斜杠也编码）。
pub fn encode_query(s: &str) -> String {
    s.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}
