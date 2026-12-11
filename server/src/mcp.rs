//! MCP 配置的存储与服务器端连接（docs/spec.md 5.5）。
//! scope：global（管理员配，服务器上运行）/ user（用户私有，只能 HTTP，服务器发起）/ worker（在 worker 上运行）。

use crate::db::{params, OptionalExtension};
use crate::error::{ensure, ApiErr, ApiResult};
use crate::state::{new_id, now_ms, St};
use limon_proto::api::*;
use limon_proto::worker::{McpServerFull, McpStatusItem, ServerToWorker};
use std::net::IpAddr;

#[derive(Clone, Debug)]
pub struct McpRecord {
    pub id: String,
    pub scope: String,
    pub worker_id: Option<String>,
    pub owner_id: Option<String>,
    pub all_users: bool,
    pub users: Vec<String>,
    pub config: McpServerInput,
}

fn mask(v: &str) -> String {
    if v.is_empty() {
        return String::new();
    }
    let head: String = v.chars().take(4).collect();
    format!("{head}••••")
}

pub fn masked(mut c: McpServerInput) -> McpServerInput {
    for kv in c.env.iter_mut().chain(c.headers.iter_mut()) {
        kv.value = mask(&kv.value);
    }
    c
}

/// 读 MCP 记录。`filter` 是 SQL 条件（只用常量拼接），参数一个。
pub async fn load(st: &St, filter: &'static str, arg: String) -> ApiResult<Vec<McpRecord>> {
    let rows: Vec<(String, String, Option<String>, Option<String>, i64, String, Vec<String>)> = st
        .db
        .call(move |c| {
            let mut q = c.prepare(&format!("SELECT id, scope, worker_id, owner_id, all_users, config_enc FROM mcp_servers WHERE {filter} ORDER BY created_at"))?;
            let base = q.query_map(params![arg], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)))?.collect::<Result<Vec<(String, String, Option<String>, Option<String>, i64, String)>, _>>()?;
            let mut out = Vec::new();
            for (id, scope, w, o, all, enc) in base {
                let mut uq = c.prepare("SELECT user_id FROM mcp_users WHERE mcp_id = ?1")?;
                let users = uq.query_map(params![id], |r| r.get(0))?.collect::<Result<Vec<String>, _>>()?;
                out.push((id, scope, w, o, all, enc, users));
            }
            Ok(out)
        })
        .await?;
    let mut out = Vec::new();
    for (id, scope, worker_id, owner_id, all, enc, users) in rows {
        match st.keys.open(&format!("mcp_servers:{id}"), &enc).ok().and_then(|j| serde_json::from_str::<McpServerInput>(&j).ok()) {
            Some(config) => out.push(McpRecord { id, scope, worker_id, owner_id, all_users: all != 0, users, config }),
            None => tracing::warn!("MCP 配置 {id} 解不开"),
        }
    }
    Ok(out)
}

pub async fn load_one(st: &St, id: &str) -> ApiResult<Option<McpRecord>> {
    Ok(load(st, "id = ?1", id.to_string()).await?.into_iter().next())
}

pub async fn worker_records(st: &St, worker_id: &str) -> ApiResult<Vec<McpRecord>> {
    load(st, "scope = 'worker' AND worker_id = ?1", worker_id.to_string()).await
}

/// 这个用户能用的服务器端 MCP（全局授权的 + 自己私有的）。
pub async fn user_server_records(st: &St, user_id: &str) -> ApiResult<Vec<McpRecord>> {
    let all = load(st, "scope IN ('global', 'user') AND ?1 = ?1", String::new()).await?;
    Ok(all
        .into_iter()
        .filter(|r| match r.scope.as_str() {
            "global" => r.all_users || r.users.iter().any(|u| u == user_id),
            _ => r.owner_id.as_deref() == Some(user_id),
        })
        .collect())
}

pub(crate) fn validate(c: &mut McpServerInput, http_only: bool) -> ApiResult<()> {
    c.name = c.name.trim().to_string();
    ensure(!c.name.is_empty() && c.name.chars().count() <= 40, "名字不能为空，最长 40 个字")?;
    if http_only {
        ensure(c.transport == McpTransport::Http, "个人 MCP 只能用 HTTP 方式")?;
    }
    match c.transport {
        McpTransport::Stdio => ensure(!c.command.trim().is_empty(), "请填写命令")?,
        McpTransport::Http => ensure(c.url.starts_with("http://") || c.url.starts_with("https://"), "URL 要以 http:// 或 https:// 开头")?,
    }
    c.env.retain(|kv| !kv.key.trim().is_empty());
    c.headers.retain(|kv| !kv.key.trim().is_empty());
    Ok(())
}

/// 用户私有 MCP 不许指向回环、内网、链路本地地址（防止借服务器访问内网）。
pub async fn check_public_url(url: &str) -> ApiResult<()> {
    let u = url::Url::parse(url).map_err(|_| ApiErr::invalid("URL 格式不对"))?;
    let host = u.host_str().ok_or_else(|| ApiErr::invalid("URL 格式不对"))?.to_string();
    let port = u.port_or_known_default().unwrap_or(443);
    let addrs: Vec<IpAddr> = tokio::net::lookup_host((host.trim_matches(|c| c == '[' || c == ']'), port)).await.map_err(|_| ApiErr::invalid("解析不到这个域名"))?.map(|a| a.ip()).collect();
    ensure(!addrs.is_empty(), "解析不到这个域名")?;
    for ip in addrs {
        let bad = match ip {
            IpAddr::V4(v) => v.is_loopback() || v.is_private() || v.is_link_local() || v.is_unspecified() || v.is_broadcast() || v.octets()[0] == 100 && (v.octets()[1] & 0xC0) == 64,
            IpAddr::V6(v) => v.is_loopback() || v.is_unspecified() || (v.segments()[0] & 0xfe00) == 0xfc00 || (v.segments()[0] & 0xffc0) == 0xfe80 || v.to_ipv4_mapped().map(|m| m.is_private() || m.is_loopback()).unwrap_or(false),
        };
        ensure(!bad, "个人 MCP 不能指向内网或本机地址")?;
    }
    Ok(())
}

pub struct NewMcp {
    pub scope: &'static str,
    pub worker_id: Option<String>,
    pub owner_id: Option<String>,
    pub all_users: bool,
    pub users: Vec<String>,
}

pub async fn create(st: &St, n: NewMcp, mut c: McpServerInput) -> ApiResult<String> {
    validate(&mut c, n.scope == "user")?;
    if n.scope == "user" {
        check_public_url(&c.url).await?;
    }
    let id = new_id();
    save(st, &id, Some(&n), &c).await?;
    after_change(st, n.scope, n.worker_id.as_deref()).await;
    Ok(id)
}

/// 更新；值仍是遮蔽形式的字段保持原值。`grants` 为全局 MCP 的授权（None 表示不改）。
pub async fn update(st: &St, old: &McpRecord, mut c: McpServerInput, grants: Option<(bool, Vec<String>)>) -> ApiResult<()> {
    for kv in c.env.iter_mut() {
        if kv.value.ends_with("••••") {
            if let Some(o) = old.config.env.iter().find(|o| o.key == kv.key) {
                kv.value = o.value.clone();
            }
        }
    }
    for kv in c.headers.iter_mut() {
        if kv.value.ends_with("••••") {
            if let Some(o) = old.config.headers.iter().find(|o| o.key == kv.key) {
                kv.value = o.value.clone();
            }
        }
    }
    validate(&mut c, old.scope == "user")?;
    if old.scope == "user" {
        check_public_url(&c.url).await?;
    }
    save(st, &old.id, None, &c).await?;
    if let Some((all, users)) = grants {
        let id = old.id.clone();
        st.db
            .call(move |cn| {
                cn.execute("UPDATE mcp_servers SET all_users = ?1 WHERE id = ?2", params![all as i64, id])?;
                cn.execute("DELETE FROM mcp_users WHERE mcp_id = ?1", params![id])?;
                for u in users {
                    cn.execute("INSERT OR IGNORE INTO mcp_users(mcp_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![id, u])?;
                }
                Ok(())
            })
            .await?;
    }
    after_change(st, if old.scope == "worker" { "worker" } else { "server" }, old.worker_id.as_deref()).await;
    Ok(())
}

async fn save(st: &St, id: &str, new: Option<&NewMcp>, c: &McpServerInput) -> ApiResult<()> {
    let enc = st.keys.seal(&format!("mcp_servers:{id}"), serde_json::to_string(c).map_err(ApiErr::internal)?.as_bytes());
    let (id2, name, now) = (id.to_string(), c.name.clone(), now_ms());
    let ins = new.map(|n| (n.scope.to_string(), n.worker_id.clone(), n.owner_id.clone(), n.all_users, n.users.clone()));
    st.db
        .call(move |cn| {
            match ins {
                Some((scope, w, o, all, users)) => {
                    cn.execute(
                        "INSERT INTO mcp_servers(id, scope, worker_id, owner_id, all_users, name, config_enc, created_at, updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?8)",
                        params![id2, scope, w, o, all as i64, name, enc, now],
                    )?;
                    for u in users {
                        cn.execute("INSERT OR IGNORE INTO mcp_users(mcp_id, user_id) SELECT ?1, id FROM users WHERE id = ?2", params![id2, u])?;
                    }
                }
                None => {
                    cn.execute("UPDATE mcp_servers SET name = ?1, config_enc = ?2, updated_at = ?3 WHERE id = ?4", params![name, enc, now, id2])?;
                }
            }
            Ok(())
        })
        .await?;
    Ok(())
}

pub async fn delete(st: &St, rec: &McpRecord) -> ApiResult<()> {
    let id = rec.id.clone();
    st.db.call(move |c| c.execute("DELETE FROM mcp_servers WHERE id = ?1", params![id])).await?;
    after_change(st, if rec.scope == "worker" { "worker" } else { "server" }, rec.worker_id.as_deref()).await;
    Ok(())
}

async fn after_change(st: &St, scope: &str, worker_id: Option<&str>) {
    if scope == "worker" {
        if let Some(w) = worker_id {
            push_worker(st, w).await;
            crate::workers::broadcast_worker(st, w).await;
        }
    } else {
        reload_server(st).await;
    }
}

/// 把 worker 的 MCP 配置下发给它。
pub async fn push_worker(st: &St, worker_id: &str) {
    if let Ok(recs) = worker_records(st, worker_id).await {
        let servers = recs.into_iter().map(|r| McpServerFull { id: r.id, config: r.config }).collect();
        st.send_worker(worker_id, ServerToWorker::McpConfig { servers });
    }
}

/// 服务器端（全局 + 私有）MCP 重新应用到连接管理器。
pub async fn reload_server(st: &St) {
    match load(st, "scope IN ('global', 'user') AND ?1 = ?1", String::new()).await {
        Ok(recs) => st.mcp.apply(recs.into_iter().map(|r| (r.id, r.config)).collect()),
        Err(e) => tracing::warn!("读服务器 MCP 配置失败：{}", e.message),
    }
}

/// 给客户端看的状态。
pub fn status_of(st: &St, rec: &McpRecord) -> McpStatus {
    if !rec.config.enabled {
        return McpStatus { state: "disabled".into(), ..Default::default() };
    }
    let tools_out = |tools: Vec<McpToolInfo>| tools.into_iter().map(|t| McpToolInfo { name: t.name, description: t.description, input_schema: None }).collect();
    match rec.scope.as_str() {
        "worker" => {
            let w = rec.worker_id.clone().unwrap_or_default();
            if !st.worker_online(&w) {
                return McpStatus { state: "offline".into(), ..Default::default() };
            }
            match worker_status(st, &w, &rec.id) {
                Some(s) => McpStatus { state: s.state, error: s.error, tools: tools_out(s.tools) },
                None => McpStatus { state: "connecting".into(), ..Default::default() },
            }
        }
        _ => match st.mcp.state(&rec.id) {
            Some(s) => McpStatus { state: s.state, error: s.error, tools: s.tools.into_iter().map(|t| McpToolInfo { name: t.name, description: t.description, input_schema: None }).collect() },
            None => McpStatus { state: "connecting".into(), ..Default::default() },
        },
    }
}

pub fn to_api(st: &St, rec: &McpRecord) -> McpServer {
    McpServer { id: rec.id.clone(), scope: rec.scope.clone(), worker_id: rec.worker_id.clone(), config: masked(rec.config.clone()), status: status_of(st, rec) }
}

pub fn worker_status(st: &St, worker_id: &str, mcp_id: &str) -> Option<McpStatusItem> {
    st.worker_mcp.read().get(worker_id).and_then(|m| m.get(mcp_id)).cloned()
}

/// 用户能不能改这台 worker 的 MCP。
pub async fn worker_mcp_owned(st: &St, worker_id: &str, mcp_id: &str) -> ApiResult<McpRecord> {
    let r = load_one(st, mcp_id).await?.ok_or_else(|| ApiErr::not_found("MCP 服务器"))?;
    if r.scope != "worker" || r.worker_id.as_deref() != Some(worker_id) {
        return Err(ApiErr::not_found("MCP 服务器"));
    }
    Ok(r)
}

pub async fn name_taken(st: &St, scope: &str, worker_id: Option<&str>, owner: Option<&str>, name: &str, except: &str) -> ApiResult<bool> {
    let (s, w, o, n, e) = (scope.to_string(), worker_id.map(|x| x.to_string()), owner.map(|x| x.to_string()), name.trim().to_string(), except.to_string());
    let r: Option<i64> = st
        .db
        .call(move |c| {
            c.query_row(
                "SELECT 1 FROM mcp_servers WHERE scope = ?1 AND IFNULL(worker_id, '') = IFNULL(?2, '') AND IFNULL(owner_id, '') = IFNULL(?3, '') AND name = ?4 AND id <> ?5",
                params![s, w, o, n, e],
                |r| r.get(0),
            )
            .optional()
        })
        .await?;
    Ok(r.is_some())
}
