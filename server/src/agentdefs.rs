//! 智能体定义（docs/platform.md 1）：系统智能体由管理员建，个人智能体由用户建。

use crate::admin::Admin;
use crate::auth::Auth;
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use axum::extract::{Path, State};
use axum::routing::{get, put};
use axum::{Json, Router};
use limon_proto::api::*;
use serde_json::{json, Value};

pub fn routes() -> Router<St> {
    Router::new()
        .route("/agents", get(list).post(create))
        .route("/agents/{id}", put(update).delete(remove).get(get_one))
        .route("/admin/agents", get(admin_list).post(admin_create))
        .route("/admin/agents/{id}", put(admin_update).delete(admin_remove))
}

/// docs/platform.md 1.1
pub const AGENT_ICONS: [&str; 40] = [
    "bot", "sparkles", "code", "terminal", "languages", "book-open", "pen-line", "file-text", "search", "globe", "brain", "lightbulb", "calculator", "chart-line", "database", "server", "monitor", "cpu", "shield", "wrench",
    "palette", "image", "camera", "music", "mail", "calendar", "clock", "briefcase", "graduation-cap", "heart", "star", "rocket", "map", "shopping-cart", "messages-square", "list-checks", "folder", "user", "flask-conical", "scale",
];
pub const AGENT_COLORS: [&str; 10] = ["lemon", "green", "teal", "blue", "indigo", "purple", "pink", "red", "orange", "gray"];

struct Row {
    id: String,
    scope: String,
    owner_id: Option<String>,
    all_users: bool,
    users: Vec<String>,
    body: String,
    created_at: i64,
    updated_at: i64,
}

fn to_def(r: Row, editable: bool) -> Option<AgentDef> {
    let mut input: AgentInput = serde_json::from_str(&r.body).ok()?;
    input.all_users = r.all_users;
    input.users = r.users;
    Some(AgentDef { id: r.id, scope: r.scope, input, created_at: r.created_at, updated_at: r.updated_at, editable })
}

async fn load_rows(st: &St, filter: &'static str, arg: String) -> ApiResult<Vec<Row>> {
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT id, scope, owner_id, all_users, body, created_at, updated_at FROM agent_defs WHERE {filter} ORDER BY created_at"))?;
            let base = q
                .query_map(params![arg], |r| {
                    Ok(Row { id: r.get(0)?, scope: r.get(1)?, owner_id: r.get(2)?, all_users: r.get::<_, i64>(3)? != 0, users: vec![], body: r.get(4)?, created_at: r.get(5)?, updated_at: r.get(6)? })
                })?
                .collect::<Result<Vec<_>, _>>()?;
            let mut out = Vec::new();
            for mut r in base {
                let mut uq = c.prepare("SELECT user_id FROM agent_def_users WHERE agent_id = ?1")?;
                r.users = uq.query_map(params![r.id], |x| x.get(0))?.collect::<Result<_, _>>()?;
                out.push(r);
            }
            Ok(out)
        })
        .await?)
}

/// 用户能用的智能体（分给他的系统智能体 + 自己的）。
pub async fn available(st: &St, user_id: &str) -> ApiResult<Vec<AgentDef>> {
    let rows = load_rows(st, "?1 = ?1", String::new()).await?;
    Ok(rows
        .into_iter()
        .filter_map(|r| {
            let ok = match r.scope.as_str() {
                "global" => r.all_users || r.users.iter().any(|u| u == user_id),
                _ => r.owner_id.as_deref() == Some(user_id),
            };
            if !ok {
                return None;
            }
            let editable = r.scope == "user";
            to_def(r, editable)
        })
        .collect())
}

/// 读一个用户能用的智能体。
pub async fn get_for_user(st: &St, user_id: &str, id: &str) -> ApiResult<Option<AgentDef>> {
    Ok(available(st, user_id).await?.into_iter().find(|a| a.id == id))
}

fn validate(i: &mut AgentInput) -> ApiResult<()> {
    i.name = crate::auth::clip(&i.name, 40);
    ensure(!i.name.is_empty(), "请填写智能体名字")?;
    i.description = crate::auth::clip(&i.description, 200);
    ensure(i.prompt.len() <= 32 * 1024, "提示词最长 32 KB")?;
    i.icon = crate::auth::clip(&i.icon, 40);
    if !AGENT_ICONS.contains(&i.icon.as_str()) {
        i.icon = "bot".into();
    }
    i.color = crate::auth::clip(&i.color, 20);
    if !AGENT_COLORS.contains(&i.color.as_str()) {
        i.color = "lemon".into();
    }
    i.greeting = i.greeting.chars().take(1000).collect();
    i.examples = i.examples.iter().map(|e| crate::auth::clip(e, 200)).filter(|e| !e.is_empty()).take(6).collect();
    Ok(())
}

async fn save(st: &St, id: &str, scope: &str, owner: Option<&str>, i: &AgentInput, create: bool) -> ApiResult<()> {
    let mut body = i.clone();
    body.users.clear();
    let (id2, scope2, owner2, all, users, name, j, now) =
        (id.to_string(), scope.to_string(), owner.map(|s| s.to_string()), i.all_users, i.users.clone(), i.name.clone(), serde_json::to_string(&body).map_err(ApiErr::internal)?, now_ms());
    st.db
        .call(move |c| {
            let tx = c.transaction()?;
            if create {
                tx.execute("INSERT INTO agent_defs(id, scope, owner_id, all_users, name, body, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?7)", params![id2, scope2, owner2, all as i64, name, j, now])?;
            } else {
                tx.execute("UPDATE agent_defs SET all_users = ?1, name = ?2, body = ?3, updated_at = ?4 WHERE id = ?5", params![all as i64, name, j, now, id2])?;
            }
            tx.execute("DELETE FROM agent_def_users WHERE agent_id = ?1", params![id2])?;
            if scope2 == "global" {
                for u in users {
                    tx.execute("INSERT OR IGNORE INTO agent_def_users(agent_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![id2, u])?;
                }
            }
            tx.commit()
        })
        .await?;
    Ok(())
}

async fn list(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<AgentDef>>> {
    Ok(Json(available(&st, &a.user.id).await?))
}

async fn get_one(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<AgentDef>> {
    Ok(Json(get_for_user(&st, &a.user.id, &id).await?.ok_or_else(|| ApiErr::not_found("智能体"))?))
}

async fn create(State(st): State<St>, a: Auth, Json(mut i): Json<AgentInput>) -> ApiResult<Json<AgentDef>> {
    validate(&mut i)?;
    let uid = a.user.id.clone();
    let n: i64 = st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM agent_defs WHERE scope = 'user' AND owner_id = ?1", params![uid], |r| r.get(0))).await?;
    ensure(n < 100, "个人智能体最多 100 个")?;
    for w in &i.workers {
        ensure(crate::workers::user_has_worker(&st, &a.user.id, w).await?, "引用了没有权限的电脑")?;
    }
    i.all_users = false;
    i.users.clear();
    let id = new_id();
    save(&st, &id, "user", Some(&a.user.id), &i, true).await?;
    Ok(Json(get_for_user(&st, &a.user.id, &id).await?.ok_or_else(|| ApiErr::not_found("智能体"))?))
}

async fn own(st: &St, user_id: &str, id: &str) -> ApiResult<()> {
    let (id2, uid) = (id.to_string(), user_id.to_string());
    let r: Option<i64> = st.db.call(move |c| c.query_row("SELECT 1 FROM agent_defs WHERE id = ?1 AND scope = 'user' AND owner_id = ?2", params![id2, uid], |r| r.get(0)).optional()).await?;
    r.map(|_| ()).ok_or_else(|| ApiErr::forbidden("只能修改自己创建的智能体"))
}

async fn update(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(mut i): Json<AgentInput>) -> ApiResult<Json<AgentDef>> {
    own(&st, &a.user.id, &id).await?;
    validate(&mut i)?;
    for w in &i.workers {
        ensure(crate::workers::user_has_worker(&st, &a.user.id, w).await?, "引用了没有权限的电脑")?;
    }
    i.all_users = false;
    i.users.clear();
    save(&st, &id, "user", Some(&a.user.id), &i, false).await?;
    Ok(Json(get_for_user(&st, &a.user.id, &id).await?.ok_or_else(|| ApiErr::not_found("智能体"))?))
}

async fn remove(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    own(&st, &a.user.id, &id).await?;
    st.db.call(move |c| c.execute("DELETE FROM agent_defs WHERE id = ?1", params![id])).await?;
    Ok(Json(json!({})))
}

async fn admin_list(State(st): State<St>, _a: Admin) -> ApiResult<Json<Vec<AgentDef>>> {
    Ok(Json(load_rows(&st, "scope = 'global' AND ?1 = ?1", String::new()).await?.into_iter().filter_map(|r| to_def(r, true)).collect()))
}

async fn admin_create(State(st): State<St>, a: Admin, Json(mut i): Json<AgentInput>) -> ApiResult<Json<Value>> {
    validate(&mut i)?;
    i.workers.clear();
    let id = new_id();
    save(&st, &id, "global", None, &i, true).await?;
    crate::audit::log(&st, &a.user.username, "agent_create", &id, &i.name, String::new()).await;
    Ok(Json(json!({"id": id})))
}

async fn admin_update(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(mut i): Json<AgentInput>) -> ApiResult<Json<Value>> {
    validate(&mut i)?;
    i.workers.clear();
    let id2 = id.clone();
    let ok: Option<i64> = st.db.call(move |c| c.query_row("SELECT 1 FROM agent_defs WHERE id = ?1 AND scope = 'global'", params![id2], |r| r.get(0)).optional()).await?;
    ensure(ok.is_some(), "智能体不存在")?;
    save(&st, &id, "global", None, &i, false).await?;
    crate::audit::log(&st, &a.user.username, "agent_update", &id, &i.name, String::new()).await;
    Ok(Json(json!({})))
}

async fn admin_remove(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM agent_defs WHERE id = ?1 AND scope = 'global'", params![id2])).await?;
    crate::audit::log(&st, &a.user.username, "agent_delete", &id, "", String::new()).await;
    Ok(Json(json!({})))
}
