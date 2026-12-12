//! control 客户端接口（docs/api.md 3、4、6）。

use crate::auth::Auth;
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use axum::body::Body;
use axum::extract::{DefaultBodyLimit, Multipart, Path, Query, State};
use axum::http::header;
use axum::response::Response;
use axum::routing::{get, post, put};
use axum::{Json, Router};
use limon_proto::api::*;
use serde::Deserialize;
use serde_json::{json, Value};

pub fn routes() -> Router<St> {
    Router::new()
        .route("/info", get(info))
        .route("/models", get(models))
        .route("/workers", get(workers))
        .route("/workers/{id}", get(worker))
        .route("/workers/{id}/fs", get(worker_fs))
        .route("/workers/{id}/mcp", get(worker_mcp).post(add_worker_mcp))
        .route("/workers/{id}/mcp/{mid}", put(put_worker_mcp).delete(del_worker_mcp))
        .route("/mcp", get(my_mcp).post(add_my_mcp))
        .route("/mcp/{mid}", put(put_my_mcp).delete(del_my_mcp))
        .route("/sessions", get(list_sessions).post(create_session))
        .route("/sessions/{id}", get(get_session).patch(patch_session).delete(delete_session))
        .route("/sessions/{id}/mcp", get(session_mcp))
        .route("/sessions/{id}/messages", get(list_messages).post(send_message))
        .route("/sessions/{id}/cancel", post(cancel))
        .route("/sessions/{id}/confirm", post(confirm))
        .route("/sessions/{id}/secret", post(secret))
        .route("/me/credentials", get(list_credentials))
        .route("/me/credentials/{cid}", axum::routing::delete(del_credential))
        .route("/sessions/{id}/ui/{ui_id}/answer", post(ui_answer))
        .route("/browser/calls/{call_id}/result", post(browser_result).layer(DefaultBodyLimit::max(24 << 20)))
        .route("/location/calls/{call_id}/result", post(location_result))
        .route("/attachments", post(upload).layer(DefaultBodyLimit::max(1100 << 20)))
        .route("/attachments/{id}", get(download))
        .route("/notifications", get(notifications))
        .route("/notifications/read", post(read_notifications))
}

async fn info() -> Json<ServerInfo> {
    Json(ServerInfo { product: "limon".into(), version: limon_proto::version().into(), time: now_ms() })
}

async fn models(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<ModelInfo>>> {
    Ok(Json(crate::providers::user_models(&st, &a.user.id).await?))
}

// ---------------- worker ----------------

async fn workers(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<WorkerInfo>>> {
    Ok(Json(crate::workers::user_workers(&st, &a.user.id).await?))
}

async fn my_worker(st: &St, a: &Auth, id: &str) -> ApiResult<WorkerInfo> {
    if !crate::workers::user_has_worker(st, &a.user.id, id).await? {
        return Err(ApiErr::not_found("Worker"));
    }
    crate::workers::worker_info(st, id).await?.ok_or_else(|| ApiErr::not_found("Worker"))
}

async fn worker(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<WorkerInfo>> {
    Ok(Json(my_worker(&st, &a, &id).await?))
}

#[derive(Deserialize)]
struct FsQ {
    #[serde(default)]
    path: String,
}

/// 浏览 worker 上的文件：path 为空时列驱动器（docs/api.md 3）。
async fn worker_fs(State(st): State<St>, a: Auth, Path(id): Path<String>, Query(q): Query<FsQ>) -> ApiResult<Json<FsListing>> {
    my_worker(&st, &a, &id).await?;
    ensure(st.worker_online(&id), "这台电脑不在线")?;
    let req = limon_proto::worker::ToolCallReq { call_id: String::new(), tool: "fs_list".into(), args: json!({"path": q.path}), mcp_id: None, mcp_tool: None, permission: Permission::Readonly };
    let r = crate::workers::call_tool(&st, &id, req, std::time::Duration::from_secs(30), &limon_llm::tokio_util_cancel::Token::default()).await;
    ensure(r.ok, &r.text)?;
    Ok(Json(serde_json::from_str(&r.text).map_err(ApiErr::internal)?))
}

async fn worker_mcp(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Vec<McpServer>>> {
    my_worker(&st, &a, &id).await?;
    Ok(Json(crate::mcp::worker_records(&st, &id).await?.iter().map(|r| crate::mcp::to_api(&st, r)).collect()))
}

async fn add_worker_mcp(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(c): Json<McpServerInput>) -> ApiResult<Json<McpServer>> {
    my_worker(&st, &a, &id).await?;
    ensure(!crate::mcp::name_taken(&st, "worker", Some(&id), None, &c.name, "").await?, "这台电脑上已经有同名的 MCP")?;
    let mid = crate::mcp::create(&st, crate::mcp::NewMcp { scope: "worker", worker_id: Some(id), owner_id: None, all_users: true, users: vec![] }, c).await?;
    crate::audit::log(&st, &a.user.username, "worker_mcp_add", &mid, "", String::new()).await;
    let r = crate::mcp::load_one(&st, &mid).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    Ok(Json(crate::mcp::to_api(&st, &r)))
}

async fn put_worker_mcp(State(st): State<St>, a: Auth, Path((id, mid)): Path<(String, String)>, Json(c): Json<McpServerInput>) -> ApiResult<Json<McpServer>> {
    my_worker(&st, &a, &id).await?;
    let old = crate::mcp::worker_mcp_owned(&st, &id, &mid).await?;
    ensure(!crate::mcp::name_taken(&st, "worker", Some(&id), None, &c.name, &mid).await?, "这台电脑上已经有同名的 MCP")?;
    crate::mcp::update(&st, &old, c, None).await?;
    let r = crate::mcp::load_one(&st, &mid).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    Ok(Json(crate::mcp::to_api(&st, &r)))
}

async fn del_worker_mcp(State(st): State<St>, a: Auth, Path((id, mid)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    my_worker(&st, &a, &id).await?;
    let old = crate::mcp::worker_mcp_owned(&st, &id, &mid).await?;
    crate::mcp::delete(&st, &old).await?;
    Ok(Json(json!({})))
}

// ---------------- 服务器 MCP（全局只读 + 私有） ----------------

async fn my_mcp(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<McpServer>>> {
    Ok(Json(crate::mcp::user_server_records(&st, &a.user.id).await?.iter().map(|r| {
        let mut v = crate::mcp::to_api(&st, r);
        if r.scope == "global" {
            // 全局的配置细节不给普通用户看
            v.config.command = String::new();
            v.config.args.clear();
            v.config.env.clear();
            v.config.headers.clear();
            v.config.url = String::new();
            v.config.cwd = String::new();
        }
        v
    }).collect()))
}

async fn add_my_mcp(State(st): State<St>, a: Auth, Json(c): Json<McpServerInput>) -> ApiResult<Json<McpServer>> {
    ensure(!crate::mcp::name_taken(&st, "user", None, Some(&a.user.id), &c.name, "").await?, "已经有同名的 MCP")?;
    let n: i64 = {
        let uid = a.user.id.clone();
        st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM mcp_servers WHERE scope = 'user' AND owner_id = ?1", params![uid], |r| r.get(0))).await?
    };
    ensure(n < 30, "个人 MCP 最多 30 个")?;
    let mid = crate::mcp::create(&st, crate::mcp::NewMcp { scope: "user", worker_id: None, owner_id: Some(a.user.id.clone()), all_users: false, users: vec![] }, c).await?;
    let r = crate::mcp::load_one(&st, &mid).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    Ok(Json(crate::mcp::to_api(&st, &r)))
}

async fn own_user_mcp(st: &St, a: &Auth, mid: &str) -> ApiResult<crate::mcp::McpRecord> {
    let r = crate::mcp::load_one(st, mid).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    if r.scope != "user" || r.owner_id.as_deref() != Some(&a.user.id) {
        return Err(ApiErr::forbidden("只能修改自己添加的 MCP"));
    }
    Ok(r)
}

async fn put_my_mcp(State(st): State<St>, a: Auth, Path(mid): Path<String>, Json(c): Json<McpServerInput>) -> ApiResult<Json<McpServer>> {
    let old = own_user_mcp(&st, &a, &mid).await?;
    ensure(!crate::mcp::name_taken(&st, "user", None, Some(&a.user.id), &c.name, &mid).await?, "已经有同名的 MCP")?;
    crate::mcp::update(&st, &old, c, None).await?;
    let r = crate::mcp::load_one(&st, &mid).await?.ok_or_else(|| ApiErr::not_found("MCP"))?;
    Ok(Json(crate::mcp::to_api(&st, &r)))
}

async fn del_my_mcp(State(st): State<St>, a: Auth, Path(mid): Path<String>) -> ApiResult<Json<Value>> {
    let old = own_user_mcp(&st, &a, &mid).await?;
    crate::mcp::delete(&st, &old).await?;
    Ok(Json(json!({})))
}

// ---------------- 会话 ----------------

#[derive(Deserialize)]
struct ListQ {
    before: Option<i64>,
    limit: Option<i64>,
}

async fn list_sessions(State(st): State<St>, a: Auth, Query(q): Query<ListQ>) -> ApiResult<Json<Vec<Session>>> {
    let uid = a.user.id.clone();
    let before = q.before.unwrap_or(i64::MAX);
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let mut v: Vec<Session> = st
        .db
        .call(move |c| {
            let mut s = c.prepare(&format!(
                "SELECT {} FROM sessions WHERE user_id = ?1 AND (pinned = 1 AND ?2 = {} OR pinned = 0 AND updated_at < ?2) ORDER BY pinned DESC, updated_at DESC LIMIT ?3",
                crate::sessions::SESSION_COLS,
                i64::MAX
            ))?;
            let v = s.query_map(params![uid, before, limit], crate::sessions::session_from_row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?;
    for s in v.iter_mut() {
        s.pending_confirm = crate::sessions::pending_confirm_of(&st, &s.id);
    }
    Ok(Json(v))
}

async fn check_workers(st: &St, a: &Auth, ws: &mut Vec<String>) -> ApiResult<()> {
    ws.dedup();
    ensure(ws.len() <= 20, "引用的电脑太多")?;
    for w in ws.iter() {
        ensure(crate::workers::user_has_worker(st, &a.user.id, w).await?, "引用了没有权限的电脑")?;
    }
    Ok(())
}

async fn create_session(State(st): State<St>, a: Auth, Json(mut req): Json<NewSession>) -> ApiResult<Json<Session>> {
    // 智能体的实例：套用它的默认 worker、档位、能力（docs/platform.md 1）
    let agent = match &req.agent_id {
        Some(id) => Some(crate::agentdefs::get_for_user(&st, &a.user.id, id).await?.ok_or_else(|| ApiErr::not_found("智能体"))?),
        None => None,
    };
    if let Some(ag) = &agent {
        if req.workers.is_empty() && ag.input.capabilities.computer {
            for w in &ag.input.workers {
                if crate::workers::user_has_worker(&st, &a.user.id, w).await? {
                    req.workers.push(w.clone());
                }
            }
        }
        if req.permission.is_none() {
            req.permission = ag.input.permission;
        }
        if !ag.input.capabilities.computer {
            req.workers.clear();
        }
        if !ag.input.capabilities.memory {
            req.use_memory = Some(false);
            req.contribute_memory = Some(false);
        }
    }
    ensure(crate::providers::user_can_use(&st, &a.user.id, &req.model).await?, "不能用这个模型")?;
    check_workers(&st, &a, &mut req.workers).await?;
    let id = new_id();
    let now = now_ms();
    let title = req.title.map(|t| crate::auth::clip(&t, 60)).unwrap_or_default();
    let perm = req.permission.unwrap_or_default();
    let (id2, uid, p, m, ws, dm) = (id.clone(), a.user.id.clone(), req.model.provider_id.clone(), req.model.model_id.clone(), serde_json::to_string(&req.workers).unwrap_or_default(), serde_json::to_string(&req.disabled_mcp).unwrap_or_default());
    let (agent_id, um, cm) = (agent.as_ref().map(|x| x.id.clone()), req.use_memory.unwrap_or(true) as i64, req.contribute_memory.unwrap_or(true) as i64);
    let ws_on = req.web_search.unwrap_or(true) as i64;
    let effort = check_effort(&st, &req.model, req.reasoning_effort.unwrap_or_default()).await?;
    st.db
        .call(move |c| {
            c.execute(
                "INSERT INTO sessions(id, user_id, title, provider_id, model_id, permission, workers, disabled_mcp, agent_id, use_memory, contribute_memory, web_search, created_at, updated_at, reasoning_effort) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?13,?12,?12,?14)",
                params![id2, uid, title, p, m, perm.as_str(), ws, dm, agent_id, um, cm, now, ws_on, effort],
            )
        })
        .await?;
    crate::sessions::push_session(&st, &id).await;
    Ok(Json(crate::sessions::load_session(&st, &id).await?.ok_or_else(|| ApiErr::not_found("会话"))?))
}

/// 思考等级只能取模型支持的档位；空 = 模型默认。
async fn check_effort(st: &St, m: &ModelRef, e: String) -> ApiResult<String> {
    if e.is_empty() {
        return Ok(e);
    }
    let ok = crate::providers::model_info(st, m).await.map(|i| i.efforts.contains(&e)).unwrap_or(false);
    ensure(ok, "这个模型不支持这一档思考等级")?;
    Ok(e)
}

async fn get_session(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Session>> {
    Ok(Json(crate::sessions::owned_session(&st, &a.user.id, false, &id).await?))
}

async fn patch_session(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(mut req): Json<PatchSession>) -> ApiResult<Json<Session>> {
    let s = crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    if let Some(m) = &req.model {
        ensure(crate::providers::user_can_use(&st, &a.user.id, m).await?, "不能用这个模型")?;
        crate::sessions::switch_model(&st, &s, m).await?;
    }
    // 同时换模型时按新模型校验（switch_model 已按需清掉旧档位）
    let effort = match req.reasoning_effort.take() {
        Some(e) => Some(check_effort(&st, req.model.as_ref().unwrap_or(&s.model), e).await?),
        None => None,
    };
    if let Some(ws) = req.workers.as_mut() {
        check_workers(&st, &a, ws).await?;
    }
    let (um, cm, wsch) = (req.use_memory, req.contribute_memory, req.web_search);
    let (sid, title, perm, pinned, ws, dm) = (
        s.id.clone(),
        req.title.map(|t| crate::auth::clip(&t, 60)),
        req.permission.map(|p| p.as_str()),
        req.pinned,
        req.workers.map(|w| serde_json::to_string(&w).unwrap_or_default()),
        req.disabled_mcp.map(|w| serde_json::to_string(&w).unwrap_or_default()),
    );
    st.db
        .call(move |c| {
            if let Some(t) = title {
                c.execute("UPDATE sessions SET title = ?1, title_auto = 0 WHERE id = ?2", params![t, sid])?;
            }
            if let Some(p) = perm {
                c.execute("UPDATE sessions SET permission = ?1 WHERE id = ?2", params![p, sid])?;
            }
            if let Some(p) = pinned {
                c.execute("UPDATE sessions SET pinned = ?1 WHERE id = ?2", params![p as i64, sid])?;
            }
            if let Some(w) = ws {
                c.execute("UPDATE sessions SET workers = ?1 WHERE id = ?2", params![w, sid])?;
            }
            if let Some(d) = dm {
                c.execute("UPDATE sessions SET disabled_mcp = ?1 WHERE id = ?2", params![d, sid])?;
            }
            if let Some(u) = um {
                c.execute("UPDATE sessions SET use_memory = ?1 WHERE id = ?2", params![u as i64, sid])?;
            }
            if let Some(v) = cm {
                c.execute("UPDATE sessions SET contribute_memory = ?1 WHERE id = ?2", params![v as i64, sid])?;
            }
            if let Some(v) = wsch {
                c.execute("UPDATE sessions SET web_search = ?1 WHERE id = ?2", params![v as i64, sid])?;
            }
            if let Some(v) = effort {
                c.execute("UPDATE sessions SET reasoning_effort = ?1 WHERE id = ?2", params![v, sid])?;
            }
            Ok(())
        })
        .await?;
    crate::sessions::push_session(&st, &id).await;
    Ok(Json(crate::sessions::load_session(&st, &id).await?.ok_or_else(|| ApiErr::not_found("会话"))?))
}

async fn delete_session(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    crate::sessions::delete_session(&st, &id).await?;
    Ok(Json(json!({})))
}

/// 会话可选的全部 MCP（服务器的 + 引用的每台 worker 的）。
async fn session_mcp(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Vec<Value>>> {
    let s = crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    let mut out = Vec::new();
    for r in crate::mcp::user_server_records(&st, &a.user.id).await? {
        let v = crate::mcp::to_api(&st, &r);
        out.push(json!({"id": v.id, "scope": v.scope, "worker_id": null, "name": v.config.name, "enabled": v.config.enabled, "status": v.status, "enabled_in_session": !s.disabled_mcp.contains(&r.id)}));
    }
    for w in &s.workers {
        for r in crate::mcp::worker_records(&st, w).await? {
            let v = crate::mcp::to_api(&st, &r);
            out.push(json!({"id": v.id, "scope": "worker", "worker_id": w, "name": v.config.name, "enabled": v.config.enabled, "status": v.status, "enabled_in_session": !s.disabled_mcp.contains(&r.id)}));
        }
    }
    Ok(Json(out))
}

#[derive(Deserialize)]
struct MsgQ {
    after_seq: Option<i64>,
    before_seq: Option<i64>,
    limit: Option<i64>,
}

async fn list_messages(State(st): State<St>, a: Auth, Path(id): Path<String>, Query(q): Query<MsgQ>) -> ApiResult<Json<Vec<Message>>> {
    crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    let limit = q.limit.unwrap_or(200).clamp(1, 1000);
    if let Some(before) = q.before_seq {
        return Ok(Json(st.db.call(move |c| crate::sessions::messages_before_sync(c, &id, before, limit)).await?));
    }
    let after = q.after_seq.unwrap_or(0);
    Ok(Json(st.db.call(move |c| crate::sessions::messages_sync(c, &id, after, limit)).await?))
}

async fn send_message(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<SendMessage>) -> ApiResult<Json<Message>> {
    let s = crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    ensure(!req.text.trim().is_empty() || !req.attachments.is_empty(), "消息不能为空")?;
    ensure(req.text.len() <= 200_000, "消息太长")?;
    ensure(req.attachments.len() <= 20, "附件太多")?;
    if let Some(m) = &req.model {
        ensure(crate::providers::user_can_use(&st, &a.user.id, m).await?, "不能用这个模型")?;
    }
    // 附件必须是自己上传、还没挂到别的会话上的
    let (uid, ids, sid) = (a.user.id.clone(), req.attachments.clone(), s.id.clone());
    let atts: Vec<AttachmentInfo> = st
        .db
        .call(move |c| {
            let mut v = Vec::new();
            for i in ids {
                let r: Option<AttachmentInfo> = c
                    .query_row("SELECT id, name, mime, size FROM attachments WHERE id = ?1 AND user_id = ?2 AND (session_id IS NULL OR session_id = ?3)", params![i, uid, sid], |r| {
                        Ok(AttachmentInfo { id: r.get(0)?, name: r.get(1)?, mime: r.get(2)?, size: r.get(3)? })
                    })
                    .optional()?;
                if let Some(x) = r {
                    v.push(x);
                }
            }
            Ok(v)
        })
        .await?;
    // 引用 worker 上的文件：那台电脑必须分给了我，并自动加入会话引用
    let mut refs = req.refs.clone();
    refs.truncate(50);
    for r in &refs {
        ensure(crate::workers::user_has_worker(&st, &a.user.id, &r.worker_id).await?, "引用了没有权限的电脑上的文件")?;
        ensure(!r.path.trim().is_empty() && r.path.len() <= 4096, "文件路径不对")?;
    }
    if let Some(w) = &req.deliver_worker {
        ensure(crate::workers::user_has_worker(&st, &a.user.id, w).await?, "没有这台电脑的权限")?;
        ensure(!atts.is_empty(), "没有要转发的附件")?;
    }
    for w in refs.iter().map(|r| r.worker_id.clone()).chain(req.deliver_worker.clone()) {
        crate::sessions::add_worker(&st, &s.id, &w).await?;
    }
    let extra = crate::sessions::Extra { refs, deliver_worker: req.deliver_worker.clone(), ui_answer: None, steer: req.mode.as_deref() == Some("steer") };
    set_browser_token(&st, &s.id, &a.token_id).await?;
    Ok(Json(crate::sessions::post_user_message_ex(&st, &s, req.text, atts, req.model, extra).await?))
}

async fn cancel(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    crate::sessions::cancel(&st, &id);
    Ok(Json(json!({})))
}

async fn confirm(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<ConfirmReq>) -> ApiResult<Json<Value>> {
    crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    crate::sessions::confirm_reply(&st, &a.user, &id, &req.confirm_id, req.approve, req.choice.clone())?;
    Ok(Json(json!({})))
}

async fn secret(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<SecretAnswer>) -> ApiResult<Json<Value>> {
    crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    for v in [&req.username, &req.password].into_iter().flatten() {
        ensure(v.len() <= 1000, "内容太长")?;
    }
    ensure(req.values.values().all(|v| v.len() <= 1000), "内容太长")?;
    crate::sessions::secret_reply(&st, &a.user, &id, req)?;
    Ok(Json(json!({})))
}

async fn list_credentials(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<SavedCredential>>> {
    Ok(Json(crate::credentials::list(&st, &a.user.id, None).await?))
}

async fn del_credential(State(st): State<St>, a: Auth, Path(cid): Path<String>) -> ApiResult<Json<Value>> {
    ensure(crate::credentials::delete(&st, &a.user.id, &cid).await?, "没有这个账号")?;
    crate::audit::log(&st, &a.user.id, "credential.delete", &cid, "", String::new()).await;
    Ok(Json(json!({})))
}

#[derive(serde::Deserialize)]
struct UiAnswerReq {
    value: Value,
}

/// 作答交互组件（docs/ui-components.md 1）：校验、写回组件、再以用户身份发一条带摘要的消息。
async fn ui_answer(State(st): State<St>, a: Auth, Path((id, ui_id)): Path<(String, String)>, Json(req): Json<UiAnswerReq>) -> ApiResult<Json<Message>> {
    // 同一时刻只处理一个作答，避免连点两次都生效
    static LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _g = LOCK.lock().await;
    let s = crate::sessions::owned_session(&st, &a.user.id, false, &id).await?;
    let mut m = crate::sessions::find_ui(&st, &id, Some(&ui_id), None).await?.ok_or_else(|| ApiErr::not_found("组件"))?;
    let u = m.ui.as_mut().ok_or_else(|| ApiErr::not_found("组件"))?;
    ensure(u.interactive, "这个组件不需要作答")?;
    ensure(u.answer.is_none(), "这个组件已经作答过了")?;
    let (value, summary) = crate::agent::ui::check_answer(&u.component, &req.value).map_err(ApiErr::invalid)?;
    u.answer = Some(value.clone());
    u.answer_text = summary.clone();
    u.answered_at = now_ms();
    crate::sessions::update_message(&st, &m).await?;
    let extra = crate::sessions::Extra { refs: vec![], deliver_worker: None, ui_answer: Some(UiAnswer { ui_id, value }), steer: false };
    set_browser_token(&st, &s.id, &a.token_id).await?;
    Ok(Json(crate::sessions::post_user_message_ex(&st, &s, summary, vec![], None, extra).await?))
}

/// 记下这个会话最后是哪台设备（令牌）发的消息：模型的浏览器操作发给那台设备（docs/browser.md 4.1）。
async fn set_browser_token(st: &St, session_id: &str, token_id: &str) -> ApiResult<()> {
    let (sid, tid) = (session_id.to_string(), token_id.to_string());
    st.db.call(move |c| c.execute("UPDATE sessions SET browser_token = ?1 WHERE id = ?2", params![tid, sid])).await?;
    Ok(())
}

/// 设备回报浏览器一步的结果。只认发出这一步时选中的那台设备。
async fn browser_result(State(st): State<St>, a: Auth, Path(call_id): Path<String>, Json(r): Json<BrowserResult>) -> ApiResult<Json<Value>> {
    let w = {
        let mut waits = st.browser_waits.lock();
        match waits.get(&call_id) {
            Some((tid, _)) if *tid == a.token_id => waits.remove(&call_id),
            Some(_) => return Err(ApiErr::not_found("浏览器调用")),
            None => None,
        }
    };
    if let Some((_, tx)) = w {
        let _ = tx.send(r);
    }
    // 已经超时或取消的也回 {}，客户端不用处理
    Ok(Json(json!({})))
}

/// 设备回报定位结果（docs/location.md）。只认发出请求时选中的那台设备。
async fn location_result(State(st): State<St>, a: Auth, Path(call_id): Path<String>, Json(r): Json<LocationResult>) -> ApiResult<Json<Value>> {
    let w = {
        let mut waits = st.location_waits.lock();
        match waits.get(&call_id) {
            Some((tid, _)) if *tid == a.token_id => waits.remove(&call_id),
            Some(_) => return Err(ApiErr::not_found("定位请求")),
            None => None,
        }
    };
    if let Some((_, tx)) = w {
        let _ = tx.send(r);
    }
    Ok(Json(json!({})))
}

// ---------------- 附件 ----------------

fn sniff_mime(name: &str, data: &[u8], given: &str) -> String {
    if data.starts_with(b"\x89PNG") {
        return "image/png".into();
    }
    if data.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return "image/jpeg".into();
    }
    if data.starts_with(b"GIF8") {
        return "image/gif".into();
    }
    if data.len() > 12 && &data[..4] == b"RIFF" && &data[8..12] == b"WEBP" {
        return "image/webp".into();
    }
    if data.starts_with(b"%PDF") {
        return "application/pdf".into();
    }
    let g = given.split(';').next().unwrap_or("").trim();
    // 客户端说是图片但内容不是常见图片格式：当普通文件
    if g.starts_with("image/") && g != "image/svg+xml" {
        return "application/octet-stream".into();
    }
    if !g.is_empty() && g != "application/octet-stream" {
        return g.to_string();
    }
    mime_guess::from_path(name).first_raw().unwrap_or("application/octet-stream").to_string()
}

async fn upload(State(st): State<St>, a: Auth, mut mp: Multipart) -> ApiResult<Json<AttachmentInfo>> {
    while let Some(f) = mp.next_field().await.map_err(|e| ApiErr::invalid(format!("上传失败：{e}")))? {
        if f.name() != Some("file") {
            continue;
        }
        let name = f.file_name().unwrap_or("file").to_string();
        let ct = f.content_type().unwrap_or("").to_string();
        let data = f.bytes().await.map_err(|e| ApiErr::invalid(format!("上传失败：{e}")))?;
        ensure(!data.is_empty(), "文件是空的")?;
        let max_mb = st.settings.read().max_upload_mb.clamp(1, 1024);
        ensure(data.len() as i64 <= max_mb << 20, &format!("单个文件最大 {max_mb} MB"))?;
        let mime = sniff_mime(&name, &data, &ct);
        return Ok(Json(crate::sessions::save_attachment(&st, &a.user.id, None, &name, &mime, &data).await?));
    }
    Err(ApiErr::invalid("没有收到文件"))
}

#[derive(Deserialize)]
struct DlQ {
    thumb: Option<u8>,
}

async fn download(State(st): State<St>, a: Auth, Path(id): Path<String>, Query(q): Query<DlQ>) -> ApiResult<Response> {
    let (aid, uid, admin) = (id.clone(), a.user.id.clone(), a.user.is_admin());
    let row: Option<(String, String)> = st
        .db
        .call(move |c| c.query_row("SELECT name, mime FROM attachments WHERE id = ?1 AND (user_id = ?2 OR ?3 = 1)", params![aid, uid, admin as i64], |r| Ok((r.get(0)?, r.get(1)?))).optional())
        .await?;
    let (name, mime) = row.ok_or_else(|| ApiErr::not_found("附件"))?;
    let data = crate::sessions::read_attachment(&st, &id).await.ok_or_else(|| ApiErr::not_found("附件"))?;
    let (data, mime) = if q.thumb == Some(1) && mime.starts_with("image/") && mime != "image/svg+xml" {
        let d2 = data.clone();
        match tokio::task::spawn_blocking(move || -> Option<Vec<u8>> {
            let img = image::load_from_memory(&d2).ok()?;
            let t = img.thumbnail(512, 512);
            let mut out = std::io::Cursor::new(Vec::new());
            t.write_to(&mut out, image::ImageFormat::Png).ok()?;
            Some(out.into_inner())
        })
        .await
        .ok()
        .flatten()
        {
            Some(t) => (t, "image/png".to_string()),
            None => (data, mime),
        }
    } else {
        (data, mime)
    };
    // 非图片一律当附件下载，SVG 也不内联（防脚本）
    let inline = mime.starts_with("image/") && mime != "image/svg+xml";
    let disp = format!("{}; filename*=UTF-8''{}", if inline { "inline" } else { "attachment" }, url::form_urlencoded::byte_serialize(name.as_bytes()).collect::<String>());
    Response::builder()
        .header(header::CONTENT_TYPE, mime)
        .header(header::CONTENT_DISPOSITION, disp)
        .header(header::CACHE_CONTROL, "private, max-age=86400")
        .header("Content-Security-Policy", "default-src 'none'; sandbox")
        .body(Body::from(data))
        .map_err(ApiErr::internal)
}

// ---------------- 通知 ----------------

async fn notifications(State(st): State<St>, a: Auth, Query(q): Query<ListQ>) -> ApiResult<Json<NotificationList>> {
    let uid = a.user.id.clone();
    let before = q.before.unwrap_or(i64::MAX);
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let (items, unread) = st
        .db
        .call(move |c| {
            let mut s = c.prepare("SELECT id, kind, title, body, session_id, task_id, read, created_at FROM notifications WHERE user_id = ?1 AND created_at < ?2 ORDER BY created_at DESC LIMIT ?3")?;
            let v = s
                .query_map(params![uid, before, limit], |r| {
                    Ok(Notification { id: r.get(0)?, kind: r.get(1)?, title: r.get(2)?, body: r.get(3)?, session_id: r.get(4)?, task_id: r.get(5)?, read: r.get::<_, i64>(6)? != 0, created_at: r.get(7)? })
                })?
                .collect::<Result<Vec<_>, _>>()?;
            let unread: i64 = c.query_row("SELECT COUNT(*) FROM notifications WHERE user_id = ?1 AND read = 0", params![uid], |r| r.get(0))?;
            Ok((v, unread))
        })
        .await?;
    Ok(Json(NotificationList { items, unread }))
}

#[derive(Deserialize)]
struct ReadReq {
    #[serde(default)]
    ids: Vec<String>,
    #[serde(default)]
    all: bool,
}

async fn read_notifications(State(st): State<St>, a: Auth, Json(req): Json<ReadReq>) -> ApiResult<Json<Value>> {
    let uid = a.user.id.clone();
    st.db
        .call(move |c| {
            if req.all {
                c.execute("UPDATE notifications SET read = 1 WHERE user_id = ?1", params![uid])?;
            } else {
                for i in req.ids {
                    c.execute("UPDATE notifications SET read = 1 WHERE user_id = ?1 AND id = ?2", params![uid, i])?;
                }
            }
            Ok(())
        })
        .await?;
    Ok(Json(json!({})))
}
