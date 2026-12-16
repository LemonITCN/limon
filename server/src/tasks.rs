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
        .route("/tasks/{id}/data", get(data_get).put(data_put_api))
        .route("/tasks/{id}/notes", axum::routing::put(notes_put_api))
        .route("/tasks/{id}/data/delete", post(data_delete_api))
        .route("/tasks/{id}/data/rename", post(data_rename_api))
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

pub struct TaskRow {
    pub id: String,
    pub user_id: String,
    pub input: TaskInput,
    pub enabled: bool,
    pub next_run_at: Option<i64>,
    pub session_id: Option<String>,
    pub created_at: i64,
    pub notes: String,
    pub origin_session_id: Option<String>,
}

const TASK_COLS: &str = "id, user_id, body, enabled, next_run_at, session_id, created_at, notes, origin_session_id";

fn task_from_row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<Option<TaskRow>> {
    let body: String = r.get(2)?;
    let Ok(mut input) = serde_json::from_str::<TaskInput>(&body) else { return Ok(None) };
    let enabled = r.get::<_, i64>(3)? != 0;
    input.enabled = enabled;
    Ok(Some(TaskRow { id: r.get(0)?, user_id: r.get(1)?, input, enabled, next_run_at: r.get(4)?, session_id: r.get(5)?, created_at: r.get(6)?, notes: r.get(7)?, origin_session_id: r.get(8)? }))
}

fn run_from_row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<TaskRun> {
    Ok(TaskRun { id: r.get(0)?, task_id: r.get(1)?, session_id: r.get(2)?, started_at: r.get(3)?, finished_at: r.get(4)?, status: r.get(5)?, summary: r.get(6)?, error: r.get(7)? })
}

const RUN_COLS: &str = "id, task_id, session_id, started_at, finished_at, status, summary, error";

pub async fn load_task(st: &St, id: &str) -> ApiResult<Option<TaskRow>> {
    let id = id.to_string();
    Ok(st.db.call(move |c| c.query_row(&format!("SELECT {TASK_COLS} FROM tasks WHERE id = ?1"), params![id], task_from_row).optional().map(|o| o.flatten())).await?)
}

pub async fn to_api(st: &St, t: TaskRow) -> ApiResult<Task> {
    let tid = t.id.clone();
    let last: Option<TaskRun> = st.db.call(move |c| c.query_row(&format!("SELECT {RUN_COLS} FROM task_runs WHERE task_id = ?1 ORDER BY started_at DESC LIMIT 1"), params![tid], run_from_row).optional()).await?;
    let tables = data_tables(st, &t.id).await?;
    Ok(Task {
        id: t.id,
        input: t.input,
        next_run_at: if t.enabled { t.next_run_at } else { None },
        last_run: last,
        created_at: t.created_at,
        user_id: t.user_id,
        notes: t.notes,
        origin_session_id: t.origin_session_id,
        tables,
    })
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
    check_input_for(st, &a.user.id, t).await
}

/// 校验并规整任务设置（表单与聊天里的 task_create / task_update 共用）。
pub async fn check_input_for(st: &St, user_id: &str, t: &mut TaskInput) -> ApiResult<()> {
    t.name = crate::auth::clip(&t.name, 60);
    ensure(!t.name.is_empty(), "请填写名字")?;
    ensure(!t.prompt.trim().is_empty(), "请填写提示词")?;
    ensure(t.prompt.len() <= 20_000, "提示词太长")?;
    ensure(t.missed == "catch_up" || t.missed == "skip", "错过时的处理不对")?;
    validate(&t.schedule)?;
    t.workers.dedup();
    ensure(t.workers.len() <= 20, "引用的电脑太多")?;
    for w in &t.workers {
        ensure(crate::workers::user_has_worker(st, user_id, w).await?, "引用了没有权限的电脑")?;
    }
    ensure(crate::providers::user_can_use(st, user_id, &t.model).await?, "不能用这个模型")?;
    Ok(())
}

async fn create(State(st): State<St>, a: Auth, Json(mut t): Json<TaskInput>) -> ApiResult<Json<Task>> {
    check_input(&st, &a, &mut t).await?;
    Ok(Json(create_task(&st, &a.user.id, t, None).await?))
}

/// 新建任务（已校验过）。
pub async fn create_task(st: &St, user_id: &str, t: TaskInput, origin_session_id: Option<String>) -> ApiResult<Task> {
    let id = new_id();
    let now = now_ms();
    let next = next_run(&t.schedule, now, now);
    let (id2, uid, body, en) = (id.clone(), user_id.to_string(), serde_json::to_string(&t).map_err(ApiErr::internal)?, t.enabled as i64);
    st.db
        .call(move |c| {
            c.execute(
                "INSERT INTO tasks(id, user_id, body, enabled, next_run_at, created_at, origin_session_id) VALUES(?1,?2,?3,?4,?5,?6,?7)",
                params![id2, uid, body, en, next, now, origin_session_id],
            )
        })
        .await?;
    to_api(st, load_task(st, &id).await?.ok_or_else(|| ApiErr::not_found("任务"))?).await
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
    Ok(Json(update_task(&st, &old, t).await?))
}

/// 改任务（已校验过、已确认是主人的）。
pub async fn update_task(st: &St, old: &TaskRow, t: TaskInput) -> ApiResult<Task> {
    let id = old.id.clone();
    let now = now_ms();
    let next = next_run(&t.schedule, now, if t.schedule == old.input.schedule { old.created_at } else { now });
    let reset_session = !t.reuse_session;
    // 从「每次新开」改成「沿用」：接着最近一次执行留下的那个会话（还在的话），没有就等下次执行新建
    let switched = t.reuse_session && !old.input.reuse_session;
    let adopt = if switched { latest_run_session(st, &id).await? } else { None };
    // 那个会话的标题还是当初自动起的「任务名 · 时间」时，改成任务名；用户自己改过的不动
    let retitle = adopt.as_ref().filter(|s| s.title.ends_with(&format!(" · {}", fmt_local(s.created_at)))).map(|_| t.name.clone());
    let adopt_id = adopt.map(|s| s.id);
    let (id2, body, en, aid) = (id.clone(), serde_json::to_string(&t).map_err(ApiErr::internal)?, t.enabled as i64, adopt_id.clone());
    st.db
        .call(move |c| {
            c.execute("UPDATE tasks SET body = ?1, enabled = ?2, next_run_at = ?3, pending_catch_up = 0 WHERE id = ?4", params![body, en, next, id2])?;
            if reset_session {
                c.execute("UPDATE tasks SET session_id = NULL WHERE id = ?1", params![id2])?;
            } else if switched {
                c.execute("UPDATE tasks SET session_id = ?1 WHERE id = ?2", params![aid, id2])?;
                if let (Some(sid), Some(title)) = (&aid, &retitle) {
                    c.execute("UPDATE sessions SET title = ?1, title_auto = 0 WHERE id = ?2", params![title, sid])?;
                }
            }
            Ok(())
        })
        .await?;
    if let Some(sid) = &adopt_id {
        crate::sessions::push_session(st, sid).await;
    }
    to_api(st, load_task(st, &id).await?.ok_or_else(|| ApiErr::not_found("任务"))?).await
}

/// 最近一次执行用的会话；已经删掉（或那次没建会话）就是 None。
async fn latest_run_session(st: &St, task_id: &str) -> ApiResult<Option<Session>> {
    let tid = task_id.to_string();
    let sid: Option<String> = st
        .db
        .call(move |c| c.query_row("SELECT session_id FROM task_runs WHERE task_id = ?1 AND session_id IS NOT NULL ORDER BY started_at DESC LIMIT 1", params![tid], |r| r.get(0)).optional())
        .await?;
    let Some(sid) = sid else { return Ok(None) };
    Ok(crate::sessions::load_session(st, &sid).await?.filter(|s| s.source == "task" && s.task_id.as_deref() == Some(task_id)))
}

/// 沿用的会话按任务现在的设置执行：任务改过模型、电脑、档位、MCP 开关后，下一次执行就生效。
async fn sync_session(st: &St, s: &Session, t: &TaskInput) -> ApiResult<()> {
    crate::sessions::switch_model(st, s, &t.model).await?;
    if s.permission == t.permission && s.workers == t.workers && s.disabled_mcp == t.disabled_mcp {
        return Ok(());
    }
    let (sid, perm) = (s.id.clone(), t.permission.as_str());
    let (ws, dm) = (serde_json::to_string(&t.workers).unwrap_or_default(), serde_json::to_string(&t.disabled_mcp).unwrap_or_default());
    st.db.call(move |c| c.execute("UPDATE sessions SET permission = ?1, workers = ?2, disabled_mcp = ?3 WHERE id = ?4", params![perm, ws, dm, sid])).await?;
    Ok(())
}

async fn remove(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    delete_task(&st, &id).await?;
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
    Ok(Json(list_runs(&st, &id, q.limit.unwrap_or(50)).await?))
}

pub async fn list_runs(st: &St, task_id: &str, limit: i64) -> ApiResult<Vec<TaskRun>> {
    let (id, limit) = (task_id.to_string(), limit.clamp(1, 200));
    Ok(st
        .db
        .call(move |c| {
            let mut s = c.prepare(&format!("SELECT {RUN_COLS} FROM task_runs WHERE task_id = ?1 ORDER BY started_at DESC LIMIT ?2"))?;
            let v = s.query_map(params![id, limit], run_from_row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

/// 按 id 或名字找用户自己的任务（聊天里的工具用）。
pub async fn find_task(st: &St, user_id: &str, id_or_name: &str) -> ApiResult<Option<TaskRow>> {
    let key = id_or_name.trim();
    if key.is_empty() {
        return Ok(None);
    }
    if let Some(t) = load_task(st, key).await? {
        return Ok((t.user_id == user_id).then_some(t));
    }
    let (uid, k) = (user_id.to_string(), key.to_string());
    let rows: Vec<TaskRow> = st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT {TASK_COLS} FROM tasks WHERE user_id = ?1 ORDER BY created_at"))?;
            let mut v = Vec::new();
            for r in q.query_map(params![uid], task_from_row)? {
                if let Some(t) = r? {
                    v.push(t);
                }
            }
            Ok(v)
        })
        .await?;
    let exact: Vec<TaskRow> = rows.into_iter().filter(|t| t.input.name == k || t.input.name.eq_ignore_ascii_case(&k)).collect();
    Ok(if exact.len() == 1 { exact.into_iter().next() } else { None })
}

pub async fn delete_task(st: &St, id: &str) -> ApiResult<()> {
    let id = id.to_string();
    st.db
        .call(move |c| {
            c.execute("DELETE FROM task_data WHERE task_id = ?1", params![id])?;
            c.execute("DELETE FROM tasks WHERE id = ?1", params![id])
        })
        .await?;
    Ok(())
}

/// 记下管理会话（新会话里管理了一个管理会话已不在的任务时换过来）。
pub async fn set_origin(st: &St, task_id: &str, session_id: Option<&str>) {
    let (tid, sid) = (task_id.to_string(), session_id.map(|s| s.to_string()));
    let _ = st.db.call(move |c| c.execute("UPDATE tasks SET origin_session_id = ?1 WHERE id = ?2", params![sid, tid])).await;
}

// ---------------- 任务笔记与数据表（docs/spec.md 8.2） ----------------

pub const NOTES_MAX_CHARS: usize = 20_000;
pub const MAX_TABLES: i64 = 50;
pub const MAX_ROWS: i64 = 10_000;
pub const MAX_ROW_BYTES: usize = 16 * 1024;

pub async fn set_notes(st: &St, task_id: &str, notes: &str) -> ApiResult<()> {
    ensure(notes.chars().count() <= NOTES_MAX_CHARS, "笔记最多 2 万字，请精简后再写")?;
    let (tid, n) = (task_id.to_string(), notes.to_string());
    st.db.call(move |c| c.execute("UPDATE tasks SET notes = ?1 WHERE id = ?2", params![n, tid])).await?;
    Ok(())
}

pub async fn data_tables(st: &St, task_id: &str) -> ApiResult<Vec<TaskTable>> {
    let tid = task_id.to_string();
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT tbl, COUNT(*) FROM task_data WHERE task_id = ?1 GROUP BY tbl ORDER BY tbl")?;
            let v = q.query_map(params![tid], |r| Ok(TaskTable { name: r.get(0)?, rows: r.get(1)? }))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

fn check_name(what: &str, v: &str, max: usize) -> ApiResult<()> {
    ensure(!v.trim().is_empty(), &format!("{what}不能为空"))?;
    ensure(v.chars().count() <= max, &format!("{what}太长（最多 {max} 字）"))
}

/// 查一张表：按关键词过滤（key 或内容包含），按更新时间倒序。返回（这一页、总行数）。
pub async fn data_query(st: &St, task_id: &str, table: &str, keyword: &str, limit: i64, offset: i64) -> ApiResult<(Vec<TaskDataRow>, i64)> {
    let (tid, t, kw) = (task_id.to_string(), table.to_string(), format!("%{}%", keyword.replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_")));
    let (limit, offset) = (limit.clamp(1, 500), offset.max(0));
    Ok(st
        .db
        .call(move |c| {
            let total: i64 = c.query_row(
                "SELECT COUNT(*) FROM task_data WHERE task_id = ?1 AND tbl = ?2 AND (key LIKE ?3 ESCAPE '\\' OR data LIKE ?3 ESCAPE '\\')",
                params![tid, t, kw],
                |r| r.get(0),
            )?;
            let mut q = c.prepare(
                "SELECT key, data, updated_at FROM task_data WHERE task_id = ?1 AND tbl = ?2 AND (key LIKE ?3 ESCAPE '\\' OR data LIKE ?3 ESCAPE '\\') ORDER BY updated_at DESC, key LIMIT ?4 OFFSET ?5",
            )?;
            let v = q
                .query_map(params![tid, t, kw, limit, offset], |r| {
                    let d: String = r.get(1)?;
                    Ok(TaskDataRow { key: r.get(0)?, data: serde_json::from_str(&d).unwrap_or(Value::Null), updated_at: r.get(2)? })
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok((v, total))
        })
        .await?)
}

/// 按 key 新增或整行替换。
pub async fn data_put(st: &St, task_id: &str, table: &str, rows: Vec<(String, Value)>) -> ApiResult<usize> {
    check_name("表名", table, 40)?;
    ensure(!rows.is_empty(), "没有要写的行")?;
    ensure(rows.len() <= 100, "一次最多写 100 行")?;
    let mut prepared = Vec::new();
    for (k, d) in rows {
        check_name("key", &k, 200)?;
        ensure(d.is_object(), "每行的 data 必须是 JSON 对象")?;
        let s = d.to_string();
        ensure(s.len() <= MAX_ROW_BYTES, &format!("「{k}」这一行超过 16 KB"))?;
        prepared.push((k, s));
    }
    let (tid, t, now) = (task_id.to_string(), table.to_string(), now_ms());
    let n = prepared.len();
    let res: Result<(), String> = st
        .db
        .call(move |c| {
            let tx = c.transaction()?;
            let tables: i64 = tx.query_row("SELECT COUNT(DISTINCT tbl) FROM task_data WHERE task_id = ?1 AND tbl <> ?2", params![tid, t], |r| r.get(0))?;
            let exists: i64 = tx.query_row("SELECT COUNT(*) FROM task_data WHERE task_id = ?1 AND tbl = ?2", params![tid, t], |r| r.get(0))?;
            if exists == 0 && tables >= MAX_TABLES {
                return Ok(Err(format!("一个任务最多 {MAX_TABLES} 张表")));
            }
            for (k, d) in &prepared {
                tx.execute(
                    "INSERT INTO task_data(task_id, tbl, key, data, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?5)
                     ON CONFLICT(task_id, tbl, key) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at",
                    params![tid, t, k, d, now],
                )?;
            }
            let total: i64 = tx.query_row("SELECT COUNT(*) FROM task_data WHERE task_id = ?1", params![tid], |r| r.get(0))?;
            if total > MAX_ROWS {
                return Ok(Err(format!("一个任务最多 {MAX_ROWS} 行数据，先删掉没用的")));
            }
            tx.commit()?;
            Ok(Ok(()))
        })
        .await?;
    res.map_err(ApiErr::invalid)?;
    Ok(n)
}

pub async fn data_delete(st: &St, task_id: &str, table: &str, keys: Vec<String>) -> ApiResult<usize> {
    ensure(keys.len() <= 500, "一次最多删 500 行")?;
    let (tid, t) = (task_id.to_string(), table.to_string());
    Ok(st
        .db
        .call(move |c| {
            let mut n = 0;
            for k in &keys {
                n += c.execute("DELETE FROM task_data WHERE task_id = ?1 AND tbl = ?2 AND key = ?3", params![tid, t, k])?;
            }
            Ok(n)
        })
        .await?)
}

/// 删掉整张表。
pub async fn data_drop_table(st: &St, task_id: &str, table: &str) -> ApiResult<usize> {
    let (tid, t) = (task_id.to_string(), table.to_string());
    Ok(st.db.call(move |c| c.execute("DELETE FROM task_data WHERE task_id = ?1 AND tbl = ?2", params![tid, t])).await?)
}

/// 表改名（目标表名已存在时报错）。
pub async fn data_rename(st: &St, task_id: &str, from: &str, to: &str) -> ApiResult<()> {
    let to = to.trim().to_string();
    check_name("表名", &to, 40)?;
    ensure(from != to, "新表名和原来一样")?;
    let (tid, f, t2) = (task_id.to_string(), from.to_string(), to.clone());
    let r: Result<(), String> = st
        .db
        .call(move |c| {
            let tx = c.transaction()?;
            let src: i64 = tx.query_row("SELECT COUNT(*) FROM task_data WHERE task_id = ?1 AND tbl = ?2", params![tid, f], |r| r.get(0))?;
            if src == 0 {
                return Ok(Err("没有这张表".to_string()));
            }
            let dst: i64 = tx.query_row("SELECT COUNT(*) FROM task_data WHERE task_id = ?1 AND tbl = ?2", params![tid, t2], |r| r.get(0))?;
            if dst > 0 {
                return Ok(Err(format!("已经有名为「{t2}」的表")));
            }
            tx.execute("UPDATE task_data SET tbl = ?1 WHERE task_id = ?2 AND tbl = ?3", params![t2, tid, f])?;
            tx.commit()?;
            Ok(Ok(()))
        })
        .await?;
    r.map_err(ApiErr::invalid)
}

// ---------------- 手动编辑笔记与数据（用户端与管理后台共用） ----------------

#[derive(Deserialize)]
pub struct NotesReq {
    #[serde(default)]
    pub notes: String,
}

#[derive(Deserialize)]
pub struct PutRow {
    pub key: String,
    #[serde(default)]
    pub data: Value,
}

#[derive(Deserialize)]
pub struct DataPutReq {
    pub table: String,
    #[serde(default)]
    pub rows: Vec<PutRow>,
}

#[derive(Deserialize)]
pub struct DataDeleteReq {
    pub table: String,
    #[serde(default)]
    pub keys: Vec<String>,
    #[serde(default)]
    pub all: bool,
}

#[derive(Deserialize)]
pub struct DataRenameReq {
    pub table: String,
    pub to: String,
}

pub async fn apply_data_put(st: &St, task_id: &str, req: DataPutReq) -> ApiResult<Value> {
    let rows = req.rows.into_iter().map(|r| (r.key.trim().to_string(), r.data)).collect();
    let n = data_put(st, task_id, req.table.trim(), rows).await?;
    Ok(json!({"written": n}))
}

pub async fn apply_data_delete(st: &St, task_id: &str, req: DataDeleteReq) -> ApiResult<Value> {
    let n = if req.all { data_drop_table(st, task_id, &req.table).await? } else { data_delete(st, task_id, &req.table, req.keys).await? };
    Ok(json!({"deleted": n}))
}

/// 不带 table 时返回表的概况，带 table 时返回这一页的行。
pub async fn data_view(st: &St, task_id: &str, table: Option<String>, q: Option<String>, limit: Option<i64>, offset: Option<i64>) -> ApiResult<Value> {
    match table.filter(|t| !t.is_empty()) {
        None => Ok(json!({"tables": data_tables(st, task_id).await?})),
        Some(t) => {
            let (rows, total) = data_query(st, task_id, &t, q.as_deref().unwrap_or(""), limit.unwrap_or(100), offset.unwrap_or(0)).await?;
            Ok(json!({"rows": rows, "total": total}))
        }
    }
}

async fn notes_put_api(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<NotesReq>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    set_notes(&st, &id, &req.notes).await?;
    Ok(Json(json!({"ok": true})))
}

async fn data_put_api(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<DataPutReq>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    Ok(Json(apply_data_put(&st, &id, req).await?))
}

async fn data_delete_api(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<DataDeleteReq>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    Ok(Json(apply_data_delete(&st, &id, req).await?))
}

async fn data_rename_api(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<DataRenameReq>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    data_rename(&st, &id, &req.table, &req.to).await?;
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
pub struct DataQ {
    pub table: Option<String>,
    pub q: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// 任务页看数据：不带 table 时返回表的概况，带 table 时返回这一页的行。
async fn data_get(State(st): State<St>, a: Auth, Path(id): Path<String>, Query(q): Query<DataQ>) -> ApiResult<Json<Value>> {
    owned(&st, &a, &id).await?;
    Ok(Json(data_view(&st, &id, q.table, q.q, q.limit, q.offset).await?))
}

async fn record_run(st: &St, task_id: &str, status: &str, error: &str) {
    let (id, tid, s, e, now) = (new_id(), task_id.to_string(), status.to_string(), error.to_string(), now_ms());
    let _ = st
        .db
        .call(move |c| c.execute("INSERT INTO task_runs(id, task_id, started_at, finished_at, status, error) VALUES(?1,?2,?3,?3,?4,?5)", params![id, tid, now, s, e]))
        .await;
}

/// 执行一次：建会话（或沿用）、发提示词、开跑。
pub async fn execute(st: &St, t: &TaskRow) -> ApiResult<String> {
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
    // 沿用：上次的会话还在就接着用（按任务现在的设置），被删了就新建一个，之后沿用新的
    let reuse = match t.input.reuse_session.then(|| t.session_id.clone()).flatten() {
        Some(s) => crate::sessions::load_session(st, &s).await?,
        None => None,
    };
    let session_id = match reuse {
        Some(s) => {
            if st.runs.lock().contains_key(&s.id) {
                record_run(st, &t.id, "skipped", "会话正在运行").await;
                return Err(ApiErr::conflict("busy", "会话正在运行"));
            }
            sync_session(st, &s, &t.input).await?;
            s.id
        }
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
    report_to_origin(st, &t, task_run_id, session_id, st_name, &summary, error).await;
    let ok = st_name == "success";
    if (ok && t.input.notify.on_success) || (!ok && st_name == "failed" && t.input.notify.on_failure) {
        let (kind, title) = if ok { ("task_done", format!("定时任务完成：{}", t.input.name)) } else { ("task_failed", format!("定时任务失败：{}", t.input.name)) };
        let body = if ok { summary } else { error.to_string() };
        crate::notify::notify(st, &t.user_id, kind, &title, &body, Some(session_id), Some(&t.id)).await;
    }
}

/// 在管理会话里插一条结果卡片（docs/spec.md 8.3）。管理会话不在了就清掉记录，不报错。
async fn report_to_origin(st: &St, t: &TaskRow, task_run_id: &str, run_session: &str, status: &str, summary: &str, error: &str) {
    let Some(origin) = t.origin_session_id.clone() else { return };
    if origin == run_session {
        return;
    }
    match crate::sessions::load_session(st, &origin).await {
        Ok(Some(s)) if s.user_id == t.user_id => {}
        Ok(_) => {
            set_origin(st, &t.id, None).await;
            return;
        }
        Err(e) => {
            tracing::info!("定时任务 {} 的管理会话读取失败：{}", t.input.name, e.message);
            return;
        }
    }
    let rid = task_run_id.to_string();
    let started_at: i64 = st
        .db
        .call(move |c| c.query_row("SELECT started_at FROM task_runs WHERE id = ?1", params![rid], |r| r.get(0)).optional())
        .await
        .ok()
        .flatten()
        .unwrap_or_else(now_ms);
    let report = TaskReport {
        task_id: t.id.clone(),
        task_name: t.input.name.clone(),
        run_id: task_run_id.to_string(),
        status: status.to_string(),
        session_id: Some(run_session.to_string()),
        summary: summary.to_string(),
        error: error.to_string(),
        started_at,
    };
    let text = match status {
        "success" => format!("定时任务「{}」{} 执行完成", t.input.name, fmt_local(started_at)),
        "cancelled" => format!("定时任务「{}」{} 的执行已取消", t.input.name, fmt_local(started_at)),
        _ => format!("定时任务「{}」{} 执行失败", t.input.name, fmt_local(started_at)),
    };
    let m = Message { role: MsgRole::Notice, text, task_report: Some(report), ..Default::default() };
    match crate::sessions::insert_message(st, &origin, m).await {
        Ok(_) => crate::sessions::push_session(st, &origin).await,
        Err(e) => tracing::info!("定时任务 {} 的结果没能发回管理会话：{}", t.input.name, e.message),
    }
}

/// 给模型看的结果（管理会话的历史里，作为系统消息）。
pub fn report_for_model(r: &TaskReport) -> String {
    let result = match r.status.as_str() {
        "success" => "成功",
        "cancelled" => "已取消",
        _ => "失败",
    };
    let mut s = format!("[系统消息] 定时任务「{}」（id {}）{} 的执行结果：{result}。", r.task_name, r.task_id, fmt_local(r.started_at));
    if !r.error.is_empty() {
        s.push_str(&format!("\n错误：{}", r.error));
    }
    if !r.summary.is_empty() {
        s.push_str(&format!("\n最后的回复摘要：{}", r.summary));
    }
    s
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
