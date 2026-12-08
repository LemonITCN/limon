//! 最小的 Chrome 调试协议（CDP）客户端：一条浏览器级 WebSocket，标签页用 flatten 会话。

use anyhow::{anyhow, Result};
use futures::{SinkExt, StreamExt};
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{broadcast, mpsc, oneshot};
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use tokio_tungstenite::tungstenite::Message as WsMsg;

#[derive(Clone, Debug)]
pub struct Event {
    pub session: Option<String>,
    pub method: String,
    pub params: Value,
}

type Pending = Arc<Mutex<HashMap<u64, oneshot::Sender<Result<Value, String>>>>>;

pub struct Cdp {
    tx: mpsc::UnboundedSender<String>,
    pending: Pending,
    next: AtomicU64,
    pub events: broadcast::Sender<Event>,
    pub closed: Arc<AtomicBool>,
}

impl Cdp {
    pub async fn connect(url: &str) -> Result<Arc<Cdp>> {
        let mut cfg = WebSocketConfig::default();
        cfg.max_message_size = None;
        cfg.max_frame_size = None;
        let (ws, _) = tokio::time::timeout(Duration::from_secs(10), tokio_tungstenite::connect_async_with_config(url, Some(cfg), false)).await.map_err(|_| anyhow!("连接浏览器超时"))??;
        let (mut sink, mut stream) = ws.split();
        let (tx, mut rx) = mpsc::unbounded_channel::<String>();
        let pending: Pending = Default::default();
        let (events, _) = broadcast::channel(1024);
        let closed = Arc::new(AtomicBool::new(false));
        tokio::spawn(async move {
            while let Some(m) = rx.recv().await {
                if sink.send(WsMsg::Text(m.into())).await.is_err() {
                    break;
                }
            }
        });
        {
            let (pending, events, closed) = (pending.clone(), events.clone(), closed.clone());
            tokio::spawn(async move {
                while let Some(m) = stream.next().await {
                    let Ok(WsMsg::Text(t)) = m else {
                        if m.is_err() {
                            break;
                        }
                        continue;
                    };
                    let Ok(v) = serde_json::from_str::<Value>(&t) else { continue };
                    if let Some(id) = v.get("id").and_then(|x| x.as_u64()) {
                        if let Some(tx) = pending.lock().remove(&id) {
                            let r = match v.get("error") {
                                Some(e) => Err(e.get("message").and_then(|m| m.as_str()).unwrap_or("浏览器报错").to_string()),
                                None => Ok(v.get("result").cloned().unwrap_or(json!({}))),
                            };
                            let _ = tx.send(r);
                        }
                    } else if let Some(method) = v.get("method").and_then(|x| x.as_str()) {
                        let _ = events.send(Event { session: v.get("sessionId").and_then(|s| s.as_str()).map(|s| s.to_string()), method: method.to_string(), params: v.get("params").cloned().unwrap_or(json!({})) });
                    }
                }
                closed.store(true, Ordering::SeqCst);
                for (_, tx) in pending.lock().drain() {
                    let _ = tx.send(Err("浏览器已关闭".into()));
                }
            });
        }
        Ok(Arc::new(Cdp { tx, pending, next: AtomicU64::new(1), events, closed }))
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    pub async fn call(&self, session: Option<&str>, method: &str, params: Value) -> Result<Value> {
        self.call_timeout(session, method, params, Duration::from_secs(30)).await
    }

    pub async fn call_timeout(&self, session: Option<&str>, method: &str, params: Value, t: Duration) -> Result<Value> {
        if self.is_closed() {
            return Err(anyhow!("浏览器已关闭"));
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let mut msg = json!({"id": id, "method": method, "params": params});
        if let Some(s) = session {
            msg["sessionId"] = json!(s);
        }
        let (tx, rx) = oneshot::channel();
        self.pending.lock().insert(id, tx);
        if self.tx.send(msg.to_string()).is_err() {
            self.pending.lock().remove(&id);
            return Err(anyhow!("浏览器已关闭"));
        }
        match tokio::time::timeout(t, rx).await {
            Ok(Ok(Ok(v))) => Ok(v),
            Ok(Ok(Err(e))) => Err(anyhow!("{method}：{e}")),
            Ok(Err(_)) => Err(anyhow!("浏览器已关闭")),
            Err(_) => {
                self.pending.lock().remove(&id);
                Err(anyhow!("浏览器没有响应（{method}）"))
            }
        }
    }

    /// 不等结果（事件处理里回应 Fetch 之类）。
    pub fn fire(&self, session: Option<&str>, method: &str, params: Value) {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let mut msg = json!({"id": id, "method": method, "params": params});
        if let Some(s) = session {
            msg["sessionId"] = json!(s);
        }
        let _ = self.tx.send(msg.to_string());
    }
}
