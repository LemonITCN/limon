//! Skills（docs/platform.md 2）：系统 Skill 由管理员建，个人 Skill 由用户建；附件存库；兼容 Claude Code 的 SKILL.md 导入导出。

use crate::admin::Admin;
use crate::auth::Auth;
use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::header;
use axum::response::Response;
use axum::routing::{get, post, put};
use axum::{Json, Router};
use limon_proto::api::*;
use serde::Deserialize;
use serde_json::{json, Value};
use std::io::{Read, Write};

const MAX_FILE: usize = 5 << 20;
const MAX_TOTAL: i64 = 20 << 20;

pub fn routes() -> Router<St> {
    Router::new()
        .route("/skills", get(list).post(create))
        .route("/skills/import", post(import).layer(DefaultBodyLimit::max(25 << 20)))
        .route("/skills/{id}", get(get_one).put(update).delete(remove))
        .route("/skills/{id}/enabled", put(set_enabled))
        .route("/skills/{id}/export", get(export))
        .route("/skills/{id}/files/{*path}", get(get_file).put(put_file).delete(del_file).layer(DefaultBodyLimit::max(MAX_FILE + 1024)))
        .route("/admin/skills", get(admin_list).post(admin_create))
        .route("/admin/skills/import", post(admin_import).layer(DefaultBodyLimit::max(25 << 20)))
        .route("/admin/skills/{id}", get(admin_get).put(admin_update).delete(admin_remove))
        .route("/admin/skills/{id}/export", get(admin_export))
        .route("/admin/skills/{id}/files/{*path}", get(admin_get_file).put(admin_put_file).delete(admin_del_file).layer(DefaultBodyLimit::max(MAX_FILE + 1024)))
}

#[derive(Clone)]
pub struct Row {
    pub id: String,
    pub scope: String,
    pub owner_id: Option<String>,
    pub all_users: bool,
    pub users: Vec<String>,
    pub name: String,
    pub title: String,
    pub description: String,
    pub body: String,
    pub files: Vec<SkillFileInfo>,
    pub created_at: i64,
    pub updated_at: i64,
}

async fn load(st: &St, filter: &'static str, arg: String) -> ApiResult<Vec<Row>> {
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT id, scope, owner_id, all_users, name, title, description, body, created_at, updated_at FROM skills WHERE {filter} ORDER BY name"))?;
            let base = q
                .query_map(params![arg], |r| {
                    Ok(Row {
                        id: r.get(0)?,
                        scope: r.get(1)?,
                        owner_id: r.get(2)?,
                        all_users: r.get::<_, i64>(3)? != 0,
                        users: vec![],
                        name: r.get(4)?,
                        title: r.get(5)?,
                        description: r.get(6)?,
                        body: r.get(7)?,
                        files: vec![],
                        created_at: r.get(8)?,
                        updated_at: r.get(9)?,
                    })
                })?
                .collect::<Result<Vec<_>, _>>()?;
            let mut out = Vec::new();
            for mut r in base {
                let mut uq = c.prepare("SELECT user_id FROM skill_users WHERE skill_id = ?1")?;
                r.users = uq.query_map(params![r.id], |x| x.get(0))?.collect::<Result<_, _>>()?;
                let mut fq = c.prepare("SELECT path, LENGTH(data) FROM skill_files WHERE skill_id = ?1 ORDER BY path")?;
                r.files = fq.query_map(params![r.id], |x| Ok(SkillFileInfo { path: x.get(0)?, size: x.get(1)? }))?.collect::<Result<_, _>>()?;
                out.push(r);
            }
            Ok(out)
        })
        .await?)
}

fn to_api(r: Row, enabled: bool, editable: bool) -> Skill {
    Skill {
        id: r.id,
        scope: r.scope,
        input: SkillInput { name: r.name, title: r.title, description: r.description, body: r.body, all_users: r.all_users, users: r.users },
        files: r.files,
        enabled,
        editable,
        created_at: r.created_at,
        updated_at: r.updated_at,
    }
}

/// 用户能看到的 Skills：（行，是否启用）。
pub async fn visible(st: &St, user_id: &str) -> ApiResult<Vec<(Row, bool)>> {
    let rows = load(st, "?1 = ?1", String::new()).await?;
    let uid = user_id.to_string();
    let disabled: Vec<String> = st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT skill_id FROM skill_disabled WHERE user_id = ?1")?;
            let v = q.query_map(params![uid], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
            Ok(v)
        })
        .await?;
    Ok(rows
        .into_iter()
        .filter(|r| match r.scope.as_str() {
            "global" => r.all_users || r.users.iter().any(|u| u == user_id),
            _ => r.owner_id.as_deref() == Some(user_id),
        })
        .map(|r| {
            let en = !disabled.contains(&r.id);
            (r, en)
        })
        .collect())
}

/// 当前对话可用的 Skills（启用的；个人 Skill 与系统 Skill 重名时个人的优先）。`only` 为智能体限定的 ID 列表。
pub async fn usable(st: &St, user_id: &str, only: Option<&[String]>) -> ApiResult<Vec<Row>> {
    let mut v: Vec<Row> = visible(st, user_id).await?.into_iter().filter(|(_, en)| *en).map(|(r, _)| r).collect();
    if let Some(ids) = only {
        v.retain(|r| ids.contains(&r.id));
    }
    v.sort_by_key(|r| (r.name.clone(), r.scope != "user"));
    v.dedup_by(|a, b| a.name == b.name);
    Ok(v)
}

pub async fn read_file(st: &St, skill_id: &str, path: &str) -> ApiResult<Option<Vec<u8>>> {
    let (id, p) = (skill_id.to_string(), path.to_string());
    Ok(st.db.call(move |c| c.query_row("SELECT data FROM skill_files WHERE skill_id = ?1 AND path = ?2", params![id, p], |r| r.get(0)).optional()).await?)
}

fn valid_name(n: &str) -> bool {
    !n.is_empty() && n.len() <= 64 && n.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-') && !n.starts_with('-')
}

pub(crate) fn clean_path(p: &str) -> ApiResult<String> {
    let p = p.trim().trim_start_matches('/').replace('\\', "/");
    ensure(!p.is_empty() && p.len() <= 200, "文件路径不对")?;
    ensure(!p.split('/').any(|s| s.is_empty() || s == "." || s == ".."), "文件路径不对")?;
    ensure(p != "SKILL.md", "SKILL.md 是正文，请直接编辑正文")?;
    Ok(p)
}

pub(crate) fn validate(i: &mut SkillInput) -> ApiResult<()> {
    i.name = i.name.trim().to_lowercase();
    ensure(valid_name(&i.name), "名字只能用小写字母、数字和 -，最长 64 个字符")?;
    i.title = crate::auth::clip(&i.title, 60);
    i.description = i.description.trim().chars().take(1024).collect();
    ensure(!i.description.is_empty(), "请写描述：这个 Skill 做什么、什么时候用")?;
    ensure(i.body.len() <= 64 * 1024, "正文最长 64 KB")?;
    Ok(())
}

async fn name_taken(st: &St, scope: &str, owner: Option<&str>, name: &str, except: &str) -> ApiResult<bool> {
    let (s, o, n, e) = (scope.to_string(), owner.map(|x| x.to_string()), name.to_string(), except.to_string());
    let r: Option<i64> = st
        .db
        .call(move |c| c.query_row("SELECT 1 FROM skills WHERE scope = ?1 AND IFNULL(owner_id, '') = IFNULL(?2, '') AND name = ?3 AND id <> ?4", params![s, o, n, e], |r| r.get(0)).optional())
        .await?;
    Ok(r.is_some())
}

async fn save(st: &St, id: &str, scope: &str, owner: Option<&str>, i: &SkillInput, create: bool) -> ApiResult<()> {
    ensure(!name_taken(st, scope, owner, &i.name, id).await?, "已经有同名的 Skill")?;
    let (id2, s2, o2, i2, now) = (id.to_string(), scope.to_string(), owner.map(|x| x.to_string()), i.clone(), now_ms());
    st.db
        .call(move |c| {
            let tx = c.transaction()?;
            if create {
                tx.execute(
                    "INSERT INTO skills(id, scope, owner_id, all_users, name, title, description, body, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?9)",
                    params![id2, s2, o2, i2.all_users as i64, i2.name, i2.title, i2.description, i2.body, now],
                )?;
            } else {
                tx.execute(
                    "UPDATE skills SET all_users = ?1, name = ?2, title = ?3, description = ?4, body = ?5, updated_at = ?6 WHERE id = ?7",
                    params![i2.all_users as i64, i2.name, i2.title, i2.description, i2.body, now, id2],
                )?;
            }
            tx.execute("DELETE FROM skill_users WHERE skill_id = ?1", params![id2])?;
            if s2 == "global" {
                for u in i2.users {
                    tx.execute("INSERT OR IGNORE INTO skill_users(skill_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![id2, u])?;
                }
            }
            tx.commit()
        })
        .await?;
    Ok(())
}

pub(crate) async fn create_personal(st: &St, user_id: &str, mut i: SkillInput) -> ApiResult<Row> {
    validate(&mut i)?;
    i.all_users = false;
    i.users.clear();
    let uid = user_id.to_string();
    let n: i64 = st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM skills WHERE scope = 'user' AND owner_id = ?1", params![uid], |r| r.get(0))).await?;
    ensure(n < 200, "个人 Skill 最多 200 个")?;
    let id = new_id();
    save(st, &id, "user", Some(user_id), &i, true).await?;
    Ok(find_visible(st, user_id, &id).await?.0)
}

pub(crate) async fn update_personal(st: &St, user_id: &str, id: &str, mut i: SkillInput) -> ApiResult<Row> {
    find_own(st, user_id, id).await?;
    validate(&mut i)?;
    i.all_users = false;
    i.users.clear();
    save(st, id, "user", Some(user_id), &i, false).await?;
    Ok(find_visible(st, user_id, id).await?.0)
}

pub(crate) async fn delete_personal(st: &St, user_id: &str, id: &str) -> ApiResult<()> {
    find_own(st, user_id, id).await?;
    let id = id.to_string();
    st.db.call(move |c| c.execute("DELETE FROM skills WHERE id = ?1", params![id])).await?;
    Ok(())
}

pub(crate) async fn write_personal_file(st: &St, user_id: &str, id: &str, path: &str, data: Vec<u8>) -> ApiResult<()> {
    find_own(st, user_id, id).await?;
    let p = clean_path(path)?;
    put_file_data(st, id, &p, data).await
}

pub(crate) async fn delete_personal_file(st: &St, user_id: &str, id: &str, path: &str) -> ApiResult<()> {
    find_own(st, user_id, id).await?;
    let p = clean_path(path)?;
    let (id2, p2) = (id.to_string(), p);
    let n = st.db.call(move |c| c.execute("DELETE FROM skill_files WHERE skill_id = ?1 AND path = ?2", params![id2, p2])).await?;
    ensure(n > 0, "没有这个附件")?;
    Ok(())
}

async fn put_file_data(st: &St, id: &str, path: &str, data: Vec<u8>) -> ApiResult<()> {
    ensure(data.len() <= MAX_FILE, "单个附件最大 5 MB")?;
    let (id2, p) = (id.to_string(), path.to_string());
    let total: i64 = st.db.call(move |c| c.query_row("SELECT COALESCE(SUM(LENGTH(data)), 0) FROM skill_files WHERE skill_id = ?1 AND path <> ?2", params![id2, p], |r| r.get(0))).await?;
    ensure(total + data.len() as i64 <= MAX_TOTAL, "每个 Skill 的附件合计最多 20 MB")?;
    let (id2, p, now) = (id.to_string(), path.to_string(), now_ms());
    st.db
        .call(move |c| {
            c.execute("INSERT INTO skill_files(skill_id, path, data) VALUES(?1,?2,?3) ON CONFLICT(skill_id, path) DO UPDATE SET data = excluded.data", params![id2, p, data])?;
            c.execute("UPDATE skills SET updated_at = ?1 WHERE id = ?2", params![now, id2])
        })
        .await?;
    Ok(())
}

// ---------------- SKILL.md 导入导出 ----------------

/// 解析 SKILL.md：`---` frontmatter 里的 name、description，其余是正文。
fn parse_skill_md(text: &str) -> (Option<String>, Option<String>, String) {
    let t = text.trim_start_matches('\u{feff}');
    if let Some(rest) = t.strip_prefix("---") {
        if let Some(end) = rest.find("\n---") {
            let fm = &rest[..end];
            let body = rest[end + 4..].trim_start_matches(['\r', '\n']).to_string();
            let get = |k: &str| {
                fm.lines().find_map(|l| l.trim().strip_prefix(&format!("{k}:")).map(|v| v.trim().trim_matches(['"', '\'']).to_string()))
            };
            return (get("name"), get("description"), body);
        }
    }
    (None, None, t.to_string())
}

/// zip 包（可以带一层顶级目录）→（输入，附件）。
fn unpack(data: &[u8]) -> ApiResult<(SkillInput, Vec<(String, Vec<u8>)>)> {
    let mut z = zip::ZipArchive::new(std::io::Cursor::new(data)).map_err(|_| ApiErr::invalid("不是有效的 zip 文件"))?;
    let mut entries: Vec<(String, Vec<u8>)> = Vec::new();
    let mut total = 0usize;
    for i in 0..z.len() {
        let mut f = z.by_index(i).map_err(|_| ApiErr::invalid("zip 文件损坏"))?;
        if f.is_dir() {
            continue;
        }
        let name = f.name().replace('\\', "/");
        if name.starts_with("__MACOSX/") || name.ends_with(".DS_Store") {
            continue;
        }
        let mut buf = Vec::new();
        f.by_ref().take(MAX_FILE as u64 + 1).read_to_end(&mut buf).map_err(|_| ApiErr::invalid("zip 文件损坏"))?;
        ensure(buf.len() <= MAX_FILE, "单个附件最大 5 MB")?;
        total += buf.len();
        ensure(total as i64 <= MAX_TOTAL + 64 * 1024, "压缩包内容太大（附件合计最多 20 MB）")?;
        entries.push((name, buf));
    }
    let md = entries.iter().find(|(n, _)| n == "SKILL.md" || n.ends_with("/SKILL.md") && n.matches('/').count() == 1).cloned().ok_or_else(|| ApiErr::invalid("压缩包里没有 SKILL.md"))?;
    let prefix = md.0.strip_suffix("SKILL.md").unwrap_or("").to_string();
    let (name, desc, body) = parse_skill_md(&String::from_utf8_lossy(&md.1));
    let dir_name = prefix.trim_end_matches('/').to_string();
    let input = SkillInput {
        name: name.unwrap_or(dir_name).to_lowercase().replace([' ', '_'], "-"),
        title: String::new(),
        description: desc.unwrap_or_default(),
        body,
        all_users: true,
        users: vec![],
    };
    let files = entries.into_iter().filter(|(n, _)| n != &md.0 && n.starts_with(&prefix)).map(|(n, d)| (n[prefix.len()..].to_string(), d)).collect();
    Ok((input, files))
}

fn pack(r: &Row, files: Vec<(String, Vec<u8>)>) -> ApiResult<Vec<u8>> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let opt = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        let md = format!("---\nname: {}\ndescription: {}\n---\n\n{}", r.name, r.description.replace('\n', " "), r.body);
        z.start_file(format!("{}/SKILL.md", r.name), opt).map_err(ApiErr::internal)?;
        z.write_all(md.as_bytes()).map_err(ApiErr::internal)?;
        for (p, d) in files {
            z.start_file(format!("{}/{}", r.name, p), opt).map_err(ApiErr::internal)?;
            z.write_all(&d).map_err(ApiErr::internal)?;
        }
        z.finish().map_err(ApiErr::internal)?;
    }
    Ok(buf.into_inner())
}

async fn import_into(st: &St, scope: &str, owner: Option<&str>, data: &[u8]) -> ApiResult<String> {
    let (mut input, files) = unpack(data)?;
    validate(&mut input)?;
    if scope == "user" {
        input.all_users = false;
    }
    let id = new_id();
    save(st, &id, scope, owner, &input, true).await?;
    for (p, d) in files {
        let p = match clean_path(&p) {
            Ok(p) => p,
            Err(_) => continue,
        };
        put_file_data(st, &id, &p, d).await?;
    }
    Ok(id)
}

// ---------------- 用户接口 ----------------

async fn list(State(st): State<St>, a: Auth) -> ApiResult<Json<Vec<Skill>>> {
    Ok(Json(visible(&st, &a.user.id).await?.into_iter().map(|(r, en)| {
        let editable = r.scope == "user";
        to_api(r, en, editable)
    }).collect()))
}

async fn find_visible(st: &St, user_id: &str, id: &str) -> ApiResult<(Row, bool)> {
    visible(st, user_id).await?.into_iter().find(|(r, _)| r.id == id).ok_or_else(|| ApiErr::not_found("Skill"))
}

async fn find_own(st: &St, user_id: &str, id: &str) -> ApiResult<Row> {
    let (r, _) = find_visible(st, user_id, id).await?;
    ensure(r.scope == "user", "只能修改自己创建的 Skill")?;
    Ok(r)
}

async fn get_one(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Skill>> {
    let (r, en) = find_visible(&st, &a.user.id, &id).await?;
    let editable = r.scope == "user";
    Ok(Json(to_api(r, en, editable)))
}

async fn create(State(st): State<St>, a: Auth, Json(i): Json<SkillInput>) -> ApiResult<Json<Skill>> {
    let r = create_personal(&st, &a.user.id, i).await?;
    let (_, en) = find_visible(&st, &a.user.id, &r.id).await?;
    Ok(Json(to_api(r, en, true)))
}

async fn update(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(i): Json<SkillInput>) -> ApiResult<Json<Skill>> {
    let r = update_personal(&st, &a.user.id, &id, i).await?;
    let (_, en) = find_visible(&st, &a.user.id, &r.id).await?;
    Ok(Json(to_api(r, en, true)))
}

async fn remove(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    delete_personal(&st, &a.user.id, &id).await?;
    Ok(Json(json!({})))
}

#[derive(Deserialize)]
struct EnabledReq {
    enabled: bool,
}

async fn set_enabled(State(st): State<St>, a: Auth, Path(id): Path<String>, Json(req): Json<EnabledReq>) -> ApiResult<Json<Value>> {
    find_visible(&st, &a.user.id, &id).await?;
    let uid = a.user.id.clone();
    st.db
        .call(move |c| {
            if req.enabled {
                c.execute("DELETE FROM skill_disabled WHERE skill_id = ?1 AND user_id = ?2", params![id, uid])
            } else {
                c.execute("INSERT OR IGNORE INTO skill_disabled(skill_id, user_id) VALUES(?1,?2)", params![id, uid])
            }
        })
        .await?;
    Ok(Json(json!({})))
}

fn file_response(name: &str, mime: &str, data: Vec<u8>) -> ApiResult<Response> {
    let disp = format!("attachment; filename*=UTF-8''{}", url::form_urlencoded::byte_serialize(name.as_bytes()).collect::<String>());
    Response::builder()
        .header(header::CONTENT_TYPE, mime)
        .header(header::CONTENT_DISPOSITION, disp)
        .header("Content-Security-Policy", "default-src 'none'; sandbox")
        .body(Body::from(data))
        .map_err(ApiErr::internal)
}

async fn all_files(st: &St, id: &str) -> ApiResult<Vec<(String, Vec<u8>)>> {
    let id = id.to_string();
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT path, data FROM skill_files WHERE skill_id = ?1 ORDER BY path")?;
            let v = q.query_map(params![id], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

async fn export(State(st): State<St>, a: Auth, Path(id): Path<String>) -> ApiResult<Response> {
    let (r, _) = find_visible(&st, &a.user.id, &id).await?;
    ensure(r.scope == "user" || a.user.is_admin(), "系统 Skill 不能导出")?;
    let files = all_files(&st, &id).await?;
    file_response(&format!("{}.zip", r.name), "application/zip", pack(&r, files)?)
}

async fn import(State(st): State<St>, a: Auth, body: Bytes) -> ApiResult<Json<Value>> {
    let id = import_into(&st, "user", Some(&a.user.id), &body).await?;
    Ok(Json(json!({"id": id})))
}

async fn get_file(State(st): State<St>, a: Auth, Path((id, path)): Path<(String, String)>) -> ApiResult<Response> {
    find_visible(&st, &a.user.id, &id).await?;
    let p = clean_path(&path)?;
    let d = read_file(&st, &id, &p).await?.ok_or_else(|| ApiErr::not_found("文件"))?;
    file_response(p.rsplit('/').next().unwrap_or("file"), "application/octet-stream", d)
}

async fn put_file(State(st): State<St>, a: Auth, Path((id, path)): Path<(String, String)>, body: Bytes) -> ApiResult<Json<Value>> {
    find_own(&st, &a.user.id, &id).await?;
    put_file_data(&st, &id, &clean_path(&path)?, body.to_vec()).await?;
    Ok(Json(json!({})))
}

async fn del_file(State(st): State<St>, a: Auth, Path((id, path)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    find_own(&st, &a.user.id, &id).await?;
    let p = clean_path(&path)?;
    st.db.call(move |c| c.execute("DELETE FROM skill_files WHERE skill_id = ?1 AND path = ?2", params![id, p])).await?;
    Ok(Json(json!({})))
}

// ---------------- 管理后台 ----------------
// 全局 Skill 与个人 Skill 都在这里管理；个人 Skill 落在指定用户名下。

async fn admin_find(st: &St, id: &str) -> ApiResult<Row> {
    load(st, "id = ?1", id.to_string()).await?.into_iter().next().ok_or_else(|| ApiErr::not_found("Skill"))
}

#[derive(Deserialize)]
struct AdminScopeQ {
    scope: Option<String>,
}

/// 个人 Skill 的主人：（id, 用户名, 显示名）。
async fn owners(st: &St) -> ApiResult<std::collections::HashMap<String, (String, String)>> {
    Ok(st
        .db
        .call(|c| {
            let mut q = c.prepare("SELECT id, username, display_name FROM users WHERE id IN (SELECT owner_id FROM skills WHERE scope = 'user')")?;
            let v = q.query_map([], |r| Ok((r.get::<_, String>(0)?, (r.get::<_, String>(1)?, r.get::<_, String>(2)?))))?.collect::<Result<std::collections::HashMap<_, _>, _>>()?;
            Ok(v)
        })
        .await?)
}

fn owner_json(owners: &std::collections::HashMap<String, (String, String)>, id: &str) -> Value {
    match owners.get(id) {
        Some((u, d)) => json!({"id": id, "username": u, "display_name": if d.is_empty() { u } else { d }}),
        None => json!({"id": id, "username": "", "display_name": ""}),
    }
}

async fn admin_skill_value(st: &St, r: Row) -> ApiResult<Value> {
    let owner = r.owner_id.clone();
    let mut v = serde_json::to_value(to_api(r, true, true)).map_err(ApiErr::internal)?;
    if let Some(o) = owner {
        v["owner"] = owner_json(&owners(st).await?, &o);
    }
    Ok(v)
}

async fn admin_list(State(st): State<St>, _a: Admin, axum::extract::Query(q): axum::extract::Query<AdminScopeQ>) -> ApiResult<Json<Vec<Value>>> {
    if q.scope.as_deref() == Some("user") {
        let rows = load(&st, "scope = 'user' AND ?1 = ?1", String::new()).await?;
        let owners = owners(&st).await?;
        let mut out = Vec::new();
        for r in rows {
            let o = r.owner_id.clone().unwrap_or_default();
            let mut v = serde_json::to_value(to_api(r, true, true)).map_err(ApiErr::internal)?;
            v["owner"] = owner_json(&owners, &o);
            out.push(v);
        }
        return Ok(Json(out));
    }
    let rows = load(&st, "scope = 'global' AND ?1 = ?1", String::new()).await?;
    Ok(Json(rows.into_iter().map(|r| serde_json::to_value(to_api(r, true, true)).unwrap_or(json!({}))).collect()))
}

async fn admin_get(State(st): State<St>, _a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    Ok(Json(admin_skill_value(&st, admin_find(&st, &id).await?).await?))
}

/// 确认用户存在，返回用户名。
async fn owner_name(st: &St, uid: &str) -> ApiResult<String> {
    let u = uid.to_string();
    let n: Option<String> = st.db.call(move |c| c.query_row("SELECT username FROM users WHERE id = ?1", params![u], |r| r.get(0)).optional()).await?;
    n.ok_or_else(|| ApiErr::not_found("用户"))
}

async fn personal_count_ok(st: &St, uid: &str) -> ApiResult<()> {
    let u = uid.to_string();
    let n: i64 = st.db.call(move |c| c.query_row("SELECT COUNT(*) FROM skills WHERE scope = 'user' AND owner_id = ?1", params![u], |r| r.get(0))).await?;
    ensure(n < 200, "每个用户的个人 Skill 最多 200 个")
}

#[derive(Deserialize)]
struct AdminSkillInput {
    #[serde(flatten)]
    input: SkillInput,
    #[serde(default)]
    scope: Option<String>,
    #[serde(default)]
    owner_id: Option<String>,
}

async fn admin_create(State(st): State<St>, a: Admin, Json(req): Json<AdminSkillInput>) -> ApiResult<Json<Value>> {
    let mut i = req.input;
    validate(&mut i)?;
    let id = new_id();
    if req.scope.as_deref() == Some("user") {
        let uid = req.owner_id.filter(|s| !s.is_empty()).ok_or_else(|| ApiErr::invalid("请选择用户"))?;
        let uname = owner_name(&st, &uid).await?;
        personal_count_ok(&st, &uid).await?;
        i.all_users = false;
        i.users.clear();
        save(&st, &id, "user", Some(&uid), &i, true).await?;
        crate::audit::log(&st, &a.user.username, "skill_create", &id, &format!("{}（{uname} 的个人 Skill）", i.name), String::new()).await;
    } else {
        save(&st, &id, "global", None, &i, true).await?;
        crate::audit::log(&st, &a.user.username, "skill_create", &id, &i.name, String::new()).await;
    }
    Ok(Json(json!({"id": id})))
}

#[derive(Deserialize)]
struct ImportQ {
    owner_id: Option<String>,
}

async fn admin_import(State(st): State<St>, a: Admin, axum::extract::Query(q): axum::extract::Query<ImportQ>, body: Bytes) -> ApiResult<Json<Value>> {
    let id = match q.owner_id.filter(|s| !s.is_empty()) {
        Some(uid) => {
            let uname = owner_name(&st, &uid).await?;
            personal_count_ok(&st, &uid).await?;
            let id = import_into(&st, "user", Some(&uid), &body).await?;
            crate::audit::log(&st, &a.user.username, "skill_import", &id, &format!("{uname} 的个人 Skill"), String::new()).await;
            id
        }
        None => {
            let id = import_into(&st, "global", None, &body).await?;
            crate::audit::log(&st, &a.user.username, "skill_import", &id, "", String::new()).await;
            id
        }
    };
    Ok(Json(json!({"id": id})))
}

async fn admin_update(State(st): State<St>, a: Admin, Path(id): Path<String>, Json(req): Json<AdminSkillInput>) -> ApiResult<Json<Value>> {
    let old = admin_find(&st, &id).await?;
    let mut i = req.input;
    validate(&mut i)?;
    if old.scope == "user" {
        i.all_users = false;
        i.users.clear();
    }
    save(&st, &id, &old.scope, old.owner_id.as_deref(), &i, false).await?;
    crate::audit::log(&st, &a.user.username, "skill_update", &id, &i.name, String::new()).await;
    Ok(Json(json!({})))
}

async fn admin_remove(State(st): State<St>, a: Admin, Path(id): Path<String>) -> ApiResult<Json<Value>> {
    let old = admin_find(&st, &id).await?;
    let id2 = id.clone();
    st.db.call(move |c| c.execute("DELETE FROM skills WHERE id = ?1", params![id2])).await?;
    crate::audit::log(&st, &a.user.username, "skill_delete", &id, &old.name, String::new()).await;
    Ok(Json(json!({})))
}

async fn admin_export(State(st): State<St>, _a: Admin, Path(id): Path<String>) -> ApiResult<Response> {
    let r = admin_find(&st, &id).await?;
    let files = all_files(&st, &id).await?;
    file_response(&format!("{}.zip", r.name), "application/zip", pack(&r, files)?)
}

async fn admin_get_file(State(st): State<St>, _a: Admin, Path((id, path)): Path<(String, String)>) -> ApiResult<Response> {
    admin_find(&st, &id).await?;
    let p = clean_path(&path)?;
    let d = read_file(&st, &id, &p).await?.ok_or_else(|| ApiErr::not_found("文件"))?;
    file_response(p.rsplit('/').next().unwrap_or("file"), "application/octet-stream", d)
}

async fn admin_put_file(State(st): State<St>, _a: Admin, Path((id, path)): Path<(String, String)>, body: Bytes) -> ApiResult<Json<Value>> {
    admin_find(&st, &id).await?;
    put_file_data(&st, &id, &clean_path(&path)?, body.to_vec()).await?;
    Ok(Json(json!({})))
}

async fn admin_del_file(State(st): State<St>, _a: Admin, Path((id, path)): Path<(String, String)>) -> ApiResult<Json<Value>> {
    admin_find(&st, &id).await?;
    let p = clean_path(&path)?;
    st.db.call(move |c| c.execute("DELETE FROM skill_files WHERE skill_id = ?1 AND path = ?2", params![id, p])).await?;
    Ok(Json(json!({})))
}

#[cfg(test)]
mod tests {
    #[test]
    fn skill_md() {
        let (n, d, b) = super::parse_skill_md("---\nname: pdf-tools\ndescription: \"处理 PDF\"\n---\n\n# 用法\n正文");
        assert_eq!(n.as_deref(), Some("pdf-tools"));
        assert_eq!(d.as_deref(), Some("处理 PDF"));
        assert!(b.starts_with("# 用法"));
    }
}
