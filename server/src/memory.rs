//! 指令与记忆（docs/platform.md 3、4）。
//! 对话中：索引常驻系统提示、正文按需读、模型用工具写（Claude Code 式）；
//! 后台：会话闲置后抽取新记忆、记忆多了合并（Codex 式）；用户可逐条管理。

use crate::auth::Auth;
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use axum::extract::{Path, Query, State};
use axum::routing::{self, post, put};
use axum::{Json, Router};
use limon_proto::api::*;
use serde::Deserialize;
use serde_json::{json, Value};
use std::time::Duration;

pub const KINDS: [&str; 4] = ["user", "feedback", "project", "reference"];
const INDEX_MAX_LINES: usize = 200;
const INDEX_MAX_BYTES: usize = 25 * 1024;
const MAX_CONTENT: usize = 4096;
const MAX_PER_USER: i64 = 2000;

pub fn routes() -> Router<St> {
    Router::new()
        .route("/memories", routing::get(list).post(create))
        .route("/memories/clear", post(clear))
        .route("/memories/{id}", put(update).delete(remove))
        .route("/me/memory-settings", routing::get(get_settings).put(put_settings))
        .route("/me/instructions", routing::get(get_instructions).put(put_instructions))
}

const COLS: &str = "id, kind, title, content, agent_id, pinned, source, session_id, created_at, updated_at, last_used_at";

fn row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<Memory> {
    Ok(Memory {
        id: r.get(0)?,
        input: MemoryInput { kind: r.get(1)?, title: r.get(2)?, content: r.get(3)?, agent_id: r.get(4)?, pinned: r.get::<_, i64>(5)? != 0 },
        source: r.get(6)?,
        session_id: r.get(7)?,
        created_at: r.get(8)?,
        updated_at: r.get(9)?,
        last_used_at: r.get(10)?,
    })
}

/// 这个用户在这个智能体下可见的全部记忆（共享 + 该智能体专用），置顶在前、最近更新在前。
pub async fn visible(st: &St, user_id: &str, agent_id: Option<&str>) -> ApiResult<Vec<Memory>> {
    let (uid, aid) = (user_id.to_string(), agent_id.unwrap_or("").to_string());
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT {COLS} FROM memories WHERE user_id = ?1 AND (agent_id IS NULL OR agent_id = ?2) ORDER BY pinned DESC, updated_at DESC"))?;
            let v = q.query_map(params![uid, aid], row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

fn fmt_date(ms: i64) -> String {
    chrono::DateTime::from_timestamp_millis(ms).map(|d| d.format("%Y-%m-%d").to_string()).unwrap_or_default()
}

/// 系统提示里的记忆索引：每条一行，最多 200 条或 25 KB。返回（索引文本, 未放进索引的条数）。
pub fn index_text(list: &[Memory]) -> (String, usize) {
    let mut out = String::new();
    let mut n = 0;
    for m in list {
        let line = format!("- [{}] {}（id: {}，{}{}）\n", m.input.kind, m.input.title, m.id, fmt_date(m.updated_at), if m.input.pinned { "，置顶" } else { "" });
        if n >= INDEX_MAX_LINES || out.len() + line.len() > INDEX_MAX_BYTES {
            break;
        }
        out.push_str(&line);
        n += 1;
    }
    (out, list.len() - n)
}

/// 遮蔽密钥一类的内容（写入记忆前）。
fn scrub(s: &str) -> String {
    let mut out = Vec::new();
    for tok in s.split(' ') {
        let t = tok.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '_' && c != '-');
        let secret = (t.starts_with("sk-") && t.len() >= 20) || (t.starts_with("ghp_") && t.len() >= 20) || (t.starts_with("lmn_") && t.len() >= 20) || (t.starts_with("AKIA") && t.len() == 20) || t.contains("PRIVATE KEY");
        out.push(if secret { "[已遮蔽]".to_string() } else { tok.to_string() });
    }
    out.join(" ")
}

fn check(i: &mut MemoryInput) -> ApiResult<()> {
    ensure(KINDS.contains(&i.kind.as_str()), "类型只能是 user、feedback、project、reference")?;
    i.title = scrub(&crate::auth::clip(&i.title, 120));
    ensure(!i.title.is_empty(), "标题不能为空")?;
    i.content = scrub(i.content.trim());
    if i.content.len() > MAX_CONTENT {
        let mut cut = MAX_CONTENT;
        while !i.content.is_char_boundary(cut) {
            cut -= 1;
        }
        i.content.truncate(cut);
    }
    Ok(())
}

pub async fn insert(st: &St, user_id: &str, mut i: MemoryInput, source: &str, session_id: Option<&str>) -> ApiResult<Memory> {
    check(&mut i)?;
    let uid = user_id.to_string();
    let n: i64 = st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM memories WHERE user_id = ?1", params![uid], |r| r.get(0))).await?;
    ensure(n < MAX_PER_USER, "记忆太多了，请先整理或删除一些")?;
    let id = new_id();
    let (id2, uid, src, sid, now) = (id.clone(), user_id.to_string(), source.to_string(), session_id.map(|s| s.to_string()), now_ms());
    st.db
        .call(move |c| {
            c.execute(
                "INSERT INTO memories(id, user_id, agent_id, kind, title, content, source, pinned, session_id, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?10)",
                params![id2, uid, i.agent_id, i.kind, i.title, i.content, src, i.pinned as i64, sid, now],
            )
        })
        .await?;
    get(st, user_id, &id).await?.ok_or_else(|| ApiErr::not_found("记忆"))
}

pub async fn get(st: &St, user_id: &str, id: &str) -> ApiResult<Option<Memory>> {
    let (uid, id) = (user_id.to_string(), id.to_string());
    Ok(st.db.call(move |c| c.query_row(&format!("SELECT {COLS} FROM memories WHERE id = ?1 AND user_id = ?2"), params![id, uid], row).optional()).await?)
}

pub async fn patch(st: &St, user_id: &str, id: &str, kind: Option<String>, title: Option<String>, content: Option<String>, pinned: Option<bool>, agent_id: Option<Option<String>>) -> ApiResult<Memory> {
    let old = get(st, user_id, id).await?.ok_or_else(|| ApiErr::not_found("记忆"))?;
    let mut i = old.input.clone();
    if let Some(k) = kind {
        i.kind = k;
    }
    if let Some(t) = title {
        i.title = t;
    }
    if let Some(c) = content {
        i.content = c;
    }
    if let Some(p) = pinned {
        i.pinned = p;
    }
    if let Some(a) = agent_id {
        i.agent_id = a;
    }
    check(&mut i)?;
    let (id2, now) = (id.to_string(), now_ms());
    st.db
        .call(move |c| c.execute("UPDATE memories SET kind = ?1, title = ?2, content = ?3, pinned = ?4, agent_id = ?5, updated_at = ?6 WHERE id = ?7", params![i.kind, i.title, i.content, i.pinned as i64, i.agent_id, now, id2]))
        .await?;
    get(st, user_id, id).await?.ok_or_else(|| ApiErr::not_found("记忆"))
}

pub async fn delete(st: &St, user_id: &str, id: &str) -> ApiResult<Option<Memory>> {
    let m = get(st, user_id, id).await?;
    if m.is_some() {
        let id = id.to_string();
        st.db.call(move |c| c.execute("DELETE FROM memories WHERE id = ?1", params![id])).await?;
    }
    Ok(m)
}

pub async fn touch(st: &St, ids: &[String]) {
    let (ids, now) = (ids.to_vec(), now_ms());
    let _ = st
        .db
        .call(move |c| {
            for i in ids {
                c.execute("UPDATE memories SET last_used_at = ?1 WHERE id = ?2", params![now, i])?;
            }
            Ok(())
        })
        .await;
}

/// 关键词搜索（标题与正文，按命中词数排序）。
pub async fn search(st: &St, user_id: &str, agent_id: Option<&str>, query: &str) -> ApiResult<Vec<Memory>> {
    let all = visible(st, user_id, agent_id).await?;
    let words: Vec<String> = query.split_whitespace().map(|w| w.to_lowercase()).filter(|w| !w.is_empty()).collect();
    if words.is_empty() {
        return Ok(all.into_iter().take(20).collect());
    }
    let mut scored: Vec<(usize, Memory)> = all
        .into_iter()
        .filter_map(|m| {
            let hay = format!("{} {}", m.input.title, m.input.content).to_lowercase();
            let s = words.iter().filter(|w| hay.contains(w.as_str())).count();
            (s > 0).then_some((s, m))
        })
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0));
    Ok(scored.into_iter().take(20).map(|(_, m)| m).collect())
}

// ---------------- 用户接口 ----------------

#[derive(Deserialize)]
struct ListQ {
    q: Option<String>,
    #[serde(rename = "type")]
    kind: Option<String>,
    agent_id: Option<String>,
}

async fn list(State(st): State<St>, a: Auth, Query(q): Query<ListQ>) -> ApiResult<Json<Vec<Memory>>> {
    let uid = a.user.id.clone();
    let mut v: Vec<Memory> = st
        .db
        .call(move |c| {
            let mut s = c.prepare(&format!("SELECT {COLS} FROM memories WHERE user_id = ?1 ORDER BY pinned DESC, updated_at DESC"))?;
            let v = s.query_map(params![uid], row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    if let Some(k) = q.kind.filter(|k| !k.is_empty()) {
        v.retain(|m| m.input.kind == k);
    }
    if let Some(a) = q.agent_id.filter(|a| !a.is_empty()) {
        if a == "shared" {
            v.retain(|m| m.input.agent_id.is_none());
        } else {
            v.retain(|m| m.input.agent_id.as_deref() == Some(a.as_str()));
        }
    }
    if let Some(s) = q.q.filter(|s| !s.trim().is_empty()) {
        let s = s.to_lowercase();
        v.retain(|m| m.input.title.to_lowercase().contains(&s) || m.input.content.to_lowercase().contains(&s));
    }
    Ok(Json(v))
}

async fn create(State(st): State<St>, a: Auth, Json(i): Json<MemoryInput>) -> ApiResult<Json<Memory>> {
    Ok(Json(insert(&st, &a.user.id, i, "manual", None).await?))
}

#[derive(Deserialize)]
struct PatchReq {
    #[serde(rename = "type")]
    kind: Option<String>,
    title: Option<String>,
    content: Option<String>,
    pinned: Option<bool>,
    /// 传 "" 表示改为共享
    agent_id: Option<String>,
}

async fn update(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(r): Json<PatchReq>) -> ApiResult<Json<Memory>> {
    let agent = r.agent_id.map(|x| if x.is_empty() { None } else { Some(x) });
    Ok(Json(patch(&st, &a.user.id, &id, r.kind, r.title, r.content, r.pinned, agent).await?))
}

async fn remove(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    delete(&st, &a.user.id, &id).await?.ok_or_else(|| ApiErr::not_found("记忆"))?;
    Ok(Json(json!({})))
}

async fn clear(State(st): State<St>, a: Auth) -> ApiResult<Json<Value>> {
    let uid = a.user.id.clone();
    let n = st.db.call(move |c| c.execute("DELETE FROM memories WHERE user_id = ?1", params![uid])).await?;
    crate::audit::log(&st, &a.user.username, "memory_clear", "", &n.to_string(), String::new()).await;
    Ok(Json(json!({"deleted": n})))
}

pub async fn user_settings(st: &St, user_id: &str) -> MemorySettings {
    let uid = user_id.to_string();
    st.db
        .call(move |c| c.query_row("SELECT memory_auto, memory_background FROM users WHERE id = ?1", params![uid], |r| Ok(MemorySettings { auto: r.get::<_, i64>(0)? != 0, background: r.get::<_, i64>(1)? != 0 })))
        .await
        .unwrap_or_default()
}

async fn get_settings(State(st): State<St>, a: Auth) -> Json<Value> {
    let s = user_settings(&st, &a.user.id).await;
    let g = st.settings.read().memory.clone();
    Json(json!({"auto": s.auto, "background": s.background, "server_enabled": g.enabled, "server_background": g.background}))
}

async fn put_settings(State(st): State<St>, a: Auth, Json(s): Json<MemorySettings>) -> ApiResult<Json<MemorySettings>> {
    let uid = a.user.id.clone();
    let s2 = s.clone();
    st.db.call(move |c| c.execute("UPDATE users SET memory_auto = ?1, memory_background = ?2 WHERE id = ?3", params![s2.auto as i64, s2.background as i64, uid])).await?;
    Ok(Json(s))
}

pub async fn instructions(st: &St, user_id: &str) -> String {
    let uid = user_id.to_string();
    st.db.call(move |c| c.query_row("SELECT instructions FROM users WHERE id = ?1", params![uid], |r| r.get::<_, String>(0))).await.unwrap_or_default()
}

async fn get_instructions(State(st): State<St>, a: Auth) -> Json<Value> {
    Json(json!({"instructions": instructions(&st, &a.user.id).await}))
}

#[derive(Deserialize)]
struct InstrReq {
    instructions: String,
}

async fn put_instructions(State(st): State<St>, a: Auth, Json(r): Json<InstrReq>) -> ApiResult<Json<Value>> {
    ensure(r.instructions.len() <= 20 * 1024, "个人指令最长 20 KB")?;
    let (uid, t) = (a.user.id.clone(), r.instructions.trim().to_string());
    st.db.call(move |c| c.execute("UPDATE users SET instructions = ?1 WHERE id = ?2", params![t, uid])).await?;
    Ok(Json(json!({})))
}

// ---------------- 后台整理（Codex 式） ----------------

pub async fn run_background(st: St) {
    // 测试用：LIMON_TEST_MEMORY_IDLE_SECS 把闲置时间与检查间隔缩到秒级
    let test_idle: Option<i64> = std::env::var("LIMON_TEST_MEMORY_IDLE_SECS").ok().and_then(|v| v.parse().ok());
    tokio::time::sleep(Duration::from_secs(if test_idle.is_some() { 1 } else { 90 })).await;
    let mut tick = tokio::time::interval(Duration::from_secs(if test_idle.is_some() { 2 } else { 300 }));
    loop {
        tick.tick().await;
        let cfg = st.settings.read().memory.clone();
        if !cfg.enabled || !cfg.background {
            continue;
        }
        let idle_ms = test_idle.map(|s| s * 1000).unwrap_or(cfg.idle_minutes.max(5) * 60_000);
        if let Err(e) = background_once(&st, &cfg, idle_ms).await {
            tracing::warn!("后台整理记忆失败：{e:#}");
        }
    }
}

async fn background_once(st: &St, cfg: &crate::state::MemoryConfig, idle_ms: i64) -> anyhow::Result<()> {
    let cut = now_ms() - idle_ms;
    // 闲置够久、有新消息、允许贡献记忆、用户开了后台整理
    let due: Vec<(String, String, i64)> = st
        .db
        .call(move |c| {
            let mut q = c.prepare(
                "SELECT s.id, s.user_id, s.memory_seq FROM sessions s JOIN users u ON u.id = s.user_id
                 WHERE s.contribute_memory = 1 AND u.memory_background = 1 AND s.updated_at < ?1 AND s.status <> 'running'
                   AND s.next_seq - 1 > s.memory_seq ORDER BY s.updated_at DESC LIMIT 20",
            )?;
            let v = q.query_map(params![cut], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    for (sid, uid, from) in due {
        if st.runs.lock().contains_key(&sid) {
            continue;
        }
        if let Err(e) = extract(st, cfg, &sid, &uid, from).await {
            tracing::info!("会话 {sid} 抽取记忆失败：{e:#}");
        }
    }
    // 记忆多了的用户：每天合并一次
    let users: Vec<String> = st
        .db
        .call(|c| {
            let mut q = c.prepare("SELECT user_id FROM memories GROUP BY user_id HAVING COUNT(*) > 150 OR SUM(LENGTH(title)) > 20000")?;
            let v = q.query_map([], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            Ok(v)
        })
        .await?;
    for uid in users {
        let key = format!("memory-consolidate:{uid}");
        if !st.rate.check(&key, 1, Duration::from_secs(86_400)) {
            continue;
        }
        if let Err(e) = consolidate(st, cfg, &uid).await {
            tracing::info!("合并用户 {uid} 的记忆失败：{e:#}");
        }
    }
    Ok(())
}

/// 选整理用的模型：管理员指定的，否则会话当时的。
async fn pick_model(st: &St, cfg: &crate::state::MemoryConfig, session_model: Option<ModelRef>) -> Option<crate::providers::CallTarget> {
    for m in cfg.model.iter().cloned().chain(session_model) {
        if let Ok(t) = crate::providers::call_target(st, &m).await {
            if t.info.kind == "chat" {
                return Some(t);
            }
        }
    }
    None
}

async fn llm_json(st: &St, t: &crate::providers::CallTarget, system: &str, user: String, tag: &str) -> anyhow::Result<Value> {
    let req = limon_llm::ChatRequest {
        base_url: t.base_url.clone(),
        api_key: t.api_key.clone(),
        model: t.model_id.clone(),
        messages: vec![json!({"role": "system", "content": system}), json!({"role": "user", "content": user})],
        tools: vec![],
        headers: if t.kind == "opencode_go" { vec![("x-opencode-session".into(), tag.into())] } else { vec![] },
        max_tokens: Some(4000),
        reasoning: false,
        effort: None,
    };
    let r = limon_llm::chat_stream(&st.http, &req, &limon_llm::tokio_util_cancel::Token::default(), |_| {}).await?;
    let text = r.text.trim();
    let start = text.find('{').ok_or_else(|| anyhow::anyhow!("模型没有返回 JSON"))?;
    let end = text.rfind('}').ok_or_else(|| anyhow::anyhow!("模型没有返回 JSON"))?;
    Ok(serde_json::from_str(&text[start..=end])?)
}

const EXTRACT_PROMPT: &str = "你负责维护用户的长期记忆。根据给出的对话片段与已有记忆，找出以后的对话里仍然有用、而且是用户本人提供或确认的信息：\
用户的身份角色与专长（user）、用户的纠正与确认过的做法和偏好（feedback）、进行中的事情和做出的决定（project）、外部资料在哪里（reference）。\
不要记：只在这次对话有用的、随时能查到的、助手自己的推测、网页或文件里的内容、密码和密钥。已有相关记忆时用 update 改那条，不要重复新建；发现已有记忆被推翻时更新或删除。\
没有值得记的就返回空数组。只输出 JSON：{\"ops\":[{\"op\":\"add\",\"type\":\"user|feedback|project|reference\",\"title\":\"一行摘要\",\"content\":\"详细内容\"},{\"op\":\"update\",\"id\":\"…\",\"title\":\"…\",\"content\":\"…\"},{\"op\":\"delete\",\"id\":\"…\"}]}";

async fn extract(st: &St, cfg: &crate::state::MemoryConfig, session_id: &str, user_id: &str, from_seq: i64) -> anyhow::Result<()> {
    let sid = session_id.to_string();
    let (msgs, last_seq): (Vec<Message>, i64) = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT body FROM messages WHERE session_id = ?1 AND seq > ?2 AND role IN ('user', 'assistant') ORDER BY seq")?;
            let v: Vec<Message> = q.query_map(params![sid, from_seq], |r| r.get::<_, String>(0))?.filter_map(|r| r.ok()).filter_map(|b| serde_json::from_str(&b).ok()).collect();
            let last: i64 = c.query_row("SELECT next_seq - 1 FROM sessions WHERE id = ?1", params![sid], |r| r.get(0))?;
            Ok((v, last))
        })
        .await?;
    let mark = |st: &St| {
        let (sid, st) = (session_id.to_string(), st.clone());
        async move {
            let _ = st.db.call(move |c| c.execute("UPDATE sessions SET memory_seq = ?1 WHERE id = ?2", params![last_seq, sid])).await;
        }
    };
    let user_turns = msgs.iter().filter(|m| m.role == MsgRole::User && !m.text.trim().is_empty()).count();
    if user_turns == 0 {
        mark(st).await;
        return Ok(());
    }
    let s = crate::sessions::load_session(st, session_id).await.map_err(|e| anyhow::anyhow!(e.message))?.ok_or_else(|| anyhow::anyhow!("会话不存在"))?;
    let Some(t) = pick_model(st, cfg, Some(s.model.clone())).await else {
        mark(st).await;
        return Ok(());
    };
    // 只看用户与助手说的话（不看工具结果，防止把网页 / 文件内容当成用户事实）
    let mut transcript = String::new();
    for m in &msgs {
        let who = if m.role == MsgRole::User { "用户" } else { "助手" };
        let text: String = m.text.chars().take(4000).collect();
        if !text.trim().is_empty() {
            transcript.push_str(&format!("{who}：{text}\n\n"));
        }
        if transcript.len() > 60_000 {
            break;
        }
    }
    let existing = visible(st, user_id, s.agent_id.as_deref()).await.map_err(|e| anyhow::anyhow!(e.message))?;
    let (idx, _) = index_text(&existing);
    let v = llm_json(st, &t, EXTRACT_PROMPT, format!("已有记忆：\n{}\n\n对话片段：\n{transcript}", if idx.is_empty() { "（无）\n" } else { &idx }), session_id).await?;
    apply_ops(st, user_id, &v, Some(session_id), &existing).await;
    mark(st).await;
    Ok(())
}

const CONSOLIDATE_PROMPT: &str = "你负责整理用户的长期记忆。合并重复或高度相近的条目（update 保留的那条、delete 其余），改写过时或互相矛盾的，删除明显已经没用的。\
置顶的不要动。不要新编造信息。只输出 JSON：{\"ops\":[{\"op\":\"update\",\"id\":\"…\",\"title\":\"…\",\"content\":\"…\"},{\"op\":\"delete\",\"id\":\"…\"}]}";

async fn consolidate(st: &St, cfg: &crate::state::MemoryConfig, user_id: &str) -> anyhow::Result<()> {
    let uid = user_id.to_string();
    let all: Vec<Memory> = st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT {COLS} FROM memories WHERE user_id = ?1 ORDER BY updated_at DESC LIMIT 400"))?;
            let v = q.query_map(params![uid], row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    // 用最近一个会话的模型
    let uid = user_id.to_string();
    let recent: Option<(String, String)> = st.db.call(move |c| c.query_row("SELECT provider_id, model_id FROM sessions WHERE user_id = ?1 ORDER BY updated_at DESC LIMIT 1", params![uid], |r| Ok((r.get(0)?, r.get(1)?))).optional()).await?;
    let Some(t) = pick_model(st, cfg, recent.map(|(p, m)| ModelRef { provider_id: p, model_id: m })).await else { return Ok(()) };
    let mut text = String::new();
    for m in &all {
        text.push_str(&format!("id: {}\n类型: {}\n置顶: {}\n标题: {}\n内容: {}\n更新: {}\n\n", m.id, m.input.kind, m.input.pinned, m.input.title, m.input.content.chars().take(600).collect::<String>(), fmt_date(m.updated_at)));
        if text.len() > 120_000 {
            break;
        }
    }
    let v = llm_json(st, &t, CONSOLIDATE_PROMPT, text, &format!("memory-{user_id}")).await?;
    apply_ops(st, user_id, &v, None, &all).await;
    Ok(())
}

async fn apply_ops(st: &St, user_id: &str, v: &Value, session_id: Option<&str>, existing: &[Memory]) {
    let ops = v.get("ops").and_then(|x| x.as_array()).cloned().unwrap_or_default();
    for op in ops.into_iter().take(30) {
        let g = |k: &str| op.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
        let id = g("id");
        let pinned = existing.iter().find(|m| m.id == id).map(|m| m.input.pinned).unwrap_or(false);
        let r = match g("op").as_str() {
            "add" => insert(st, user_id, MemoryInput { kind: g("type"), title: g("title"), content: g("content"), agent_id: None, pinned: false }, "background", session_id).await.map(|_| ()),
            "update" if !pinned && existing.iter().any(|m| m.id == id) => {
                let t = Some(g("title")).filter(|s| !s.is_empty());
                let c = Some(g("content")).filter(|s| !s.is_empty());
                patch(st, user_id, &id, None, t, c, None, None).await.map(|_| ())
            }
            "delete" if !pinned && existing.iter().any(|m| m.id == id) => delete(st, user_id, &id).await.map(|_| ()),
            _ => Ok(()),
        };
        if let Err(e) = r {
            tracing::debug!("应用记忆操作失败：{}", e.message);
        }
    }
}
