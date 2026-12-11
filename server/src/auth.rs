//! 客户端登录、令牌、两步验证、「每次进入 App 都验证」（docs/security.md 2）。

use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, LoginTicket, St};
use crate::tls::PeerAddr;
use axum::extract::{ConnectInfo, FromRequestParts, Path, State};
use axum::http::request::Parts;
use axum::routing::{delete, get, post, put};
use axum::{Json, Router};
use limon_proto::api::*;
use r2d2_sqlite::rusqlite::{Connection, Row};
use serde::Deserialize;
use serde_json::{json, Value};
use std::time::{Duration, Instant};

pub const TOKEN_IDLE_MS: i64 = 30 * 86_400_000;
pub const TOKEN_MAX_MS: i64 = 180 * 86_400_000;

pub fn routes() -> Router<St> {
    Router::new()
        .route("/auth/login", post(login))
        .route("/auth/login/totp", post(login_totp))
        .route("/auth/qr", post(qr_create))
        .route("/auth/qr/scan", post(qr_scan))
        .route("/auth/qr/approve", post(qr_approve))
        .route("/auth/qr/{id}", get(qr_poll))
        .route("/auth/logout", post(logout))
        .route("/auth/lock", post(lock))
        .route("/auth/unlock", post(unlock))
        .route("/auth/unlock/challenge", post(unlock_challenge))
        .route("/auth/unlock/biometric", post(unlock_biometric))
        .route("/me", get(me).patch(patch_me))
        .route("/me/password", post(change_password))
        .route("/me/totp/setup", post(totp_setup))
        .route("/me/totp/enable", post(totp_enable))
        .route("/me/totp/disable", post(totp_disable))
        .route("/me/security", put(put_security))
        .route("/me/biometric-keys", post(add_bio_key))
        .route("/me/biometric-keys/{id}", delete(del_bio_key))
        .route("/me/tokens", get(list_tokens))
        .route("/me/tokens/{id}", delete(del_token))
        .route("/me/notify-prefs", get(get_prefs).put(put_prefs))
        .route("/me/browser", put(put_browser))
        .route("/me/location", put(put_location))
}

// ---------------- 密码 ----------------

pub fn valid_username(s: &str) -> bool {
    let n = s.chars().count();
    (3..=32).contains(&n) && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-')
}

pub fn valid_password(p: &str) -> bool {
    p.chars().count() >= 10 && p.chars().count() <= 200
}

fn argon() -> argon2::Argon2<'static> {
    argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, argon2::Params::new(19 * 1024, 2, 1, None).expect("params"))
}

pub fn hash_password(pw: &str) -> anyhow::Result<String> {
    use argon2::password_hash::{PasswordHasher, SaltString};
    let salt = SaltString::generate(&mut rand::rngs::OsRng);
    Ok(argon().hash_password(pw.as_bytes(), &salt).map_err(|e| anyhow::anyhow!("{e}"))?.to_string())
}

pub fn verify_password(pw: &str, hash: &str) -> bool {
    use argon2::password_hash::{PasswordHash, PasswordVerifier};
    match PasswordHash::new(hash) {
        Ok(h) => argon().verify_password(pw.as_bytes(), &h).is_ok(),
        Err(_) => false,
    }
}

/// 账号不存在时也跑一次哈希，防止按耗时猜账号。
fn dummy_verify(pw: &str) {
    static DUMMY: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    let h = DUMMY.get_or_init(|| hash_password("limon-dummy-password").unwrap_or_default());
    let _ = verify_password(pw, h);
}

// ---------------- 用户行 ----------------

#[derive(Clone)]
pub struct UserRow {
    pub id: String,
    pub username: String,
    pub display_name: String,
    pub email: String,
    pub role: Role,
    pub password_hash: String,
    pub must_change_password: bool,
    pub disabled: bool,
    pub totp_secret: Option<String>,
    pub totp_pending: Option<String>,
    pub totp_last_step: i64,
    pub recovery_codes: String,
    pub twofa_mode: TwofaMode,
    pub launch_method: LaunchMethod,
    pub lock_after_s: i64,
    pub models_all: bool,
    pub notify_prefs: String,
    #[allow(dead_code)]
    pub failed_logins: i64,
    pub locked_until: i64,
}

pub const USER_COLS: &str = "id, username, display_name, email, role, password_hash, must_change_password, disabled, totp_secret, totp_pending, totp_last_step, recovery_codes, twofa_mode, launch_method, lock_after_s, models_all, notify_prefs, failed_logins, locked_until";

pub fn user_from_row(r: &Row) -> r2d2_sqlite::rusqlite::Result<UserRow> {
    let role: String = r.get(4)?;
    let mode: String = r.get(12)?;
    let method: String = r.get(13)?;
    Ok(UserRow {
        id: r.get(0)?,
        username: r.get(1)?,
        display_name: r.get(2)?,
        email: r.get(3)?,
        role: if role == "admin" { Role::Admin } else { Role::User },
        password_hash: r.get(5)?,
        must_change_password: r.get::<_, i64>(6)? != 0,
        disabled: r.get::<_, i64>(7)? != 0,
        totp_secret: r.get(8)?,
        totp_pending: r.get(9)?,
        totp_last_step: r.get(10)?,
        recovery_codes: r.get(11)?,
        twofa_mode: match mode.as_str() {
            "login" => TwofaMode::Login,
            "launch" => TwofaMode::Launch,
            _ => TwofaMode::Off,
        },
        launch_method: if method == "biometric" { LaunchMethod::Biometric } else { LaunchMethod::Totp },
        lock_after_s: r.get(14)?,
        models_all: r.get::<_, i64>(15)? != 0,
        notify_prefs: r.get(16)?,
        failed_logins: r.get(17)?,
        locked_until: r.get(18)?,
    })
}

impl UserRow {
    pub fn public(&self) -> User {
        User {
            id: self.id.clone(),
            username: self.username.clone(),
            display_name: if self.display_name.is_empty() { self.username.clone() } else { self.display_name.clone() },
            email: self.email.clone(),
            role: self.role,
            disabled: self.disabled,
        }
    }
    pub fn totp_enabled(&self) -> bool {
        self.totp_secret.is_some()
    }
    pub fn is_admin(&self) -> bool {
        self.role == Role::Admin
    }
}

pub fn load_user(c: &Connection, id: &str) -> r2d2_sqlite::rusqlite::Result<Option<UserRow>> {
    c.query_row(&format!("SELECT {USER_COLS} FROM users WHERE id = ?1"), params![id], user_from_row).optional()
}

pub fn load_user_by_name(c: &Connection, name: &str) -> r2d2_sqlite::rusqlite::Result<Option<UserRow>> {
    c.query_row(&format!("SELECT {USER_COLS} FROM users WHERE username = ?1"), params![name], user_from_row).optional()
}

pub fn mode_str(m: TwofaMode) -> &'static str {
    match m {
        TwofaMode::Off => "off",
        TwofaMode::Login => "login",
        TwofaMode::Launch => "launch",
    }
}

// ---------------- 客户端地址 ----------------

pub struct ClientIp(pub String);

/// IPv4 映射的 IPv6 地址显示成 IPv4。
pub fn ip_string(ip: std::net::IpAddr) -> String {
    match ip {
        std::net::IpAddr::V6(v) => v.to_ipv4_mapped().map(|x| x.to_string()).unwrap_or_else(|| v.to_string()),
        v => v.to_string(),
    }
}

impl<S: Send + Sync> FromRequestParts<S> for ClientIp {
    type Rejection = ApiErr;
    async fn from_request_parts(parts: &mut Parts, _s: &S) -> Result<Self, ApiErr> {
        let ip = parts.extensions.get::<ConnectInfo<PeerAddr>>().map(|c| ip_string(c.0 .0.ip())).unwrap_or_default();
        Ok(ClientIp(ip))
    }
}

// ---------------- 令牌鉴权 ----------------

/// 已登录、未锁定、不需要改密码的用户。
pub struct Auth {
    pub user: UserRow,
    pub token_id: String,
}

/// 已登录（锁定、需要改密码也放行）。
pub struct AuthAny {
    pub user: UserRow,
    pub token_id: String,
    pub locked: bool,
    /// 用网页 Cookie 登录时的 CSRF 值
    pub web_csrf: Option<String>,
}

fn bearer(parts: &Parts) -> Option<String> {
    let h = parts.headers.get(axum::http::header::AUTHORIZATION)?.to_str().ok()?;
    let t = h.strip_prefix("Bearer ").or_else(|| h.strip_prefix("bearer "))?.trim();
    t.starts_with("lmn_").then(|| t.to_string())
}

// ---------------- 网页聊天的 Cookie 登录（docs/security.md 2.5） ----------------

/// 网页聊天的会话 Cookie（与管理后台的 Cookie 分开）。
pub const WEB_COOKIE: &str = "limon_web";
const WEB_COOKIE_DAYS: i64 = 30;

/// 请求是不是网页聊天发起的登录（要把令牌放进 Cookie）。
pub fn is_web_login(h: &axum::http::HeaderMap) -> bool {
    h.get("x-limon-web").and_then(|v| v.to_str().ok()) == Some("1")
}

/// 取某个 Cookie。HTTP/2 下浏览器会把多个 Cookie 拆成多条 `cookie` 请求头，所以要遍历全部。
pub fn cookie_value(h: &axum::http::HeaderMap, name: &str) -> Option<String> {
    let prefix = format!("{name}=");
    h.get_all(axum::http::header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|c| c.split(';'))
        .map(|x| x.trim())
        .find_map(|x| x.strip_prefix(prefix.as_str()).map(|v| v.to_string()))
}

pub fn web_cookie_token(h: &axum::http::HeaderMap) -> Option<String> {
    cookie_value(h, WEB_COOKIE).filter(|v| v.starts_with("lmn_"))
}

/// CSRF 值由令牌派生：不用另存，刷新页面后 GET /api/me 能拿回来（跨站读不到响应，SameSite=Strict 也不会带 Cookie）。
pub fn web_csrf(token: &str) -> String {
    limon_crypto::sha256_hex(format!("limon-web-csrf|{token}").as_bytes())[..32].to_string()
}

pub fn web_cookie_header(token: &str, max_age_s: i64) -> axum::http::HeaderValue {
    axum::http::HeaderValue::from_str(&format!("{WEB_COOKIE}={token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age={max_age_s}")).expect("cookie")
}

/// 浏览器请求的 Origin 必须是本站（WebSocket 不受 SameSite 以外的同源保护）。
pub fn same_origin(h: &axum::http::HeaderMap) -> bool {
    let Some(origin) = h.get(axum::http::header::ORIGIN).and_then(|v| v.to_str().ok()) else { return false };
    let Some(host) = h.get(axum::http::header::HOST).and_then(|v| v.to_str().ok()) else { return false };
    origin.strip_prefix("https://").map(|o| o.eq_ignore_ascii_case(host)).unwrap_or(false)
}

pub fn token_hash(token: &str) -> String {
    limon_crypto::sha256_hex(token.as_bytes())
}

/// 查令牌：返回（用户, 令牌 ID, 是否锁定）。顺便更新最近活跃时间与 IP。
pub async fn resolve_token(st: &St, token: &str, ip: &str) -> ApiResult<(UserRow, String, bool)> {
    let h = token_hash(token);
    let ip = ip.to_string();
    let now = now_ms();
    let r = st
        .db
        .call(move |c| {
            let row: Option<(String, String, i64, i64, i64)> = c
                .query_row("SELECT id, user_id, created_at, last_seen, locked FROM tokens WHERE token_hash = ?1", params![h], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))
                .optional()?;
            let Some((tid, uid, created, last_seen, locked)) = row else { return Ok(None) };
            if now - last_seen > TOKEN_IDLE_MS || now - created > TOKEN_MAX_MS {
                c.execute("DELETE FROM tokens WHERE id = ?1", params![tid])?;
                return Ok(None);
            }
            let Some(u) = load_user(c, &uid)? else { return Ok(None) };
            if u.disabled {
                return Ok(None);
            }
            let mut locked = locked != 0;
            if u.twofa_mode == TwofaMode::Launch && u.totp_enabled() && !locked && now - last_seen > u.lock_after_s.max(30) * 1000 {
                locked = true;
                c.execute("UPDATE tokens SET locked = 1 WHERE id = ?1", params![tid])?;
            }
            if u.twofa_mode != TwofaMode::Launch && locked {
                locked = false;
                c.execute("UPDATE tokens SET locked = 0 WHERE id = ?1", params![tid])?;
            }
            if !locked && now - last_seen > 15_000 {
                c.execute("UPDATE tokens SET last_seen = ?1, last_ip = ?2 WHERE id = ?3", params![now, ip, tid])?;
            }
            Ok(Some((u, tid, locked)))
        })
        .await?;
    r.ok_or_else(ApiErr::unauthorized)
}

impl FromRequestParts<St> for AuthAny {
    type Rejection = ApiErr;
    async fn from_request_parts(parts: &mut Parts, st: &St) -> Result<Self, ApiErr> {
        let (token, web) = match bearer(parts) {
            Some(t) => (t, false),
            None => (web_cookie_token(&parts.headers).ok_or_else(ApiErr::unauthorized)?, true),
        };
        let web_csrf = web.then(|| web_csrf(&token));
        // Cookie 登录：写操作必须带 CSRF 头
        if let Some(csrf) = &web_csrf {
            if !matches!(parts.method, axum::http::Method::GET | axum::http::Method::HEAD) {
                let given = parts.headers.get("x-limon-csrf").and_then(|v| v.to_str().ok()).unwrap_or("");
                if !limon_crypto::ct_eq(given.as_bytes(), csrf.as_bytes()) {
                    return Err(ApiErr::forbidden("请求校验失败，请刷新页面"));
                }
            }
        }
        let ClientIp(ip) = ClientIp::from_request_parts(parts, st).await?;
        let (user, token_id, locked) = resolve_token(st, &token, &ip).await?;
        Ok(AuthAny { user, token_id, locked, web_csrf })
    }
}

impl FromRequestParts<St> for Auth {
    type Rejection = ApiErr;
    async fn from_request_parts(parts: &mut Parts, st: &St) -> Result<Self, ApiErr> {
        let a = AuthAny::from_request_parts(parts, st).await?;
        if a.locked {
            return Err(ApiErr::locked());
        }
        if a.user.must_change_password {
            return Err(ApiErr::forbidden("请先修改密码").with_code("password_change_required"));
        }
        Ok(Auth { user: a.user, token_id: a.token_id })
    }
}

impl ApiErr {
    pub fn with_code(mut self, code: &'static str) -> Self {
        self.code = code;
        self
    }
}

// ---------------- 登录 ----------------

/// 登录失败计数：连续 5 次锁 15 分钟，之后每 5 次翻倍，最长 24 小时。
pub async fn record_failure(st: &St, user_id: &str) {
    let uid = user_id.to_string();
    let now = now_ms();
    let _ = st
        .db
        .call(move |c| {
            let n: i64 = c.query_row("SELECT failed_logins FROM users WHERE id = ?1", params![uid], |r| r.get::<_, i64>(0))? + 1;
            let lock = if n >= 5 && n % 5 == 0 { (15 * 60_000i64 << ((n / 5 - 1).min(7))).min(86_400_000) } else { 0 };
            c.execute(
                "UPDATE users SET failed_logins = ?1, locked_until = CASE WHEN ?2 > 0 THEN ?3 + ?2 ELSE locked_until END WHERE id = ?4",
                params![n, lock, now, uid],
            )
        })
        .await;
}

pub async fn reset_failures(st: &St, user_id: &str) {
    let uid = user_id.to_string();
    let now = now_ms();
    let _ = st.db.call(move |c| c.execute("UPDATE users SET failed_logins = 0, locked_until = 0, last_login_at = ?1 WHERE id = ?2", params![now, uid])).await;
}

/// 校验用户名密码（含限速、锁定），返回用户。
pub async fn check_password(st: &St, ip: &str, username: &str, password: &str) -> ApiResult<UserRow> {
    if !st.rate.check(&format!("login-ip:{ip}"), 10, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let name = username.trim().to_string();
    let user = st.db.call(move |c| load_user_by_name(c, &name)).await?;
    let pw = password.to_string();
    let Some(user) = user else {
        tokio::task::spawn_blocking(move || dummy_verify(&pw)).await.ok();
        return Err(ApiErr::new(axum::http::StatusCode::UNAUTHORIZED, "bad_credentials", "用户名或密码错误"));
    };
    if user.locked_until > now_ms() {
        return Err(ApiErr::new(axum::http::StatusCode::TOO_MANY_REQUESTS, "rate_limited", "密码错误次数太多，账号暂时锁定，请稍后再试"));
    }
    let hash = user.password_hash.clone();
    let ok = tokio::task::spawn_blocking(move || verify_password(&pw, &hash)).await.unwrap_or(false);
    if !ok {
        record_failure(st, &user.id).await;
        return Err(ApiErr::new(axum::http::StatusCode::UNAUTHORIZED, "bad_credentials", "用户名或密码错误"));
    }
    if user.disabled {
        return Err(ApiErr::forbidden("账号已被停用，请联系管理员"));
    }
    Ok(user)
}

/// 校验 TOTP 或恢复码，成功后更新防重放时间片 / 恢复码。
pub async fn check_second_factor(st: &St, user: &UserRow, code: &str) -> ApiResult<bool> {
    let Some(enc) = &user.totp_secret else { return Ok(false) };
    let Some(secret) = crate::totp::user_secret(st, &user.id, enc) else { return Ok(false) };
    let uid = user.id.clone();
    if let Some(step) = crate::totp::check(&secret, &user.username, code, user.totp_last_step) {
        st.db.call(move |c| c.execute("UPDATE users SET totp_last_step = ?1 WHERE id = ?2", params![step, uid])).await?;
        return Ok(true);
    }
    let stored = user.recovery_codes.clone();
    let code = code.to_string();
    if let Some(rest) = tokio::task::spawn_blocking(move || crate::totp::use_recovery(&stored, &code)).await.unwrap_or(None) {
        st.db.call(move |c| c.execute("UPDATE users SET recovery_codes = ?1 WHERE id = ?2", params![rest, uid])).await?;
        return Ok(true);
    }
    Ok(false)
}

pub fn new_ticket(st: &St, t: LoginTicket) -> String {
    let id = limon_crypto::random_token(24);
    let mut m = st.tickets.lock();
    m.retain(|_, v| v.created.elapsed() < Duration::from_secs(300));
    m.insert(id.clone(), t);
    id
}

/// 用票据换验证码：返回票据（失败次数超限、过期则删除）。
pub fn take_ticket(st: &St, ticket: &str, admin: bool) -> ApiResult<LoginTicket> {
    let mut m = st.tickets.lock();
    let Some(t) = m.get_mut(ticket) else { return Err(ApiErr::invalid("登录已过期，请重新输入密码")) };
    if t.created.elapsed() > Duration::from_secs(300) || t.admin != admin || t.attempts >= 5 {
        m.remove(ticket);
        return Err(ApiErr::invalid("登录已过期，请重新输入密码"));
    }
    t.attempts += 1;
    Ok(LoginTicket { user_id: t.user_id.clone(), device_name: t.device_name.clone(), platform: t.platform.clone(), admin: t.admin, created: t.created, attempts: t.attempts })
}

async fn issue_token(st: &St, user: &UserRow, device: &str, platform: &str, ip: &str) -> ApiResult<LoginResult> {
    let token = format!("lmn_{}", limon_crypto::random_token(32));
    let h = token_hash(&token);
    let (uid, dev, plat, ip2) = (user.id.clone(), clip(device, 60), clip(platform, 30), ip.to_string());
    let now = now_ms();
    let tid = new_id();
    st.db
        .call(move |c| c.execute("INSERT INTO tokens(id, token_hash, user_id, device_name, platform, last_ip, created_at, last_seen) VALUES(?1,?2,?3,?4,?5,?6,?7,?7)", params![tid, h, uid, dev, plat, ip2, now]))
        .await?;
    reset_failures(st, &user.id).await;
    crate::audit::log(st, &user.username, "login", "", platform, ip.to_string()).await;
    Ok(LoginResult { token: Some(token), user: Some(user.public()), must_change_password: user.must_change_password, need_totp: false, ticket: None, csrf: None })
}

pub fn clip(s: &str, n: usize) -> String {
    s.trim().chars().filter(|c| !c.is_control()).take(n).collect()
}

/// 网页登录：令牌改放 HttpOnly Cookie，响应里只给 CSRF 值。
fn login_response(r: LoginResult, web: bool) -> axum::response::Response {
    login_response_with(r, web, None)
}

/// 同 login_response，可以在结果里多带一个 status（扫码登录轮询用）。
fn login_response_with(r: LoginResult, web: bool, status: Option<&str>) -> axum::response::Response {
    use axum::response::IntoResponse;
    let (body, cookie) = match (web, r.token.clone()) {
        (true, Some(token)) => (LoginResult { token: None, csrf: Some(web_csrf(&token)), ..r }, Some(web_cookie_header(&token, WEB_COOKIE_DAYS * 86400))),
        _ => (r, None),
    };
    let mut v = serde_json::to_value(&body).unwrap_or_else(|_| json!({}));
    if let Some(s) = status {
        v["status"] = json!(s);
    }
    let mut resp = Json(v).into_response();
    if let Some(c) = cookie {
        resp.headers_mut().insert(axum::http::header::SET_COOKIE, c);
    }
    resp
}

async fn login(State(st): State<St>, ClientIp(ip): ClientIp, headers: axum::http::HeaderMap, Json(req): Json<LoginReq>) -> ApiResult<axum::response::Response> {
    let web = is_web_login(&headers);
    let user = check_password(&st, &ip, &req.username, &req.password).await?;
    if user.totp_enabled() && user.twofa_mode != TwofaMode::Off {
        let ticket = new_ticket(&st, LoginTicket { user_id: user.id.clone(), device_name: req.device_name.clone(), platform: req.platform.clone(), admin: false, created: Instant::now(), attempts: 0 });
        return Ok(login_response(LoginResult { need_totp: true, ticket: Some(ticket), ..Default::default() }, web));
    }
    Ok(login_response(issue_token(&st, &user, &req.device_name, &req.platform, &ip).await?, web))
}

#[derive(Deserialize)]
struct TotpReq {
    ticket: String,
    code: String,
}

async fn login_totp(State(st): State<St>, ClientIp(ip): ClientIp, headers: axum::http::HeaderMap, Json(req): Json<TotpReq>) -> ApiResult<axum::response::Response> {
    let web = is_web_login(&headers);
    let t = take_ticket(&st, &req.ticket, false)?;
    let uid = t.user_id.clone();
    let user = st.db.call(move |c| load_user(c, &uid)).await?.ok_or_else(ApiErr::unauthorized)?;
    if !check_second_factor(&st, &user, &req.code).await? {
        return Err(ApiErr::invalid("验证码不对"));
    }
    st.tickets.lock().remove(&req.ticket);
    Ok(login_response(issue_token(&st, &user, &t.device_name, &t.platform, &ip).await?, web))
}

// ---------------- 扫码登录（docs/api.md 1.6） ----------------

const QR_LOGIN_TTL: Duration = Duration::from_secs(120);

#[derive(Deserialize)]
struct QrCreateReq {
    #[serde(default)]
    device_name: String,
    #[serde(default)]
    platform: String,
}

async fn qr_create(State(st): State<St>, ClientIp(ip): ClientIp, Json(req): Json<QrCreateReq>) -> ApiResult<Json<Value>> {
    if !st.rate.check(&format!("qr-login:{ip}"), 10, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let meta = json!({"device_name": clip(&req.device_name, 60), "platform": clip(&req.platform, 30)});
    let c = crate::qr::create(crate::qr::Kind::Login, QR_LOGIN_TTL, &ip, meta)?;
    Ok(Json(json!({"id": c.id, "code": c.code, "poll_key": c.poll_key, "expires_at": c.expires_at})))
}

#[derive(Deserialize)]
struct PollQ {
    #[serde(default)]
    key: String,
}

/// 扫码人的公开信息。
pub async fn qr_user_brief(st: &St, user_id: Option<&str>) -> Value {
    let Some(uid) = user_id.map(|s| s.to_string()) else { return Value::Null };
    match st.db.call(move |c| load_user(c, &uid)).await {
        Ok(Some(u)) => {
            let p = u.public();
            json!({"username": p.username, "display_name": p.display_name})
        }
        _ => Value::Null,
    }
}

async fn qr_poll(State(st): State<St>, ClientIp(ip): ClientIp, headers: axum::http::HeaderMap, Path(id): Path<String>, axum::extract::Query(q): axum::extract::Query<PollQ>) -> ApiResult<axum::response::Response> {
    use axum::response::IntoResponse;
    use crate::qr::Status;
    if !st.rate.check(&format!("qr-poll:{ip}"), 240, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let Some(r) = crate::qr::poll(crate::qr::Kind::Login, &id, &q.key) else { return Ok(Json(json!({"status": "expired"})).into_response()) };
    match r.status {
        Status::Pending | Status::Denied => Ok(Json(json!({"status": r.status.as_str()})).into_response()),
        Status::Scanned => Ok(Json(json!({"status": "scanned", "user": qr_user_brief(&st, r.user_id.as_deref()).await})).into_response()),
        Status::Approved => {
            let uid = r.user_id.clone().unwrap_or_default();
            let Some(user) = st.db.call(move |c| load_user(c, &uid)).await?.filter(|u| !u.disabled) else { return Ok(Json(json!({"status": "expired"})).into_response()) };
            let web = is_web_login(&headers);
            let device = r.meta["device_name"].as_str().unwrap_or("").to_string();
            let platform = r.meta["platform"].as_str().unwrap_or("").to_string();
            if user.totp_enabled() && user.twofa_mode != TwofaMode::Off {
                let ticket = new_ticket(&st, LoginTicket { user_id: user.id.clone(), device_name: device, platform, admin: false, created: Instant::now(), attempts: 0 });
                return Ok(login_response_with(LoginResult { need_totp: true, ticket: Some(ticket), ..Default::default() }, web, Some("approved")));
            }
            Ok(login_response_with(issue_token(&st, &user, &device, &platform, &ip).await?, web, Some("approved")))
        }
    }
}

#[derive(Deserialize)]
struct QrScanReq {
    id: String,
    code: String,
}

async fn qr_scan(State(st): State<St>, a: Auth, Json(req): Json<QrScanReq>) -> ApiResult<Json<Value>> {
    if !st.rate.check(&format!("qr-scan:{}", a.user.id), 30, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let r = crate::qr::scan(crate::qr::Kind::Login, req.id.trim(), req.code.trim(), &a.user.id)?;
    Ok(Json(json!({"device_name": r.meta["device_name"], "platform": r.meta["platform"], "ip": r.ip, "kind": "login"})))
}

#[derive(Deserialize)]
struct QrApproveReq {
    id: String,
    code: String,
    approve: bool,
}

async fn qr_approve(State(st): State<St>, a: Auth, Json(req): Json<QrApproveReq>) -> ApiResult<Json<Value>> {
    if !st.rate.check(&format!("qr-scan:{}", a.user.id), 30, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    let (id, code) = (req.id.trim(), req.code.trim());
    let r = crate::qr::check(crate::qr::Kind::Login, id, code, &a.user.id)?;
    crate::qr::finish(crate::qr::Kind::Login, id, code, &a.user.id, req.approve, Value::Null)?;
    if req.approve {
        let detail = format!("{} · {}", r.meta["device_name"].as_str().unwrap_or(""), r.meta["platform"].as_str().unwrap_or(""));
        crate::audit::log(&st, &a.user.username, "login_qr", "", &detail, r.ip.clone()).await;
    }
    Ok(Json(json!({"ok": true})))
}

async fn logout(State(st): State<St>, a: AuthAny) -> ApiResult<axum::response::Response> {
    use axum::response::IntoResponse;
    let tid = a.token_id.clone();
    st.db.call(move |c| c.execute("DELETE FROM tokens WHERE id = ?1", params![tid])).await?;
    kick_token(&st, &a.token_id);
    let mut r = Json(json!({})).into_response();
    if a.web_csrf.is_some() {
        r.headers_mut().insert(axum::http::header::SET_COOKIE, web_cookie_header("", 0));
    }
    Ok(r)
}

/// 断开某令牌的事件流。
pub fn kick_token(st: &St, token_id: &str) {
    st.clients.write().retain(|_, c| {
        if c.token_id == token_id {
            let _ = c.tx.send(ServerWs::Locked);
            false
        } else {
            true
        }
    });
}

pub fn kick_user(st: &St, user_id: &str) {
    st.clients.write().retain(|_, c| {
        if c.user_id == user_id {
            let _ = c.tx.send(ServerWs::Locked);
            false
        } else {
            true
        }
    });
}

async fn lock(State(st): State<St>, a: AuthAny) -> ApiResult<Json<Value>> {
    if a.user.twofa_mode == TwofaMode::Launch && a.user.totp_enabled() {
        let tid = a.token_id.clone();
        st.db.call(move |c| c.execute("UPDATE tokens SET locked = 1 WHERE id = ?1", params![tid])).await?;
        kick_token(&st, &a.token_id);
        return Ok(Json(json!({"locked": true})));
    }
    Ok(Json(json!({"locked": false})))
}

async fn set_unlocked(st: &St, token_id: &str) -> ApiResult<()> {
    let tid = token_id.to_string();
    let now = now_ms();
    st.db.call(move |c| c.execute("UPDATE tokens SET locked = 0, last_seen = ?1 WHERE id = ?2", params![now, tid])).await?;
    Ok(())
}

#[derive(Deserialize)]
struct CodeReq {
    code: String,
}

async fn unlock(State(st): State<St>, a: AuthAny, Json(req): Json<CodeReq>) -> ApiResult<Json<Value>> {
    if !st.rate.check(&format!("unlock:{}", a.token_id), 5, Duration::from_secs(60)) {
        return Err(ApiErr::rate_limited());
    }
    if !check_second_factor(&st, &a.user, &req.code).await? {
        return Err(ApiErr::invalid("验证码不对"));
    }
    set_unlocked(&st, &a.token_id).await?;
    Ok(Json(json!({})))
}

async fn unlock_challenge(State(st): State<St>, a: AuthAny) -> ApiResult<Json<Value>> {
    let nonce = limon_crypto::random_token(32);
    st.unlock_nonces.lock().insert(a.token_id.clone(), (nonce.clone(), Instant::now()));
    Ok(Json(json!({"nonce": nonce, "token_id": a.token_id})))
}

#[derive(Deserialize)]
struct BioUnlock {
    key_id: String,
    nonce: String,
    signature: String,
}

async fn unlock_biometric(State(st): State<St>, a: AuthAny, Json(req): Json<BioUnlock>) -> ApiResult<Json<Value>> {
    let ok_nonce = match st.unlock_nonces.lock().remove(&a.token_id) {
        Some((n, t)) => n == req.nonce && t.elapsed() < Duration::from_secs(60),
        None => false,
    };
    ensure(ok_nonce, "验证已过期，请重试")?;
    let (kid, tid) = (req.key_id.clone(), a.token_id.clone());
    let pk: Option<Vec<u8>> = st.db.call(move |c| c.query_row("SELECT public_key FROM biometric_keys WHERE id = ?1 AND token_id = ?2", params![kid, tid], |r| r.get(0)).optional()).await?;
    let pk = pk.ok_or_else(|| ApiErr::invalid("这台设备没有登记生物识别，请用验证码"))?;
    let sig = limon_crypto::unb64(&req.signature).map_err(|_| ApiErr::invalid("签名格式不对"))?;
    let msg = format!("limon-unlock-v1|{}|{}", a.token_id, req.nonce);
    limon_crypto::verify_bio(&pk, msg.as_bytes(), &sig).map_err(|_| ApiErr::invalid("生物识别验证失败"))?;
    set_unlocked(&st, &a.token_id).await?;
    Ok(Json(json!({})))
}

// ---------------- 我的账号 ----------------

pub async fn me_value(st: &St, user: &UserRow, token_id: &str, locked: bool) -> ApiResult<Me> {
    let (uid, tid) = (user.id.clone(), token_id.to_string());
    let keys: Vec<BiometricKey> = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT id, label, created_at, token_id FROM biometric_keys WHERE user_id = ?1 ORDER BY created_at")?;
            let v = q
                .query_map(params![uid], |r| Ok(BiometricKey { id: r.get(0)?, label: r.get(1)?, created_at: r.get(2)?, current_device: r.get::<_, String>(3)? == tid }))?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    let web_search_available = crate::search::available(st).await;
    let tid = token_id.to_string();
    let (browser, location): (bool, bool) = st
        .db
        .call(move |c| c.query_row("SELECT browser, location FROM tokens WHERE id = ?1", params![tid], |r| Ok((r.get::<_, i64>(0)? != 0, r.get::<_, i64>(1)? == 1))).optional())
        .await?
        .unwrap_or((false, false));
    Ok(Me {
        user: user.public(),
        security: SecurityInfo { totp_enabled: user.totp_enabled(), twofa_mode: user.twofa_mode, launch_method: user.launch_method, lock_after_s: user.lock_after_s, biometric_keys: keys },
        locked,
        must_change_password: user.must_change_password,
        token_id: token_id.to_string(),
        max_upload_mb: st.settings.read().max_upload_mb,
        web_search_available,
        browser,
        location,
        csrf: None,
    })
}

/// 这台设备的内置浏览器开关（docs/browser.md 3.1）：记在当前令牌上。
async fn put_browser(State(st): State<St>, a: Auth, Json(req): Json<BrowserSetting>) -> ApiResult<Json<serde_json::Value>> {
    let (tid, v) = (a.token_id.clone(), req.enabled as i64);
    st.db.call(move |c| c.execute("UPDATE tokens SET browser = ?1 WHERE id = ?2", params![v, tid])).await?;
    Ok(Json(serde_json::json!({})))
}

/// 这台设备的「允许 AI 获取位置」开关（docs/location.md）：记在当前令牌上。
/// 上报过（开或关）就说明这台设备的 Limon 支持定位。
async fn put_location(State(st): State<St>, a: Auth, Json(req): Json<LocationSetting>) -> ApiResult<Json<serde_json::Value>> {
    let (tid, v) = (a.token_id.clone(), if req.enabled { 1i64 } else { 2 });
    st.db.call(move |c| c.execute("UPDATE tokens SET location = ?1 WHERE id = ?2", params![v, tid])).await?;
    Ok(Json(serde_json::json!({})))
}

async fn me(State(st): State<St>, a: AuthAny) -> ApiResult<Json<Me>> {
    let mut m = me_value(&st, &a.user, &a.token_id, a.locked).await?;
    m.csrf = a.web_csrf.clone();
    Ok(Json(m))
}

#[derive(Deserialize)]
struct PatchMe {
    display_name: Option<String>,
    email: Option<String>,
}

async fn patch_me(State(st): State<St>, a: Auth, Json(req): Json<PatchMe>) -> ApiResult<Json<Me>> {
    let uid = a.user.id.clone();
    if let Some(e) = &req.email {
        ensure(e.is_empty() || (e.contains('@') && e.len() < 200), "邮箱格式不对")?;
    }
    let dn = req.display_name.map(|s| clip(&s, 40));
    let em = req.email.map(|s| s.trim().to_string());
    st.db
        .call(move |c| {
            if let Some(d) = dn {
                c.execute("UPDATE users SET display_name = ?1 WHERE id = ?2", params![d, uid])?;
            }
            if let Some(e) = em {
                c.execute("UPDATE users SET email = ?1 WHERE id = ?2", params![e, uid])?;
            }
            Ok(())
        })
        .await?;
    let uid = a.user.id.clone();
    let u = st.db.call(move |c| load_user(c, &uid)).await?.ok_or_else(ApiErr::unauthorized)?;
    Ok(Json(me_value(&st, &u, &a.token_id, false).await?))
}

#[derive(Deserialize)]
struct PwChange {
    old_password: String,
    new_password: String,
}

async fn change_password(State(st): State<St>, a: AuthAny, Json(req): Json<PwChange>) -> ApiResult<Json<Value>> {
    if a.locked {
        return Err(ApiErr::locked());
    }
    ensure(valid_password(&req.new_password), "新密码至少 10 位")?;
    ensure(req.new_password != req.old_password, "新密码不能和旧密码一样")?;
    let hash = a.user.password_hash.clone();
    let old = req.old_password.clone();
    let ok = tokio::task::spawn_blocking(move || verify_password(&old, &hash)).await.unwrap_or(false);
    if !ok {
        record_failure(&st, &a.user.id).await;
        return Err(ApiErr::invalid("原密码不对"));
    }
    let new = req.new_password.clone();
    let h = tokio::task::spawn_blocking(move || hash_password(&new)).await.map_err(ApiErr::internal)??;
    let (uid, tid) = (a.user.id.clone(), a.token_id.clone());
    st.db
        .call(move |c| {
            c.execute("UPDATE users SET password_hash = ?1, must_change_password = 0 WHERE id = ?2", params![h, uid])?;
            // 其他设备全部下线
            c.execute("DELETE FROM tokens WHERE user_id = ?1 AND id <> ?2", params![uid, tid])?;
            c.execute("DELETE FROM admin_sessions WHERE user_id = ?1", params![uid])
        })
        .await?;
    let tid = a.token_id.clone();
    st.clients.write().retain(|_, c| !(c.user_id == a.user.id && c.token_id != tid));
    crate::audit::log(&st, &a.user.username, "change_password", "", "", String::new()).await;
    Ok(Json(json!({})))
}

async fn totp_setup(State(st): State<St>, a: Auth) -> ApiResult<Json<Value>> {
    let secret = crate::totp::generate_secret();
    let enc = st.keys.seal(&format!("users.totp_pending:{}", a.user.id), &secret);
    let uid = a.user.id.clone();
    st.db.call(move |c| c.execute("UPDATE users SET totp_pending = ?1 WHERE id = ?2", params![enc, uid])).await?;
    Ok(Json(json!({"secret": crate::totp::secret_base32(&secret), "otpauth_url": crate::totp::otpauth_url(&secret, &a.user.username)})))
}

/// 用待定密钥的验证码确认启用，返回恢复码。
pub async fn finish_totp(st: &St, user: &UserRow, code: &str) -> ApiResult<Vec<String>> {
    let pending = user.totp_pending.clone().ok_or_else(|| ApiErr::invalid("请先获取二维码"))?;
    let secret = limon_crypto::decrypt(&st.keys.master, &format!("users.totp_pending:{}", user.id), &pending).map_err(|_| ApiErr::invalid("请重新获取二维码"))?;
    let step = crate::totp::check(&secret, &user.username, code, 0).ok_or_else(|| ApiErr::invalid("验证码不对，请核对手机时间后重试"))?;
    let enc = crate::totp::seal_secret(st, &user.id, &secret);
    let (plain, hashed) = tokio::task::spawn_blocking(crate::totp::recovery_codes).await.map_err(ApiErr::internal)??;
    let uid = user.id.clone();
    st.db
        .call(move |c| c.execute("UPDATE users SET totp_secret = ?1, totp_pending = NULL, totp_last_step = ?2, recovery_codes = ?3 WHERE id = ?4", params![enc, step, hashed, uid]))
        .await?;
    Ok(plain)
}

async fn totp_enable(State(st): State<St>, a: Auth, Json(req): Json<CodeReq>) -> ApiResult<Json<Value>> {
    let codes = finish_totp(&st, &a.user, &req.code).await?;
    // 启用后默认「登录时验证」
    if a.user.twofa_mode == TwofaMode::Off {
        let uid = a.user.id.clone();
        st.db.call(move |c| c.execute("UPDATE users SET twofa_mode = 'login' WHERE id = ?1", params![uid])).await?;
    }
    crate::audit::log(&st, &a.user.username, "totp_enable", "", "", String::new()).await;
    Ok(Json(json!({"recovery_codes": codes})))
}

#[derive(Deserialize)]
struct TotpDisable {
    password: String,
    code: String,
}

async fn totp_disable(State(st): State<St>, a: Auth, Json(req): Json<TotpDisable>) -> ApiResult<Json<Value>> {
    ensure(!a.user.is_admin(), "管理员必须开启两步验证")?;
    let hash = a.user.password_hash.clone();
    let pw = req.password.clone();
    ensure(tokio::task::spawn_blocking(move || verify_password(&pw, &hash)).await.unwrap_or(false), "密码不对")?;
    ensure(check_second_factor(&st, &a.user, &req.code).await?, "验证码不对")?;
    let uid = a.user.id.clone();
    st.db
        .call(move |c| {
            c.execute("UPDATE users SET totp_secret = NULL, totp_pending = NULL, recovery_codes = '[]', twofa_mode = 'off' WHERE id = ?1", params![uid])?;
            c.execute("DELETE FROM biometric_keys WHERE user_id = ?1", params![uid])
        })
        .await?;
    crate::audit::log(&st, &a.user.username, "totp_disable", "", "", String::new()).await;
    Ok(Json(json!({})))
}

#[derive(Deserialize)]
struct SecurityReq {
    twofa_mode: TwofaMode,
    launch_method: LaunchMethod,
    lock_after_s: i64,
}

async fn put_security(State(st): State<St>, a: Auth, Json(req): Json<SecurityReq>) -> ApiResult<Json<Me>> {
    if req.twofa_mode != TwofaMode::Off {
        ensure(a.user.totp_enabled(), "请先启用两步验证（绑定身份验证器）")?;
    }
    ensure([60, 300, 900, 3600].contains(&req.lock_after_s), "离开时间只能是 1、5、15、60 分钟")?;
    let (uid, mode, method) = (a.user.id.clone(), mode_str(req.twofa_mode), if req.launch_method == LaunchMethod::Biometric { "biometric" } else { "totp" });
    let lock = req.lock_after_s;
    st.db.call(move |c| c.execute("UPDATE users SET twofa_mode = ?1, launch_method = ?2, lock_after_s = ?3 WHERE id = ?4", params![mode, method, lock, uid])).await?;
    let uid = a.user.id.clone();
    let u = st.db.call(move |c| load_user(c, &uid)).await?.ok_or_else(ApiErr::unauthorized)?;
    Ok(Json(me_value(&st, &u, &a.token_id, false).await?))
}

#[derive(Deserialize)]
struct BioKeyReq {
    public_key: String,
    #[serde(default)]
    label: String,
}

async fn add_bio_key(State(st): State<St>, a: Auth, Json(req): Json<BioKeyReq>) -> ApiResult<Json<Value>> {
    ensure(a.user.totp_enabled(), "请先启用两步验证")?;
    let raw = limon_crypto::unb64(&req.public_key).map_err(|_| ApiErr::invalid("公钥格式不对"))?;
    let pk = limon_crypto::normalize_bio_key(&raw).map_err(|e| ApiErr::invalid(e.to_string()))?;
    let id = new_id();
    let (uid, tid, label, now, id2) = (a.user.id.clone(), a.token_id.clone(), clip(&req.label, 60), now_ms(), id.clone());
    st.db
        .call(move |c| {
            c.execute("DELETE FROM biometric_keys WHERE token_id = ?1", params![tid])?;
            c.execute("INSERT INTO biometric_keys(id, user_id, token_id, public_key, label, created_at) VALUES(?1,?2,?3,?4,?5,?6)", params![id2, uid, tid, pk, label, now])
        })
        .await?;
    Ok(Json(json!({"key_id": id})))
}

async fn del_bio_key(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let uid = a.user.id.clone();
    st.db.call(move |c| c.execute("DELETE FROM biometric_keys WHERE id = ?1 AND user_id = ?2", params![id, uid])).await?;
    Ok(Json(json!({})))
}

async fn list_tokens(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<TokenInfo>>> {
    let (uid, tid) = (a.user.id.clone(), a.token_id.clone());
    let v = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT id, device_name, platform, last_ip, last_seen, created_at FROM tokens WHERE user_id = ?1 ORDER BY last_seen DESC")?;
            let v = q
                .query_map(params![uid], |r| {
                    let id: String = r.get(0)?;
                    Ok(TokenInfo { current: id == tid, id, device_name: r.get(1)?, platform: r.get(2)?, last_ip: r.get(3)?, last_seen: r.get(4)?, created_at: r.get(5)? })
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

async fn del_token(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let uid = a.user.id.clone();
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM tokens WHERE id = ?1 AND user_id = ?2", params![id2, uid])).await?;
    kick_token(&st, &id);
    Ok(Json(json!({})))
}

pub fn prefs_of(u: &UserRow) -> NotifyPrefs {
    serde_json::from_str(&u.notify_prefs).unwrap_or(NotifyPrefs { email: EmailPrefs { task_done: false, task_failed: true, confirm: true, session_error: false } })
}

async fn get_prefs(a: Auth) -> Json<NotifyPrefs> {
    Json(prefs_of(&a.user))
}

async fn put_prefs(State(st): State<St>, a: Auth, Json(p): Json<NotifyPrefs>) -> ApiResult<Json<NotifyPrefs>> {
    let j = serde_json::to_string(&p).map_err(ApiErr::internal)?;
    let uid = a.user.id.clone();
    st.db.call(move |c| c.execute("UPDATE users SET notify_prefs = ?1 WHERE id = ?2", params![j, uid])).await?;
    Ok(Json(p))
}
