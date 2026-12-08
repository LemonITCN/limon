//! worker 内置浏览器保存的网站账号密码（docs/worker-browser.md 3.5）：按用户 + 网站（主机名:端口）保存，密码用主密钥加密。

use crate::db::{params, OptionalExtension};
use crate::error::ApiResult;
use crate::state::{new_id, now_ms, St};
use limon_proto::api::SavedCredential;

fn aad(user_id: &str, id: &str) -> String {
    format!("browser-credential|{user_id}|{id}")
}

pub async fn list(st: &St, user_id: &str, origin: Option<&str>) -> ApiResult<Vec<SavedCredential>> {
    let (uid, o) = (user_id.to_string(), origin.map(|s| s.to_string()));
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT id, origin, username, created_at, last_used_at FROM browser_credentials WHERE user_id = ?1 AND (?2 IS NULL OR origin = ?2) ORDER BY origin, last_used_at DESC, created_at DESC")?;
            let v = q
                .query_map(params![uid, o], |r| Ok(SavedCredential { id: r.get(0)?, origin: r.get(1)?, username: r.get(2)?, created_at: r.get(3)?, last_used_at: r.get(4)? }))?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

/// 取出一个账号（用户名, 密码），并记下使用时间。
pub async fn take(st: &St, user_id: &str, id: &str, origin: &str) -> ApiResult<Option<(String, String)>> {
    let (uid, cid, o) = (user_id.to_string(), id.to_string(), origin.to_string());
    let row: Option<(String, String)> = st
        .db
        .call(move |c| {
            let r = c.query_row("SELECT username, password_enc FROM browser_credentials WHERE id = ?1 AND user_id = ?2 AND origin = ?3", params![cid, uid, o], |r| Ok((r.get(0)?, r.get(1)?))).optional()?;
            if r.is_some() {
                c.execute("UPDATE browser_credentials SET last_used_at = ?1 WHERE id = ?2", params![now_ms(), cid])?;
            }
            Ok(r)
        })
        .await?;
    let Some((user, enc)) = row else { return Ok(None) };
    let pw = st.keys.open(&aad(user_id, id), &enc).map_err(|_| crate::error::ApiErr::invalid("保存的密码无法解密（服务器密钥变了），请删掉重新保存"))?;
    Ok(Some((user, pw)))
}

/// 保存一个账号；同一网站同一用户名的覆盖密码。
pub async fn save(st: &St, user_id: &str, origin: &str, username: &str, password: &str) -> ApiResult<String> {
    let (uid, o, un) = (user_id.to_string(), origin.to_string(), username.to_string());
    let existing: Option<String> = {
        let (uid, o, un) = (uid.clone(), o.clone(), un.clone());
        st.db.call(move |c| c.query_row("SELECT id FROM browser_credentials WHERE user_id = ?1 AND origin = ?2 AND username = ?3", params![uid, o, un], |r| r.get(0)).optional()).await?
    };
    let id = existing.clone().unwrap_or_else(new_id);
    let enc = st.keys.seal(&aad(user_id, &id), password.as_bytes());
    let (id2, now) = (id.clone(), now_ms());
    st.db
        .call(move |c| {
            if existing.is_some() {
                c.execute("UPDATE browser_credentials SET password_enc = ?1, last_used_at = ?2 WHERE id = ?3", params![enc, now, id2])
            } else {
                c.execute("INSERT INTO browser_credentials(id, user_id, origin, username, password_enc, created_at, last_used_at) VALUES(?1,?2,?3,?4,?5,?6,?6)", params![id2, uid, o, un, enc, now])
            }
        })
        .await?;
    Ok(id)
}

pub async fn delete(st: &St, user_id: &str, id: &str) -> ApiResult<bool> {
    let (uid, cid) = (user_id.to_string(), id.to_string());
    Ok(st.db.call(move |c| c.execute("DELETE FROM browser_credentials WHERE id = ?1 AND user_id = ?2", params![cid, uid])).await? > 0)
}

/// 网址 → 网站（主机名:端口；默认端口不写）。
pub fn origin_of(url: &str) -> String {
    let rest = url.split("://").nth(1).unwrap_or(url);
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = host.rsplit('@').next().unwrap_or(host).to_lowercase();
    let scheme = url.split("://").next().unwrap_or("").to_lowercase();
    match host.rsplit_once(':') {
        Some((h, p)) if !h.ends_with(']') || host.starts_with('[') => {
            if (scheme == "https" && p == "443") || (scheme == "http" && p == "80") {
                h.to_string()
            } else {
                host.clone()
            }
        }
        _ => host,
    }
}

#[cfg(test)]
mod t {
    use super::origin_of;
    #[test]
    fn origin() {
        assert_eq!(origin_of("http://192.168.1.1/login"), "192.168.1.1");
        assert_eq!(origin_of("http://192.168.31.1:8080/x?y"), "192.168.31.1:8080");
        assert_eq!(origin_of("https://NAS.local:443/"), "nas.local");
        assert_eq!(origin_of("https://user@a.com:5001"), "a.com:5001");
    }
}
