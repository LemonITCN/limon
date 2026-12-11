//! Worker：注册、长连接、远程执行工具、信息推送（docs/spec.md 5）。

use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St, WorkerConn};
use crate::tls::PeerAddr;
use axum::extract::ws::{Message as WsMsg, WebSocket, WebSocketUpgrade};
use axum::extract::{ConnectInfo, State};
use axum::response::Response;
use axum::routing::{get, post};
use axum::{Json, Router};
use futures::StreamExt;
use limon_proto::api::*;
use limon_proto::worker::*;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

pub fn routes() -> Router<St> {
    Router::new()
        .route("/worker/enroll", post(enroll))
        .route("/worker/qr-join", post(qr_join_create))
        .route("/worker/qr-join/scan", post(qr_join_scan))
        .route("/worker/qr-join/approve", post(qr_join_approve))
        .route("/worker/qr-join/{id}", get(qr_join_poll))
        .route("/worker/ws", get(ws_handler))
        .route("/worker/download/{token}", get(download))
}

// ---------------- 扫码加入（docs/api.md 4.3） ----------------

const QR_JOIN_TTL: Duration = Duration::from_secs(300);
/// 扫码确认后签发的一次性注册令牌有效期
const QR_ENROLL_TTL_MS: i64 = 10 * 60_000;

#[derive(serde::Deserialize)]
struct QrJoinReq {
    #[serde(default)]
    name: String,
    #[serde(default)]
    platform: String,
    #[serde(default)]
    hostname: String,
}

async fn qr_join_create(State(st): State<St>, ConnectInfo(PeerAddr(addr)): ConnectInfo<PeerAddr>, Json(req): Json<QrJoinReq>) -> ApiResult<Json<serde_json::Value>> {
    let ip = crate::auth::ip_string(addr.ip());
    if !st.rate.check(&format!("qr-join:{ip}"), 10, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let meta = serde_json::json!({"name": crate::auth::clip(&req.name, 60), "platform": crate::auth::clip(&req.platform, 40), "hostname": crate::auth::clip(&req.hostname, 100)});
    let c = crate::qr::create(crate::qr::Kind::Worker, QR_JOIN_TTL, &ip, meta)?;
    Ok(Json(serde_json::json!({"id": c.id, "code": c.code, "poll_key": c.poll_key, "expires_at": c.expires_at})))
}

#[derive(serde::Deserialize)]
struct PollQ {
    #[serde(default)]
    key: String,
}

async fn qr_join_poll(
    State(st): State<St>,
    ConnectInfo(PeerAddr(addr)): ConnectInfo<PeerAddr>,
    axum::extract::Path(id): axum::extract::Path<String>,
    axum::extract::Query(q): axum::extract::Query<PollQ>,
) -> ApiResult<Json<serde_json::Value>> {
    use crate::qr::Status;
    let ip = crate::auth::ip_string(addr.ip());
    if !st.rate.check(&format!("qr-poll:{ip}"), 240, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let Some(r) = crate::qr::poll(crate::qr::Kind::Worker, &id, &q.key) else { return Ok(Json(serde_json::json!({"status": "expired"}))) };
    Ok(Json(match r.status {
        Status::Pending | Status::Denied => serde_json::json!({"status": r.status.as_str()}),
        Status::Scanned => serde_json::json!({"status": "scanned", "user": crate::auth::qr_user_brief(&st, r.user_id.as_deref()).await}),
        Status::Approved => serde_json::json!({"status": "approved", "enroll_token": r.result["enroll_token"]}),
    }))
}

#[derive(serde::Deserialize)]
struct QrScanReq {
    id: String,
    code: String,
}

async fn qr_join_scan(State(st): State<St>, a: crate::auth::Auth, Json(req): Json<QrScanReq>) -> ApiResult<Json<serde_json::Value>> {
    if !st.rate.check(&format!("qr-scan:{}", a.user.id), 30, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let r = crate::qr::scan(crate::qr::Kind::Worker, req.id.trim(), req.code.trim(), &a.user.id)?;
    Ok(Json(serde_json::json!({"name": r.meta["name"], "platform": r.meta["platform"], "hostname": r.meta["hostname"], "ip": r.ip, "kind": "worker"})))
}

#[derive(serde::Deserialize)]
struct QrApproveReq {
    id: String,
    code: String,
    approve: bool,
    #[serde(default)]
    name: Option<String>,
}

async fn qr_join_approve(State(st): State<St>, a: crate::auth::Auth, Json(req): Json<QrApproveReq>) -> ApiResult<Json<serde_json::Value>> {
    if !st.rate.check(&format!("qr-scan:{}", a.user.id), 30, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let (id, code) = (req.id.trim(), req.code.trim());
    let r = crate::qr::check(crate::qr::Kind::Worker, id, code, &a.user.id)?;
    if !req.approve {
        crate::qr::finish(crate::qr::Kind::Worker, id, code, &a.user.id, false, serde_json::Value::Null)?;
        return Ok(Json(serde_json::json!({"ok": true})));
    }
    // 为扫码确认的用户新建一次性注册令牌：只分配给这个用户，10 分钟有效
    let name = req.name.as_deref().map(|n| crate::auth::clip(n, 60)).filter(|n| !n.is_empty()).unwrap_or_else(|| r.meta["name"].as_str().unwrap_or("").to_string());
    let token = limon_crypto::random_token(24);
    let eid = new_id();
    let now = now_ms();
    let (eid2, h, n2, users, by) = (eid.clone(), limon_crypto::sha256_hex(token.as_bytes()), name.clone(), serde_json::to_string(&vec![a.user.id.clone()]).unwrap_or_default(), a.user.username.clone());
    st.db
        .call(move |c| c.execute("INSERT INTO enrollments(id, token_hash, name, users, created_by, created_at, expires_at) VALUES(?1,?2,?3,?4,?5,?6,?7)", params![eid2, h, n2, users, by, now, now + QR_ENROLL_TTL_MS]))
        .await?;
    if let Err(e) = crate::qr::finish(crate::qr::Kind::Worker, id, code, &a.user.id, true, serde_json::json!({"enroll_token": token})) {
        let eid2 = eid.clone();
        let _ = st.db.call(move |c| c.execute("DELETE FROM enrollments WHERE id = ?1", params![eid2])).await;
        return Err(e);
    }
    crate::audit::log(&st, &a.user.username, "worker_qr_join", &eid, &name, r.ip.clone()).await;
    Ok(Json(serde_json::json!({"ok": true})))
}

/// 让 worker 来取的文件。
#[derive(Clone, Debug)]
pub enum DlSource {
    Attachment(String),
    SkillFile(String, String),
}

fn downloads() -> &'static parking_lot::Mutex<std::collections::HashMap<String, (String, DlSource, std::time::Instant)>> {
    static M: std::sync::OnceLock<parking_lot::Mutex<std::collections::HashMap<String, (String, DlSource, std::time::Instant)>>> = std::sync::OnceLock::new();
    M.get_or_init(Default::default)
}

/// 一次性、15 分钟有效、只给这台 worker 用的下载令牌。
pub fn new_download(worker_id: &str, src: DlSource) -> String {
    let t = limon_crypto::random_token(24);
    let mut m = downloads().lock();
    m.retain(|_, v| v.2.elapsed() < std::time::Duration::from_secs(900));
    m.insert(t.clone(), (worker_id.to_string(), src, std::time::Instant::now()));
    t
}

/// 校验 worker 的签名请求头 `X-Limon-Worker: <worker_id>.<毫秒时间>.<签名>`，返回 worker_id。
pub async fn verify_worker_header(st: &St, h: &axum::http::HeaderMap) -> Option<String> {
    let v = h.get("x-limon-worker")?.to_str().ok()?;
    let parts: Vec<&str> = v.split('.').collect();
    if parts.len() != 3 {
        return None;
    }
    let ts: i64 = parts[1].parse().ok()?;
    if (now_ms() - ts).abs() > 300_000 {
        return None;
    }
    let wid = parts[0].to_string();
    let w2 = wid.clone();
    let pk: Vec<u8> = st.db.call(move |c| c.query_row("SELECT sign_pub FROM workers WHERE id = ?1", params![w2], |r| r.get(0)).optional()).await.ok()??;
    let sig = limon_crypto::unb64(parts[2]).ok()?;
    limon_crypto::verify(&pk, &http_auth_message(&wid, ts), &sig).ok()?;
    Some(wid)
}

async fn download(State(st): State<St>, headers: axum::http::HeaderMap, axum::extract::Path(token): axum::extract::Path<String>) -> ApiResult<axum::response::Response> {
    let wid = verify_worker_header(&st, &headers).await.ok_or_else(ApiErr::unauthorized)?;
    let entry = downloads().lock().get(&token).cloned();
    let (owner, src, at) = entry.ok_or_else(|| ApiErr::not_found("文件"))?;
    if owner != wid || at.elapsed() > std::time::Duration::from_secs(900) {
        return Err(ApiErr::not_found("文件"));
    }
    let data = match &src {
        DlSource::Attachment(id) => crate::sessions::read_attachment(&st, id).await,
        DlSource::SkillFile(id, path) => crate::skills::read_file(&st, id, path).await?,
    }
    .ok_or_else(|| ApiErr::not_found("文件"))?;
    // 支持断点续传（Range），下完由 worker 核对 SHA-256
    let total = data.len();
    if let Some(start) = headers.get(axum::http::header::RANGE).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("bytes=")).and_then(|r| r.split('-').next()).and_then(|s| s.parse::<usize>().ok()) {
        if start < total {
            return axum::response::Response::builder()
                .status(axum::http::StatusCode::PARTIAL_CONTENT)
                .header(axum::http::header::CONTENT_TYPE, "application/octet-stream")
                .header(axum::http::header::CONTENT_RANGE, format!("bytes {start}-{}/{total}", total - 1))
                .body(axum::body::Body::from(data[start..].to_vec()))
                .map_err(ApiErr::internal);
        }
    }
    axum::response::Response::builder().header(axum::http::header::CONTENT_TYPE, "application/octet-stream").body(axum::body::Body::from(data)).map_err(ApiErr::internal)
}

/// 注册码：`limon-join:<base64url(JSON {s: 服务器地址, t: 令牌})>`
pub fn make_join_code(address: &str, token: &str) -> String {
    let j = serde_json::json!({"s": address, "t": token}).to_string();
    format!("limon-join:{}", limon_crypto::b64url(j.as_bytes()))
}

async fn enroll(State(st): State<St>, ConnectInfo(PeerAddr(addr)): ConnectInfo<PeerAddr>, Json(req): Json<EnrollReq>) -> ApiResult<Json<EnrollResp>> {
    let ip = crate::auth::ip_string(addr.ip());
    if !st.rate.check(&format!("enroll:{ip}"), 10, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let sign_pub = limon_crypto::unb64(&req.sign_pub).map_err(|_| ApiErr::invalid("公钥格式不对"))?;
    ensure(sign_pub.len() == 32, "公钥长度不对")?;
    let h = limon_crypto::sha256_hex(req.token.trim().as_bytes());
    let now = now_ms();
    let worker_id = new_id();
    let (wid, hostname, os, arch, ip2) = (worker_id.clone(), crate::auth::clip(&req.hostname, 100), crate::auth::clip(&req.os, 40), crate::auth::clip(&req.arch, 20), ip.clone());
    let req_name = crate::auth::clip(&req.name, 60);
    let name = st
        .db
        .call(move |c| {
            let tx = c.transaction()?;
            let row: Option<(String, String, String, i64, Option<String>)> = tx
                .query_row("SELECT id, name, users, expires_at, used_by FROM enrollments WHERE token_hash = ?1", params![h], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))
                .optional()?;
            let Some((eid, ename, users, exp, used)) = row else { return Ok(None) };
            if used.is_some() || exp < now {
                return Ok(None);
            }
            let name = if !req_name.is_empty() { req_name } else if !ename.is_empty() { ename } else if !hostname.is_empty() { hostname.clone() } else { "Worker".to_string() };
            tx.execute("INSERT INTO workers(id, name, hostname, os, arch, sign_pub, created_at, last_ip) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)", params![wid, name, hostname, os, arch, sign_pub, now, ip2])?;
            tx.execute("UPDATE enrollments SET used_by = ?1 WHERE id = ?2", params![wid, eid])?;
            for u in serde_json::from_str::<Vec<String>>(&users).unwrap_or_default() {
                tx.execute("INSERT OR IGNORE INTO worker_users(worker_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![wid, u])?;
            }
            tx.commit()?;
            Ok(Some(name))
        })
        .await?;
    let name = name.ok_or_else(|| ApiErr::invalid("注册码无效或已过期，请在管理后台重新生成"))?;
    crate::audit::log(&st, "worker", "worker_enroll", &worker_id, &name, ip).await;
    tracing::info!("新 worker 加入：{name}（{worker_id}）");
    Ok(Json(EnrollResp { worker_id, name }))
}

async fn ws_handler(State(st): State<St>, ConnectInfo(PeerAddr(addr)): ConnectInfo<PeerAddr>, ws: WebSocketUpgrade) -> Response {
    ws.max_message_size(48 << 20).on_upgrade(move |sock| async move {
        if let Err(e) = worker_conn(st, sock, crate::auth::ip_string(addr.ip())).await {
            tracing::debug!("worker 连接结束：{e:#}");
        }
    })
}

async fn recv_json<T: serde::de::DeserializeOwned>(sock: &mut WebSocket) -> anyhow::Result<T> {
    loop {
        match tokio::time::timeout(Duration::from_secs(20), sock.next()).await? {
            Some(Ok(WsMsg::Text(t))) => return Ok(serde_json::from_str(&t)?),
            Some(Ok(WsMsg::Ping(_))) | Some(Ok(WsMsg::Pong(_))) => continue,
            _ => anyhow::bail!("连接断开"),
        }
    }
}

async fn send_json(sock: &mut WebSocket, v: &ServerToWorker) -> anyhow::Result<()> {
    sock.send(WsMsg::Text(serde_json::to_string(v)?.into())).await?;
    Ok(())
}

async fn worker_conn(st: St, mut sock: WebSocket, ip: String) -> anyhow::Result<()> {
    let nonce = limon_crypto::random_token(32);
    send_json(&mut sock, &ServerToWorker::Challenge { nonce: nonce.clone() }).await?;
    let hello = match recv_json::<WorkerToServer>(&mut sock).await? {
        WorkerToServer::Auth(h) => h,
        _ => anyhow::bail!("第一条消息必须是 auth"),
    };
    let wid = hello.worker_id.clone();
    let row: Option<(String, Vec<u8>, String)> = st.db.call(move |c| c.query_row("SELECT name, sign_pub, max_permission FROM workers WHERE id = ?1", params![wid], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()).await?;
    let Some((name, sign_pub, max_perm)) = row else {
        let _ = send_json(&mut sock, &ServerToWorker::Revoked {}).await;
        anyhow::bail!("worker {} 不存在或已被删除", hello.worker_id);
    };
    let sig = limon_crypto::unb64(&hello.signature)?;
    if limon_crypto::verify(&sign_pub, &auth_message(&hello.worker_id, &nonce), &sig).is_err() {
        anyhow::bail!("worker {} 签名不对", hello.worker_id);
    }
    let worker_id = hello.worker_id.clone();
    {
        let (wid, h, ip2, now) = (worker_id.clone(), hello.clone(), ip.clone(), now_ms());
        st.db
            .call(move |c| {
                c.execute(
                    "UPDATE workers SET hostname = ?1, os = ?2, arch = ?3, version = ?4, has_gui = ?5, local_max_permission = ?6, last_seen = ?7, last_ip = ?8 WHERE id = ?9",
                    params![crate::auth::clip(&h.hostname, 100), crate::auth::clip(&h.os, 40), crate::auth::clip(&h.arch, 20), crate::auth::clip(&h.version, 30), h.has_gui as i64, h.local_max_permission.as_str(), now, ip2, wid],
                )
            })
            .await?;
    }
    let (tx, mut rx) = mpsc::unbounded_channel::<ServerToWorker>();
    let conn_id = st.conn_id();
    st.worker_browser.write().insert(worker_id.clone(), hello.browser.clone());
    if st.workers.write().insert(worker_id.clone(), WorkerConn { conn_id, tx: tx.clone(), has_gui: hello.has_gui }).is_some() {
        fail_pending(&st, &worker_id);
    }
    tracing::info!("worker 上线：{name}（{worker_id}，{} {}，版本 {}）", hello.os, hello.arch, hello.version);
    let _ = tx.send(ServerToWorker::Welcome { worker: WelcomeWorker { id: worker_id.clone(), name: name.clone(), max_permission: Permission::parse(&max_perm).unwrap_or_default() }, server_version: limon_proto::version().into() });
    crate::mcp::push_worker(&st, &worker_id).await;
    broadcast_worker(&st, &worker_id).await;
    crate::tasks::worker_online(&st, &worker_id).await;

    let mut ping = tokio::time::interval(Duration::from_secs(25));
    let mut last_rx = std::time::Instant::now();
    let r: anyhow::Result<()> = async {
        loop {
            tokio::select! {
                m = rx.recv() => {
                    let Some(m) = m else { break };
                    let revoked = matches!(m, ServerToWorker::Revoked {});
                    sock.send(WsMsg::Text(serde_json::to_string(&m)?.into())).await?;
                    if revoked { break; }
                }
                m = sock.next() => {
                    last_rx = std::time::Instant::now();
                    match m {
                        Some(Ok(WsMsg::Text(t))) => match serde_json::from_str::<WorkerToServer>(&t) {
                            Ok(msg) => handle(&st, &worker_id, msg).await,
                            Err(e) => tracing::warn!("worker {worker_id} 消息格式不对：{e}"),
                        },
                        Some(Ok(WsMsg::Close(_))) | None | Some(Err(_)) => break,
                        _ => {}
                    }
                }
                _ = ping.tick() => {
                    if last_rx.elapsed() > Duration::from_secs(90) {
                        anyhow::bail!("worker 心跳超时");
                    }
                    sock.send(WsMsg::Text(serde_json::to_string(&ServerToWorker::Ping)?.into())).await?;
                }
            }
        }
        Ok(())
    }
    .await;
    let mine = {
        let mut w = st.workers.write();
        if w.get(&worker_id).map(|c| c.conn_id) == Some(conn_id) {
            w.remove(&worker_id);
            true
        } else {
            false
        }
    };
    if mine {
        tracing::info!("worker 下线：{name}（{worker_id}）");
        let (wid, now) = (worker_id.clone(), now_ms());
        let _ = st.db.call(move |c| c.execute("UPDATE workers SET last_seen = ?1 WHERE id = ?2", params![now, wid])).await;
        fail_pending(&st, &worker_id);
        broadcast_worker(&st, &worker_id).await;
    }
    r
}

/// worker 断线：等它回结果的工具调用全部按失败返回。
fn fail_pending(st: &St, worker_id: &str) {
    let mut m = st.tool_calls.lock();
    let ids: Vec<String> = m.iter().filter(|(_, (w, _))| w == worker_id).map(|(k, _)| k.clone()).collect();
    for id in ids {
        if let Some((_, tx)) = m.remove(&id) {
            let _ = tx.send(ToolResult { call_id: id, ok: false, text: "worker 断开连接，没有执行完".into(), ..Default::default() });
        }
    }
}

async fn handle(st: &St, worker_id: &str, msg: WorkerToServer) {
    match msg {
        WorkerToServer::Auth(_) | WorkerToServer::Pong => {}
        WorkerToServer::BrowserStatus { browser } => {
            let changed = st.worker_browser.write().insert(worker_id.to_string(), browser.clone()).map(|o| o.enabled != browser.enabled).unwrap_or(true);
            if changed {
                broadcast_worker(st, worker_id).await;
            }
        }
        WorkerToServer::ToolResult(r) => {
            let mut m = st.tool_calls.lock();
            if m.get(&r.call_id).map(|(w, _)| w == worker_id).unwrap_or(false) {
                if let Some((_, tx)) = m.remove(&r.call_id) {
                    let _ = tx.send(*r);
                }
            }
        }
        WorkerToServer::McpStatus { servers } => {
            st.worker_mcp.write().insert(worker_id.to_string(), servers.into_iter().map(|s| (s.id.clone(), s)).collect());
        }
        WorkerToServer::McpUpsert { id, server } => {
            let r = match id {
                Some(id) => match crate::mcp::worker_mcp_owned(st, worker_id, &id).await {
                    Ok(old) => crate::mcp::update(st, &old, server, None).await,
                    Err(e) => Err(e),
                },
                None => crate::mcp::create(st, crate::mcp::NewMcp { scope: "worker", worker_id: Some(worker_id.to_string()), owner_id: None, all_users: true, users: vec![] }, server).await.map(|_| ()),
            };
            if let Err(e) = r {
                tracing::warn!("worker {worker_id} 改 MCP 失败：{}", e.message);
            }
        }
        WorkerToServer::McpDelete { id } => {
            if let Ok(old) = crate::mcp::worker_mcp_owned(st, worker_id, &id).await {
                let _ = crate::mcp::delete(st, &old).await;
            }
        }
        WorkerToServer::SetLocalPermission { permission } => {
            let wid = worker_id.to_string();
            let _ = st.db.call(move |c| c.execute("UPDATE workers SET local_max_permission = ?1 WHERE id = ?2", params![permission.as_str(), wid])).await;
            broadcast_worker(st, worker_id).await;
        }
    }
}

/// 请 worker 执行一个工具并等结果。
pub async fn call_tool(st: &St, worker_id: &str, mut req: ToolCallReq, timeout: Duration, cancel: &limon_llm::tokio_util_cancel::Token) -> ToolResult {
    if req.call_id.is_empty() {
        req.call_id = new_id();
    }
    let call_id = req.call_id.clone();
    let (tx, rx) = oneshot::channel();
    st.tool_calls.lock().insert(call_id.clone(), (worker_id.to_string(), tx));
    if !st.send_worker(worker_id, ServerToWorker::ToolCall(Box::new(req))) {
        st.tool_calls.lock().remove(&call_id);
        return ToolResult { call_id, ok: false, text: "worker 不在线".into(), ..Default::default() };
    }
    let r = tokio::select! {
        r = tokio::time::timeout(timeout, rx) => match r {
            Ok(Ok(v)) => v,
            Ok(Err(_)) => ToolResult { call_id: call_id.clone(), ok: false, text: "worker 断开连接".into(), ..Default::default() },
            Err(_) => {
                st.send_worker(worker_id, ServerToWorker::Cancel { call_id: call_id.clone() });
                ToolResult { call_id: call_id.clone(), ok: false, text: format!("worker 执行超时（{} 秒）", timeout.as_secs()), ..Default::default() }
            }
        },
        _ = cancel.cancelled() => {
            st.send_worker(worker_id, ServerToWorker::Cancel { call_id: call_id.clone() });
            ToolResult { call_id: call_id.clone(), ok: false, text: "已取消".into(), ..Default::default() }
        }
    };
    st.tool_calls.lock().remove(&call_id);
    r
}

// ---------------- worker 信息 ----------------

pub const WORKER_COLS: &str = "w.id, w.name, w.hostname, w.os, w.arch, w.version, w.has_gui, w.max_permission, w.local_max_permission, w.last_seen, (SELECT COUNT(*) FROM mcp_servers m WHERE m.worker_id = w.id)";

pub fn worker_from_row(st: &St, r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<WorkerInfo> {
    let id: String = r.get(0)?;
    let max = Permission::parse(&r.get::<_, String>(7)?).unwrap_or_default();
    let local = Permission::parse(&r.get::<_, String>(8)?).unwrap_or_default();
    let version: String = r.get(5)?;
    let latest = st.updates.latest_version("worker");
    Ok(WorkerInfo {
        browser: st.worker_online(&id) && st.worker_browser.read().get(&id).map(|b| b.enabled).unwrap_or(false),
        online: st.worker_online(&id),
        update_version: latest.filter(|l| !version.is_empty() && limon_proto::release::version_newer(l, &version)),
        id,
        name: r.get(1)?,
        hostname: r.get(2)?,
        os: r.get(3)?,
        arch: r.get(4)?,
        version,
        has_gui: r.get::<_, i64>(6)? != 0,
        max_permission: max.min(local),
        last_seen: r.get(9)?,
        mcp_count: r.get(10)?,
    })
}

pub async fn worker_info(st: &St, id: &str) -> ApiResult<Option<WorkerInfo>> {
    let (st2, id2) = (st.clone(), id.to_string());
    Ok(st.db.call(move |c| c.query_row(&format!("SELECT {WORKER_COLS} FROM workers w WHERE w.id = ?1"), params![id2], |r| worker_from_row(&st2, r)).optional()).await?)
}

/// 分配给用户的全部 worker。
pub async fn user_workers(st: &St, user_id: &str) -> ApiResult<Vec<WorkerInfo>> {
    let (st2, uid) = (st.clone(), user_id.to_string());
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT {WORKER_COLS} FROM workers w JOIN worker_users wu ON wu.worker_id = w.id WHERE wu.user_id = ?1 ORDER BY w.name"))?;
            let v = q.query_map(params![uid], |r| worker_from_row(&st2, r))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

pub async fn user_has_worker(st: &St, user_id: &str, worker_id: &str) -> ApiResult<bool> {
    let (u, w) = (user_id.to_string(), worker_id.to_string());
    let r: Option<i64> = st.db.call(move |c| c.query_row("SELECT 1 FROM worker_users WHERE user_id = ?1 AND worker_id = ?2", params![u, w], |r| r.get(0)).optional()).await?;
    Ok(r.is_some())
}

/// 把 worker 的最新信息推给分配了它的用户。
pub async fn broadcast_worker(st: &St, worker_id: &str) {
    let Ok(Some(info)) = worker_info(st, worker_id).await else { return };
    let wid = worker_id.to_string();
    let users: Vec<String> = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT user_id FROM worker_users WHERE worker_id = ?1")?;
            let v = q.query_map(params![wid], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            Ok(v)
        })
        .await
        .unwrap_or_default();
    for u in users {
        st.to_user(&u, ServerWs::Worker { worker: info.clone() });
    }
}

/// 删除 worker：吊销连接、删数据，会话里的引用去掉。
pub async fn remove_worker(st: &St, worker_id: &str) -> ApiResult<()> {
    st.send_worker(worker_id, ServerToWorker::Revoked {});
    let wid = worker_id.to_string();
    st.db.call(move |c| c.execute("DELETE FROM workers WHERE id = ?1", params![wid])).await?;
    st.workers.write().remove(worker_id);
    st.worker_mcp.write().remove(worker_id);
    fail_pending(st, worker_id);
    Ok(())
}
