//! Web 管理后台接口（docs/api.md 10，docs/security.md 2.4）。只给管理员，Cookie + CSRF，强制 TOTP。

use crate::auth::{self, ClientIp, UserRow};
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, LoginTicket, St};
use axum::extract::{FromRequestParts, Path, Query, State};
use axum::http::request::Parts;
use axum::http::{header, HeaderMap, HeaderValue, Method};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post, put};
use axum::{Json, Router};
use limon_proto::api::*;
use serde::Deserialize;
use serde_json::{json, Value};
use std::time::{Duration, Instant};

pub const COOKIE: &str = "limon_admin";
const IDLE_MS: i64 = 30 * 60_000;
const MAX_MS: i64 = 12 * 3600_000;

pub fn routes() -> Router<St> {
    Router::new()
        .route("/setup/state", get(setup_state))
        .route("/setup/admin", post(setup_admin))
        .route("/setup/totp", post(setup_totp))
        .route("/admin/login", post(login))
        .route("/admin/login/totp", post(login_totp))
        .route("/admin/logout", post(logout))
        .route("/admin/me", get(me))
        .route("/admin/me/recovery-codes", post(new_recovery_codes))
        .route("/admin/me/password", post(change_password))
        .route("/admin/overview", get(overview))
        .route("/admin/users", get(users).post(create_user))
        .route("/admin/users/{id}", put(update_user).delete(delete_user))
        .route("/admin/users/{id}/reset-password", post(reset_password))
        .route("/admin/users/{id}/reset-2fa", post(reset_2fa))
        .route("/admin/users/{id}/revoke-tokens", post(revoke_tokens))
        .route("/admin/workers", get(workers))
        .route("/admin/workers/{id}", put(update_worker).delete(delete_worker))
        .route("/admin/workers/{id}/upgrade", post(upgrade_worker))
        .route("/admin/workers/{id}/mcp", get(worker_mcp).post(add_worker_mcp))
        .route("/admin/workers/{id}/mcp/{mid}", put(put_worker_mcp).delete(del_worker_mcp))
        .route("/admin/enrollments", get(enrollments).post(create_enrollment))
        .route("/admin/enrollments/{id}", delete(delete_enrollment))
        .route("/admin/mcp", get(server_mcp).post(add_server_mcp))
        .route("/admin/mcp/{id}", put(put_server_mcp).delete(del_server_mcp))
        .route("/admin/providers", get(providers).post(add_provider))
        .route("/admin/providers/{id}", put(update_provider).delete(delete_provider))
        .route("/admin/providers/{id}/refresh", post(refresh_provider))
        .route("/admin/providers/{id}/models", post(add_model))
        .route("/admin/providers/{id}/models/{model_id}", put(update_model).delete(delete_model))
        .route("/admin/providers/{id}/models/{model_id}/test", post(test_model))
        .route("/admin/search", get(search_list).post(search_add))
        .route("/admin/search/order", put(search_order))
        .route("/admin/search/{id}", put(search_update).delete(search_delete))
        .route("/admin/search/{id}/test", post(search_test))
        .route("/admin/sessions", get(sessions))
        .route("/admin/sessions/{id}/messages", get(session_messages))
        .route("/admin/tasks", get(tasks))
        .route("/admin/tasks/{id}", get(task_one))
        .route("/admin/tasks/{id}/notes", put(task_notes))
        .route("/admin/tasks/{id}/data", get(task_data).put(task_data_put))
        .route("/admin/tasks/{id}/data/delete", post(task_data_delete))
        .route("/admin/tasks/{id}/data/rename", post(task_data_rename))
        .route("/admin/usage", get(usage))
        .route("/admin/audit", get(audit))
        .route("/admin/settings", get(get_settings).put(put_settings))
        .route("/admin/settings/smtp-test", post(smtp_test))
        .route("/admin/storage", get(storage))
        .route("/admin/server", get(server_info))
        .route("/admin/server/update", post(server_update))
}

// ---------------- 会话 Cookie ----------------

pub struct Admin {
    pub user: UserRow,
}

fn cookie_token(h: &HeaderMap) -> Option<String> {
    auth::cookie_value(h, COOKIE)
}

impl FromRequestParts<St> for Admin {
    type Rejection = ApiErr;
    async fn from_request_parts(parts: &mut Parts, st: &St) -> Result<Self, ApiErr> {
        let token = cookie_token(&parts.headers).ok_or_else(ApiErr::unauthorized)?;
        let h = auth::token_hash(&token);
        let now = now_ms();
        let row: Option<(String, String, i64, i64)> = st
            .db
            .call(move |c| c.query_row("SELECT user_id, csrf, created_at, last_seen FROM admin_sessions WHERE token_hash = ?1", params![h], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))).optional())
            .await?;
        let (uid, csrf, created, last) = row.ok_or_else(ApiErr::unauthorized)?;
        let h = auth::token_hash(&token);
        if now - last > IDLE_MS || now - created > MAX_MS {
            st.db.call(move |c| c.execute("DELETE FROM admin_sessions WHERE token_hash = ?1", params![h])).await?;
            return Err(ApiErr::unauthorized());
        }
        if parts.method != Method::GET {
            let given = parts.headers.get("x-limon-csrf").and_then(|v| v.to_str().ok()).unwrap_or("");
            if !limon_crypto::ct_eq(given.as_bytes(), csrf.as_bytes()) {
                return Err(ApiErr::forbidden("请求校验失败，请刷新页面"));
            }
        }
        let user = st.db.call(move |c| auth::load_user(c, &uid)).await?.ok_or_else(ApiErr::unauthorized)?;
        if !user.is_admin() || user.disabled {
            return Err(ApiErr::unauthorized());
        }
        // 被重置过密码的管理员：只能看自己、改密码、退出
        if user.must_change_password {
            let p = parts.uri.path();
            if !(p.ends_with("/admin/me") || p.ends_with("/admin/me/password") || p.ends_with("/admin/logout")) {
                return Err(ApiErr::forbidden("请先修改密码").with_code("password_change_required"));
            }
        }
        if now - last > 15_000 {
            st.db.call(move |c| c.execute("UPDATE admin_sessions SET last_seen = ?1 WHERE token_hash = ?2", params![now, h])).await?;
        }
        Ok(Admin { user })
    }
}

fn set_cookie(token: &str, max_age: i64) -> HeaderValue {
    HeaderValue::from_str(&format!("{COOKIE}={token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age={max_age}")).expect("cookie")
}

async fn start_session(st: &St, user: &UserRow, ip: &str) -> ApiResult<Response> {
    let token = limon_crypto::random_token(32);
    let csrf = limon_crypto::random_token(24);
    let (h, uid, c2, ip2, now) = (auth::token_hash(&token), user.id.clone(), csrf.clone(), ip.to_string(), now_ms());
    st.db.call(move |c| c.execute("INSERT INTO admin_sessions(token_hash, user_id, csrf, ip, created_at, last_seen) VALUES(?1,?2,?3,?4,?5,?5)", params![h, uid, c2, ip2, now])).await?;
    auth::reset_failures(st, &user.id).await;
    crate::audit::log(st, &user.username, "admin_login", "", "", ip.to_string()).await;
    let mut r = Json(json!({"csrf": csrf, "user": user.public(), "must_change_password": user.must_change_password})).into_response();
    r.headers_mut().insert(header::SET_COOKIE, set_cookie(&token, MAX_MS / 1000));
    Ok(r)
}

// ---------------- 初始化 ----------------

async fn admin_count(st: &St) -> ApiResult<i64> {
    Ok(st.db.call(|c| c.query_row("SELECT COUNT(*) FROM users WHERE role = 'admin' AND totp_secret IS NOT NULL", [], |r| r.get(0))).await?)
}

async fn setup_state(State(st): State<St>) -> ApiResult<Json<Value>> {
    Ok(Json(json!({"needs_setup": admin_count(&st).await? == 0, "fingerprint": st.keys.fingerprint, "version": limon_proto::version()})))
}

#[derive(Deserialize)]
struct SetupAdmin {
    setup_token: String,
    username: String,
    password: String,
}

async fn setup_admin(State(st): State<St>, ClientIp(ip): ClientIp, Json(req): Json<SetupAdmin>) -> ApiResult<Json<Value>> {
    if !st.rate.check(&format!("setup:{ip}"), 10, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    ensure(admin_count(&st).await? == 0, "已经初始化过了")?;
    let ok = st.setup_token.lock().as_deref().map(|t| limon_crypto::ct_eq(t.as_bytes(), req.setup_token.trim().as_bytes())).unwrap_or(false);
    ensure(ok, "初始化令牌不对，请用服务器打印的初始化网址打开")?;
    ensure(auth::valid_username(&req.username), "用户名需为 3 到 32 位字母、数字或 ._-")?;
    ensure(auth::valid_password(&req.password), "密码至少 10 位")?;
    let pw = req.password.clone();
    let h = tokio::task::spawn_blocking(move || auth::hash_password(&pw)).await.map_err(ApiErr::internal)??;
    let id = new_id();
    let secret = crate::totp::generate_secret();
    let pending = st.keys.seal(&format!("users.totp_pending:{id}"), &secret);
    let (id2, name, now) = (id.clone(), req.username.trim().to_string(), now_ms());
    st.db
        .call(move |c| {
            // 上次没做完的初始化：删掉未绑定 TOTP 的管理员
            c.execute("DELETE FROM users WHERE role = 'admin' AND totp_secret IS NULL", [])?;
            c.execute("INSERT INTO users(id, username, display_name, role, password_hash, totp_pending, created_at) VALUES(?1,?2,?2,'admin',?3,?4,?5)", params![id2, name, h, pending, now])
        })
        .await?;
    let ticket = auth::new_ticket(&st, LoginTicket { user_id: id, device_name: "setup".into(), platform: "web".into(), admin: true, created: Instant::now(), attempts: 0 });
    Ok(Json(json!({"ticket": ticket, "secret": crate::totp::secret_base32(&secret), "otpauth_url": crate::totp::otpauth_url(&secret, req.username.trim())})))
}

#[derive(Deserialize)]
struct TicketCode {
    ticket: String,
    code: String,
}

async fn setup_totp(State(st): State<St>, ClientIp(ip): ClientIp, Json(req): Json<TicketCode>) -> ApiResult<Response> {
    let t = auth::take_ticket(&st, &req.ticket, true)?;
    let uid = t.user_id.clone();
    let user = st.db.call(move |c| auth::load_user(c, &uid)).await?.ok_or_else(|| ApiErr::invalid("请重新开始初始化"))?;
    let codes = auth::finish_totp(&st, &user, &req.code).await?;
    st.tickets.lock().remove(&req.ticket);
    *st.setup_token.lock() = None;
    let _ = std::fs::remove_file(st.data_dir.join("keys").join("setup.token"));
    let uid = user.id.clone();
    st.db.call(move |c| c.execute("UPDATE users SET twofa_mode = 'login' WHERE id = ?1", params![uid])).await?;
    tracing::info!("初始化完成，管理员 {}", user.username);
    let mut r = start_session(&st, &user, &ip).await?;
    // 把恢复码放进响应（start_session 返回 csrf 与 user）
    let body = json!({"recovery_codes": codes});
    r.headers_mut().insert("x-limon-recovery", HeaderValue::from_static("1"));
    let (parts, b) = r.into_parts();
    let bytes = axum::body::to_bytes(b, 1 << 20).await.map_err(ApiErr::internal)?;
    let mut v: Value = serde_json::from_slice(&bytes).unwrap_or(json!({}));
    v["recovery_codes"] = body["recovery_codes"].clone();
    Ok(Response::from_parts(parts, axum::body::Body::from(v.to_string())))
}

// ---------------- 登录 ----------------

#[derive(Deserialize)]
struct LoginReq {
    username: String,
    password: String,
}

async fn login(State(st): State<St>, ClientIp(ip): ClientIp, Json(req): Json<LoginReq>) -> ApiResult<Json<Value>> {
    let user = auth::check_password(&st, &ip, &req.username, &req.password).await?;
    if !user.is_admin() {
        return Err(ApiErr::forbidden("管理后台只允许管理员登录，请使用 Limon 客户端"));
    }
    let needs_bind = !user.totp_enabled();
    if needs_bind {
        // 管理员还没绑定两步验证（比如命令行刚重置过）：先绑定
        let secret = crate::totp::generate_secret();
        let pending = st.keys.seal(&format!("users.totp_pending:{}", user.id), &secret);
        let uid = user.id.clone();
        st.db.call(move |c| c.execute("UPDATE users SET totp_pending = ?1 WHERE id = ?2", params![pending, uid])).await?;
        let ticket = auth::new_ticket(&st, LoginTicket { user_id: user.id.clone(), device_name: "web".into(), platform: "web".into(), admin: true, created: Instant::now(), attempts: 0 });
        return Ok(Json(json!({"ticket": ticket, "bind": true, "secret": crate::totp::secret_base32(&secret), "otpauth_url": crate::totp::otpauth_url(&secret, &user.username)})));
    }
    let ticket = auth::new_ticket(&st, LoginTicket { user_id: user.id.clone(), device_name: "web".into(), platform: "web".into(), admin: true, created: Instant::now(), attempts: 0 });
    Ok(Json(json!({"ticket": ticket, "bind": false})))
}

async fn login_totp(State(st): State<St>, ClientIp(ip): ClientIp, Json(req): Json<TicketCode>) -> ApiResult<Response> {
    let t = auth::take_ticket(&st, &req.ticket, true)?;
    let uid = t.user_id.clone();
    let user = st.db.call(move |c| auth::load_user(c, &uid)).await?.ok_or_else(ApiErr::unauthorized)?;
    if !user.totp_enabled() {
        let codes = auth::finish_totp(&st, &user, &req.code).await?;
        st.tickets.lock().remove(&req.ticket);
        let r = start_session(&st, &user, &ip).await?;
        let (parts, b) = r.into_parts();
        let bytes = axum::body::to_bytes(b, 1 << 20).await.map_err(ApiErr::internal)?;
        let mut v: Value = serde_json::from_slice(&bytes).unwrap_or(json!({}));
        v["recovery_codes"] = json!(codes);
        return Ok(Response::from_parts(parts, axum::body::Body::from(v.to_string())));
    }
    if !auth::check_second_factor(&st, &user, &req.code).await? {
        return Err(ApiErr::invalid("验证码不对"));
    }
    st.tickets.lock().remove(&req.ticket);
    start_session(&st, &user, &ip).await
}

async fn logout(State(st): State<St>, headers: HeaderMap) -> ApiResult<Response> {
    if let Some(t) = cookie_token(&headers) {
        let h = auth::token_hash(&t);
        st.db.call(move |c| c.execute("DELETE FROM admin_sessions WHERE token_hash = ?1", params![h])).await?;
    }
    let mut r = Json(json!({})).into_response();
    r.headers_mut().insert(header::SET_COOKIE, set_cookie("", 0));
    Ok(r)
}

async fn me(State(st): State<St>, a: Admin, headers: HeaderMap) -> ApiResult<Json<Value>> {
    let t = cookie_token(&headers).unwrap_or_default();
    let h = auth::token_hash(&t);
    let csrf: String = st.db.call(move |c| c.query_row("SELECT csrf FROM admin_sessions WHERE token_hash = ?1", params![h], |r| r.get(0))).await?;
    Ok(Json(json!({"user": a.user.public(), "csrf": csrf, "must_change_password": a.user.must_change_password})))
}

async fn new_recovery_codes(State(st): State<St>, a: Admin) -> ApiResult<Json<Value>> {
    let (plain, hashed) = tokio::task::spawn_blocking(crate::totp::recovery_codes).await.map_err(ApiErr::internal)??;
    let uid = a.user.id.clone();
    st.db.call(move |c| c.execute("UPDATE users SET recovery_codes = ?1 WHERE id = ?2", params![hashed, uid])).await?;
    Ok(Json(json!({"recovery_codes": plain})))
}

#[derive(Deserialize)]
struct PwReq {
    old_password: String,
    new_password: String,
}

async fn change_password(State(st): State<St>, a: Admin, Json(req): Json<PwReq>) -> ApiResult<Json<Value>> {
    ensure(auth::valid_password(&req.new_password), "新密码至少 10 位")?;
    let (hash, old) = (a.user.password_hash.clone(), req.old_password.clone());
    ensure(tokio::task::spawn_blocking(move || auth::verify_password(&old, &hash)).await.unwrap_or(false), "原密码不对")?;
    let new = req.new_password.clone();
    let h = tokio::task::spawn_blocking(move || auth::hash_password(&new)).await.map_err(ApiErr::internal)??;
    let uid = a.user.id.clone();
    st.db.call(move |c| c.execute("UPDATE users SET password_hash = ?1, must_change_password = 0 WHERE id = ?2", params![h, uid])).await?;
    crate::audit::log(&st, &a.user.username, "admin_change_password", "", "", String::new()).await;
    Ok(Json(json!({})))
}

// ---------------- 概览 ----------------

async fn overview(State(st): State<St>, _a: Admin) -> ApiResult<Json<Value>> {
    let since = now_ms() - 86_400_000;
    let (users, workers, sessions, tokens): (i64, i64, i64, (i64, i64)) = st
        .db
        .call(move |c| {
            Ok((
                c.query_row("SELECT COUNT(*) FROM users", [], |r| r.get(0))?,
                c.query_row("SELECT COUNT(*) FROM workers", [], |r| r.get(0))?,
                c.query_row("SELECT COUNT(*) FROM sessions", [], |r| r.get(0))?,
                c.query_row("SELECT COALESCE(SUM(prompt),0), COALESCE(SUM(completion),0) FROM usage WHERE at > ?1", params![since], |r| Ok((r.get(0)?, r.get(1)?)))?,
            ))
        })
        .await?;
    Ok(Json(json!({
        "users": users, "workers": workers, "workers_online": st.workers.read().len(), "sessions": sessions,
        "running": st.runs.lock().len(), "clients_online": st.clients.read().len(),
        "tokens_24h": {"prompt": tokens.0, "completion": tokens.1},
        "version": limon_proto::version(), "latest_version": st.updates.latest_version("server"),
    })))
}

// ---------------- 用户 ----------------

#[derive(Deserialize)]
struct UserInput {
    #[serde(default)]
    username: String,
    #[serde(default)]
    password: String,
    #[serde(default)]
    display_name: String,
    #[serde(default)]
    email: String,
    #[serde(default)]
    role: Role,
    #[serde(default)]
    disabled: bool,
    #[serde(default)]
    workers: Vec<String>,
    #[serde(default)]
    models: Option<ModelsGrant>,
}

#[derive(Deserialize)]
struct ModelsGrant {
    all: bool,
    #[serde(default)]
    list: Vec<ModelRef>,
}

async fn users(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<Value>>> {
    let v = st
        .db
        .call(|c| {
            let mut q = c.prepare(&format!("SELECT {}, last_login_at, created_at FROM users ORDER BY created_at", auth::USER_COLS))?;
            let rows = q.query_map([], |r| Ok((auth::user_from_row(r)?, r.get::<_, i64>(19)?, r.get::<_, i64>(20)?)))?.collect::<Result<Vec<_>, _>>()?;
            let mut out = Vec::new();
            for (u, last, created) in rows {
                let mut wq = c.prepare("SELECT worker_id FROM worker_users WHERE user_id = ?1")?;
                let workers: Vec<String> = wq.query_map(params![u.id], |r| r.get(0))?.collect::<Result<_, _>>()?;
                let mut mq = c.prepare("SELECT provider_id, model_id FROM user_models WHERE user_id = ?1")?;
                let models: Vec<Value> = mq.query_map(params![u.id], |r| Ok(json!({"provider_id": r.get::<_, String>(0)?, "model_id": r.get::<_, String>(1)?})))?.collect::<Result<_, _>>()?;
                out.push(json!({
                    "id": u.id, "username": u.username, "display_name": u.display_name, "email": u.email, "role": u.role, "disabled": u.disabled,
                    "totp_enabled": u.totp_enabled(), "twofa_mode": u.twofa_mode, "must_change_password": u.must_change_password,
                    "workers": workers, "models": {"all": u.models_all, "list": models}, "last_login_at": last, "created_at": created,
                }));
            }
            Ok(out)
        })
        .await?;
    Ok(Json(v))
}

async fn save_grants(st: &St, uid: &str, workers: Vec<String>, models: Option<ModelsGrant>) -> ApiResult<()> {
    let uid = uid.to_string();
    st.db
        .call(move |c| {
            let tx = c.transaction()?;
            tx.execute("DELETE FROM worker_users WHERE user_id = ?1", params![uid])?;
            for w in workers {
                tx.execute("INSERT OR IGNORE INTO worker_users(worker_id, user_id) SELECT id, ?2 FROM workers WHERE id = ?1", params![w, uid])?;
            }
            if let Some(m) = models {
                tx.execute("UPDATE users SET models_all = ?1 WHERE id = ?2", params![m.all as i64, uid])?;
                tx.execute("DELETE FROM user_models WHERE user_id = ?1", params![uid])?;
                for x in m.list {
                    tx.execute("INSERT OR IGNORE INTO user_models(user_id, provider_id, model_id) VALUES(?1,?2,?3)", params![uid, x.provider_id, x.model_id])?;
                }
            }
            tx.commit()
        })
        .await?;
    Ok(())
}

async fn create_user(State(st): State<St>, a: Admin, Json(u): Json<UserInput>) -> ApiResult<Json<Value>> {
    ensure(auth::valid_username(&u.username), "用户名需为 3 到 32 位字母、数字或 ._-")?;
    ensure(auth::valid_password(&u.password), "初始密码至少 10 位")?;
    ensure(u.email.is_empty() || u.email.contains('@'), "邮箱格式不对")?;
    let name = u.username.trim().to_string();
    let n2 = name.clone();
    let exists: Option<i64> = st.db.call(move |c| c.query_row("SELECT 1 FROM users WHERE username = ?1", params![n2], |r| r.get(0)).optional()).await?;
    ensure(exists.is_none(), "用户名已存在")?;
    let pw = u.password.clone();
    let h = tokio::task::spawn_blocking(move || auth::hash_password(&pw)).await.map_err(ApiErr::internal)??;
    let id = new_id();
    let role = if u.role == Role::Admin { "admin" } else { "user" };
    let (id2, dn, em, now) = (id.clone(), auth::clip(&u.display_name, 40), u.email.trim().to_string(), now_ms());
    st.db
        .call(move |c| c.execute("INSERT INTO users(id, username, display_name, email, role, password_hash, must_change_password, created_at) VALUES(?1,?2,?3,?4,?5,?6,1,?7)", params![id2, name, dn, em, role, h, now]))
        .await?;
    save_grants(&st, &id, u.workers, u.models).await?;
    crate::audit::log(&st, &a.user.username, "user_create", &u.username, role, String::new()).await;
    Ok(Json(json!({"id": id})))
}

async fn update_user(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(u): Json<UserInput>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    let old = st.db.call(move |c| auth::load_user(c, &id2)).await?.ok_or_else(|| ApiErr::not_found("用户"))?;
    ensure(u.email.is_empty() || u.email.contains('@'), "邮箱格式不对")?;
    if old.id == a.user.id {
        ensure(u.role == Role::Admin && !u.disabled, "不能取消自己的管理员身份或停用自己")?;
    }
    let role = if u.role == Role::Admin { "admin" } else { "user" };
    let (id2, dn, em, dis) = (id.clone(), auth::clip(&u.display_name, 40), u.email.trim().to_string(), u.disabled as i64);
    st.db.call(move |c| c.execute("UPDATE users SET display_name = ?1, email = ?2, role = ?3, disabled = ?4 WHERE id = ?5", params![dn, em, role, dis, id2])).await?;
    save_grants(&st, &id, u.workers, u.models).await?;
    if u.disabled {
        let id2 = id.clone();
        st.db.call(move |c| c.execute("DELETE FROM tokens WHERE user_id = ?1", params![id2])).await?;
        auth::kick_user(&st, &id);
    }
    crate::audit::log(&st, &a.user.username, "user_update", &old.username, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn delete_user(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    ensure(id != a.user.id, "不能删除自己")?;
    let id2 = id.clone();
    let old = st.db.call(move |c| auth::load_user(c, &id2)).await?.ok_or_else(|| ApiErr::not_found("用户"))?;
    // 先删会话（含附件文件）
    let id2 = id.clone();
    let sessions: Vec<String> = st.db.call(move |c| {
        let mut q = c.prepare("SELECT id FROM sessions WHERE user_id = ?1")?;
        let v = q.query_map(params![id2], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
        Ok(v)
    }).await?;
    for s in sessions {
        crate::sessions::delete_session(&st, &s).await?;
    }
    auth::kick_user(&st, &id);
    st.db.call(move |c| c.execute("DELETE FROM users WHERE id = ?1", params![id])).await?;
    crate::audit::log(&st, &a.user.username, "user_delete", &old.username, "", String::new()).await;
    Ok(Json(json!({})))
}

#[derive(Deserialize)]
struct ResetPw {
    password: String,
}

async fn reset_password(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(r): Json<ResetPw>) -> ApiResult<Json<Value>> {
    ensure(auth::valid_password(&r.password), "密码至少 10 位")?;
    let pw = r.password.clone();
    let h = tokio::task::spawn_blocking(move || auth::hash_password(&pw)).await.map_err(ApiErr::internal)??;
    let id2 = id.clone();
    let n = st
        .db
        .call(move |c| {
            let n = c.execute("UPDATE users SET password_hash = ?1, must_change_password = 1, failed_logins = 0, locked_until = 0 WHERE id = ?2", params![h, id2])?;
            c.execute("DELETE FROM tokens WHERE user_id = ?1", params![id2])?;
            Ok(n)
        })
        .await?;
    ensure(n > 0, "用户不存在")?;
    auth::kick_user(&st, &id);
    crate::audit::log(&st, &a.user.username, "user_reset_password", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn reset_2fa(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    st.db
        .call(move |c| {
            c.execute("UPDATE users SET totp_secret = NULL, totp_pending = NULL, recovery_codes = '[]', twofa_mode = 'off' WHERE id = ?1", params![id2])?;
            c.execute("DELETE FROM biometric_keys WHERE user_id = ?1", params![id2])?;
            c.execute("DELETE FROM tokens WHERE user_id = ?1", params![id2])?;
            c.execute("DELETE FROM admin_sessions WHERE user_id = ?1", params![id2])
        })
        .await?;
    auth::kick_user(&st, &id);
    crate::audit::log(&st, &a.user.username, "user_reset_2fa", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn revoke_tokens(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM tokens WHERE user_id = ?1", params![id2])).await?;
    auth::kick_user(&st, &id);
    crate::audit::log(&st, &a.user.username, "user_revoke_tokens", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

// ---------------- worker ----------------

async fn workers(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<Value>>> {
    let st2 = st.clone();
    let v = st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT {}, w.max_permission, w.local_max_permission, w.last_ip, w.created_at FROM workers w ORDER BY w.created_at", crate::workers::WORKER_COLS))?;
            let rows = q
                .query_map([], |r| Ok((crate::workers::worker_from_row(&st2, r)?, r.get::<_, String>(11)?, r.get::<_, String>(12)?, r.get::<_, String>(13)?, r.get::<_, i64>(14)?)))?
                .collect::<Result<Vec<_>, _>>()?;
            let mut out = Vec::new();
            for (w, max, local, ip, created) in rows {
                let mut uq = c.prepare("SELECT user_id FROM worker_users WHERE worker_id = ?1")?;
                let users: Vec<String> = uq.query_map(params![w.id], |r| r.get(0))?.collect::<Result<_, _>>()?;
                let mut v = serde_json::to_value(&w).unwrap_or(json!({}));
                v["admin_max_permission"] = json!(max);
                v["local_max_permission"] = json!(local);
                v["last_ip"] = json!(ip);
                v["created_at"] = json!(created);
                v["users"] = json!(users);
                out.push(v);
            }
            Ok(out)
        })
        .await?;
    Ok(Json(v))
}

#[derive(Deserialize)]
struct WorkerUpdate {
    name: String,
    max_permission: Permission,
    #[serde(default)]
    users: Vec<String>,
}

async fn update_worker(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(w): Json<WorkerUpdate>) -> ApiResult<Json<Value>> {
    let name = auth::clip(&w.name, 60);
    ensure(!name.is_empty(), "名字不能为空")?;
    let id2 = id.clone();
    let n = st
        .db
        .call(move |c| {
            let tx = c.transaction()?;
            let n = tx.execute("UPDATE workers SET name = ?1, max_permission = ?2 WHERE id = ?3", params![name, w.max_permission.as_str(), id2])?;
            tx.execute("DELETE FROM worker_users WHERE worker_id = ?1", params![id2])?;
            for u in w.users {
                tx.execute("INSERT OR IGNORE INTO worker_users(worker_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![id2, u])?;
            }
            tx.commit()?;
            Ok(n)
        })
        .await?;
    ensure(n > 0, "worker 不存在")?;
    st.send_worker(&id, limon_proto::worker::ServerToWorker::SetMaxPermission { permission: w.max_permission });
    crate::workers::broadcast_worker(&st, &id).await;
    crate::audit::log(&st, &a.user.username, "worker_update", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn delete_worker(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    crate::workers::remove_worker(&st, &id).await?;
    crate::audit::log(&st, &a.user.username, "worker_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn upgrade_worker(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    ensure(st.send_worker(&id, limon_proto::worker::ServerToWorker::Upgrade {}), "worker 不在线")?;
    crate::audit::log(&st, &a.user.username, "worker_upgrade", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn worker_mcp(State(st): State<St>, _a: Admin, Path(id): Path<String>) -> ApiResult<Json<Vec<McpServer>>> {
    Ok(Json(crate::mcp::worker_records(&st, &id).await?.iter().map(|r| crate::mcp::to_api(&st, r)).collect()))
}

async fn add_worker_mcp(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(c): Json<McpServerInput>) -> ApiResult<Json<Value>> {
    ensure(crate::workers::worker_info(&st, &id).await?.is_some(), "worker 不存在")?;
    ensure(!crate::mcp::name_taken(&st, "worker", Some(&id), None, &c.name, "").await?, "这台电脑上已经有同名的 MCP")?;
    let mid = crate::mcp::create(&st, crate::mcp::NewMcp { scope: "worker", worker_id: Some(id.clone()), owner_id: None, all_users: true, users: vec![] }, c).await?;
    crate::audit::log(&st, &a.user.username, "worker_mcp_add", &id, &mid, String::new()).await;
    Ok(Json(json!({"id": mid})))
}

async fn put_worker_mcp(State(st): State<St>, a: Admin, Path((id, mid)): Path<(String, String)>, Json(c): Json<McpServerInput>) -> ApiResult<Json<Value>> {
    let old = crate::mcp::worker_mcp_owned(&st, &id, &mid).await?;
    ensure(!crate::mcp::name_taken(&st, "worker", Some(&id), None, &c.name, &mid).await?, "这台电脑上已经有同名的 MCP")?;
    crate::mcp::update(&st, &old, c, None).await?;
    crate::audit::log(&st, &a.user.username, "worker_mcp_update", &id, &mid, String::new()).await;
    Ok(Json(json!({})))
}

async fn del_worker_mcp(State(st): State<St>, a: Admin, Path((id, mid)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    let old = crate::mcp::worker_mcp_owned(&st, &id, &mid).await?;
    crate::mcp::delete(&st, &old).await?;
    crate::audit::log(&st, &a.user.username, "worker_mcp_delete", &id, &mid, String::new()).await;
    Ok(Json(json!({})))
}

// ---------------- 注册码 ----------------

async fn enrollments(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<Value>>> {
    let now = now_ms();
    let v = st
        .db
        .call(move |c| {
            c.execute("DELETE FROM enrollments WHERE expires_at < ?1 - 7 * 86400000", params![now])?;
            let mut q = c.prepare("SELECT id, name, users, created_by, created_at, expires_at, used_by FROM enrollments ORDER BY created_at DESC")?;
            let v = q
                .query_map([], |r| {
                    Ok(json!({"id": r.get::<_, String>(0)?, "name": r.get::<_, String>(1)?, "users": serde_json::from_str::<Value>(&r.get::<_, String>(2)?).unwrap_or(json!([])),
                        "created_by": r.get::<_, String>(3)?, "created_at": r.get::<_, i64>(4)?, "expires_at": r.get::<_, i64>(5)?, "used_by": r.get::<_, Option<String>>(6)?}))
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

#[derive(Deserialize)]
struct EnrollInput {
    #[serde(default)]
    name: String,
    #[serde(default)]
    users: Vec<String>,
    #[serde(default)]
    ttl_hours: Option<i64>,
}

async fn create_enrollment(State(st): State<St>, a: Admin, Json(e): Json<EnrollInput>) -> ApiResult<Json<Value>> {
    let ttl = e.ttl_hours.unwrap_or(24).clamp(1, 24 * 30);
    let token = limon_crypto::random_token(24);
    let id = new_id();
    let exp = now_ms() + ttl * 3600_000;
    let (id2, h, name, users, by, now) = (id.clone(), limon_crypto::sha256_hex(token.as_bytes()), auth::clip(&e.name, 60), serde_json::to_string(&e.users).unwrap_or_default(), a.user.username.clone(), now_ms());
    st.db
        .call(move |c| c.execute("INSERT INTO enrollments(id, token_hash, name, users, created_by, created_at, expires_at) VALUES(?1,?2,?3,?4,?5,?6,?7)", params![id2, h, name, users, by, now, exp]))
        .await?;
    let code = crate::workers::make_join_code(&st.client_address(), &token);
    crate::audit::log(&st, &a.user.username, "enrollment_create", &id, &e.name, String::new()).await;
    Ok(Json(json!({"id": id, "code": code, "expires_at": exp, "command": format!("limon-worker join '{code}'")})))
}

async fn delete_enrollment(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM enrollments WHERE id = ?1", params![id2])).await?;
    crate::audit::log(&st, &a.user.username, "enrollment_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

// ---------------- 服务器 MCP ----------------

#[derive(Deserialize)]
struct ServerMcpInput {
    #[serde(flatten)]
    config: McpServerInput,
    #[serde(default = "yes")]
    all_users: bool,
    #[serde(default)]
    users: Vec<String>,
}

fn yes() -> bool {
    true
}

#[derive(Deserialize)]
struct ScopeQ {
    scope: Option<String>,
}

async fn server_mcp(State(st): State<St>, _a: Admin, Query(q): Query<ScopeQ>) -> ApiResult<Json<Vec<Value>>> {
    let scope = if q.scope.as_deref() == Some("user") { "user" } else { "global" };
    let recs = crate::mcp::load(&st, "scope = ?1", scope.to_string()).await?;
    Ok(Json(
        recs.iter()
            .map(|r| {
                let mut v = serde_json::to_value(crate::mcp::to_api(&st, r)).unwrap_or(json!({}));
                v["all_users"] = json!(r.all_users);
                v["users"] = json!(r.users);
                v["owner_id"] = json!(r.owner_id);
                v
            })
            .collect(),
    ))
}

async fn add_server_mcp(State(st): State<St>, a: Admin, Json(m): Json<ServerMcpInput>) -> ApiResult<Json<Value>> {
    ensure(!crate::mcp::name_taken(&st, "global", None, None, &m.config.name, "").await?, "已经有同名的 MCP")?;
    let id = crate::mcp::create(&st, crate::mcp::NewMcp { scope: "global", worker_id: None, owner_id: None, all_users: m.all_users, users: m.users }, m.config).await?;
    crate::audit::log(&st, &a.user.username, "server_mcp_add", &id, "", String::new()).await;
    Ok(Json(json!({"id": id})))
}

async fn put_server_mcp(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(m): Json<ServerMcpInput>) -> ApiResult<Json<Value>> {
    let old = crate::mcp::load_one(&st, &id).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    ensure(old.scope != "worker", "请到 worker 页面修改")?;
    let grants = (old.scope == "global").then(|| (m.all_users, m.users.clone()));
    crate::mcp::update(&st, &old, m.config, grants).await?;
    crate::audit::log(&st, &a.user.username, "server_mcp_update", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn del_server_mcp(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let old = crate::mcp::load_one(&st, &id).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    crate::mcp::delete(&st, &old).await?;
    crate::audit::log(&st, &a.user.username, "server_mcp_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

// ---------------- 供应商 ----------------

async fn providers(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<Value>>> {
    let v = st
        .db
        .call(|c| {
            let mut q = c.prepare("SELECT id, name, kind, base_url, key_hint, created_at, refreshed_at, refresh_error FROM providers ORDER BY created_at")?;
            let ps = q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?, r.get::<_, String>(3)?, r.get::<_, String>(4)?, r.get::<_, i64>(5)?, r.get::<_, i64>(6)?, r.get::<_, String>(7)?)))?.collect::<Result<Vec<_>, _>>()?;
            let mut out = Vec::new();
            for (id, name, kind, base, hint, created, refreshed, err) in ps {
                let mut mq = c.prepare("SELECT model_id, name, vision, context, reasoning, supported, enabled, mtype, manual FROM provider_models WHERE provider_id = ?1 ORDER BY sort, model_id")?;
                let models: Vec<Value> = mq
                    .query_map(params![id], |r| {
                        Ok(json!({"model_id": r.get::<_, String>(0)?, "name": r.get::<_, String>(1)?, "vision": r.get::<_, i64>(2)? != 0, "context": r.get::<_, i64>(3)?, "reasoning": r.get::<_, i64>(4)? != 0,
                            "supported": r.get::<_, i64>(5)? != 0, "enabled": r.get::<_, i64>(6)? != 0, "kind": r.get::<_, String>(7)?, "manual": r.get::<_, i64>(8)? != 0}))
                    })?
                    .collect::<Result<_, _>>()?;
                out.push(json!({"id": id, "name": name, "kind": kind, "kind_label": crate::providers::kind_label(&kind), "base_url": base, "key_hint": hint, "created_at": created, "refreshed_at": refreshed, "refresh_error": err, "models": models}));
            }
            Ok(out)
        })
        .await?;
    Ok(Json(v))
}

#[derive(Deserialize)]
struct ProviderInput {
    name: String,
    #[serde(default)]
    kind: String,
    #[serde(default)]
    api_key: String,
    #[serde(default)]
    base_url: String,
}

/// 供应商接口地址：https，或本机回环地址的 http（本机跑的模型服务）。
fn base_url_ok(u: &str) -> bool {
    let u = u.trim();
    u.is_empty() || u.starts_with("https://") || u.starts_with("http://127.0.0.1") || u.starts_with("http://localhost") || u.starts_with("http://[::1]")
}

fn key_hint(k: &str) -> String {
    let k = k.trim();
    if k.len() <= 8 {
        "••••".into()
    } else {
        format!("{}••••{}", &k[..4], &k[k.len() - 4..])
    }
}

async fn add_provider(State(st): State<St>, a: Admin, Json(p): Json<ProviderInput>) -> ApiResult<Json<Value>> {
    ensure(crate::providers::KINDS.contains(&p.kind.as_str()), "不支持的供应商类型")?;
    ensure(!p.api_key.trim().is_empty(), "请填写 API Key")?;
    let name = auth::clip(&p.name, 40);
    ensure(!name.is_empty(), "请填写名字")?;
    ensure(base_url_ok(&p.base_url), "接口地址要以 https:// 开头（本机地址可以用 http://）")?;
    let id = new_id();
    let enc = st.keys.seal(&format!("providers:{id}"), p.api_key.trim().as_bytes());
    let (id2, kind, base, hint, now) = (id.clone(), p.kind.clone(), p.base_url.trim().trim_end_matches('/').to_string(), key_hint(&p.api_key), now_ms());
    st.db
        .call(move |c| c.execute("INSERT INTO providers(id, name, kind, base_url, api_key_enc, key_hint, created_at) VALUES(?1,?2,?3,?4,?5,?6,?7)", params![id2, name, kind, base, enc, hint, now]))
        .await?;
    crate::audit::log(&st, &a.user.username, "provider_add", &id, &p.kind, String::new()).await;
    let refresh = crate::providers::refresh(&st, &id).await;
    Ok(Json(json!({"id": id, "refresh_error": refresh.err().map(|e| e.message)})))
}

async fn update_provider(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(p): Json<ProviderInput>) -> ApiResult<Json<Value>> {
    let name = auth::clip(&p.name, 40);
    ensure(!name.is_empty(), "请填写名字")?;
    ensure(base_url_ok(&p.base_url), "接口地址要以 https:// 开头（本机地址可以用 http://）")?;
    let key = p.api_key.trim().to_string();
    let enc = (!key.is_empty()).then(|| st.keys.seal(&format!("providers:{id}"), key.as_bytes()));
    let (id2, base, hint) = (id.clone(), p.base_url.trim().trim_end_matches('/').to_string(), key_hint(&key));
    let n = st
        .db
        .call(move |c| {
            let n = c.execute("UPDATE providers SET name = ?1, base_url = ?2 WHERE id = ?3", params![name, base, id2])?;
            if let Some(e) = enc {
                c.execute("UPDATE providers SET api_key_enc = ?1, key_hint = ?2 WHERE id = ?3", params![e, hint, id2])?;
            }
            Ok(n)
        })
        .await?;
    ensure(n > 0, "供应商不存在")?;
    crate::audit::log(&st, &a.user.username, if key.is_empty() { "provider_update" } else { "provider_update_key" }, &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn delete_provider(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM providers WHERE id = ?1", params![id2])).await?;
    crate::audit::log(&st, &a.user.username, "provider_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn refresh_provider(State(st): State<St>, _a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let n = crate::providers::refresh(&st, &id).await?;
    Ok(Json(json!({"count": n})))
}

#[derive(Deserialize)]
struct ModelInput {
    #[serde(default)]
    model_id: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    vision: Option<bool>,
    #[serde(default)]
    context: Option<i64>,
    /// chat / image
    #[serde(default)]
    kind: String,
    #[serde(default)]
    enabled: Option<bool>,
}

async fn add_model(State(st): State<St>, _a: Admin, Path(id): Path<String>, Json(m): Json<ModelInput>) -> ApiResult<Json<Value>> {
    let mid = m.model_id.trim().to_string();
    ensure(!mid.is_empty() && mid.len() <= 200, "请填写模型 ID")?;
    let name = if m.name.trim().is_empty() { mid.clone() } else { auth::clip(&m.name, 60) };
    let kind = if m.kind == "image" { "image" } else { "chat" };
    let (id2, ctx) = (id.clone(), m.context.unwrap_or(128_000).clamp(1000, 10_000_000));
    let r = st
        .db
        .call(move |c| {
            c.execute(
                "INSERT INTO provider_models(provider_id, model_id, name, vision, context, supported, enabled, mtype, manual, sort) VALUES(?1,?2,?3,?4,?5,1,1,?6,1,1000)",
                params![id2, mid, name, m.vision.unwrap_or(false) as i64, ctx, kind],
            )
        })
        .await;
    r.map_err(|_| ApiErr::invalid("这个模型已经存在"))?;
    Ok(Json(json!({})))
}

async fn test_model(State(st): State<St>, _a: Admin, Path((id, model_id)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::providers::test_model(&st, &ModelRef { provider_id: id, model_id }).await?))
}

async fn update_model(State(st): State<St>, _a: Admin, Path((id, model_id)): Path<(String, String)>, Json(m): Json<ModelInput>) -> ApiResult<Json<Value>> {
    let (id2, mid) = (id.clone(), model_id.clone());
    let kind = if m.kind == "image" { Some("image") } else if m.kind == "chat" { Some("chat") } else { None };
    let n = st
        .db
        .call(move |c| {
            let mut n = 0;
            if let Some(e) = m.enabled {
                n += c.execute("UPDATE provider_models SET enabled = ?1 WHERE provider_id = ?2 AND model_id = ?3 AND (supported = 1 OR ?1 = 0)", params![e as i64, id2, mid])?;
            }
            if !m.name.trim().is_empty() {
                n += c.execute("UPDATE provider_models SET name = ?1 WHERE provider_id = ?2 AND model_id = ?3", params![m.name.trim(), id2, mid])?;
            }
            // 管理员改过看图 / 类型 / 上下文后，刷新模型列表不再覆盖（manual_edit）
            if let Some(v) = m.vision {
                n += c.execute("UPDATE provider_models SET vision = ?1, manual_edit = 1 WHERE provider_id = ?2 AND model_id = ?3", params![v as i64, id2, mid])?;
            }
            if let Some(k) = kind {
                n += c.execute("UPDATE provider_models SET mtype = ?1, manual_edit = 1 WHERE provider_id = ?2 AND model_id = ?3", params![k, id2, mid])?;
            }
            if let Some(x) = m.context {
                n += c.execute("UPDATE provider_models SET context = ?1, manual_edit = 1 WHERE provider_id = ?2 AND model_id = ?3", params![x.clamp(1000, 10_000_000), id2, mid])?;
            }
            Ok(n)
        })
        .await?;
    ensure(n > 0, "模型不存在或不支持")?;
    Ok(Json(json!({})))
}

async fn delete_model(State(st): State<St>, _a: Admin, Path((id, model_id)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    st.db.call(move |c| c.execute("DELETE FROM provider_models WHERE provider_id = ?1 AND model_id = ?2 AND manual = 1", params![id, model_id])).await?;
    Ok(Json(json!({})))
}

// ---------------- 联网搜索服务 ----------------

async fn search_list(State(st): State<St>, _a: Admin) -> ApiResult<Json<Value>> {
    let kinds: Vec<Value> = crate::search::KINDS.iter().map(|k| json!({"kind": k, "label": crate::search::kind_label(k)})).collect();
    Ok(Json(json!({"providers": crate::search::list(&st).await?, "kinds": kinds})))
}

#[derive(Deserialize)]
struct SearchInput {
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    kind: String,
    #[serde(default)]
    api_key: Option<String>,
    #[serde(default)]
    enabled: Option<bool>,
    /// SearXNG 的地址
    #[serde(default)]
    base_url: Option<String>,
}

async fn search_add(State(st): State<St>, a: Admin, Json(p): Json<SearchInput>) -> ApiResult<Json<Value>> {
    let id = crate::search::add(&st, p.name.as_deref().unwrap_or(""), &p.kind, p.api_key.as_deref().unwrap_or(""), p.base_url.as_deref().unwrap_or("")).await?;
    crate::audit::log(&st, &a.user.username, "search_add", &id, &p.kind, String::new()).await;
    Ok(Json(json!({"id": id})))
}

async fn search_update(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(p): Json<SearchInput>) -> ApiResult<Json<Value>> {
    let key_changed = p.api_key.as_deref().map(|k| !k.trim().is_empty()).unwrap_or(false);
    crate::search::update(&st, &id, p.name, p.api_key, p.enabled, p.base_url).await?;
    crate::audit::log(&st, &a.user.username, if key_changed { "search_update_key" } else { "search_update" }, &id, "", String::new()).await;
    Ok(Json(json!({})))
}

async fn search_delete(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    crate::search::delete(&st, &id).await?;
    crate::audit::log(&st, &a.user.username, "search_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}

#[derive(Deserialize)]
struct OrderInput {
    ids: Vec<String>,
}

async fn search_order(State(st): State<St>, _a: Admin, Json(o): Json<OrderInput>) -> ApiResult<Json<Value>> {
    crate::search::reorder(&st, o.ids).await?;
    Ok(Json(json!({})))
}

#[derive(Deserialize)]
struct SearchTest {
    #[serde(default)]
    query: String,
}

/// 用这一家搜一次，返回前几条结果（启用与否都能测）。
async fn search_test(State(st): State<St>, _a: Admin, Path(id): Path<String>, Json(t): Json<SearchTest>) -> ApiResult<Json<Value>> {
    let q = crate::search::Query { query: if t.query.trim().is_empty() { "今天的新闻".into() } else { auth::clip(&t.query, 100) }, count: 5, ..Default::default() };
    let started = std::time::Instant::now();
    match crate::search::search(&st, &q, Some(&id)).await {
        Ok(o) => Ok(Json(json!({
            "ok": true,
            "ms": started.elapsed().as_millis() as i64,
            "results": o.hits.iter().map(|h| json!({"title": h.title, "url": h.url, "site": h.site, "published": h.published, "content": h.content.chars().take(200).collect::<String>()})).collect::<Vec<_>>(),
        }))),
        Err(e) => Ok(Json(json!({"ok": false, "error": e.trim_start_matches("所有搜索服务都失败了：")}))),
    }
}

// ---------------- 审计与统计 ----------------

#[derive(Deserialize)]
struct SessQ {
    user_id: Option<String>,
    before: Option<i64>,
    limit: Option<i64>,
}

async fn sessions(State(st): State<St>, _a: Admin, Query(q): Query<SessQ>) -> ApiResult<Json<Vec<Value>>> {
    let before = q.before.unwrap_or(i64::MAX);
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let uid = q.user_id.unwrap_or_default();
    let v = st
        .db
        .call(move |c| {
            let mut s = c.prepare(&format!(
                "SELECT {}, (SELECT username FROM users u WHERE u.id = sessions.user_id), (SELECT COUNT(*) FROM messages m WHERE m.session_id = sessions.id) FROM sessions WHERE (?1 = '' OR user_id = ?1) AND updated_at < ?2 ORDER BY updated_at DESC LIMIT ?3",
                crate::sessions::SESSION_COLS
            ))?;
            let v = s
                .query_map(params![uid, before, limit], |r| {
                    let s = crate::sessions::session_from_row(r)?;
                    let mut v = serde_json::to_value(&s).unwrap_or(json!({}));
                    v["username"] = json!(r.get::<_, Option<String>>(19)?);
                    v["message_count"] = json!(r.get::<_, i64>(20)?);
                    Ok(v)
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

async fn session_messages(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Vec<Message>>> {
    crate::audit::log(&st, &a.user.username, "session_view", &id, "", String::new()).await;
    Ok(Json(st.db.call(move |c| crate::sessions::messages_sync(c, &id, 0, 5000)).await?))
}

async fn tasks(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<Task>>> {
    Ok(Json(crate::tasks::list_tasks(&st, None).await?))
}

async fn admin_task(st: &St, id: &str) -> ApiResult<crate::tasks::TaskRow> {
    crate::tasks::load_task(st, id).await?.ok_or_else(|| ApiErr::not_found("任务"))
}

async fn task_one(State(st): State<St>, _a: Admin, Path(id): Path<String>) -> ApiResult<Json<Task>> {
    let t = admin_task(&st, &id).await?;
    Ok(Json(crate::tasks::to_api(&st, t).await?))
}

async fn task_notes(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(req): Json<crate::tasks::NotesReq>) -> ApiResult<Json<Value>> {
    admin_task(&st, &id).await?;
    crate::tasks::set_notes(&st, &id, &req.notes).await?;
    crate::audit::log(&st, &a.user.username, "task_notes_edit", &id, "", String::new()).await;
    Ok(Json(json!({"ok": true})))
}

async fn task_data(State(st): State<St>, _a: Admin, Path(id): Path<String>, Query(q): Query<crate::tasks::DataQ>) -> ApiResult<Json<Value>> {
    admin_task(&st, &id).await?;
    Ok(Json(crate::tasks::data_view(&st, &id, q.table, q.q, q.limit, q.offset).await?))
}

async fn task_data_put(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(req): Json<crate::tasks::DataPutReq>) -> ApiResult<Json<Value>> {
    admin_task(&st, &id).await?;
    let table = req.table.clone();
    let v = crate::tasks::apply_data_put(&st, &id, req).await?;
    crate::audit::log(&st, &a.user.username, "task_data_edit", &id, &format!("写入「{table}」"), String::new()).await;
    Ok(Json(v))
}

async fn task_data_delete(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(req): Json<crate::tasks::DataDeleteReq>) -> ApiResult<Json<Value>> {
    admin_task(&st, &id).await?;
    let detail = if req.all { format!("删除表「{}」", req.table) } else { format!("删除「{}」{} 行", req.table, req.keys.len()) };
    let v = crate::tasks::apply_data_delete(&st, &id, req).await?;
    crate::audit::log(&st, &a.user.username, "task_data_edit", &id, &detail, String::new()).await;
    Ok(Json(v))
}

async fn task_data_rename(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(req): Json<crate::tasks::DataRenameReq>) -> ApiResult<Json<Value>> {
    admin_task(&st, &id).await?;
    crate::tasks::data_rename(&st, &id, &req.table, &req.to).await?;
    crate::audit::log(&st, &a.user.username, "task_data_edit", &id, &format!("表「{}」改名为「{}」", req.table, req.to.trim()), String::new()).await;
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
struct UsageQ {
    group: Option<String>,
    from: Option<i64>,
    to: Option<i64>,
}

async fn usage(State(st): State<St>, _a: Admin, Query(q): Query<UsageQ>) -> ApiResult<Json<Vec<Value>>> {
    let from = q.from.unwrap_or(now_ms() - 30 * 86_400_000);
    let to = q.to.unwrap_or(i64::MAX);
    let key = match q.group.as_deref() {
        Some("model") => "COALESCE((SELECT p.name FROM providers p WHERE p.id = usage.provider_id), provider_id) || ' / ' || model_id",
        Some("day") => "strftime('%Y-%m-%d', at / 1000, 'unixepoch', 'localtime')",
        _ => "(SELECT username FROM users u WHERE u.id = usage.user_id)",
    };
    let sql = format!("SELECT {key} AS k, SUM(prompt), SUM(completion), COUNT(*) FROM usage WHERE at >= ?1 AND at < ?2 GROUP BY k ORDER BY k");
    let v = st
        .db
        .call(move |c| {
            let mut s = c.prepare(&sql)?;
            let v = s
                .query_map(params![from, to], |r| Ok(json!({"key": r.get::<_, Option<String>>(0)?.unwrap_or_default(), "prompt": r.get::<_, i64>(1)?, "completion": r.get::<_, i64>(2)?, "calls": r.get::<_, i64>(3)?})))?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

#[derive(Deserialize)]
struct AuditQ {
    before: Option<i64>,
    limit: Option<i64>,
}

async fn audit(State(st): State<St>, _a: Admin, Query(q): Query<AuditQ>) -> ApiResult<Json<Vec<Value>>> {
    let before = q.before.unwrap_or(i64::MAX);
    let limit = q.limit.unwrap_or(100).clamp(1, 500);
    let v = st
        .db
        .call(move |c| {
            let mut s = c.prepare("SELECT id, at, actor, action, target, detail, ip FROM audit WHERE id < ?1 ORDER BY id DESC LIMIT ?2")?;
            let v = s
                .query_map(params![before, limit], |r| {
                    Ok(json!({"id": r.get::<_, i64>(0)?, "at": r.get::<_, i64>(1)?, "actor": r.get::<_, String>(2)?, "action": r.get::<_, String>(3)?, "target": r.get::<_, String>(4)?, "detail": r.get::<_, String>(5)?, "ip": r.get::<_, String>(6)?}))
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

// ---------------- 设置 ----------------

fn settings_out(s: &crate::state::Settings) -> Value {
    json!({
        "public_host": s.public_host,
        "smtp": {"host": s.smtp.host, "port": s.smtp.port, "security": s.smtp.security, "username": s.smtp.username, "has_password": !s.smtp.password_enc.is_empty(), "from": s.smtp.from},
        "retention": s.retention,
        "default_image_model": s.default_image_model,
        "update_check_hours": s.update_check_hours,
        "update_github_repo": s.update_github_repo,
        "audit_retention_days": s.audit_retention_days,
        "global_instructions": s.global_instructions,
        "memory": s.memory,
        "max_upload_mb": s.max_upload_mb,
    })
}

async fn get_settings(State(st): State<St>, _a: Admin) -> Json<Value> {
    Json(settings_out(&st.settings.read()))
}

#[derive(Deserialize)]
struct SmtpIn {
    #[serde(default)]
    host: String,
    #[serde(default)]
    port: u16,
    #[serde(default)]
    security: String,
    #[serde(default)]
    username: String,
    /// 空表示不改
    #[serde(default)]
    password: Option<String>,
    #[serde(default)]
    from: String,
}

#[derive(Deserialize)]
struct SettingsIn {
    public_host: Option<String>,
    smtp: Option<SmtpIn>,
    retention: Option<crate::state::Retention>,
    #[serde(default, deserialize_with = "double_option")]
    default_image_model: Option<Option<ModelRef>>,
    update_check_hours: Option<u32>,
    audit_retention_days: Option<u32>,
    global_instructions: Option<String>,
    memory: Option<crate::state::MemoryConfig>,
    max_upload_mb: Option<i64>,
}

/// 区分「没传」（None）与「传了 null」（Some(None)）。
fn double_option<'de, D, T>(d: D) -> Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: serde::Deserialize<'de>,
{
    use serde::Deserialize as _;
    Option::<T>::deserialize(d).map(Some)
}

async fn put_settings(State(st): State<St>, a: Admin, Json(i): Json<SettingsIn>) -> ApiResult<Json<Value>> {
    let mut s = st.settings.read().clone();
    if let Some(h) = i.public_host {
        let h = h.trim().to_string();
        ensure(h.len() <= 253 && !h.contains('/') && !h.contains(' '), "对外地址只填域名或 IP")?;
        s.public_host = h;
    }
    if let Some(m) = i.smtp {
        ensure(["starttls", "tls", "none"].contains(&m.security.as_str()), "加密方式不对")?;
        s.smtp.host = m.host.trim().to_string();
        s.smtp.port = if m.port == 0 { 587 } else { m.port };
        s.smtp.security = m.security;
        s.smtp.username = m.username.trim().to_string();
        s.smtp.from = m.from.trim().to_string();
        if let Some(p) = m.password {
            s.smtp.password_enc = if p.is_empty() { String::new() } else { st.keys.seal("settings:smtp", p.as_bytes()) };
        }
    }
    if let Some(r) = i.retention {
        ensure(["forever", "days", "count", "size"].contains(&r.mode.as_str()), "存储方案不对")?;
        ensure(r.mode != "days" || r.days >= 1, "保留天数至少 1 天")?;
        ensure(r.mode != "count" || r.count >= 1, "会话数量至少 1 个")?;
        ensure(r.mode != "size" || r.size_gb >= 0.01, "空间至少 0.01 GB")?;
        s.retention = r;
    }
    if let Some(m) = i.default_image_model {
        if let Some(mr) = &m {
            let info = crate::providers::model_info(&st, mr).await.ok_or_else(|| ApiErr::invalid("模型不存在"))?;
            ensure(info.kind == "image", "请选择画图模型")?;
        }
        s.default_image_model = m;
    }
    if let Some(h) = i.update_check_hours {
        s.update_check_hours = h.min(24 * 7);
    }
    if let Some(d) = i.audit_retention_days {
        s.audit_retention_days = d.min(3650);
    }
    if let Some(g) = i.global_instructions {
        ensure(g.len() <= 20 * 1024, "全局指令最长 20 KB")?;
        s.global_instructions = g.trim().to_string();
    }
    if let Some(mut m) = i.memory {
        m.idle_minutes = m.idle_minutes.clamp(5, 24 * 60);
        if let Some(mr) = &m.model {
            let info = crate::providers::model_info(&st, mr).await.ok_or_else(|| ApiErr::invalid("记忆整理模型不存在"))?;
            ensure(info.kind == "chat", "记忆整理要用对话模型")?;
        }
        s.memory = m;
    }
    if let Some(mb) = i.max_upload_mb {
        ensure((1..=1024).contains(&mb), "附件上限要在 1 到 1024 MB 之间")?;
        s.max_upload_mb = mb;
    }
    crate::state::save_settings(&st, s).await?;
    crate::audit::log(&st, &a.user.username, "settings_update", "", "", String::new()).await;
    Ok(Json(settings_out(&st.settings.read())))
}

#[derive(Deserialize)]
struct SmtpTest {
    to: String,
}

async fn smtp_test(State(st): State<St>, _a: Admin, Json(t): Json<SmtpTest>) -> ApiResult<Json<Value>> {
    let smtp = st.settings.read().smtp.clone();
    crate::notify::send_mail(&st, &smtp, t.to.trim(), "[Limon] 测试邮件", "这是一封测试邮件，收到说明 SMTP 配置正确。").await.map_err(|e| ApiErr::invalid(format!("发送失败：{e:#}")))?;
    Ok(Json(json!({})))
}

async fn storage(State(st): State<St>, _a: Admin) -> ApiResult<Json<Value>> {
    Ok(Json(crate::retention::usage_overview(&st).await?))
}

// ---------------- 服务器 ----------------

async fn server_info(State(st): State<St>, _a: Admin) -> Json<Value> {
    Json(json!({
        "version": limon_proto::version(),
        "fingerprint": st.keys.fingerprint,
        "self_signed": st.keys.self_signed,
        "client_address": st.client_address(),
        "data_dir": st.data_dir.display().to_string(),
        "port": st.port,
        "public_port": st.public_port,
        "behind_proxy": st.behind_proxy,
        "latest_version": st.updates.latest_version("server"),
        "update_error": st.updates.last_error(),
    }))
}

async fn server_update(State(st): State<St>, a: Admin) -> ApiResult<Json<Value>> {
    crate::audit::log(&st, &a.user.username, "server_update", "", "", String::new()).await;
    let src = crate::update::sources(&st.settings.read());
    let r = crate::update::self_update(&src, false, false).await.map_err(|e| ApiErr::invalid(format!("升级失败：{e:#}")))?;
    match r {
        None => Ok(Json(json!({"updated": false, "message": "已是最新版本"}))),
        Some(u) => {
            let v = u.version.clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(1)).await;
                if let Err(e) = crate::service::restart_if_installed() {
                    tracing::warn!("升级后重启服务失败：{e:#}");
                }
            });
            Ok(Json(json!({"updated": true, "version": v, "message": "已升级，正在重启"})))
        }
    }
}
