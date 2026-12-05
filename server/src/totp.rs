#![allow(deprecated)]
//! 两步验证（TOTP，SHA-1、6 位、30 秒）与恢复码。

use crate::state::St;

pub fn make(secret: &[u8], account: &str) -> anyhow::Result<totp_rs::TOTP> {
    totp_rs::TOTP::new(totp_rs::Algorithm::SHA1, 6, 1, 30, secret.to_vec(), Some("Limon".to_string()), account.to_string()).map_err(|e| anyhow::anyhow!("{e}"))
}

pub fn generate_secret() -> Vec<u8> {
    limon_crypto::random_bytes::<20>().to_vec()
}

/// 校验验证码，返回命中的时间片（防重放：调用方要求大于上次用过的时间片）。
pub fn check(secret: &[u8], account: &str, code: &str, last_step: i64) -> Option<i64> {
    let code: String = code.chars().filter(|c| c.is_ascii_digit()).collect();
    if code.len() != 6 {
        return None;
    }
    let t = make(secret, account).ok()?;
    let now = crate::state::now_ms() / 1000;
    for skew in [0i64, -1, 1] {
        let ts = now + skew * 30;
        let step = ts / 30;
        if step <= last_step {
            continue;
        }
        let expect = t.generate(ts as u64).to_string();
        if limon_crypto::ct_eq(expect.as_bytes(), code.as_bytes()) {
            return Some(step);
        }
    }
    None
}

pub fn secret_base32(secret: &[u8]) -> String {
    make(secret, "x").map(|t| t.get_secret_base32()).unwrap_or_default()
}

pub fn otpauth_url(secret: &[u8], account: &str) -> String {
    make(secret, account).map(|t| t.get_url()).unwrap_or_default()
}

/// 生成 10 个恢复码：返回（明文列表, 存库的哈希 JSON）。
pub fn recovery_codes() -> anyhow::Result<(Vec<String>, String)> {
    let mut plain = Vec::new();
    let mut hashed = Vec::new();
    for _ in 0..10 {
        let b = limon_crypto::random_bytes::<5>();
        let s = hex::encode(b);
        let code = format!("{}-{}", &s[..5], &s[5..]);
        hashed.push(crate::auth::hash_password(&code)?);
        plain.push(code);
    }
    Ok((plain, serde_json::to_string(&hashed)?))
}

/// 试恢复码：对了返回去掉这个码之后的 JSON。
pub fn use_recovery(stored: &str, code: &str) -> Option<String> {
    let code = code.trim().to_lowercase();
    if code.len() != 11 {
        return None;
    }
    let mut list: Vec<String> = serde_json::from_str(stored).ok()?;
    let idx = list.iter().position(|h| crate::auth::verify_password(&code, h))?;
    list.remove(idx);
    serde_json::to_string(&list).ok()
}

/// 解出用户已启用的 TOTP 密钥。
pub fn user_secret(st: &St, user_id: &str, enc: &str) -> Option<Vec<u8>> {
    limon_crypto::decrypt(&st.keys.master, &format!("users.totp:{user_id}"), enc).ok().map(|v| v.to_vec())
}

pub fn seal_secret(st: &St, user_id: &str, secret: &[u8]) -> String {
    st.keys.seal(&format!("users.totp:{user_id}"), secret)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn totp_roundtrip() {
        let s = generate_secret();
        let t = make(&s, "a").unwrap();
        let code = t.generate((crate::state::now_ms() / 1000) as u64).to_string();
        let step = check(&s, "a", &code, 0).unwrap();
        assert!(check(&s, "a", &code, step).is_none(), "同一时间片不能重用");
        assert!(check(&s, "a", "000000x", 0).is_none());
    }
}
