//! 扫码确认的待办记录（扫码登录、worker 扫码加入，docs/api.md 1.6 / 4.3）。
//! 只存在内存里：服务器重启后旧二维码全部失效，电脑端刷新即可。

use crate::error::{ApiErr, ApiResult};
use parking_lot::Mutex;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Login,
    Worker,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Status {
    Pending,
    Scanned,
    Denied,
    Approved,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Pending => "pending",
            Status::Scanned => "scanned",
            Status::Denied => "denied",
            Status::Approved => "approved",
        }
    }
}

#[derive(Clone)]
pub struct Rec {
    pub kind: Kind,
    code: String,
    poll_key: String,
    created: Instant,
    ttl: Duration,
    pub status: Status,
    /// 扫码（并确认）的用户
    pub user_id: Option<String>,
    /// 发起端的 IP
    pub ip: String,
    /// 发起端提交的信息（设备名、平台、主机名等）
    pub meta: Value,
    /// 确认时由服务器补充的结果（例如 worker 的一次性注册令牌）
    pub result: Value,
}

impl Rec {
    fn expired(&self) -> bool {
        self.created.elapsed() > self.ttl
    }
}

fn map() -> &'static Mutex<HashMap<String, Rec>> {
    static M: OnceLock<Mutex<HashMap<String, Rec>>> = OnceLock::new();
    M.get_or_init(Default::default)
}

pub struct Created {
    pub id: String,
    pub code: String,
    pub poll_key: String,
    pub expires_at: i64,
}

/// 新建一条待扫码记录，顺便清掉过期的。
pub fn create(kind: Kind, ttl: Duration, ip: &str, meta: Value) -> ApiResult<Created> {
    let mut m = map().lock();
    m.retain(|_, r| !r.expired());
    if m.len() > 20_000 {
        return Err(ApiErr::rate_limited());
    }
    let id = limon_crypto::random_token(12);
    let code = limon_crypto::random_token(12);
    let poll_key = limon_crypto::random_token(24);
    m.insert(id.clone(), Rec { kind, code: code.clone(), poll_key: poll_key.clone(), created: Instant::now(), ttl, status: Status::Pending, user_id: None, ip: ip.to_string(), meta, result: Value::Null });
    Ok(Created { id, code, poll_key, expires_at: crate::state::now_ms() + ttl.as_millis() as i64 })
}

/// 发起端轮询：返回 None 表示过期或不存在。
/// approved / denied 只返回一次，取过后记录作废。
pub fn poll(kind: Kind, id: &str, key: &str) -> Option<Rec> {
    let mut m = map().lock();
    let r = m.get(id)?;
    if r.kind != kind || !limon_crypto::ct_eq(r.poll_key.as_bytes(), key.as_bytes()) {
        return None;
    }
    if r.expired() {
        m.remove(id);
        return None;
    }
    if matches!(r.status, Status::Approved | Status::Denied) {
        return m.remove(id);
    }
    Some(r.clone())
}

fn expired_err(kind: Kind) -> ApiErr {
    match kind {
        Kind::Login => ApiErr::invalid("二维码已过期，请在电脑上刷新"),
        Kind::Worker => ApiErr::invalid("二维码已过期，请在 worker 上重新扫码加入"),
    }
}

/// 取一条可操作的记录：id、code 对得上，没过期，没被别人扫过，还没有结果。
fn get_live<'a>(m: &'a mut HashMap<String, Rec>, kind: Kind, id: &str, code: &str, user_id: &str) -> ApiResult<&'a mut Rec> {
    let ok = match m.get(id) {
        Some(r) => r.kind == kind && limon_crypto::ct_eq(r.code.as_bytes(), code.as_bytes()) && !r.expired() && matches!(r.status, Status::Pending | Status::Scanned),
        None => false,
    };
    if !ok {
        return Err(expired_err(kind));
    }
    let r = m.get_mut(id).ok_or_else(|| expired_err(kind))?;
    if r.user_id.as_deref().is_some_and(|u| u != user_id) {
        return Err(ApiErr::invalid("这个二维码已经被别人扫过了"));
    }
    Ok(r)
}

/// 手机扫码：状态改成 scanned，返回记录。
pub fn scan(kind: Kind, id: &str, code: &str, user_id: &str) -> ApiResult<Rec> {
    let mut m = map().lock();
    let r = get_live(&mut m, kind, id, code, user_id)?;
    r.status = Status::Scanned;
    r.user_id = Some(user_id.to_string());
    Ok(r.clone())
}

/// 先校验能否确认（不改状态），返回记录副本。确认前要做的耗时操作（写库）放在这之后、`finish` 之前。
pub fn check(kind: Kind, id: &str, code: &str, user_id: &str) -> ApiResult<Rec> {
    let mut m = map().lock();
    Ok(get_live(&mut m, kind, id, code, user_id)?.clone())
}

/// 手机确认或取消。
pub fn finish(kind: Kind, id: &str, code: &str, user_id: &str, approve: bool, result: Value) -> ApiResult<()> {
    let mut m = map().lock();
    let r = get_live(&mut m, kind, id, code, user_id)?;
    r.user_id = Some(user_id.to_string());
    r.status = if approve { Status::Approved } else { Status::Denied };
    r.result = result;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flow() {
        let c = create(Kind::Login, Duration::from_secs(60), "1.2.3.4", serde_json::json!({"device_name": "PC"})).unwrap();
        assert_eq!(poll(Kind::Login, &c.id, &c.poll_key).unwrap().status, Status::Pending);
        assert!(poll(Kind::Worker, &c.id, &c.poll_key).is_none());
        assert!(poll(Kind::Login, &c.id, "wrong").is_none());
        assert!(scan(Kind::Login, &c.id, "wrong", "u1").is_err());
        assert_eq!(scan(Kind::Login, &c.id, &c.code, "u1").unwrap().status, Status::Scanned);
        assert!(scan(Kind::Login, &c.id, &c.code, "u2").is_err());
        assert!(finish(Kind::Login, &c.id, &c.code, "u2", true, Value::Null).is_err());
        finish(Kind::Login, &c.id, &c.code, "u1", true, Value::Null).unwrap();
        assert_eq!(poll(Kind::Login, &c.id, &c.poll_key).unwrap().status, Status::Approved);
        // 结果只能取一次
        assert!(poll(Kind::Login, &c.id, &c.poll_key).is_none());
    }

    /// 新加的路由与已有路由不冲突（axum 在建路由时才报冲突）。
    #[test]
    fn routes_build() {
        let _ = crate::auth::routes();
        let _ = crate::workers::routes();
        let _ = crate::tasks::routes();
        let _ = crate::admin::routes();
        let _ = crate::skills::routes();
    }

    #[test]
    fn expires() {
        let c = create(Kind::Worker, Duration::from_millis(0), "", Value::Null).unwrap();
        std::thread::sleep(Duration::from_millis(5));
        assert!(poll(Kind::Worker, &c.id, &c.poll_key).is_none());
        assert!(scan(Kind::Worker, &c.id, &c.code, "u1").is_err());
    }
}
