//! 会话：消息落库、开跑 / 排队 / 停止、确认（docs/spec.md 6）。agent loop 本身在 `agent` 模块。

use crate::db::{params, OptionalExtension};
use crate::error::{ApiErr, ApiResult};
use crate::state::{new_id, now_ms, ActiveRun, PendingConfirm, QueuedMsg, St};
use limon_proto::api::*;
use r2d2_sqlite::rusqlite::{Connection, Row};
use std::collections::VecDeque;
use std::time::{Duration, Instant};
use tokio::sync::oneshot;

pub const SESSION_COLS: &str = "id, title, provider_id, model_id, permission, workers, disabled_mcp, status, source, task_id, pinned, created_at, updated_at, preview, user_id, agent_id, use_memory, contribute_memory, web_search, reasoning_effort";

pub fn session_from_row(r: &Row) -> r2d2_sqlite::rusqlite::Result<Session> {
    Ok(Session {
        id: r.get(0)?,
        title: r.get(1)?,
        model: ModelRef { provider_id: r.get(2)?, model_id: r.get(3)? },
        permission: Permission::parse(&r.get::<_, String>(4)?).unwrap_or_default(),
        workers: serde_json::from_str(&r.get::<_, String>(5)?).unwrap_or_default(),
        disabled_mcp: serde_json::from_str(&r.get::<_, String>(6)?).unwrap_or_default(),
        status: SessionStatus::parse(&r.get::<_, String>(7)?),
        source: r.get(8)?,
        task_id: r.get(9)?,
        pinned: r.get::<_, i64>(10)? != 0,
        created_at: r.get(11)?,
        updated_at: r.get(12)?,
        last_message_preview: r.get(13)?,
        pending_confirm: None,
        user_id: r.get(14)?,
        agent_id: r.get(15)?,
        use_memory: r.get::<_, i64>(16)? != 0,
        contribute_memory: r.get::<_, i64>(17)? != 0,
        web_search: r.get::<_, i64>(18)? != 0,
        reasoning_effort: r.get(19)?,
    })
}

pub fn load_session_sync(c: &Connection, id: &str) -> r2d2_sqlite::rusqlite::Result<Option<Session>> {
    c.query_row(&format!("SELECT {SESSION_COLS} FROM sessions WHERE id = ?1"), params![id], session_from_row).optional()
}

pub async fn load_session(st: &St, id: &str) -> ApiResult<Option<Session>> {
    let id2 = id.to_string();
    let s = st.db.call(move |c| load_session_sync(c, &id2)).await?;
    Ok(s.map(|mut s| {
        s.pending_confirm = pending_confirm_of(st, &s.id);
        s
    }))
}

pub fn pending_confirm_of(st: &St, session_id: &str) -> Option<ConfirmInfo> {
    st.confirms.lock().values().find(|p| p.session_id == session_id).map(|p| p.info.clone())
}

/// 读会话并检查是不是这个用户的（管理员可以看全部）。
pub async fn owned_session(st: &St, user_id: &str, is_admin: bool, id: &str) -> ApiResult<Session> {
    let s = load_session(st, id).await?.ok_or_else(|| ApiErr::not_found("会话"))?;
    if s.user_id != user_id && !is_admin {
        return Err(ApiErr::not_found("会话"));
    }
    Ok(s)
}

pub async fn push_session(st: &St, id: &str) {
    if let Ok(Some(s)) = load_session(st, id).await {
        let uid = s.user_id.clone();
        st.to_user(&uid, ServerWs::Session { session: s });
    }
}

pub async fn set_status(st: &St, id: &str, status: SessionStatus) {
    let id2 = id.to_string();
    let now = now_ms();
    let _ = st.db.call(move |c| c.execute("UPDATE sessions SET status = ?1, updated_at = ?2 WHERE id = ?3", params![status.as_str(), now, id2])).await;
    push_session(st, id).await;
}

/// 改写一条已落库的消息（附件转发结果等），并推给订阅者。
pub async fn update_message(st: &St, m: &Message) -> ApiResult<()> {
    let (id, body) = (m.id.clone(), serde_json::to_string(m).map_err(ApiErr::internal)?);
    st.db.call(move |c| c.execute("UPDATE messages SET body = ?1 WHERE id = ?2", params![body, id])).await?;
    st.to_subscribers(&m.session_id, ServerWs::Event { session_id: m.session_id.clone(), event: SessionEvent::Message { message: m.clone() } });
    Ok(())
}

/// 在会话里找一条带交互组件的消息（按组件 ID 或 key，取最新的一条）。
pub async fn find_ui(st: &St, session_id: &str, ui_id: Option<&str>, key: Option<&str>) -> ApiResult<Option<Message>> {
    let sid = session_id.to_string();
    let bodies: Vec<String> = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND role = 'tool' AND body LIKE '%\"ui\":%' ORDER BY seq DESC LIMIT 2000")?;
            let v = q.query_map(params![sid], |r| r.get::<_, String>(0))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    for b in bodies {
        let Ok(m) = serde_json::from_str::<Message>(&b) else { continue };
        let Some(u) = &m.ui else { continue };
        if ui_id.is_some_and(|i| u.id == i) || key.is_some_and(|k| u.key.as_deref() == Some(k)) {
            return Ok(Some(m));
        }
    }
    Ok(None)
}

/// 给会话加引用的 worker（模型请求、用户同意后）。
pub async fn add_worker(st: &St, session_id: &str, worker_id: &str) -> ApiResult<()> {
    let s = load_session(st, session_id).await?.ok_or_else(|| ApiErr::not_found("会话"))?;
    if s.workers.iter().any(|w| w == worker_id) {
        return Ok(());
    }
    let mut ws = s.workers.clone();
    ws.push(worker_id.to_string());
    let (sid, j) = (s.id.clone(), serde_json::to_string(&ws).unwrap_or_default());
    st.db.call(move |c| c.execute("UPDATE sessions SET workers = ?1 WHERE id = ?2", params![j, sid])).await?;
    push_session(st, session_id).await;
    Ok(())
}

fn preview_of(m: &Message) -> Option<String> {
    let t = match m.role {
        MsgRole::User | MsgRole::Assistant => m.text.trim(),
        _ => return None,
    };
    if t.is_empty() {
        return if m.attachments.is_empty() { None } else { Some("[图片]".into()) };
    }
    Some(t.chars().filter(|c| *c != '\n' && *c != '\r').take(120).collect())
}

/// 落库一条消息（分配 id 与 seq），广播给订阅者。
pub async fn insert_message(st: &St, session_id: &str, mut m: Message) -> ApiResult<Message> {
    if m.id.is_empty() {
        m.id = new_id();
    }
    m.session_id = session_id.to_string();
    if m.created_at == 0 {
        m.created_at = now_ms();
    }
    m.queued = false;
    let sid = session_id.to_string();
    let preview = preview_of(&m);
    let m = st
        .db
        .call(move |c| {
            let tx = c.transaction()?;
            let seq: i64 = tx.query_row("SELECT next_seq FROM sessions WHERE id = ?1", params![sid], |r| r.get(0))?;
            m.seq = seq;
            let body = serde_json::to_string(&m).unwrap_or_default();
            tx.execute("INSERT INTO messages(id, session_id, seq, role, body, created_at) VALUES(?1,?2,?3,?4,?5,?6)", params![m.id, sid, seq, m.role.as_str(), body, m.created_at])?;
            match &preview {
                Some(p) => tx.execute("UPDATE sessions SET next_seq = ?1, preview = ?2, updated_at = ?3 WHERE id = ?4", params![seq + 1, p, m.created_at, sid])?,
                None => tx.execute("UPDATE sessions SET next_seq = ?1, updated_at = ?2 WHERE id = ?3", params![seq + 1, m.created_at, sid])?,
            };
            for a in &m.attachments {
                tx.execute("UPDATE attachments SET session_id = ?1 WHERE id = ?2 AND session_id IS NULL", params![sid, a.id])?;
            }
            tx.commit()?;
            Ok(m)
        })
        .await?;
    st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::Message { message: m.clone() } });
    Ok(m)
}

pub async fn notice(st: &St, session_id: &str, text: &str) {
    let m = Message { role: MsgRole::Notice, text: text.to_string(), ..Default::default() };
    let _ = insert_message(st, session_id, m).await;
}

/// 某条之前的最近 limit 条（正序）。用来先取最新一页、再往前翻。
pub fn messages_before_sync(c: &Connection, session_id: &str, before_seq: i64, limit: i64) -> r2d2_sqlite::rusqlite::Result<Vec<Message>> {
    let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND seq < ?2 ORDER BY seq DESC LIMIT ?3")?;
    let mut v: Vec<Message> = q.query_map(params![session_id, before_seq, limit], |r| r.get::<_, String>(0))?.filter_map(|r| r.ok()).filter_map(|b| serde_json::from_str::<Message>(&b).ok()).collect();
    v.reverse();
    Ok(v)
}

pub fn messages_sync(c: &Connection, session_id: &str, after_seq: i64, limit: i64) -> r2d2_sqlite::rusqlite::Result<Vec<Message>> {
    let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3")?;
    let v = q.query_map(params![session_id, after_seq, limit], |r| r.get::<_, String>(0))?.filter_map(|r| r.ok()).filter_map(|b| serde_json::from_str::<Message>(&b).ok()).collect();
    Ok(v)
}

/// 给模型的历史：最近一次压缩总结 + 它覆盖范围之后的消息（不含 notice）。
pub async fn history(st: &St, session_id: &str) -> ApiResult<Vec<Message>> {
    let sid = session_id.to_string();
    Ok(st
        .db
        .call(move |c| {
            let last: Option<String> = c.query_row("SELECT body FROM messages WHERE session_id = ?1 AND role = 'compaction' ORDER BY seq DESC LIMIT 1", params![sid], |r| r.get(0)).optional()?;
            let comp = last.and_then(|b| serde_json::from_str::<Message>(&b).ok());
            let from = comp.as_ref().map(|m| m.compacted_until).unwrap_or(0);
            // notice 只留定时任务结果卡片（作为系统消息给模型，docs/spec.md 8.3）
            let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND seq > ?2 AND role <> 'compaction' ORDER BY seq")?;
            let mut v: Vec<Message> = q
                .query_map(params![sid, from], |r| r.get::<_, String>(0))?
                .filter_map(|r| r.ok())
                .filter_map(|b| serde_json::from_str::<Message>(&b).ok())
                .filter(|m| m.role != MsgRole::Notice || m.task_report.is_some())
                .collect();
            if let Some(m) = comp {
                v.insert(0, m);
            }
            Ok(v)
        })
        .await?)
}

pub fn attachment_path(st: &St, id: &str) -> std::path::PathBuf {
    let clean: String = id.chars().filter(|c| c.is_ascii_hexdigit() || *c == '-').collect();
    st.data_dir.join("attachments").join(&clean[..clean.len().min(2)]).join(clean)
}

/// 保存一个附件文件。
pub async fn save_attachment(st: &St, user_id: &str, session_id: Option<&str>, name: &str, mime: &str, data: &[u8]) -> ApiResult<AttachmentInfo> {
    let id = new_id();
    let p = attachment_path(st, &id);
    if let Some(d) = p.parent() {
        tokio::fs::create_dir_all(d).await.map_err(ApiErr::internal)?;
    }
    tokio::fs::write(&p, data).await.map_err(ApiErr::internal)?;
    let info = AttachmentInfo { id: id.clone(), name: crate::auth::clip(name, 120), mime: mime.to_string(), size: data.len() as i64 };
    let (uid, sid, i2, sha) = (user_id.to_string(), session_id.map(|s| s.to_string()), info.clone(), limon_crypto::sha256_hex(data));
    let now = now_ms();
    st.db
        .call(move |c| c.execute("INSERT INTO attachments(id, user_id, session_id, name, mime, size, sha256, created_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)", params![i2.id, uid, sid, i2.name, i2.mime, i2.size, sha, now]))
        .await?;
    Ok(info)
}

pub async fn read_attachment(st: &St, id: &str) -> Option<Vec<u8>> {
    tokio::fs::read(attachment_path(st, id)).await.ok()
}

/// 开跑一轮（会话必须空闲）。
/// 返回显式的 Send 装箱 future：一轮结束时会再调它（排队消息），递归的 async 推不出 Send。
pub fn start_run<'a>(st: &'a St, session_id: &'a str, task_run_id: Option<String>) -> std::pin::Pin<Box<dyn std::future::Future<Output = ApiResult<String>> + Send + 'a>> {
    Box::pin(start_run_inner(st, session_id, task_run_id))
}

async fn start_run_inner(st: &St, session_id: &str, task_run_id: Option<String>) -> ApiResult<String> {
    let s = load_session(st, session_id).await?.ok_or_else(|| ApiErr::not_found("会话"))?;
    let run_id = new_id();
    let cancel = limon_llm::tokio_util_cancel::Token::default();
    {
        let mut runs = st.runs.lock();
        if runs.contains_key(&s.id) {
            return Err(ApiErr::conflict("busy", "这个会话正在运行"));
        }
        runs.insert(s.id.clone(), ActiveRun { run_id: run_id.clone(), user_id: s.user_id.clone(), queue: VecDeque::new(), steer: Vec::new(), task_run_id, cancel: cancel.clone(), cancelled: false, started: Instant::now() });
    }
    set_status(st, &s.id, SessionStatus::Running).await;
    st.to_subscribers(&s.id, ServerWs::Event { session_id: s.id.clone(), event: SessionEvent::RunStarted { run_id: run_id.clone() } });
    let (st2, sid, rid) = (st.clone(), s.id.clone(), run_id.clone());
    tokio::spawn(async move {
        let r = crate::agent::run(&st2, &sid, &rid, cancel.clone()).await;
        let (status, err) = match r {
            Ok(()) if cancel.is_cancelled() => ("cancelled", String::new()),
            Ok(()) => ("done", String::new()),
            Err(_) if cancel.is_cancelled() => ("cancelled", String::new()),
            Err(e) => ("error", format!("{e:#}")),
        };
        finish_run(&st2, &sid, &rid, status, &err).await;
    });
    Ok(run_id)
}

/// 用户消息的附加内容。
#[derive(Default)]
pub struct Extra {
    pub refs: Vec<FileRef>,
    pub deliver_worker: Option<String>,
    pub ui_answer: Option<UiAnswer>,
    /// AI 正在工作时插话（否则排队）
    pub steer: bool,
}

/// 用户发消息：空闲就落库并开跑；正在跑就排队。
pub async fn post_user_message_ex(st: &St, s: &Session, text: String, attachments: Vec<AttachmentInfo>, model: Option<ModelRef>, extra: Extra) -> ApiResult<Message> {
    let mut m = Message { id: new_id(), role: MsgRole::User, text, attachments, model: Some(model.clone().unwrap_or_else(|| s.model.clone())), created_at: now_ms(), refs: extra.refs, deliver_worker: extra.deliver_worker, ui_answer: extra.ui_answer, ..Default::default() };
    {
        let mut runs = st.runs.lock();
        if let Some(r) = runs.get_mut(&s.id) {
            m.session_id = s.id.clone();
            m.queued = true;
            if extra.steer {
                m.steer = true;
                r.steer.push(QueuedMsg { message: m.clone(), model });
            } else {
                r.queue.push_back(QueuedMsg { message: m.clone(), model });
            }
            return Ok(m);
        }
    }
    if let Some(mr) = &model {
        switch_model(st, s, mr).await?;
    }
    let saved = insert_message(st, &s.id, m).await?;
    start_run(st, &s.id, None).await?;
    Ok(saved)
}

/// agent loop 每步调用模型前：把插话落库进对话（排在已执行完的工具结果之后）。返回放进去了几条。
pub async fn take_steer(st: &St, session_id: &str, run_id: &str) -> usize {
    let list = {
        let mut runs = st.runs.lock();
        match runs.get_mut(session_id) {
            Some(r) if r.run_id == run_id => std::mem::take(&mut r.steer),
            _ => return 0,
        }
    };
    let n = list.len();
    for q in list {
        if let Some(m) = &q.model {
            if let Ok(Some(s)) = load_session(st, session_id).await {
                let _ = switch_model(st, &s, m).await;
            }
        }
        let _ = insert_message(st, session_id, q.message).await;
    }
    n
}

/// 还有没放进对话的插话
pub fn has_steer(st: &St, session_id: &str, run_id: &str) -> bool {
    st.runs.lock().get(session_id).map(|r| r.run_id == run_id && !r.steer.is_empty()).unwrap_or(false)
}

pub async fn switch_model(st: &St, s: &Session, m: &ModelRef) -> ApiResult<()> {
    if &s.model == m {
        return Ok(());
    }
    // 新模型没有当前这一档思考等级时回到模型默认
    let keep = !s.reasoning_effort.is_empty() && crate::providers::model_info(st, m).await.map(|i| i.efforts.contains(&s.reasoning_effort)).unwrap_or(false);
    let effort = if keep { s.reasoning_effort.clone() } else { String::new() };
    let (sid, p, mo) = (s.id.clone(), m.provider_id.clone(), m.model_id.clone());
    st.db.call(move |c| c.execute("UPDATE sessions SET provider_id = ?1, model_id = ?2, reasoning_effort = ?3 WHERE id = ?4", params![p, mo, effort, sid])).await?;
    let name = crate::providers::model_name(st, m).await;
    notice(st, &s.id, &format!("已切换模型为 {name}")).await;
    Ok(())
}

/// 一轮结束。
pub async fn finish_run(st: &St, session_id: &str, run_id: &str, status: &str, error: &str) {
    let run = {
        let mut runs = st.runs.lock();
        match runs.get(session_id) {
            Some(r) if r.run_id == run_id => runs.remove(session_id),
            _ => None,
        }
    };
    let Some(run) = run else { return };
    // 这一轮还在等的确认作废
    let stale: Vec<String> = st.confirms.lock().iter().filter(|(_, p)| p.session_id == session_id).map(|(k, _)| k.clone()).collect();
    for k in stale {
        st.confirms.lock().remove(&k);
    }
    st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::RunFinished { run_id: run_id.to_string(), status: status.to_string(), error: error.to_string() } });
    if status == "error" && !error.is_empty() {
        notice(st, session_id, &format!("出错：{error}")).await;
    } else if status == "cancelled" {
        notice(st, session_id, "已停止").await;
    }
    if let Some(tr) = &run.task_run_id {
        crate::tasks::on_run_finished(st, tr, session_id, status, error).await;
    } else if status == "error" && !st.user_watching(&run.user_id, session_id) {
        let title = load_session(st, session_id).await.ok().flatten().map(|s| s.title).unwrap_or_default();
        crate::notify::notify(st, &run.user_id, "session_error", &format!("会话出错：{}", if title.is_empty() { "新会话" } else { &title }), error, Some(session_id), None).await;
    }
    // 这一轮没来得及读到的插话（如停在等作答的组件上）与排队消息一样，接着开下一轮
    if (!run.queue.is_empty() || !run.steer.is_empty()) && !run.cancelled {
        let Some(s) = load_session(st, session_id).await.ok().flatten() else { return };
        let mut last_model = None;
        // 没来得及读到的插话到了新一轮就是普通消息
        for q in run.steer.into_iter().map(|mut q| {
            q.message.steer = false;
            q
        }).chain(run.queue) {
            if let Some(m) = q.model {
                last_model = Some(m);
            }
            let _ = insert_message(st, session_id, q.message).await;
        }
        if let Some(m) = last_model {
            let _ = switch_model(st, &s, &m).await;
        }
        if let Err(e) = start_run(st, session_id, None).await {
            notice(st, session_id, &format!("没有发出去：{}", e.message)).await;
            set_status(st, session_id, SessionStatus::Error).await;
        }
        return;
    }
    set_status(st, session_id, if status == "error" { SessionStatus::Error } else { SessionStatus::Idle }).await;
}

/// 用户停止：取消并清空排队。
pub fn cancel(st: &St, session_id: &str) {
    let mut runs = st.runs.lock();
    if let Some(r) = runs.get_mut(session_id) {
        r.cancelled = true;
        r.queue.clear();
        r.steer.clear();
        r.cancel.cancel();
    }
    drop(runs);
    // 正在等确认的直接按拒绝
    let ids: Vec<String> = st.confirms.lock().iter().filter(|(_, p)| p.session_id == session_id).map(|(k, _)| k.clone()).collect();
    for id in ids {
        if let Some(p) = st.confirms.lock().remove(&id) {
            let _ = p.tx.send(crate::state::ConfirmAnswer { by: "已停止".into(), ..Default::default() });
        }
    }
}

/// agent loop 请求确认，等用户处理（10 分钟没人处理算拒绝）。返回（是否同意, 处理人）。
pub async fn ask_confirm(st: &St, session_id: &str, run_id: &str, info: ConfirmInfo, cancel: &limon_llm::tokio_util_cancel::Token) -> (bool, String) {
    let a = ask_confirm_ex(st, session_id, run_id, info, cancel).await;
    (a.approve, a.by)
}

/// 确认卡片（带选项、填写登录信息的也走这里）。
pub async fn ask_confirm_ex(st: &St, session_id: &str, run_id: &str, mut info: ConfirmInfo, cancel: &limon_llm::tokio_util_cancel::Token) -> crate::state::ConfirmAnswer {
    use crate::state::ConfirmAnswer;
    let user_id = match st.runs.lock().get(session_id) {
        Some(r) => r.user_id.clone(),
        None => return ConfirmAnswer::default(),
    };
    info.id = new_id();
    info.expires_at = now_ms() + 10 * 60_000;
    let (tx, rx) = oneshot::channel();
    st.confirms.lock().insert(info.id.clone(), PendingConfirm { session_id: session_id.to_string(), user_id: user_id.clone(), info: info.clone(), tx });
    st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::Confirm { run_id: run_id.to_string(), confirm: info.clone() } });
    set_status(st, session_id, SessionStatus::WaitingConfirm).await;
    if !st.user_watching(&user_id, session_id) {
        let title = if info.kind == "use_worker" { "需要确认：引用 worker".to_string() } else { format!("需要确认：{}", info.tool) };
        crate::notify::notify(st, &user_id, "confirm", &title, &info.summary, Some(session_id), None).await;
    }
    let r = tokio::select! {
        r = tokio::time::timeout(Duration::from_secs(600), rx) => match r {
            Ok(Ok(v)) => v,
            _ => ConfirmAnswer { by: "超时".into(), ..Default::default() },
        },
        _ = cancel.cancelled() => ConfirmAnswer { by: "已停止".into(), ..Default::default() },
    };
    st.confirms.lock().remove(&info.id);
    st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::ConfirmResolved { confirm_id: info.id.clone(), approved: r.approve, by: r.by.clone() } });
    if st.runs.lock().contains_key(session_id) {
        set_status(st, session_id, SessionStatus::Running).await;
    }
    r
}

/// 用户处理确认。
pub fn confirm_reply(st: &St, user: &crate::auth::UserRow, session_id: &str, confirm_id: &str, approve: bool, choice: Option<String>) -> ApiResult<()> {
    let mut m = st.confirms.lock();
    let ok = m.get(confirm_id).map(|p| p.session_id == session_id && (p.user_id == user.id || user.is_admin())).unwrap_or(false);
    if !ok {
        return Err(ApiErr::invalid("这个确认已经处理过或已过期"));
    }
    let p = m.get(confirm_id).expect("checked");
    // 有选项的卡片：选项必须是其中之一；老客户端只回同意时按第一个选项
    let choice = if p.info.choices.is_empty() {
        None
    } else if !approve {
        Some("deny".to_string())
    } else {
        match choice {
            Some(c) if p.info.choices.iter().any(|x| x.value == c) => Some(c),
            Some(_) => return Err(ApiErr::invalid("没有这个选项")),
            None => p.info.choices.first().map(|x| x.value.clone()),
        }
    };
    let approve = approve && choice.as_deref() != Some("deny");
    if p.info.secret.is_some() && approve {
        return Err(ApiErr::invalid("请填写登录信息后提交"));
    }
    let p = m.remove(confirm_id).expect("checked");
    let _ = p.tx.send(crate::state::ConfirmAnswer { approve, by: user.public().display_name, choice, secret: None });
    Ok(())
}

/// 用户提交登录信息（docs/worker-browser.md 3.4）。内容只交给等待的那一步，不落库。
pub fn secret_reply(st: &St, user: &crate::auth::UserRow, session_id: &str, ans: SecretAnswer) -> ApiResult<()> {
    let mut m = st.confirms.lock();
    let ok = m.get(&ans.confirm_id).map(|p| p.session_id == session_id && p.user_id == user.id && p.info.secret.is_some()).unwrap_or(false);
    if !ok {
        return Err(ApiErr::invalid("这个请求已经处理过或已过期"));
    }
    let p = m.remove(&ans.confirm_id).expect("checked");
    let _ = p.tx.send(crate::state::ConfirmAnswer { approve: true, by: user.public().display_name, choice: None, secret: Some(ans) });
    Ok(())
}

pub async fn delete_session(st: &St, id: &str) -> ApiResult<()> {
    cancel(st, id);
    let id2 = id.to_string();
    let (files, user): (Vec<String>, Option<String>) = st
        .db
        .call(move |c| {
            let user: Option<String> = c.query_row("SELECT user_id FROM sessions WHERE id = ?1", params![id2], |r| r.get(0)).optional()?;
            let mut q = c.prepare("SELECT id FROM attachments WHERE session_id = ?1")?;
            let v = q.query_map(params![id2], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            c.execute("DELETE FROM attachments WHERE session_id = ?1", params![id2])?;
            c.execute("DELETE FROM sessions WHERE id = ?1", params![id2])?;
            Ok((v, user))
        })
        .await?;
    for f in files {
        let _ = tokio::fs::remove_file(attachment_path(st, &f)).await;
    }
    if let Some(u) = user {
        st.to_user(&u, ServerWs::SessionDeleted { session_id: id.to_string() });
    }
    Ok(())
}

/// 服务器启动时：上次没跑完的会话标成出错。
pub async fn recover_after_restart(st: &St) {
    let _ = st
        .db
        .call(|c| {
            c.execute("UPDATE sessions SET status = 'error' WHERE status IN ('running', 'waiting_confirm')", [])?;
            c.execute("UPDATE task_runs SET status = 'failed', error = '服务器重启', finished_at = ?1 WHERE status = 'running'", params![now_ms()])
        })
        .await;
}
