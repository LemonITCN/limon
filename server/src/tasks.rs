//! 定时任务：服务器统一调度，派给 Agent（docs/spec.md 8）。

use crate::auth::Auth;
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use axum::extract::{Path, Query, State};
use axum::routing::{get, post};
use axum::{Json, Router};
use limon_proto::api::*;
use serde::Deserialize;
use serde_json::{json, Value};
use std::str::FromStr;
use std::time::Duration;

pub fn routes() -> Router<St> {
    Router::new()
        .route("/tasks", get(list).post(create))
        .route("/tasks/{id}", get(get_one).put(update).delete(remove))
        .route("/tasks/{id}/run", post(run_now))
        .route("/tasks/{id}/runs", get(runs))
}

fn server_tz() -> String {
    std::env::var("TZ").ok().filter(|s| chrono_tz::Tz::from_str(s).is_ok()).unwrap_or_else(|| "Asia/Shanghai".into())
}

/// 下次执行时间（毫秒）。
pub fn next_run(s: &Schedule, after_ms: i64, created_ms: i64) -> Option<i64> {
    match s {
        Schedule::Once { at } => (*at > after_ms).then_some(*at),
        Schedule::Interval { minutes } => {
            let step = minutes.max(&5) * 60_000;
            let base = created_ms.max(0);
            let n = ((after_ms - base) / step).max(0) + 1;
            Some(base + n * step)
        }
        Schedule::Cron { expr, tz } => {
            let tz_name = if tz.is_empty() { server_tz() } else { tz.clone() };
            let tz = chrono_tz::Tz::from_str(&tz_name).ok()?;
            let cron = croner::Cron::new(expr).parse().ok()?;
            let after = chrono::DateTime::from_timestamp_millis(after_ms)?.with_timezone(&tz);
            let next = cron.find_next_occurrence(&after, false).ok()?;
            Some(next.timestamp_millis())
        }
    }
}

fn validate(s: &Schedule) -> ApiResult<()> {
    match s {
        Schedule::Once { at } => ensure(*at > now_ms(), "执行时间要在将来"),
        Schedule::Interval { minutes } => ensure(*minutes >= 5 && *minutes <= 60 * 24 * 31, "间隔至少 5 分钟"),
        Schedule::Cron { expr, tz } => {
            ensure(expr.split_whitespace().count() == 5, "Cron 表达式要 5 段（分 时 日 月 周）")?;
            ensure(croner::Cron::new(expr).parse().is_ok(), "Cron 表达式不对")?;
            ensure(tz.is_empty() || chrono_tz::Tz::from_str(tz).is_ok(), "时区不对")
        }
    }
}

struct TaskRow {
    id: String,
    user_id: String,
    input: TaskInput,
    enabled: bool,
    next_run_at: Option<i64>,
    session_id: Option<String>,
    created_at: i64,
}

const TASK_COLS: &str = "id, user_id, body, enabled, next_run_at, session_id, created_at";

fn task_from_row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<Option<TaskRow>> {
    let body: String = r.get(2)?;
    let Ok(mut input) = serde_json::from_str::<TaskInput>(&body) else { return Ok(None) };
    let enabled = r.get::<_, i64>(3)? != 0;
    input.enabled = enabled;
    Ok(Some(TaskRow { id: r.get(0)?, user_id: r.get(1)?, input, enabled, next_run_at: r.get(4)?, session_id: r.get(5)?, created_at: r.get(6)? }))
}

fn run_from_row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<TaskRun> {
    Ok(TaskRun { id: r.get(0)?, task_id: r.get(1)?, session_id: r.get(2)?, started_at: r.get(3)?, finished_at: r.get(4)?, status: r.get(5)?, summary: r.get(6)?, error: r.get(7)? })
}

const RUN_COLS: &str = "id, task_id, session_id, started_at, finished_at, status, summary, error";

async fn load_task(st: &St, id: &str) -> ApiResult<Option<TaskRow>> {
    let id = id.to_string();
    Ok(st.db.call(move |c| c.query_row(&format!("SELECT {TASK_COLS} FROM tasks WHERE id = ?1"), params![id], task_from_row).optional().map(|o| o.flatten())).await?)
}

async fn to_api(st: &St, t: TaskRow) -> ApiResult<Task> {
    let tid = t.id.clone();
    let last: Option<TaskRun> = st.db.call(move |c| c.query_row(&format!("SELECT {RUN_COLS} FROM task_runs WHERE task_id = ?1 ORDER BY started_at DESC LIMIT 1"), params![tid], run_from_row).optional()).await?;
    Ok(Task { id: t.id, input: t.input, next_run_at: if t.enabled { t.next_run_at } else { None }, last_run: last, created_at: t.created_at, user_id: t.user_id })
}

pub async fn list_tasks(st: &St, user_id: Option<&str>) -> ApiResult<Vec<Task>> {
    let uid = user_id.map(|s| s.to_string());
    let rows: Vec<TaskRow> = st
        .db
        .call(move |c| {
            let mut v = Vec::new();
            match &uid {
                Some(u) => {
                    let mut q = c.prepare(&format!("SELECT {TASK_COLS} FROM tasks WHERE user_id = ?1 ORDER BY created_at"))?;
                    for r in q.query_map(params![u], task_from_row)? {
                        if let Some(t) = r? {
                            v.push(t);
                        }
                    }
                }
                None => {
                    let mut q = c.prepare(&format!("SELECT {TASK_COLS} FROM tasks ORDER BY created_at"))?;
                    for r in q.query_map([], task_from_row)? {
                        if let Some(t) = r? {
                            v.push(t);
                        }
                    }
                }
            }
            Ok(v)
        })
        .await?;
    let mut out = Vec::new();
    for t in rows {
        out.push(to_api(st, t).await?);
    }
    Ok(out)
}

async fn list(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<Task>>> {
    Ok(Json(list_tasks(&st, Some(&a.user.id)).await?))
}

async fn check_input(st: &St, a: &Auth, t: &mut TaskInput) -> ApiResult<()> {
    t.name = crate::auth::clip(&t.name, 60);
    ensure(!t.name.is_empty(), "请填写名字")?;
    ensure(!t.prompt.trim().is_empty(), "请填写提示词")?;
    ensure(t.prompt.len() <= 20_000, "提示词太长")?;
    ensure(t.missed == "catch_up" || t.missed == "skip", "错过时的处理不对")?;
    validate(&t.schedule)?;
    t.workers.dedup();
    ensure(t.workers.len() <= 20, "引用的电脑太多")?;
    for w in &t.workers {
        ensure(crate::workers::user_has_worker(st, &a.user.id, w).await?, "引用了没有权限的电脑")?;
    }
    ensure(crate::providers::user_can_use(st, &a.user.id, &t.model).await?, "不能用这个模型")?;
    Ok(())
}

async fn create(State(st): State<St>, a: Auth, Json(mut t): Json<TaskInput>) -> ApiResult<Json<Task>> {
    check_input(&st, &a, &mut t).await?;
    let id = new_id();
    let now = now_ms();
    let next = next_run(&t.schedule, now, now);
    let (id2, uid, body, en) = (id.clone(), a.user.id.clone(), serde_json::to_string(&t).map_err(ApiErr::internal)?, t.enabled as i64);
    st.db
        .call(move |c| c.execute("INSERT INTO tasks(id, user_id, body, enabled, next_run_at, created_at) VALUES(?1,?2,?3,?4,?5,?6)", params![id2, uid, body, en, next, now]))
        .await?;
    Ok(Json(to_api(&st, load_task(&st, &id).await?.ok_or_else(|| ApiErr::not_found("任务"))?).await?))
}

async fn owned(st: &St, a: &Auth, id: &str) -> ApiResult<TaskRow> {
    let t = load_task(st, id).await?.ok_or_else(|| ApiErr::not_found("任务"))?;
    if t.user_id != a.user.id {
        return Err(ApiErr::not_found("任务"));
    }
    Ok(t)
}

async fn get_one(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Task>> {
    let t = owned(&st, &a, &id).await?;
    Ok(Json(to_api(&st, t).await?))
}

async fn update(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(mut t): Json<TaskInput>) -> ApiResult<Json<Task>> {
    let old = owned(&st, &a, &id).await?;
    check_input(&st, &a, &mut t).await?;
    let now = now_ms();
    let next = next_run(&t.schedule, now, if t.schedule == old.input.schedule { old.created_at } else { now });
    let reset_session = !t.reuse_session;
    let _ = &old;
    let (id2, body, en) = (id.clone(), serde_json::to_string(&t).map_err(ApiErr::internal)?, t.enabled as i64);
    st.db
        .call(move |c| {
            c.execute("UPDATE tasks SET body = ?1, enabled = ?2, next_run_at = ?3, pending_catch_up = 0 WHERE id = ?4", params![body, en, next, id2])?;
            if reset_session {
                c.execute("UPDATE tasks SET session_id = NULL WHERE id = ?1", params![id2])?;
            }
            Ok(())
        })
        .await?;
    Ok(Json(to_api(&st, load_task(&st, &id).await?.ok_or_else(|| ApiErr::not_found("任务"))?).await?))
}

async fn remove(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    st.db.call(move |c| c.execute("DELETE FROM tasks WHERE id = ?1", params![id])).await?;
    Ok(Json(json!({})))
}

async fn run_now(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let t = owned(&st, &a, &id).await?;
    let sid = execute(&st, &t).await?;
    Ok(Json(json!({"session_id": sid})))
}

#[derive(Deserialize)]
struct RunsQ {
    limit: Option<i64>,
}

async fn runs(State(st): State<St>, a: Auth, Path(id): Path<String>, Query(q): Query<RunsQ>) -> ApiResult<Json<Vec<TaskRun>>> {
    owned(&st, &a, &id).await?;
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let v = st
        .db
        .call(move |c| {
            let mut s = c.prepare(&format!("SELECT {RUN_COLS} FROM task_runs WHERE task_id = ?1 ORDER BY started_at DESC LIMIT ?2"))?;
            let v = s.query_map(params![id, limit], run_from_row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(Json(v))
}

async fn record_run(st: &St, task_id: &str, status: &str, error: &str) {
    let (id, tid, s, e, now) = (new_id(), task_id.to_string(), status.to_string(), error.to_string(), now_ms());
    let _ = st
        .db
        .call(move |c| c.execute("INSERT INTO task_runs(id, task_id, started_at, finished_at, status, error) VALUES(?1,?2,?3,?3,?4,?5)", params![id, tid, now, s, e]))
        .await;
}

/// 执行一次：建会话（或沿用）、发提示词、开跑。
async fn execute(st: &St, t: &TaskRow) -> ApiResult<String> {
    // 上一次还没跑完
    let tid = t.id.clone();
    let running: Option<String> = st.db.call(move |c| c.query_row("SELECT id FROM task_runs WHERE task_id = ?1 AND status = 'running'", params![tid], |r| r.get(0)).optional()).await?;
    if running.is_some() {
        record_run(st, &t.id, "skipped", "上一次还没跑完").await;
        return Err(ApiErr::conflict("busy", "上一次还没跑完"));
    }
    if let Some(w) = t.input.workers.iter().find(|w| !st.worker_online(w)) {
        let name = crate::workers::worker_info(st, w).await?.map(|i| i.name).unwrap_or_default();
        return Err(ApiErr::conflict("worker_offline", format!("{name} 不在线")));
    }
    if !crate::providers::user_can_use(st, &t.user_id, &t.input.model).await? {
        record_run(st, &t.id, "failed", "这个模型已不可用").await;
        return Err(ApiErr::invalid("这个模型已不可用"));
    }
    let now = now_ms();
    let reuse = t.input.reuse_session.then(|| t.session_id.clone()).flatten();
    let reuse = match reuse {
        Some(s) if crate::sessions::load_session(st, &s).await?.is_some() => Some(s),
        _ => None,
    };
    let session_id = match reuse {
        Some(s) => s,
        None => {
            let sid = new_id();
            let title = if t.input.reuse_session { t.input.name.clone() } else { format!("{} · {}", t.input.name, fmt_local(now)) };
            let (sid2, uid, tid, p, m, perm) = (sid.clone(), t.user_id.clone(), t.id.clone(), t.input.model.provider_id.clone(), t.input.model.model_id.clone(), t.input.permission.as_str());
            let (ws, dm) = (serde_json::to_string(&t.input.workers).unwrap_or_default(), serde_json::to_string(&t.input.disabled_mcp).unwrap_or_default());
            st.db
                .call(move |c| {
                    c.execute(
                        "INSERT INTO sessions(id, user_id, title, provider_id, model_id, permission, workers, disabled_mcp, source, task_id, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,'task',?9,?10,?10)",
                        params![sid2, uid, title, p, m, perm, ws, dm, tid, now],
                    )?;
                    c.execute("UPDATE tasks SET session_id = ?1 WHERE id = ?2", params![sid2, tid])
                })
                .await?;
            sid
        }
    };
    if st.runs.lock().contains_key(&session_id) {
        record_run(st, &t.id, "skipped", "会话正在运行").await;
        return Err(ApiErr::conflict("busy", "会话正在运行"));
    }
    let m = Message { role: MsgRole::User, text: t.input.prompt.clone(), model: Some(t.input.model.clone()), ..Default::default() };
    crate::sessions::insert_message(st, &session_id, m).await?;
    let run_id = new_id();
    let (rid, tid, sid) = (run_id.clone(), t.id.clone(), session_id.clone());
    st.db
        .call(move |c| c.execute("INSERT INTO task_runs(id, task_id, session_id, started_at, status) VALUES(?1,?2,?3,?4,'running')", params![rid, tid, sid, now]))
        .await?;
    if let Err(e) = crate::sessions::start_run(st, &session_id, Some(run_id.clone())).await {
        let (rid, msg) = (run_id.clone(), e.message.clone());
        let _ = st.db.call(move |c| c.execute("UPDATE task_runs SET status = 'failed', error = ?1, finished_at = ?2 WHERE id = ?3", params![msg, now_ms(), rid])).await;
        return Err(e);
    }
    crate::sessions::push_session(st, &session_id).await;
    Ok(session_id)
}

fn fmt_local(ms: i64) -> String {
    let tz = chrono_tz::Tz::from_str(&server_tz()).unwrap_or(chrono_tz::Asia::Shanghai);
    chrono::DateTime::from_timestamp_millis(ms).map(|d| d.with_timezone(&tz).format("%m-%d %H:%M").to_string()).unwrap_or_default()
}

/// 一轮结束时更新执行记录并按任务设置通知。
pub async fn on_run_finished(st: &St, task_run_id: &str, session_id: &str, status: &str, error: &str) {
    let sid = session_id.to_string();
    let summary: String = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND role = 'assistant' ORDER BY seq DESC LIMIT 1")?;
            let b: Option<String> = q.query_row(params![sid], |r| r.get(0)).optional()?;
            Ok(b.and_then(|b| serde_json::from_str::<Message>(&b).ok()).map(|m| m.text.chars().take(500).collect()).unwrap_or_default())
        })
        .await
        .unwrap_or_default();
    let st_name = match status {
        "done" => "success",
        "cancelled" => "cancelled",
        _ => "failed",
    };
    let (rid, s, e, sm, now) = (task_run_id.to_string(), st_name.to_string(), error.to_string(), summary.clone(), now_ms());
    let task_id: Option<String> = st
        .db
        .call(move |c| {
            c.execute("UPDATE task_runs SET status = ?1, error = ?2, summary = ?3, finished_at = ?4 WHERE id = ?5", params![s, e, sm, now, rid])?;
            c.query_row("SELECT task_id FROM task_runs WHERE id = ?1", params![rid], |r| r.get(0)).optional()
        })
        .await
        .ok()
        .flatten();
    let Some(task_id) = task_id else { return };
    let Ok(Some(t)) = load_task(st, &task_id).await else { return };
    let ok = st_name == "success";
    if (ok && t.input.notify.on_success) || (!ok && st_name == "failed" && t.input.notify.on_failure) {
        let (kind, title) = if ok { ("task_done", format!("定时任务完成：{}", t.input.name)) } else { ("task_failed", format!("定时任务失败：{}", t.input.name)) };
        let body = if ok { summary } else { error.to_string() };
        crate::notify::notify(st, &t.user_id, kind, &title, &body, Some(session_id), Some(&t.id)).await;
    }
}

/// worker 上线：补跑引用了它、等着补跑且引用的电脑都已在线的任务。
pub async fn worker_online(st: &St, worker_id: &str) {
    let ids: Vec<String> = st
        .db
        .call(|c| {
            let mut q = c.prepare("SELECT id FROM tasks WHERE enabled = 1 AND pending_catch_up = 1")?;
            let v = q.query_map([], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            Ok(v)
        })
        .await
        .unwrap_or_default();
    if ids.is_empty() {
        return;
    }
    let st = st.clone();
    let wid = worker_id.to_string();
    tokio::spawn(async move {
        // 等 worker 收到 MCP 配置并连上
        tokio::time::sleep(Duration::from_secs(5)).await;
        for id in ids {
            let Ok(Some(t)) = load_task(&st, &id).await else { continue };
            if !t.input.workers.contains(&wid) || t.input.workers.iter().any(|w| !st.worker_online(w)) {
                continue;
            }
            let id2 = id.clone();
            let _ = st.db.call(move |c| c.execute("UPDATE tasks SET pending_catch_up = 0 WHERE id = ?1", params![id2])).await;
            if let Err(e) = execute(&st, &t).await {
                tracing::info!("补跑任务 {} 失败：{}", t.input.name, e.message);
            }
        }
    });
}

/// 调度循环。
pub async fn run(st: St) {
    let mut tick = tokio::time::interval(Duration::from_secs(15));
    loop {
        tick.tick().await;
        let now = now_ms();
        let due: Vec<TaskRow> = st
            .db
            .call(move |c| {
                let mut q = c.prepare(&format!("SELECT {TASK_COLS} FROM tasks WHERE enabled = 1 AND next_run_at IS NOT NULL AND next_run_at <= ?1"))?;
                let mut v = Vec::new();
                for r in q.query_map(params![now], task_from_row)? {
                    if let Some(t) = r? {
                        v.push(t);
                    }
                }
                Ok(v)
            })
            .await
            .unwrap_or_default();
        for t in due {
            let next = next_run(&t.input.schedule, now, t.created_at);
            let (tid, once) = (t.id.clone(), matches!(t.input.schedule, Schedule::Once { .. }));
            let _ = st
                .db
                .call(move |c| {
                    c.execute("UPDATE tasks SET next_run_at = ?1 WHERE id = ?2", params![next, tid])?;
                    if once {
                        c.execute("UPDATE tasks SET enabled = 0 WHERE id = ?1", params![tid])?;
                    }
                    Ok(())
                })
                .await;
            if t.input.workers.iter().any(|w| !st.worker_online(w)) {
                if t.input.missed == "catch_up" {
                    let tid = t.id.clone();
                    let _ = st.db.call(move |c| c.execute("UPDATE tasks SET pending_catch_up = 1 WHERE id = ?1", params![tid])).await;
                    if once {
                        // 一次性任务等补跑后再关
                        let tid = t.id.clone();
                        let _ = st.db.call(move |c| c.execute("UPDATE tasks SET enabled = 1, next_run_at = NULL WHERE id = ?1", params![tid])).await;
                    }
                } else {
                    record_run(&st, &t.id, "skipped", "引用的电脑不在线").await;
                }
                continue;
            }
            if let Err(e) = execute(&st, &t).await {
                tracing::info!("定时任务 {} 没有执行：{}", t.input.name, e.message);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn next_runs() {
        let base = 1_700_000_000_000;
        assert_eq!(next_run(&Schedule::Interval { minutes: 10 }, base + 1, base), Some(base + 600_000));
        assert_eq!(next_run(&Schedule::Once { at: base }, base + 1, 0), None);
        let n = next_run(&Schedule::Cron { expr: "0 9 * * *".into(), tz: "Asia/Shanghai".into() }, base, base).unwrap();
        let d = chrono::DateTime::from_timestamp_millis(n).unwrap().with_timezone(&chrono_tz::Asia::Shanghai);
        assert_eq!(d.format("%H:%M").to_string(), "09:00");
    }
}
