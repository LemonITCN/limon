//! 客户端事件流 `/api/ws`（docs/api.md 7）。

use crate::auth::{resolve_token, ClientIp};
use crate::db::params;
use crate::error::ApiErr;
use crate::state::{ClientConn, St};
use axum::extract::ws::{Message as WsMsg, WebSocket, WebSocketUpgrade};
use axum::extract::State;
use axum::http::HeaderMap;
use axum::response::{IntoResponse, Response};
use futures::{SinkExt, StreamExt};
use limon_proto::api::{ClientWs, ServerWs};
use std::collections::HashSet;
use std::time::Duration;
use tokio::sync::mpsc;

pub async fn handler(State(st): State<St>, ClientIp(ip): ClientIp, headers: HeaderMap, ws: WebSocketUpgrade) -> Response {
    let token = headers
        .get(axum::http::header::AUTHORIZATION)
        .and_then(|h| h.to_str().ok())
        .and_then(|h| h.strip_prefix("Bearer "))
        .map(|s| s.trim().to_string())
        // 浏览器的 WebSocket 不能带头：允许放在子协议里（limon.<令牌>）
        .or_else(|| headers.get("sec-websocket-protocol").and_then(|h| h.to_str().ok()).and_then(|p| p.split(',').map(|x| x.trim()).find_map(|x| x.strip_prefix("limon.").map(|t| t.to_string()))));
    // 网页聊天：同源的 Cookie（必须核对 Origin，防跨站 WebSocket 劫持）
    let token = token.or_else(|| if crate::auth::same_origin(&headers) { crate::auth::web_cookie_token(&headers) } else { None });
    let Some(token) = token else { return ApiErr::unauthorized().into_response() };
    let (user, token_id, locked) = match resolve_token(&st, &token, &ip).await {
        Ok(v) => v,
        Err(e) => return e.into_response(),
    };
    if locked {
        return ApiErr::locked().into_response();
    }
    let proto = headers.get("sec-websocket-protocol").and_then(|h| h.to_str().ok()).and_then(|p| p.split(',').map(|x| x.trim().to_string()).find(|x| x.starts_with("limon.")));
    let ws = match proto {
        Some(p) => ws.protocols([p]),
        None => ws,
    };
    ws.on_upgrade(move |sock| conn(st, sock, user.id, token_id, user.role == limon_proto::api::Role::Admin, token, ip))
}

async fn conn(st: St, sock: WebSocket, user_id: String, token_id: String, is_admin: bool, token: String, ip: String) {
    let (tx, mut rx) = mpsc::unbounded_channel::<ServerWs>();
    let id = st.conn_id();
    st.clients.write().insert(id, ClientConn { user_id: user_id.clone(), token_id: token_id.clone(), is_admin, tx: tx.clone(), subs: HashSet::new() });
    let uid = user_id.clone();
    let unread: i64 = st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM notifications WHERE user_id = ?1 AND read = 0", params![uid], |r| r.get(0))).await.unwrap_or(0);
    let _ = tx.send(ServerWs::Hello { unread });
    let (mut sink, mut stream) = sock.split();
    let mut tick = tokio::time::interval(Duration::from_secs(30));
    let mut last = std::time::Instant::now();
    loop {
        tokio::select! {
            m = rx.recv() => {
                let Some(m) = m else { break };
                let locked = matches!(m, ServerWs::Locked);
                let Ok(t) = serde_json::to_string(&m) else { continue };
                if sink.send(WsMsg::Text(t.into())).await.is_err() || locked { break; }
            }
            m = stream.next() => {
                last = std::time::Instant::now();
                match m {
                    Some(Ok(WsMsg::Text(t))) => match serde_json::from_str::<ClientWs>(&t) {
                        Ok(ClientWs::Subscribe { session_id }) => {
                            let ok = crate::sessions::owned_session(&st, &user_id, is_admin, &session_id).await.is_ok();
                            if ok {
                                if let Some(c) = st.clients.write().get_mut(&id) {
                                    if c.subs.len() < 50 { c.subs.insert(session_id); }
                                }
                            }
                        }
                        Ok(ClientWs::Unsubscribe { session_id }) => {
                            if let Some(c) = st.clients.write().get_mut(&id) { c.subs.remove(&session_id); }
                        }
                        Ok(ClientWs::Ping) => {
                            // 心跳也算令牌活跃（「每次进入 App 都验证」靠它判断离开多久）
                            if resolve_token(&st, &token, &ip).await.map(|v| v.2).unwrap_or(true) {
                                let _ = tx.send(ServerWs::Locked);
                            } else {
                                let _ = tx.send(ServerWs::Pong);
                            }
                        }
                        Err(_) => {}
                    },
                    Some(Ok(WsMsg::Close(_))) | None | Some(Err(_)) => break,
                    _ => {}
                }
            }
            _ = tick.tick() => {
                if last.elapsed() > Duration::from_secs(120) { break; }
            }
        }
    }
    st.clients.write().remove(&id);
}
