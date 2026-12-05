//! 数据存储时长（docs/spec.md 12）：按每个用户计算，从最老的会话删起。

use crate::db::params;
use crate::error::ApiResult;
use crate::state::{now_ms, St};
use serde_json::{json, Value};
use std::time::Duration;

/// 每个会话占用的空间（消息正文 + 附件）。
const SESSION_SIZE_SQL: &str = "SELECT s.id, s.updated_at, s.pinned,
    COALESCE((SELECT SUM(LENGTH(m.body)) FROM messages m WHERE m.session_id = s.id), 0) + COALESCE((SELECT SUM(a.size) FROM attachments a WHERE a.session_id = s.id), 0)
    FROM sessions s WHERE s.user_id = ?1 ORDER BY s.updated_at DESC";

pub async fn run(st: St) {
    tokio::time::sleep(Duration::from_secs(60)).await;
    loop {
        if let Err(e) = sweep(&st).await {
            tracing::warn!("按存储时长清理失败：{e:#}");
        }
        housekeeping(&st).await;
        tokio::time::sleep(Duration::from_secs(3600)).await;
    }
}

pub async fn sweep(st: &St) -> anyhow::Result<usize> {
    let r = st.settings.read().retention.clone();
    if r.mode == "forever" || r.mode.is_empty() {
        return Ok(0);
    }
    let users: Vec<String> = st.db.call(|c| {
        let mut q = c.prepare("SELECT id FROM users")?;
        let v = q.query_map([], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
        Ok(v)
    }).await?;
    let mut deleted = 0;
    for u in users {
        let uid = u.clone();
        let rows: Vec<(String, i64, bool, i64)> = st.db.call(move |c| {
            let mut q = c.prepare(SESSION_SIZE_SQL)?;
            let v = q.query_map(params![uid], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? != 0, r.get(3)?)))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        }).await?;
        let running: Vec<String> = st.runs.lock().keys().cloned().collect();
        let mut victims = Vec::new();
        match r.mode.as_str() {
            "days" => {
                let cut = now_ms() - r.days.max(1) * 86_400_000;
                victims.extend(rows.iter().filter(|x| x.1 < cut && !x.2).map(|x| x.0.clone()));
            }
            "count" => {
                // 新的在前：留前 N 个，置顶的不算也不删
                let mut kept = 0;
                for x in &rows {
                    if x.2 {
                        continue;
                    }
                    kept += 1;
                    if kept > r.count.max(1) {
                        victims.push(x.0.clone());
                    }
                }
            }
            "size" => {
                let limit = (r.size_gb.max(0.01) * 1024.0 * 1024.0 * 1024.0) as i64;
                let mut total: i64 = rows.iter().map(|x| x.3).sum();
                for x in rows.iter().rev() {
                    if total <= limit {
                        break;
                    }
                    if x.2 {
                        continue;
                    }
                    victims.push(x.0.clone());
                    total -= x.3;
                }
            }
            _ => {}
        }
        for v in victims {
            if running.contains(&v) {
                continue;
            }
            if crate::sessions::delete_session(st, &v).await.is_ok() {
                deleted += 1;
            }
        }
    }
    if deleted > 0 {
        tracing::info!("按存储时长删除了 {deleted} 个会话");
        let _ = st.db.call(|c| c.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")).await;
    }
    Ok(deleted)
}

/// 其他定时清理：过期的后台会话、审计日志、没挂到会话上的附件、旧注册码。
async fn housekeeping(st: &St) {
    let now = now_ms();
    let audit_days = st.settings.read().audit_retention_days as i64;
    let orphans: Vec<String> = st
        .db
        .call(move |c| {
            c.execute("DELETE FROM admin_sessions WHERE last_seen < ?1", params![now - 12 * 3600_000])?;
            if audit_days > 0 {
                c.execute("DELETE FROM audit WHERE at < ?1", params![now - audit_days * 86_400_000])?;
            }
            c.execute("DELETE FROM tokens WHERE last_seen < ?1 OR created_at < ?2", params![now - crate::auth::TOKEN_IDLE_MS, now - crate::auth::TOKEN_MAX_MS])?;
            let mut q = c.prepare("SELECT id FROM attachments WHERE session_id IS NULL AND created_at < ?1")?;
            let v = q.query_map(params![now - 86_400_000], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            c.execute("DELETE FROM attachments WHERE session_id IS NULL AND created_at < ?1", params![now - 86_400_000])?;
            Ok(v)
        })
        .await
        .unwrap_or_default();
    for f in orphans {
        let _ = tokio::fs::remove_file(crate::sessions::attachment_path(st, &f)).await;
    }
}

pub async fn usage_overview(st: &St) -> ApiResult<Value> {
    let db_size = std::fs::metadata(st.data_dir.join("server.db")).map(|m| m.len()).unwrap_or(0) + std::fs::metadata(st.data_dir.join("server.db-wal")).map(|m| m.len()).unwrap_or(0);
    let v = st
        .db
        .call(|c| {
            let att: i64 = c.query_row("SELECT COALESCE(SUM(size), 0) FROM attachments", [], |r| r.get(0))?;
            let mut q = c.prepare(
                "SELECT u.username, COUNT(s.id),
                   COALESCE(SUM((SELECT COALESCE(SUM(LENGTH(m.body)),0) FROM messages m WHERE m.session_id = s.id) + (SELECT COALESCE(SUM(a.size),0) FROM attachments a WHERE a.session_id = s.id)), 0)
                 FROM users u LEFT JOIN sessions s ON s.user_id = u.id GROUP BY u.id ORDER BY 3 DESC",
            )?;
            let users = q.query_map([], |r| Ok(json!({"username": r.get::<_, String>(0)?, "sessions": r.get::<_, i64>(1)?, "bytes": r.get::<_, i64>(2)?})))?.collect::<Result<Vec<_>, _>>()?;
            Ok(json!({"attachments_bytes": att, "users": users}))
        })
        .await?;
    let mut v = v;
    v["database_bytes"] = json!(db_size);
    Ok(v)
}
