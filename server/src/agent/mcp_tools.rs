//! 在聊天里管理 worker 上的 MCP（docs/spec.md 5.5）：用户在电脑上启动了提供 MCP 的程序后，
//! 让 AI 把它加进那台 worker 的 MCP 列表，和在后台「编辑 MCP」是同一份配置。
//! 定时任务自己的执行里没有这些工具。

use super::task_tools::confirm_card;
use super::tools::{resolve_worker, ExecCtx, Outcome, Registry};
use crate::mcp::{self, McpRecord};
use limon_proto::api::*;
use serde_json::{json, Value};
use std::time::Duration;

pub fn handles(name: &str) -> bool {
    matches!(name, "worker_mcp_list" | "worker_mcp_add" | "worker_mcp_update" | "worker_mcp_delete")
}

fn kv_schema(desc: &str) -> Value {
    json!({"type": "object", "description": desc, "additionalProperties": {"type": "string"}})
}

fn config_props() -> serde_json::Map<String, Value> {
    let v = json!({
        "name": {"type": "string", "description": "在列表里显示的名字，最长 40 字，同一台电脑上不能重名"},
        "transport": {"type": "string", "enum": ["http", "stdio"], "description": "http：程序已经在监听一个地址（Streamable HTTP，也兼容老的 SSE）；stdio：由 worker 启动一个命令，通过标准输入输出通信"},
        "url": {"type": "string", "description": "transport = http 时的地址，如 http://127.0.0.1:8080/mcp。由那台电脑自己去连，所以写 127.0.0.1 / localhost 指的是那台电脑本机"},
        "headers": kv_schema("transport = http 时要带的请求头，如 {\"Authorization\": \"Bearer …\"}"),
        "command": {"type": "string", "description": "transport = stdio 时要执行的程序，如 npx、uvx、/usr/local/bin/xxx-mcp"},
        "args": {"type": "array", "items": {"type": "string"}, "description": "transport = stdio 时的参数，一个参数一项"},
        "env": kv_schema("transport = stdio 时的环境变量"),
        "cwd": {"type": "string", "description": "transport = stdio 时的工作目录，可不填"},
        "trusted": {"type": "boolean", "description": "信任这个插件、调用时不弹确认。只有用户明确这样要求时才填 true，默认 false"},
        "enabled": {"type": "boolean", "description": "启用，默认 true；false 就是停用但保留配置"}
    });
    v.as_object().cloned().unwrap_or_default()
}

pub fn defs(manage: bool, worker_labels: &[String]) -> Vec<(&'static str, &'static str, Value)> {
    if !manage || worker_labels.is_empty() {
        return Vec::new();
    }
    let worker = json!({"type": "string", "enum": worker_labels, "description": "哪台电脑（worker）"});
    let mcp = json!({"type": "string", "description": "这台电脑上 MCP 的名字或 id（用 worker_mcp_list 查）"});
    let mut add = config_props();
    add.insert("worker".into(), worker.clone());
    let mut upd = config_props();
    upd.insert("worker".into(), worker.clone());
    upd.insert("mcp".into(), mcp.clone());
    vec![
        (
            "worker_mcp_list",
            "列出电脑上已经配置的 MCP：名字、id、方式、地址或命令、状态（已连上 / 连接中 / 出错 / 停用 / 电脑离线）、提供的工具。不填 worker 就列出全部电脑的。",
            json!({"type": "object", "properties": {"worker": worker}}),
        ),
        (
            "worker_mcp_add",
            "把用户在某台电脑上启动的、提供 MCP 服务的程序加进那台电脑的 MCP 列表（和后台「Worker → MCP → 添加」是同一份配置）。地址或命令不清楚时，先问用户，或用 run_command / read_file 在那台电脑上查（进程、监听端口、程序的配置和日志），不要猜。调用后弹卡片给用户确认，确认了才添加；添加后会等它连上，返回提供的工具，这一轮接下来就能直接调用。",
            json!({"type": "object", "properties": add, "required": ["worker", "name", "transport"]}),
        ),
        (
            "worker_mcp_update",
            "修改电脑上已有的 MCP：只传要改的字段（改地址、命令、参数、请求头、环境变量、停用或启用）。headers / env 传了就整组替换。调用后弹卡片确认。",
            json!({"type": "object", "properties": upd, "required": ["worker", "mcp"]}),
        ),
        (
            "worker_mcp_delete",
            "从电脑的 MCP 列表里删掉一个 MCP（只删配置，不会动那台电脑上的程序）。调用后弹卡片确认。",
            json!({"type": "object", "properties": {"worker": worker, "mcp": mcp}, "required": ["worker", "mcp"]}),
        ),
    ]
}

pub fn title(name: &str) -> Option<&'static str> {
    Some(match name {
        "worker_mcp_list" => "列出电脑上的 MCP",
        "worker_mcp_add" => "添加电脑上的 MCP",
        "worker_mcp_update" => "修改电脑上的 MCP",
        "worker_mcp_delete" => "删除电脑上的 MCP",
        _ => return None,
    })
}

pub fn summarize(name: &str, args: &Value) -> String {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let target = match name {
        "worker_mcp_add" => g("name"),
        "worker_mcp_list" => String::new(),
        _ => g("mcp"),
    };
    [g("worker"), target].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · ")
}

pub async fn execute(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, name: &str, args: &Value) -> Outcome {
    match run(ctx, reg, referenced, name, args).await {
        Ok(o) => o,
        Err(e) => Outcome::err(e),
    }
}

fn s(args: &Value, k: &str) -> Option<String> {
    args.get(k).and_then(|v| v.as_str()).map(|x| x.trim().to_string())
}

fn kv(args: &Value, k: &str) -> Result<Option<Vec<KeyValue>>, String> {
    match args.get(k) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Object(m)) => Ok(Some(
            m.iter().map(|(key, v)| KeyValue { key: key.trim().to_string(), value: v.as_str().map(|x| x.to_string()).unwrap_or_else(|| v.to_string()) }).collect(),
        )),
        Some(Value::Array(a)) => Ok(Some(
            a.iter()
                .filter_map(|x| Some(KeyValue { key: x.get("key")?.as_str()?.trim().to_string(), value: x.get("value").and_then(|v| v.as_str()).unwrap_or("").to_string() }))
                .collect(),
        )),
        _ => Err(format!("{k} 要写成对象，如 {{\"名字\": \"值\"}}")),
    }
}

/// 把参数套到配置上（新建时 base 是默认值）。
fn apply(base: &mut McpServerInput, args: &Value) -> Result<(), String> {
    if let Some(v) = s(args, "name") {
        base.name = v;
    }
    if let Some(v) = s(args, "transport") {
        base.transport = match v.as_str() {
            "http" | "sse" | "streamable_http" => McpTransport::Http,
            "stdio" => McpTransport::Stdio,
            _ => return Err("transport 只能是 http 或 stdio".into()),
        };
    }
    if let Some(v) = s(args, "url") {
        base.url = v;
    }
    if let Some(v) = s(args, "command") {
        base.command = v;
    }
    if let Some(v) = s(args, "cwd") {
        base.cwd = v;
    }
    if let Some(a) = args.get("args") {
        base.args = match a {
            Value::Array(list) => list.iter().map(|x| x.as_str().map(|s| s.to_string()).unwrap_or_else(|| x.to_string())).collect(),
            Value::String(one) if !one.trim().is_empty() => one.split_whitespace().map(|x| x.to_string()).collect(),
            _ => Vec::new(),
        };
    }
    if let Some(v) = kv(args, "env")? {
        base.env = v;
    }
    if let Some(v) = kv(args, "headers")? {
        base.headers = v;
    }
    if let Some(v) = args.get("trusted").and_then(|v| v.as_bool()) {
        base.trusted = v;
    }
    if let Some(v) = args.get("enabled").and_then(|v| v.as_bool()) {
        base.enabled = v;
    }
    // 只保留当前方式用得到的字段，卡片上不显示无关的旧值
    match base.transport {
        McpTransport::Http => {
            base.command.clear();
            base.args.clear();
            base.env.clear();
            base.cwd.clear();
        }
        McpTransport::Stdio => {
            base.url.clear();
            base.headers.clear();
        }
    }
    Ok(())
}

fn keys_text(v: &[KeyValue]) -> String {
    if v.is_empty() {
        return "（无）".into();
    }
    v.iter().map(|kv| format!("{}={}", kv.key, mask(&kv.value))).collect::<Vec<_>>().join("，")
}

fn mask(v: &str) -> String {
    if v.is_empty() {
        return String::new();
    }
    let head: String = v.chars().take(4).collect();
    format!("{head}••••")
}

fn shell_join(cmd: &str, args: &[String]) -> String {
    let mut out = vec![cmd.to_string()];
    for a in args {
        if a.is_empty() || a.contains(char::is_whitespace) || a.contains('"') {
            out.push(format!("\"{}\"", a.replace('"', "\\\"")));
        } else {
            out.push(a.clone());
        }
    }
    out.join(" ")
}

fn detail_rows(worker: &str, c: &McpServerInput) -> Vec<(&'static str, String)> {
    let mut v = vec![("电脑", worker.to_string()), ("名字", c.name.clone())];
    match c.transport {
        McpTransport::Http => {
            v.push(("方式", "HTTP（连接已经在运行的服务）".into()));
            v.push(("地址", c.url.clone()));
            v.push(("请求头", keys_text(&c.headers)));
        }
        McpTransport::Stdio => {
            v.push(("方式", "stdio（由这台电脑启动命令）".into()));
            v.push(("命令", shell_join(&c.command, &c.args)));
            v.push(("环境变量", keys_text(&c.env)));
            v.push(("工作目录", if c.cwd.is_empty() { "（默认）".into() } else { c.cwd.clone() }));
        }
    }
    v.push(("调用时", if c.trusted { "信任，不用确认".into() } else { "按会话档位决定是否确认".into() }));
    v.push(("状态", if c.enabled { "启用".into() } else { "停用".into() }));
    v
}

fn state_text(st: &McpStatus) -> String {
    match st.state.as_str() {
        "connected" => format!("已连上，{} 个工具", st.tools.len()),
        "connecting" => "连接中".into(),
        "error" => format!("出错：{}", st.error),
        "disabled" => "已停用".into(),
        "offline" => "电脑离线".into(),
        o => o.to_string(),
    }
}

fn worker_label(reg: &Registry, id: &str) -> String {
    reg.labels.get(id).cloned().unwrap_or_else(|| id.to_string())
}

/// 不改动会话引用，只找到这台电脑（列出 MCP 时用）。
fn lookup_worker(reg: &Registry, label: &str) -> Result<WorkerInfo, String> {
    reg.workers
        .get(label)
        .or_else(|| reg.workers.values().find(|w| w.id == label || w.name.eq_ignore_ascii_case(label)))
        .cloned()
        .ok_or_else(|| format!("没有叫「{label}」的电脑，用 list_workers 看看"))
}

async fn find_mcp(ctx: &ExecCtx<'_>, worker_id: &str, key: &str) -> Result<McpRecord, String> {
    let key = key.trim();
    let recs = mcp::worker_records(ctx.st, worker_id).await.map_err(|e| e.message)?;
    recs.into_iter().find(|r| r.id == key || r.config.name == key).ok_or_else(|| format!("这台电脑上没有叫「{key}」的 MCP，用 worker_mcp_list 看看"))
}

fn check_writable(ctx: &ExecCtx<'_>, w: &WorkerInfo) -> Result<(), String> {
    if ctx.permission.min(w.max_permission) == Permission::Readonly {
        return Err("当前是只读档位，不能改电脑上的 MCP 配置".into());
    }
    Ok(())
}

/// 等 worker 回报连接结果（最多 30 秒）。先等一会儿，免得读到修改前的旧状态。
async fn wait_ready(ctx: &ExecCtx<'_>, mcp_id: &str) -> McpStatus {
    let mut last = McpStatus { state: "connecting".into(), ..Default::default() };
    for _ in 0..60 {
        tokio::time::sleep(Duration::from_millis(500)).await;
        if ctx.cancel.is_cancelled() {
            break;
        }
        if let Ok(Some(r)) = mcp::load_one(ctx.st, mcp_id).await {
            last = mcp::status_of(ctx.st, &r);
            if last.state != "connecting" {
                return last;
            }
        }
    }
    last
}

fn result_text(status: &McpStatus, label: &str, name: &str) -> String {
    match status.state.as_str() {
        "connected" => {
            let tools: Vec<String> = status.tools.iter().map(|t| if t.description.is_empty() { t.name.clone() } else { format!("{}：{}", t.name, t.description.chars().take(80).collect::<String>()) }).collect();
            format!(
                "已连上「{name}」（{label}），提供 {} 个工具：\n- {}\n下一步起就能直接调用（名字以 wmcp__ 开头）。要在定时任务里用，task_create 的 workers 带上「{label}」。",
                tools.len(),
                if tools.is_empty() { "（没有工具）".into() } else { tools.join("\n- ") }
            )
        }
        "error" => format!("配置已保存，但「{name}」连不上：{}。检查程序是否在运行、地址或命令是否正确，改好后用 worker_mcp_update 更新（worker 每 60 秒也会自动重试）。", status.error),
        "disabled" => format!("已保存「{name}」，现在是停用状态。"),
        "offline" => format!("已保存「{name}」，但 {label} 现在离线，上线后会自动连接。"),
        _ => format!("已保存「{name}」，30 秒内还没连上（可能程序启动慢）。稍后用 worker_mcp_list 看状态。"),
    }
}

async fn run(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, name: &str, args: &Value) -> Result<Outcome, String> {
    let st = ctx.st;
    match name {
        "worker_mcp_list" => {
            let workers: Vec<WorkerInfo> = match s(args, "worker").filter(|x| !x.is_empty()) {
                Some(l) => vec![lookup_worker(reg, &l)?],
                None => reg.workers.values().cloned().collect(),
            };
            let mut out = String::new();
            for w in workers {
                let label = worker_label(reg, &w.id);
                let recs = mcp::worker_records(st, &w.id).await.map_err(|e| e.message)?;
                out.push_str(&format!("## {label}（{}）\n", if st.worker_online(&w.id) { "在线" } else { "离线" }));
                if recs.is_empty() {
                    out.push_str("（没有配置 MCP）\n");
                }
                for r in &recs {
                    let status = mcp::status_of(st, r);
                    let target = match r.config.transport {
                        McpTransport::Http => format!("HTTP {}", r.config.url),
                        McpTransport::Stdio => format!("stdio {}", shell_join(&r.config.command, &r.config.args)),
                    };
                    out.push_str(&format!("- {}（id {}）：{target}，{}", r.config.name, r.id, state_text(&status)));
                    if !status.tools.is_empty() {
                        out.push_str(&format!("；工具：{}", status.tools.iter().map(|t| t.name.as_str()).collect::<Vec<_>>().join("、")));
                    }
                    out.push('\n');
                }
            }
            Ok(Outcome::ok(if out.is_empty() { "没有可用的电脑".into() } else { out }))
        }
        "worker_mcp_add" => {
            let w = resolve_worker(ctx, reg, &s(args, "worker").unwrap_or_default(), referenced).await?;
            check_writable(ctx, &w)?;
            let label = worker_label(reg, &w.id);
            let mut c = McpServerInput { enabled: true, ..Default::default() };
            if args.get("transport").is_none() {
                return Err("缺少 transport（http 或 stdio）".into());
            }
            apply(&mut c, args)?;
            mcp::validate(&mut c, false).map_err(|e| e.message)?;
            if mcp::name_taken(st, "worker", Some(&w.id), None, &c.name, "").await.map_err(|e| e.message)? {
                return Err(format!("{label} 上已经有叫「{}」的 MCP。换个名字，或用 worker_mcp_update 改原来那个", c.name));
            }
            let details = detail_rows(&label, &c).into_iter().map(|(k, v)| ConfirmDetail { label: k.into(), value: v, old: None }).collect();
            confirm_card(ctx, "mcp", "MCP", format!("给 {label} 添加 MCP「{}」", c.name), details).await?;
            let mid = mcp::create(st, mcp::NewMcp { scope: "worker", worker_id: Some(w.id.clone()), owner_id: None, all_users: true, users: vec![] }, c.clone()).await.map_err(|e| e.message)?;
            crate::audit::log(st, ctx.username, "worker_mcp_add", &w.id, &mid, "AI 在对话里添加".into()).await;
            let status = wait_ready(ctx, &mid).await;
            let ok = status.state != "error";
            Ok(Outcome {
                ok: true,
                text: format!("id {mid}。{}", result_text(&status, &label, &c.name)),
                worker_id: Some(w.id.clone()),
                notice: Some(if ok { format!("已添加 MCP：{label} · {}", c.name) } else { format!("已添加 MCP：{label} · {}（还没连上）", c.name) }),
                ..Default::default()
            })
        }
        "worker_mcp_update" => {
            let w = resolve_worker(ctx, reg, &s(args, "worker").unwrap_or_default(), referenced).await?;
            check_writable(ctx, &w)?;
            let label = worker_label(reg, &w.id);
            let old = find_mcp(ctx, &w.id, &s(args, "mcp").unwrap_or_default()).await?;
            let mut c = old.config.clone();
            apply(&mut c, args)?;
            mcp::validate(&mut c, false).map_err(|e| e.message)?;
            if c.name != old.config.name && mcp::name_taken(st, "worker", Some(&w.id), None, &c.name, &old.id).await.map_err(|e| e.message)? {
                return Err(format!("{label} 上已经有叫「{}」的 MCP", c.name));
            }
            let before = detail_rows(&label, &old.config);
            let after = detail_rows(&label, &c);
            let mut details = Vec::new();
            let mut changed = false;
            for (k, new) in &after {
                let old_v = before.iter().find(|(bk, _)| bk == k).map(|(_, v)| v.clone());
                if old_v.as_deref() != Some(new.as_str()) {
                    changed = true;
                    details.push(ConfirmDetail { label: (*k).into(), value: new.clone(), old: Some(old_v.unwrap_or_default()) });
                } else if *k == "电脑" || *k == "名字" {
                    details.push(ConfirmDetail { label: (*k).into(), value: new.clone(), old: None });
                }
            }
            // env / headers 的值被遮蔽，只换了值时上面比不出来
            if !changed && serde_json::to_string(&c).ok() != serde_json::to_string(&old.config).ok() {
                changed = true;
                details.push(ConfirmDetail { label: "密钥类的值".into(), value: "已更换".into(), old: None });
            }
            if !changed {
                return Ok(Outcome::ok("没有要改的地方"));
            }
            confirm_card(ctx, "mcp", "MCP", format!("修改 {label} 上的 MCP「{}」", old.config.name), details).await?;
            mcp::update(st, &old, c.clone(), None).await.map_err(|e| e.message)?;
            crate::audit::log(st, ctx.username, "worker_mcp_update", &w.id, &old.id, "AI 在对话里修改".into()).await;
            let status = wait_ready(ctx, &old.id).await;
            Ok(Outcome { ok: true, text: result_text(&status, &label, &c.name), worker_id: Some(w.id.clone()), notice: Some(format!("已修改 MCP：{label} · {}", c.name)), ..Default::default() })
        }
        "worker_mcp_delete" => {
            let w = lookup_worker(reg, &s(args, "worker").unwrap_or_default())?;
            check_writable(ctx, &w)?;
            let label = worker_label(reg, &w.id);
            let old = find_mcp(ctx, &w.id, &s(args, "mcp").unwrap_or_default()).await?;
            let details = detail_rows(&label, &old.config).into_iter().map(|(k, v)| ConfirmDetail { label: k.into(), value: v, old: None }).collect();
            confirm_card(ctx, "mcp", "MCP", format!("删除 {label} 上的 MCP「{}」", old.config.name), details).await?;
            mcp::delete(st, &old).await.map_err(|e| e.message)?;
            crate::audit::log(st, ctx.username, "worker_mcp_delete", &w.id, &old.id, "AI 在对话里删除".into()).await;
            Ok(Outcome { ok: true, text: format!("已从 {label} 删掉「{}」", old.config.name), worker_id: Some(w.id), notice: Some(format!("已删除 MCP：{label} · {}", old.config.name)), ..Default::default() })
        }
        _ => Err("未知工具".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_sets() {
        let names: Vec<&str> = defs(true, &["家里 Mac".into()]).iter().map(|d| d.0).collect();
        assert_eq!(names, ["worker_mcp_list", "worker_mcp_add", "worker_mcp_update", "worker_mcp_delete"]);
        assert!(defs(false, &["家里 Mac".into()]).is_empty());
        assert!(defs(true, &[]).is_empty());
    }

    #[test]
    fn apply_http_and_stdio() {
        let mut c = McpServerInput { enabled: true, ..Default::default() };
        apply(&mut c, &json!({"name": "影视库", "transport": "http", "url": "http://127.0.0.1:9000/mcp", "headers": {"Authorization": "Bearer abcdef"}})).unwrap();
        assert_eq!(c.transport, McpTransport::Http);
        assert_eq!(c.headers[0].key, "Authorization");
        let rows = detail_rows("Mac", &c);
        assert!(rows.iter().any(|(k, v)| *k == "请求头" && v.contains("Bear••••") && !v.contains("abcdef")));

        apply(&mut c, &json!({"transport": "stdio", "command": "npx", "args": ["-y", "pan mcp"], "env": {"TOKEN": "x"}})).unwrap();
        assert_eq!(c.transport, McpTransport::Stdio);
        assert!(c.url.is_empty() && c.headers.is_empty());
        assert_eq!(shell_join(&c.command, &c.args), "npx -y \"pan mcp\"");
        assert!(apply(&mut c, &json!({"transport": "ws"})).is_err());
    }
}
