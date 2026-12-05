//! 简单的滑动窗口限速（按键：IP、账号）。

use parking_lot::Mutex;
use std::collections::HashMap;
use std::time::{Duration, Instant};

#[derive(Default)]
pub struct Limiter {
    hits: Mutex<HashMap<String, Vec<Instant>>>,
}

impl Limiter {
    /// 在 `window` 内最多 `max` 次；超过返回 false（不计数）。
    pub fn check(&self, key: &str, max: usize, window: Duration) -> bool {
        let now = Instant::now();
        let mut m = self.hits.lock();
        if m.len() > 50_000 {
            m.retain(|_, v| v.last().map(|t| now.duration_since(*t) < Duration::from_secs(3600)).unwrap_or(false));
        }
        let v = m.entry(key.to_string()).or_default();
        v.retain(|t| now.duration_since(*t) < window);
        if v.len() >= max {
            return false;
        }
        v.push(now);
        true
    }
}
