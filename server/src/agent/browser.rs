//! 内置浏览器工具（docs/browser.md）：模型调用 browser_* 工具时，服务器把这一步发给
//! 会话最后发消息的那台设备，在它的 Limon 内置浏览器里执行，等结果回来。

use super::tools::{ExecCtx, Outcome};
use crate::db::{params, OptionalExtension};
use crate::state::{new_id, St};
use limon_proto::api::{ConfirmInfo, Permission, ServerWs};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::Duration;

/// 模型看到的工具名前缀。
pub const PREFIX: &str = "browser_";

/// (不带前缀的名字, 中文标题, 是否会改动页面)
pub const TOOLS: &[(&str, &str, bool)] = &[
    ("navigate", "浏览器打开网页", false),
    ("tabs", "浏览器标签页", false),
    ("snapshot", "查看网页", false),
    ("find", "在网页里查找", false),
    ("get_text", "读取网页文字", false),
    ("screenshot", "网页截图", false),
    ("click", "点击网页", true),
    ("type", "在网页输入", true),
    ("fill_form", "填写表单", true),
    ("select", "网页下拉选择", true),
    ("press_key", "网页按键", true),
    ("scroll", "滚动网页", false),
    ("hover", "鼠标悬停", false),
    ("wait_for", "等待网页", false),
    ("evaluate", "在网页执行脚本", true),
    ("console", "网页控制台", false),
    ("dialog", "处理网页弹窗", true),
    ("fill_secret", "请用户填写登录信息", true),
];

/// 工具参数里表示 control 设备本机浏览器的 worker 值。
pub const LOCAL: &str = "本机";

pub fn title(tool: &str) -> Option<&'static str> {
    TOOLS.iter().find(|(n, _, _)| *n == tool).map(|(_, t, _)| *t)
}

fn is_write(tool: &str) -> bool {
    TOOLS.iter().any(|(n, _, w)| *n == tool && *w)
}

/// 工具定义：(名字, 说明, 参数)。`local`：本机（control 设备）浏览器可用；`workers`：可用浏览器的 worker 标签。
pub fn defs(local: bool, workers: &[String]) -> Vec<(String, &'static str, Value)> {
    let mut v = base_defs();
    if !workers.is_empty() {
        let mut choices: Vec<String> = Vec::new();
        if local {
            choices.push(LOCAL.to_string());
        }
        choices.extend(workers.iter().cloned());
        let desc = if local { format!("在哪个浏览器里操作：「{LOCAL}」是用户手上这台设备的内置浏览器，其余是那台电脑（worker）上的浏览器；不填就是{LOCAL}") } else { "在哪台电脑（worker）的浏览器里操作".to_string() };
        for (_, _, p) in v.iter_mut() {
            if let Some(props) = p.get_mut("properties").and_then(|x| x.as_object_mut()) {
                props.insert("worker".into(), json!({"type":"string","enum": choices, "description": desc}));
            }
            if !local {
                let mut req = p.get("required").and_then(|r| r.as_array()).cloned().unwrap_or_default();
                req.insert(0, json!("worker"));
                p["required"] = json!(req);
            }
        }
        v.push((
            format!("{PREFIX}fill_secret"),
            "worker 浏览器的页面要账号密码、验证码、短信码时调用：在用户那边弹出填写卡片，用户选保存过的账号或现填，内容直接填进这些输入框，你看不到。fields 按页面上的顺序列出要填的框（kind：username 用户名 / password 密码 / code 验证码或短信码 / text 其他）。填完通常还要点登录按钮。",
            json!({"type":"object","properties":{
                "worker":{"type":"string","enum": workers},
                "fields":{"type":"array","items":{"type":"object","properties":{
                    "ref":{"type":"string","description":"输入框编号"},
                    "kind":{"type":"string","enum":["username","password","code","text"]},
                    "label":{"type":"string","description":"给用户看的名字，如「管理员密码」"}
                },"required":["ref","kind"]}},
                "summary":{"type":"string","description":"一句话说明要填什么，如「登录路由器管理页面」"}
            },"required":["worker","fields","summary"]}),
        ));
    } else if !local {
        return vec![];
    }
    v
}

fn base_defs() -> Vec<(String, &'static str, Value)> {
    let summary = json!({"type":"string","description":"一句话说明这一步要做什么（显示给用户）"});
    let reff = json!({"type":"string","description":"元素编号，来自最近一次快照，如 e12"});
    let v = vec![
        ("navigate", "在内置浏览器里打开网址（会显示给用户看）。也可以 back / forward / reload。第一次访问某个网站时用户要先授权。返回页面的可交互快照。", json!({"type":"object","properties":{
            "url":{"type":"string","description":"http:// 或 https:// 网址；或 back、forward、reload"},
            "new_tab":{"type":"boolean","description":"在新标签页打开"}
        },"required":["url"]})),
        ("tabs", "管理标签页：list 列出、new 新建、select 切换、close 关闭。", json!({"type":"object","properties":{
            "action":{"type":"string","enum":["list","new","select","close"]},
            "tab":{"type":"integer","description":"标签页编号（select / close）"},
            "url":{"type":"string","description":"new 时打开的网址"}
        },"required":["action"]})),
        ("snapshot", "获取当前页面的结构快照：标题、链接、按钮、输入框等，每个可操作元素带编号 [ref=eN]，后续操作都用编号。full=true 时连正文文字一起列出。页面变化后旧编号可能失效，要重新快照。", json!({"type":"object","properties":{
            "full":{"type":"boolean","description":"同时列出正文文字"},
            "ref":{"type":"string","description":"只看这个元素内部"}
        }})),
        ("find", "按文字在当前页面里查找元素（按钮名、链接文字、输入框提示等），返回带编号的匹配项。页面很长、快照里找不到时用。", json!({"type":"object","properties":{"query":{"type":"string"}},"required":["query"]})),
        ("get_text", "读取当前页面（或某个元素）的纯文本，每次最多 2 万字，用 start 继续读。读文章、表格内容用它。", json!({"type":"object","properties":{"ref":reff,"start":{"type":"integer"}}})),
        ("screenshot", "截取浏览器当前可见区域（或某个元素）的图片。快照看不懂布局、需要看图片 / 图表 / 验证码位置时用。", json!({"type":"object","properties":{"ref":reff}})),
        ("click", "点击元素。优先用 ref；实在没有编号时用截图上的像素坐标 x、y。", json!({"type":"object","properties":{
            "ref":reff,"x":{"type":"number"},"y":{"type":"number"},
            "double":{"type":"boolean","description":"双击"},
            "button":{"type":"string","enum":["left","right"]},
            "summary":summary
        },"required":["summary"]})),
        ("type", "在输入框里输入文字（默认先清空）。不能输入密码、验证码、银行卡号，这些请用户自己填。submit=true 时输入后按回车提交。", json!({"type":"object","properties":{
            "ref":reff,"text":{"type":"string"},
            "clear":{"type":"boolean","description":"先清空，默认 true"},
            "submit":{"type":"boolean","description":"输入后按回车"},
            "summary":summary
        },"required":["ref","text","summary"]})),
        ("fill_form", "一次填写多个表单项：文本框填文字，下拉框填选项文字，勾选框 / 单选填 true 或 false。", json!({"type":"object","properties":{
            "fields":{"type":"array","items":{"type":"object","properties":{"ref":{"type":"string"},"value":{}},"required":["ref","value"]}},
            "summary":summary
        },"required":["fields","summary"]})),
        ("select", "在原生下拉框里选择选项（按选项文字或值）。自定义下拉请用 click 点开再点选项。", json!({"type":"object","properties":{
            "ref":reff,"values":{"type":"array","items":{"type":"string"}},"summary":summary
        },"required":["ref","values","summary"]})),
        ("press_key", "按键：Enter、Escape、Tab、ArrowDown、PageDown、Backspace，或组合键如 Control+A。有 ref 时先聚焦那个元素。", json!({"type":"object","properties":{
            "key":{"type":"string"},"ref":reff,"repeat":{"type":"integer","description":"按几次，默认 1"},"summary":summary
        },"required":["key"]})),
        ("scroll", "滚动页面：direction 上下左右滚 amount 屏（默认 1）；只给 ref 时把那个元素滚到可见。", json!({"type":"object","properties":{
            "direction":{"type":"string","enum":["up","down","left","right"]},
            "amount":{"type":"number"},"ref":reff
        }})),
        ("hover", "把鼠标移到元素上（展开悬停菜单、显示提示）。", json!({"type":"object","properties":{"ref":reff,"x":{"type":"number"},"y":{"type":"number"}}})),
        ("wait_for", "等页面出现某段文字、某段文字消失，或干等几秒（最多 30 秒）。", json!({"type":"object","properties":{
            "text":{"type":"string"},"text_gone":{"type":"string"},"seconds":{"type":"number"}
        }})),
        ("evaluate", "在页面里执行一段 JavaScript（函数体，用 return 返回结果），结果转成 JSON 文字。只在其他工具做不到时用，执行前要用户确认。", json!({"type":"object","properties":{
            "script":{"type":"string"},"summary":summary
        },"required":["script","summary"]})),
        ("console", "读取页面的控制台输出与脚本错误（最近 200 条）。", json!({"type":"object","properties":{"only_errors":{"type":"boolean"}}})),
        ("dialog", "处理页面弹出的 alert / confirm / prompt 对话框。", json!({"type":"object","properties":{
            "accept":{"type":"boolean"},"prompt_text":{"type":"string"}
        },"required":["accept"]})),
    ];
    v.into_iter().map(|(n, d, p)| (format!("{PREFIX}{n}"), d, p)).collect()
}

/// 这个会话现在能用哪台设备的内置浏览器（返回令牌 ID）：
/// 会话最后一条消息是那台设备发的、那台设备开着内置浏览器、事件流在线、不是定时任务。
pub async fn device(st: &St, session_id: &str) -> Option<String> {
    let sid = session_id.to_string();
    let tid: Option<String> = st
        .db
        .call(move |c| {
            c.query_row(
                "SELECT s.browser_token FROM sessions s JOIN tokens t ON t.id = s.browser_token WHERE s.id = ?1 AND s.source != 'task' AND t.browser = 1",
                params![sid],
                |r| r.get(0),
            )
            .optional()
        })
        .await
        .ok()
        .flatten();
    tid.filter(|t| st.token_online(t))
}

const SENSITIVE: &[&str] = &[
    "付款", "支付", "购买", "下单", "结算", "充值", "转账", "提交订单", "立即购买", "发送", "发布", "发表", "删除", "注销", "退订", "取消订阅", "授权", "绑定", "解绑", "修改密码", "退款", "捐赠", "打赏",
];
const SENSITIVE_EN: &[&str] = &["pay", "buy", "checkout", "purchase", "order", "send", "post", "publish", "submit", "delete", "remove", "transfer", "authorize", "unsubscribe", "donate"];

/// 文字里有没有敏感词（英文按整词匹配）。
fn sensitive_word(text: &str) -> Option<String> {
    for w in SENSITIVE {
        if text.contains(w) {
            return Some(w.to_string());
        }
    }
    let lower = text.to_lowercase();
    for word in lower.split(|c: char| !c.is_ascii_alphanumeric()) {
        if SENSITIVE_EN.contains(&word) {
            return Some(word.to_string());
        }
    }
    None
}

/// 快照行去掉网址（网址里的 /post/ 之类不算）。
fn strip_url(line: &str) -> &str {
    line.split(" url=").next().unwrap_or(line)
}

/// 这一步碰到的元素的描述（来自最近的快照）。
fn element_lines(st: &St, session_id: &str, tool: &str, args: &Value) -> Vec<String> {
    let mut refs: Vec<String> = Vec::new();
    if let Some(r) = args.get("ref").and_then(|v| v.as_str()) {
        refs.push(r.to_string());
    }
    if tool == "fill_form" {
        for f in args.get("fields").and_then(|v| v.as_array()).into_iter().flatten() {
            if let Some(r) = f.get("ref").and_then(|v| v.as_str()) {
                refs.push(r.to_string());
            }
        }
    }
    let map = st.browser_refs.lock();
    let Some(m) = map.get(session_id) else { return vec![] };
    refs.iter().filter_map(|r| m.get(r.trim()).map(|l| strip_url(l).to_string())).collect()
}

/// 判断这一步要不要用户确认，要的话返回原因。
pub fn needs_confirm(st: &St, session_id: &str, permission: Permission, tool: &str, args: &Value) -> Option<String> {
    let summary = args.get("summary").and_then(|v| v.as_str()).unwrap_or("");
    match tool {
        "evaluate" => {
            let s = args.get("script").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
            let risky = ["click", "submit", "fetch", "xmlhttprequest", "location", "cookie", "localstorage", "sessionstorage", "indexeddb", "sendbeacon", "websocket", "open(", "postmessage", ".value", "dispatchevent"];
            if permission != Permission::Full || risky.iter().any(|k| s.contains(k)) {
                return Some("在网页里执行脚本".into());
            }
            None
        }
        "click" | "type" | "fill_form" | "select" | "press_key" | "dialog" => {
            if tool == "press_key" {
                let k = args.get("key").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                if !k.ends_with("enter") {
                    return None;
                }
            }
            if tool == "type" && !args.get("submit").and_then(|v| v.as_bool()).unwrap_or(false) {
                // 只是输入文字不算敏感（提交另算）
                return sensitive_word(summary).map(|w| format!("涉及「{w}」"));
            }
            let mut hay = summary.to_string();
            for l in element_lines(st, session_id, tool, args) {
                hay.push('\n');
                hay.push_str(&l);
            }
            sensitive_word(&hay).map(|w| format!("涉及「{w}」"))
        }
        _ => None,
    }
}

/// 记下结果文字里的元素（`[ref=eN]` 行），判断敏感操作用。
fn remember_refs(st: &St, session_id: &str, text: &str) {
    let mut map = st.browser_refs.lock();
    let m = map.entry(session_id.to_string()).or_insert_with(HashMap::new);
    if m.len() > 4000 {
        m.clear();
    }
    for line in text.lines() {
        if let Some(i) = line.find("[ref=") {
            let rest = &line[i + 5..];
            if let Some(j) = rest.find(']') {
                m.insert(rest[..j].to_string(), line.trim().chars().take(300).collect());
            }
        }
    }
    // 会话太多时整体清掉（只是辅助判断）
    if map.len() > 500 {
        map.clear();
    }
}

/// 这一步给设备多少时间（毫秒）。打开新网站可能要等用户授权（最多 5 分钟）。
fn timeout_ms(tool: &str, args: &Value) -> u64 {
    match tool {
        "navigate" | "tabs" | "click" | "press_key" | "type" => 330_000,
        "wait_for" => (args.get("seconds").and_then(|v| v.as_f64()).unwrap_or(10.0).clamp(1.0, 30.0) * 1000.0) as u64 + 5_000,
        "dialog" => 15_000,
        _ => 30_000,
    }
}

fn check_args(tool: &str, args: &Value) -> Result<(), String> {
    let s = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    match tool {
        "navigate" => {
            let u = s("url");
            if u.is_empty() {
                return Err("缺少 url".into());
            }
            let special = ["back", "forward", "reload"].contains(&u.as_str());
            if !special && !(u.starts_with("http://") || u.starts_with("https://") || u == "about:blank") {
                return Err("只能打开 http:// 或 https:// 网址".into());
            }
        }
        "click" | "hover" => {
            if s("ref").is_empty() && (args.get("x").and_then(|v| v.as_f64()).is_none() || args.get("y").and_then(|v| v.as_f64()).is_none()) {
                return Err("需要 ref，或坐标 x、y".into());
            }
        }
        "type" | "select" => {
            if s("ref").is_empty() {
                return Err("缺少 ref".into());
            }
        }
        "evaluate" => {
            if s("script").is_empty() {
                return Err("缺少 script".into());
            }
        }
        _ => {}
    }
    Ok(())
}

/// 按 worker 参数分到本机浏览器或 worker 浏览器。
pub async fn dispatch(ctx: &ExecCtx<'_>, reg: &super::tools::Registry, tool: &str, args: &Value) -> Outcome {
    let target = args.get("worker").and_then(|v| v.as_str()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty() && s != LOCAL);
    match target {
        None => execute(ctx, reg.browser_token.as_deref(), tool, args).await,
        Some(label) => {
            let Some(w) = reg.browser_workers.get(&label).and_then(|id| reg.labels.get(id)).and_then(|l| reg.workers.get(l)).cloned() else {
                return Outcome::err(format!("「{label}」的浏览器不可用（没有引用、不在线，或那台电脑关掉了内置浏览器）"));
            };
            let mut a = args.clone();
            if let Some(o) = a.as_object_mut() {
                o.remove("worker");
            }
            let mut out = execute_worker(ctx, &label, &w, tool, &a).await;
            out.worker_id = Some(w.id.clone());
            out
        }
    }
}

pub async fn execute(ctx: &ExecCtx<'_>, token: Option<&str>, tool: &str, args: &Value) -> Outcome {
    if tool == "fill_secret" {
        return Outcome::err("本机内置浏览器里的账号密码请用户直接在浏览器面板里填写，告诉用户要填什么");
    }
    let Some(token) = token else {
        return Outcome::err("当前设备的内置浏览器不可用（设备离线，或那台设备关掉了内置浏览器）。请用户在开着内置浏览器的设备上继续对话。");
    };
    if let Err(e) = check_args(tool, args) {
        return Outcome::err(e);
    }
    if ctx.permission == Permission::Readonly && is_write(tool) {
        return Outcome::err("当前是只读档位，浏览器只能打开、查看、截图、滚动，不能点击、输入或执行脚本");
    }
    if let Some(reason) = needs_confirm(ctx.st, ctx.session_id, ctx.permission, tool, args) {
        let summary = args.get("summary").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()).map(|s| s.to_string()).unwrap_or_else(|| super::tools::summarize(&format!("{PREFIX}{tool}"), args));
        let info = ConfirmInfo { id: String::new(), kind: "danger".into(), tool: title(tool).unwrap_or("浏览器操作").into(), worker_id: None, summary, reason, expires_at: 0, ..Default::default() };
        let (ok, by) = crate::sessions::ask_confirm(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
        if !ok {
            return Outcome::err(match by.as_str() {
                "超时" => "10 分钟内没有人确认，已放弃这一步",
                "已停止" => "已停止",
                _ => "用户拒绝了这一步，不要换个方式绕过去",
            });
        }
    }
    let mut a = args.clone();
    if tool == "evaluate" || needs_confirm(ctx.st, ctx.session_id, ctx.permission, tool, args).is_some() {
        // 告诉设备这一步用户已确认过
        a["confirmed"] = json!(true);
    }
    let r = call(ctx, token, tool, a).await;
    match r {
        Ok(r) => {
            remember_refs(ctx.st, ctx.session_id, &r.text);
            let mut images = Vec::new();
            if let Some(img) = r.image.as_deref().filter(|s| !s.is_empty()) {
                match limon_crypto::unb64(img) {
                    Ok(d) if d.len() <= 12 << 20 => {
                        let mime = if r.image_mime.is_empty() { "image/jpeg".to_string() } else { r.image_mime.clone() };
                        let ext = if mime.contains("png") { "png" } else { "jpg" };
                        images.push((format!("browser.{ext}"), mime, d));
                    }
                    _ => {}
                }
            }
            let mut text = r.text;
            if text.trim().is_empty() {
                text = if r.ok { "完成".into() } else { "失败".into() };
            }
            Outcome { ok: r.ok, text, images, ..Default::default() }
        }
        Err(e) => Outcome::err(e),
    }
}

/// 发给设备并等结果。
async fn call(ctx: &ExecCtx<'_>, token: &str, tool: &str, args: Value) -> Result<limon_proto::api::BrowserResult, String> {
    let st = ctx.st;
    let call_id = new_id();
    let timeout = timeout_ms(tool, &args);
    let (tx, mut rx) = tokio::sync::oneshot::channel();
    st.browser_waits.lock().insert(call_id.clone(), (token.to_string(), tx));
    let msg = ServerWs::BrowserCall { call_id: call_id.clone(), session_id: ctx.session_id.to_string(), tool: tool.to_string(), args, timeout_ms: timeout };
    if !st.to_token(token, msg) {
        st.browser_waits.lock().remove(&call_id);
        return Err("设备已离线，内置浏览器不可用".into());
    }
    let deadline = tokio::time::sleep(Duration::from_millis(timeout + 10_000));
    tokio::pin!(deadline);
    let mut tick = tokio::time::interval(Duration::from_secs(3));
    tick.tick().await;
    let res = loop {
        tokio::select! {
            r = &mut rx => break r.map_err(|_| "设备没有返回结果".to_string()),
            _ = ctx.cancel.cancelled() => {
                st.to_token(token, ServerWs::BrowserCancel { call_id: call_id.clone() });
                break Err("已停止".into());
            }
            _ = &mut deadline => {
                st.to_token(token, ServerWs::BrowserCancel { call_id: call_id.clone() });
                break Err("设备上的浏览器没有在规定时间内完成这一步（可能在等用户授权、页面太慢，或 App 在后台）".into());
            }
            _ = tick.tick() => {
                if !st.token_online(token) {
                    break Err("设备断线了，内置浏览器不可用".into());
                }
            }
        }
    };
    st.browser_waits.lock().remove(&call_id);
    res
}


// ---------------- worker 浏览器（docs/worker-browser.md） ----------------

fn worker_timeout(tool: &str, args: &Value) -> u64 {
    match tool {
        // 第一次用可能要下载浏览器内核
        "navigate" | "tabs" => 900,
        "wait_for" => args.get("seconds").and_then(|v| v.as_f64()).unwrap_or(10.0).clamp(1.0, 30.0) as u64 + 30,
        _ => 180,
    }
}

#[allow(clippy::too_many_arguments)]
async fn worker_step(ctx: &ExecCtx<'_>, wid: &str, perm: Permission, tool: &str, args: Value, once: &[String], add_always: Option<&str>, secret_fields: Option<Value>) -> limon_proto::worker::ToolResult {
    let key = (ctx.session_id.to_string(), wid.to_string());
    let mut sites: Vec<String> = ctx.st.worker_site_grants.lock().get(&key).map(|s| s.iter().cloned().collect()).unwrap_or_default();
    sites.extend(once.iter().cloned());
    let mut a = json!({"tool": tool, "args": args, "session_sites": sites});
    if let Some(s) = add_always {
        a["add_always"] = json!(s);
    }
    if let Some(f) = secret_fields {
        a["secret_fields"] = f;
    }
    let timeout = worker_timeout(tool, &a["args"]);
    let req = limon_proto::worker::ToolCallReq { call_id: String::new(), tool: "browser".into(), args: a, mcp_id: None, mcp_tool: None, permission: perm };
    crate::workers::call_tool(ctx.st, wid, req, Duration::from_secs(timeout), ctx.cancel).await
}

fn worker_outcome(ctx: &ExecCtx<'_>, r: limon_proto::worker::ToolResult, prefix: &str) -> Outcome {
    remember_refs(ctx.st, ctx.session_id, &r.text);
    let mut images = Vec::new();
    for f in r.images.into_iter().take(4) {
        if let Ok(d) = limon_crypto::unb64(&f.data) {
            if d.len() <= 12 << 20 {
                images.push((if f.name.is_empty() { "browser.jpg".into() } else { f.name }, f.mime, d));
            }
        }
    }
    let mut text = format!("{prefix}{}", r.text);
    if text.trim().is_empty() {
        text = if r.ok { "完成".into() } else { "失败".into() };
    }
    Outcome { ok: r.ok, text, images, ..Default::default() }
}

/// 网站授权卡片：返回 once / session / always，拒绝返回 Err。
async fn ask_site(ctx: &ExecCtx<'_>, label: &str, wid: &str, site: &str, url: &str) -> Result<String, String> {
    let c = |v: &str, l: &str, primary: bool, danger: bool| limon_proto::api::ConfirmChoice { value: v.into(), label: l.into(), primary, danger };
    let info = ConfirmInfo {
        kind: "browser_site".into(),
        tool: "浏览器访问网站".into(),
        worker_id: Some(wid.to_string()),
        summary: format!("{label} 上的浏览器要打开 {site}"),
        reason: url.chars().take(300).collect(),
        choices: vec![c("once", "仅这次", false, false), c("session", "本会话", true, false), c("always", "一直允许", false, false), c("deny", "拒绝", false, true)],
        ..Default::default()
    };
    let a = crate::sessions::ask_confirm_ex(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
    if a.approve {
        Ok(a.choice.unwrap_or_else(|| "once".into()))
    } else {
        Err(match a.by.as_str() {
            "超时" => format!("10 分钟内没有人允许访问 {site}，已放弃"),
            "已停止" => "已停止".into(),
            _ => format!("用户没有允许访问 {site}，换别的办法或问用户"),
        })
    }
}

pub async fn execute_worker(ctx: &ExecCtx<'_>, label: &str, w: &limon_proto::api::WorkerInfo, tool: &str, args: &Value) -> Outcome {
    let perm = ctx.permission.min(w.max_permission);
    if tool != "fill_secret" {
        if let Err(e) = check_args(tool, args) {
            return Outcome::err(e);
        }
    }
    if perm == Permission::Readonly && is_write(tool) {
        return Outcome::err("当前是只读档位，浏览器只能打开、查看、截图、滚动，不能点击、输入或执行脚本");
    }
    if tool == "fill_secret" {
        return fill_secret(ctx, label, w, perm, args).await;
    }
    let sensitive = needs_confirm(ctx.st, ctx.session_id, perm, tool, args);
    if let Some(reason) = sensitive.clone() {
        let summary = args.get("summary").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()).map(|s| s.to_string()).unwrap_or_else(|| super::tools::summarize(&format!("{PREFIX}{tool}"), args));
        let info = ConfirmInfo { kind: "danger".into(), tool: format!("{}（{label}）", title(tool).unwrap_or("浏览器操作")), worker_id: Some(w.id.clone()), summary, reason, ..Default::default() };
        let (ok, by) = crate::sessions::ask_confirm(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
        if !ok {
            return Outcome::err(match by.as_str() {
                "超时" => "10 分钟内没有人确认，已放弃这一步",
                "已停止" => "已停止",
                _ => "用户拒绝了这一步，不要换个方式绕过去",
            });
        }
    }
    let mut tool = tool.to_string();
    let mut args = args.clone();
    if sensitive.is_some() || tool == "evaluate" {
        args["confirmed"] = json!(true);
    }
    let mut once: Vec<String> = Vec::new();
    let mut add_always: Option<String> = None;
    let mut prefix = String::new();
    for _ in 0..4 {
        let r = worker_step(ctx, &w.id, perm, &tool, args.clone(), &once, add_always.as_deref(), None).await;
        add_always = None;
        let need = r.meta.get("need_site").and_then(|v| v.as_str()).map(|s| s.to_string());
        let Some(site) = need else { return worker_outcome(ctx, r, &prefix) };
        let url = r.meta.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
        match ask_site(ctx, label, &w.id, &site, &url).await {
            Ok(choice) => {
                match choice.as_str() {
                    "session" => {
                        ctx.st.worker_site_grants.lock().entry((ctx.session_id.to_string(), w.id.clone())).or_default().insert(site.clone());
                    }
                    "always" => add_always = Some(site.clone()),
                    _ => once.push(site.clone()),
                }
                if tool != "navigate" && !url.is_empty() {
                    prefix = format!("（这一步要跳到 {site}，用户允许后已打开 {url}；如果原本是提交表单，需要重新填写提交）\n");
                    tool = "navigate".into();
                    args = json!({"url": url});
                }
            }
            Err(e) => return Outcome::err(e),
        }
    }
    Outcome::err("网站授权反复失败，已放弃这一步")
}

/// 请用户填写登录信息（docs/worker-browser.md 3.4）：内容只经过内存交给 worker，不进对话记录。
async fn fill_secret(ctx: &ExecCtx<'_>, label: &str, w: &limon_proto::api::WorkerInfo, perm: Permission, args: &Value) -> Outcome {
    let fields: Vec<(String, String, String)> = args
        .get("fields")
        .and_then(|v| v.as_array())
        .map(|a| {
            a.iter()
                .map(|f| {
                    let g = |k: &str| f.get(k).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                    (g("ref"), g("kind"), g("label"))
                })
                .collect()
        })
        .unwrap_or_default();
    if fields.is_empty() || fields.len() > 6 {
        return Outcome::err("fields 要有 1–6 项");
    }
    for (r, k, _) in &fields {
        if r.is_empty() {
            return Outcome::err("每一项都要有 ref（输入框编号）");
        }
        if !["username", "password", "code", "text"].contains(&k.as_str()) {
            return Outcome::err("kind 只能是 username / password / code / text");
        }
    }
    let with_account = fields.iter().any(|(_, k, _)| k == "password" || k == "username");
    // 当前网址决定是哪个网站
    let st_r = worker_step(ctx, &w.id, perm, "state", json!({}), &[], None, None).await;
    let url = st_r.meta.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if !st_r.ok || url.is_empty() || url.starts_with("about:") {
        return Outcome::err(format!("拿不到 {label} 浏览器当前的网址：{}", st_r.text));
    }
    let origin = crate::credentials::origin_of(&url);
    let saved = if with_account { crate::credentials::list(ctx.st, ctx.user_id, Some(&origin)).await.unwrap_or_default() } else { vec![] };
    let default_label = |k: &str| match k {
        "username" => "用户名",
        "password" => "密码",
        "code" => "验证码",
        _ => "内容",
    };
    let summary = args.get("summary").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()).unwrap_or("填写登录信息").to_string();
    let info = ConfirmInfo {
        kind: "browser_secret".into(),
        tool: "填写登录信息".into(),
        worker_id: Some(w.id.clone()),
        summary: format!("{summary}（{label} · {origin}）"),
        reason: "填写的内容直接送进那台电脑的浏览器，AI 看不到".into(),
        secret: Some(limon_proto::api::SecretRequest {
            origin: origin.clone(),
            fields: fields.iter().map(|(_, k, l)| limon_proto::api::SecretField { kind: k.clone(), label: if l.is_empty() { default_label(k).into() } else { l.clone() } }).collect(),
            saved,
        }),
        ..Default::default()
    };
    let a = crate::sessions::ask_confirm_ex(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
    let Some(s) = a.secret.filter(|_| a.approve) else {
        return Outcome::err(match a.by.as_str() {
            "超时" => "10 分钟内用户没有填写，已放弃",
            "已停止" => "已停止",
            _ => "用户取消了填写，不要再试，问用户怎么办",
        });
    };
    let (mut user, mut pw) = (s.username.clone().unwrap_or_default(), s.password.clone().unwrap_or_default());
    let mut account_note = String::new();
    if with_account {
        if let Some(cid) = s.credential_id.as_deref().filter(|c| !c.is_empty()) {
            match crate::credentials::take(ctx.st, ctx.user_id, cid, &origin).await {
                Ok(Some((u, p))) => {
                    user = u;
                    pw = p;
                    account_note = format!("（用了保存的账号 {user}）");
                }
                Ok(None) => return Outcome::err("用户选的账号不存在了，请重新调用 browser_fill_secret"),
                Err(e) => return Outcome::err(e.message),
            }
        } else if s.save && !pw.is_empty() {
            if let Err(e) = crate::credentials::save(ctx.st, ctx.user_id, &origin, &user, &pw).await {
                return Outcome::err(e.message);
            }
            account_note = format!("（已为 {origin} 保存账号 {user}）");
        }
    }
    let mut secret_fields = Vec::new();
    let mut names = Vec::new();
    for (i, (r, k, l)) in fields.iter().enumerate() {
        let v = match k.as_str() {
            "username" => user.clone(),
            "password" => pw.clone(),
            _ => s.values.get(&i.to_string()).cloned().unwrap_or_default(),
        };
        let name = if l.is_empty() { default_label(k).to_string() } else { l.clone() };
        if v.is_empty() && k != "username" {
            return Outcome::err(format!("用户没有填写「{name}」"));
        }
        secret_fields.push(json!({"ref": r, "value": v}));
        names.push(name);
    }
    let refs: Vec<Value> = fields.iter().map(|(r, k, _)| json!({"ref": r, "kind": k})).collect();
    let r = worker_step(ctx, &w.id, perm, "fill_secret", json!({"fields": refs}), &[], None, Some(Value::Array(secret_fields))).await;
    let mut out = worker_outcome(ctx, r, "");
    if out.ok {
        out.text = format!("用户已填写：{}{account_note}\n{}", names.join("、"), out.text);
    }
    out
}

/// 较早的浏览器结果（快照很长）在发给模型时缩短，只保留最近几次的全文。
pub const KEEP_FULL: usize = 3;

pub fn shorten_old(text: &str) -> String {
    let head: String = text.lines().take(3).collect::<Vec<_>>().join("\n");
    let head: String = head.chars().take(400).collect();
    if head.len() + 20 >= text.len() {
        return text.to_string();
    }
    format!("{head}\n…（较早的页面内容已省略，需要时重新 browser_snapshot）")
}

#[cfg(test)]
mod t {
    use super::*;

    #[test]
    fn sensitive() {
        assert_eq!(sensitive_word("点击「立即支付」按钮").as_deref(), Some("支付"));
        assert_eq!(sensitive_word("button \"Submit order\" [ref=e3]").as_deref(), Some("submit"));
        assert!(sensitive_word("button \"Sort by border\" [ref=e3]").is_none());
        assert!(sensitive_word("link \"Posts\"").is_none());
        assert_eq!(strip_url("link \"文章\" [ref=e2] url=https://x.com/post/1"), "link \"文章\" [ref=e2]");
        assert!(sensitive_word(strip_url("link \"文章\" [ref=e2] url=https://x.com/post/1")).is_none());
    }

    #[test]
    fn args() {
        assert!(check_args("navigate", &json!({"url": "file:///etc/passwd"})).is_err());
        assert!(check_args("navigate", &json!({"url": "javascript:alert(1)"})).is_err());
        assert!(check_args("navigate", &json!({"url": "https://example.com"})).is_ok());
        assert!(check_args("navigate", &json!({"url": "back"})).is_ok());
        assert!(check_args("click", &json!({"summary": "x"})).is_err());
        assert!(check_args("click", &json!({"x": 1, "y": 2})).is_ok());
        assert_eq!(defs(true, &[]).len(), TOOLS.len() - 1);
        assert_eq!(defs(false, &["家里".into()]).len(), TOOLS.len());
        assert!(defs(false, &[]).is_empty());
    }

    #[test]
    fn shorten() {
        let long = format!("页面：A — https://a.com\n滚动位置 0\n- link \"x\" [ref=e1]\n{}", "- button \"y\"\n".repeat(200));
        let s = shorten_old(&long);
        assert!(s.len() < 600 && s.contains("已省略"));
        assert_eq!(shorten_old("短"), "短");
    }
}
