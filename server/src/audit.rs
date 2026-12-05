//! 审计日志。

use crate::db::params;
use crate::state::{now_ms, St};

pub async fn log(st: &St, actor: &str, action: &str, target: &str, detail: &str, ip: String) {
    let (a, b, c2, d) = (actor.to_string(), action.to_string(), target.to_string(), detail.to_string());
    let now = now_ms();
    if let Err(e) = st.db.call(move |c| c.execute("INSERT INTO audit(at, actor, action, target, detail, ip) VALUES(?1,?2,?3,?4,?5,?6)", params![now, a, b, c2, d, ip])).await {
        tracing::warn!("写审计日志失败：{e:#}");
    }
}
