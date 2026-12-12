//! 本机控制接口：命令行和有头版界面经它查询状态、改 MCP、改权限（只监听 127.0.0.1，带令牌）。

use crate::config::{self, ControlInfo, PendingOp};
use crate::conn::Shared;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use limon_proto::api::{McpServerInput, Permission};
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;

#[derive(Clone)]
struct Ctl {
    sh: Arc<Shared>,
    token: String,
}

fn check(c: &Ctl, h: &HeaderMap) -> Result<(), Response> {
    let ok = h.get("authorization").and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer ")).map(|t| limon_crypto::ct_eq(t.as_bytes(), c.token.as_bytes())).unwrap_or(false);
    if ok {
        Ok(())
    } else {
        Err((StatusCode::UNAUTHORIZED, Json(json!({"error": "unauthorized"}))).into_response())
    }
}

pub async fn serve(sh: Arc<Shared>) -> anyhow::Result<()> {
    let token = limon_crypto::random_token(24);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    config::save_control(&sh.dir, &ControlInfo { port, token: token.clone(), pid: std::process::id() })?;
    let c = Ctl { sh, token };
    let app = Router::new()
        .route("/status", get(status))
        .route("/mcp", get(list_mcp).post(add_mcp))
        .route("/mcp/{id}", put(put_mcp).delete(del_mcp))
        .route("/permission", put(set_permission))
        .route("/update", post(update))
        .route("/browser", get(get_browser).put(put_browser))
        .route("/browser/sites/{site}", axum::routing::delete(del_site))
        .route("/browser/clear", post(clear_browser))
        .with_state(c);
    axum::serve(listener, app).await?;
    Ok(())
}

pub fn status_value(sh: &Shared) -> Value {
    let s = sh.status.lock().clone();
    let states: std::collections::HashMap<String, limon_mcp::ServerState> = sh.mcp.states().into_iter().collect();
    let mcp: Vec<Value> = sh
        .mcp_configs
        .lock()
        .iter()
        .map(|m| {
            let st = states.get(&m.id).cloned().unwrap_or_default();
            let mut v = serde_json::to_value(&m.config).unwrap_or(json!({}));
            v["id"] = json!(m.id);
            v["state"] = json!(st.state);
            v["error"] = json!(st.error);
            v["tools"] = json!(st.tools.len());
            v
        })
        .collect();
    let pending = config::load_pending(&sh.dir).len();
    let (screen, access) = limon_tools::permissions();
    let idle_secs = crate::update::idle_for(sh).map(|d| d.as_secs());
    let auto_update = sh.config().map(|c| c.auto_update).unwrap_or(true);
    json!({"version": limon_proto::version(), "status": s, "update": sh.update.lock().clone(), "auto_update": auto_update, "idle_secs": idle_secs, "mcp": mcp, "pending_changes": pending, "data_dir": sh.dir.display().to_string(), "permissions": {"screen_recording": screen, "accessibility": access}})
}

async fn status(State(c): State<Ctl>, h: HeaderMap) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    Json(status_value(&c.sh)).into_response()
}

async fn list_mcp(State(c): State<Ctl>, h: HeaderMap) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    Json(json!(c.sh.mcp_configs.lock().clone())).into_response()
}

async fn add_mcp(State(c): State<Ctl>, h: HeaderMap, Json(m): Json<McpServerInput>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    c.sh.mcp_op(PendingOp::Upsert { id: None, server: m });
    Json(json!({"ok": true})).into_response()
}

async fn put_mcp(State(c): State<Ctl>, h: HeaderMap, Path(id): Path<String>, Json(m): Json<McpServerInput>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    c.sh.mcp_op(PendingOp::Upsert { id: Some(id), server: m });
    Json(json!({"ok": true})).into_response()
}

async fn del_mcp(State(c): State<Ctl>, h: HeaderMap, Path(id): Path<String>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    c.sh.mcp_op(PendingOp::Delete { id });
    Json(json!({"ok": true})).into_response()
}

#[derive(Deserialize)]
struct PermReq {
    permission: Permission,
}

async fn set_permission(State(c): State<Ctl>, h: HeaderMap, Json(p): Json<PermReq>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    if let Some(mut cfg) = c.sh.config() {
        cfg.local_max_permission = p.permission;
        if cfg.save(&c.sh.dir).is_err() {
            return (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": "保存失败"}))).into_response();
        }
    }
    c.sh.status.lock().local_max_permission = p.permission;
    c.sh.send(limon_proto::worker::WorkerToServer::SetLocalPermission { permission: p.permission });
    Json(json!({"ok": true})).into_response()
}

#[derive(Deserialize, Default)]
struct UpdateReq {
    /// true：只检查（有新版本就下载好，按自动升级规则换）；默认立即升级
    #[serde(default)]
    check: bool,
}

async fn update(State(c): State<Ctl>, h: HeaderMap, body: Option<Json<UpdateReq>>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    if body.map(|b| b.0.check).unwrap_or(false) {
        c.sh.check_now.notify_one();
    } else {
        c.sh.update_now.notify_one();
    }
    Json(json!({"ok": true})).into_response()
}

pub fn browser_value(sh: &Shared) -> Value {
    let cfg = sh.config().map(|c| c.browser).unwrap_or_default();
    json!({"status": sh.browser.status(), "always_sites": cfg.always_sites, "profile_dir": sh.browser.profile_dir().display().to_string()})
}

async fn get_browser(State(c): State<Ctl>, h: HeaderMap) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    Json(browser_value(&c.sh)).into_response()
}

#[derive(Deserialize)]
struct BrowserReq {
    enabled: Option<bool>,
    headed: Option<bool>,
}

async fn put_browser(State(c): State<Ctl>, h: HeaderMap, Json(b): Json<BrowserReq>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    let Some(mut cfg) = c.sh.config() else { return (StatusCode::BAD_REQUEST, Json(json!({"error": "还没有加入服务器"}))).into_response() };
    let mut restart = false;
    if let Some(e) = b.enabled {
        restart |= !e && cfg.browser.enabled;
        cfg.browser.enabled = e;
    }
    if let Some(hd) = b.headed {
        restart |= hd != cfg.browser.headed;
        cfg.browser.headed = hd;
    }
    if cfg.save(&c.sh.dir).is_err() {
        return (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": "保存失败"}))).into_response();
    }
    c.sh.browser.settings_changed(restart).await;
    Json(browser_value(&c.sh)).into_response()
}

async fn del_site(State(c): State<Ctl>, h: HeaderMap, Path(site): Path<String>) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    if let Some(mut cfg) = c.sh.config() {
        cfg.browser.always_sites.retain(|s| *s != site);
        if cfg.save(&c.sh.dir).is_err() {
            return (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": "保存失败"}))).into_response();
        }
    }
    Json(browser_value(&c.sh)).into_response()
}

async fn clear_browser(State(c): State<Ctl>, h: HeaderMap) -> Response {
    if let Err(r) = check(&c, &h) {
        return r;
    }
    match c.sh.browser.clear_data().await {
        Ok(()) => Json(json!({"ok": true})).into_response(),
        Err(e) => (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": format!("清除失败：{e:#}")}))).into_response(),
    }
}

/// 命令行调用正在运行的服务。
pub async fn call(dir: &std::path::Path, method: &str, path: &str, body: Option<Value>) -> anyhow::Result<Value> {
    let info = config::load_control(dir).ok_or_else(|| anyhow::anyhow!("worker 服务没有在运行"))?;
    let http = reqwest::Client::builder().no_proxy().timeout(std::time::Duration::from_secs(10)).build()?;
    let url = format!("http://127.0.0.1:{}{path}", info.port);
    let mut rb = match method {
        "POST" => http.post(&url),
        "PUT" => http.put(&url),
        "DELETE" => http.delete(&url),
        _ => http.get(&url),
    }
    .bearer_auth(&info.token);
    if let Some(b) = body {
        rb = rb.json(&b);
    }
    let r = rb.send().await.map_err(|_| anyhow::anyhow!("worker 服务没有在运行"))?;
    anyhow::ensure!(r.status().is_success(), "worker 服务返回 {}", r.status());
    Ok(r.json().await?)
}
