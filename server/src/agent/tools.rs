//! 给模型的工具注册表与执行（docs/spec.md 5.4、docs/platform.md）。

use crate::state::St;
use limon_proto::api::*;
use limon_proto::risk::{self, Risk};
use limon_proto::worker::{builtin_tools, ToolCallReq};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::Duration;

#[derive(Clone, Debug)]
pub enum ToolKind {
    /// 服务器自带工具
    Server(&'static str),
    /// worker 内置工具（参数里带 worker）
    Worker(&'static str),
    ServerMcp { mcp_id: String, tool: String, trusted: bool, label: String },
    WorkerMcp { worker_id: String, mcp_id: String, tool: String, trusted: bool, label: String },
    /// 内置浏览器（不带 browser_ 前缀的名字，docs/browser.md）
    Browser(&'static str),
}

pub struct Registry {
    pub defs: Vec<Value>,
    pub map: HashMap<String, ToolKind>,
    /// worker 标签 → worker
    pub workers: HashMap<String, WorkerInfo>,
    /// worker id → 标签
    pub labels: HashMap<String, String>,
    /// 浏览器操作发给哪台设备（令牌 ID）
    pub browser_token: Option<String>,
    /// 可用浏览器的 worker：标签 → worker ID
    pub browser_workers: HashMap<String, String>,
    /// 定位找哪台设备（docs/location.md）
    pub location: super::location::Target,
}

fn func(name: &str, desc: &str, params: Value) -> Value {
    json!({"type": "function", "function": {"name": name, "description": desc, "parameters": params}})
}

/// 工具名只能用字母数字下划线横线、最长 64。
fn tool_name(prefix: &str, idx: usize, tool: &str) -> String {
    let clean: String = tool.chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
    let mut n = format!("{prefix}{idx}__{clean}");
    n.truncate(64);
    n
}

/// 给每台 worker 起一个不重复的标签（名字，重名时加序号）。
pub fn worker_labels(workers: &[WorkerInfo]) -> Vec<(String, WorkerInfo)> {
    let mut seen: HashMap<String, usize> = HashMap::new();
    workers
        .iter()
        .map(|w| {
            let base = if w.name.trim().is_empty() { w.hostname.clone() } else { w.name.trim().to_string() };
            let n = seen.entry(base.to_lowercase()).or_insert(0);
            *n += 1;
            let label = if *n == 1 { base } else { format!("{base} #{n}") };
            (label, w.clone())
        })
        .collect()
}

pub struct BuildInput<'a> {
    pub all_workers: &'a [(String, WorkerInfo)],
    pub referenced: &'a [String],
    pub server_mcp: &'a [crate::mcp::McpRecord],
    pub worker_mcp: &'a [crate::mcp::McpRecord],
    pub disabled: &'a [String],
    pub can_draw: bool,
    pub caps: &'a Capabilities,
    pub skills: &'a [crate::skills::Row],
    pub memory_read: bool,
    pub memory_write: bool,
    /// 会话开着联网搜索、服务器配了搜索服务、智能体允许联网
    pub web_search: bool,
    /// 内置浏览器所在设备（令牌 ID）；None = 没有浏览器工具
    pub browser_token: Option<String>,
    /// 开着内置浏览器、在线、已引用的 worker（ID）
    pub browser_workers: &'a [String],
    /// 定位找哪台设备（docs/location.md）；工具总是给，拿不到时返回原因
    pub location: super::location::Target,
    /// 普通会话：能在聊天里管理定时任务（docs/spec.md 8.1）
    pub task_manage: bool,
    /// 定时任务自己的会话：只有本任务的笔记与数据工具（docs/spec.md 8.2）
    pub task_self: bool,
}

/// show_ui 的工具说明（完整规范见 docs/ui-components.md）。
const SHOW_UI_DESC: &str = "在对话里显示交互组件。需要用户从明确选项里选、填几项信息、确认操作时用交互组件（choice / form / confirm，或带按钮的 card、可选行的 table、可选时间的 calendar、interactive 的 checklist），调用后结束这一轮等用户作答，作答会作为用户的下一条消息到达；列多行数据用 table，趋势或占比用 chart，时间安排用 calendar 或 timeline，长任务用 steps / progress 并带 key（再次用同一 key 调用就是原地更新）。简单回答直接用文字。所有正文字段支持 Markdown；颜色只用 lemon green teal blue indigo purple pink red orange gray；时间用 YYYY-MM-DD、HH:MM、YYYY-MM-DDTHH:MM；不要编造数据。
组件（component.type 及字段，title 都可选）：
choice：question?, options[{value,label,description?}] 2–12 个, multiple?, min?, max?, allow_other?, submit_label?
form：fields[{name,label,kind: text|textarea|number|select|multiselect|date|time|datetime|slider|switch, required?, placeholder?, default?, min?, max?, step?, options?[{value,label}]}] 1–20 个, submit_label?
confirm：message, confirm_label?, cancel_label?, danger?
card：title, subtitle?, icon?(Lucide 名), color?, attachment?(本会话附件 ID), body?, fields?[{label,value}], links?[{label,url}], buttons?[{value,label,primary?}]
cards：layout?: grid|list, cards[card] 最多 12 张
stats：items[{label,value,delta?,trend?: up|down|flat,hint?}] 1–8 项
kv：items[{key,value}]
callout：level?: info|success|warning|error, text
progress：key?, label, value, max?(默认100), status?: running|done|error, detail?；或 items[{label,value,max?,status?,detail?}]
steps：key?, direction?: horizontal|vertical, steps[{title,description?,status?: done|active|pending|error|skipped}] 2–12 步
checklist：key?, interactive?, items[{text,done?}], submit_label?
timeline：items[{time?,title,description?,status?: done|active|pending|error,icon?}]
table：columns[{key,label,kind?: text|number|date|datetime|percent|link|tag, align?}] 1–20 列, rows[{列key: 值}] 最多 500 行（link 的值是 {label,url}，tag 的值是文字或 {label,color}）, sortable?, filterable?, page_size?, select?: none|single|multiple, submit_label?
chart：kind: bar|line|area|pie|donut, x[标签], series[{name,data[数字，与 x 一一对应],color?}] 最多 12 组, unit?, stacked?, horizontal?
calendar：view?: month|week|agenda, date?(聚焦日期), events[{title,start,end?,all_day?,color?,location?,description?}], select?: none|day|slot|event, slot_minutes?, day_start?, day_end?, submit_label?";

pub fn build(st: &St, b: &BuildInput) -> Registry {
    let mut defs = Vec::new();
    let mut map = HashMap::new();
    let workers: HashMap<String, WorkerInfo> = b.all_workers.iter().map(|(l, w)| (l.clone(), w.clone())).collect();
    let labels: HashMap<String, String> = b.all_workers.iter().map(|(w_l, w)| (w.id.clone(), w_l.clone())).collect();
    fn add(defs: &mut Vec<Value>, map: &mut HashMap<String, ToolKind>, name: &'static str, desc: &str, params: Value) {
        defs.push(func(name, desc, params));
        map.insert(name.to_string(), ToolKind::Server(name));
    }

    add(&mut defs, &mut map, "show_ui", SHOW_UI_DESC, json!({"type":"object","properties":{"component":{"type":"object","description":"组件，必须有 type 字段，其余字段见工具说明","properties":{"type":{"type":"string","enum":["choice","form","confirm","card","cards","stats","kv","callout","progress","steps","checklist","timeline","table","chart","calendar"]}},"required":["type"]}},"required":["component"]}));
    if b.web_search {
        add(
            &mut defs,
            &mut map,
            "web_search",
            "在互联网上搜索，返回带编号的结果（标题、网址、站点、发布时间、摘要）。用于最新消息、实时数据（价格、天气、比分、汇率、版本）、你不确定或可能已经过时的事实、用户问到的具体网站 / 产品 / 机构 / 人物的近况。query 用简洁的关键词，不超过 100 字，一次只搜一个主题；需要多方面信息就分几次搜，结果不理想就换个说法再搜。摘要不够时用 web_fetch 打开结果网址读全文。",
            json!({"type":"object","properties":{
                "query":{"type":"string","description":"搜索词，简洁的关键词"},
                "freshness":{"type":"string","enum":["day","week","month","year"],"description":"只要最近一天 / 一周 / 一个月 / 一年的结果；不填不限"},
                "sites":{"type":"array","items":{"type":"string"},"description":"只搜这些站点的域名，如 [\"gov.cn\"]"},
                "exclude_sites":{"type":"array","items":{"type":"string"},"description":"排除这些站点的域名"},
                "count":{"type":"integer","description":"结果条数 1–20，默认 8"}
            },"required":["query"]}),
        );
    }
    {
        let (n, d, p) = super::location::def();
        add(&mut defs, &mut map, n, d, p);
    }
    if b.caps.web {
        add(
            &mut defs,
            &mut map,
            "web_fetch",
            "在服务器上打开一个网页，返回正文（Markdown，保留链接）；也能读 PDF 和纯文本。只能打开对话里出现过的网址：用户发来的、web_search 结果里的、之前打开的网页里的链接，不能自己拼网址。页面很长时分段返回，用 start 继续往后读。需要登录或靠脚本加载的页面读不到。",
            json!({"type":"object","properties":{
                "url":{"type":"string"},
                "start":{"type":"integer","description":"从第几个字开始读，默认 0"}
            },"required":["url"]}),
        );
    }
    let browser_workers: HashMap<String, String> = b.all_workers.iter().filter(|(_, w)| b.browser_workers.contains(&w.id)).map(|(l, w)| (l.clone(), w.id.clone())).collect();
    {
        let mut wl: Vec<String> = browser_workers.keys().cloned().collect();
        wl.sort();
        for (name, desc, params) in super::browser::defs(b.browser_token.is_some(), &wl) {
            let short = super::browser::TOOLS.iter().find(|(n, _, _)| format!("{}{n}", super::browser::PREFIX) == name).map(|(n, _, _)| *n).unwrap_or("");
            defs.push(func(&name, desc, params));
            map.insert(name, ToolKind::Browser(short));
        }
    }
    if b.can_draw && b.caps.draw {
        add(
            &mut defs,
            &mut map,
            "generate_image",
            "根据描述画图，图片会显示给用户。可以附参考图（用户上传过的图片 ID）。",
            json!({"type":"object","properties":{"prompt":{"type":"string","description":"画面描述，越具体越好"},"size":{"type":"string","description":"如 1024x1024、1920x1080，默认 1024x1024"},"reference_ids":{"type":"array","items":{"type":"string"}}},"required":["prompt"]}),
        );
    }
    // 定时任务、在聊天里管理 Skill（定时任务自己的执行里不能改 Skill）
    {
        let wl: Vec<String> = b.all_workers.iter().map(|(l, _)| l.clone()).collect();
        for (n, d, p) in super::task_tools::defs(b.task_manage, b.task_self, &wl) {
            add(&mut defs, &mut map, n, d, p);
        }
        for (n, d, p) in super::skill_tools::defs(b.task_manage) {
            add(&mut defs, &mut map, n, d, p);
        }
        for (n, d, p) in super::mcp_tools::defs(b.task_manage && b.caps.computer, &wl) {
            add(&mut defs, &mut map, n, d, p);
        }
    }
    // 记忆
    if b.memory_read {
        add(&mut defs, &mut map, "memory_read", "读取记忆的完整内容（索引里只有一行标题）。", json!({"type":"object","properties":{"ids":{"type":"array","items":{"type":"string"}}},"required":["ids"]}));
        add(&mut defs, &mut map, "memory_search", "按关键词搜索用户的记忆（索引放不下的旧记忆也能搜到）。", json!({"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}));
    }
    if b.memory_write {
        add(
            &mut defs,
            &mut map,
            "memory_save",
            "保存一条长期记忆。先看索引，有相关的就用 memory_update 改那条，不要重复新建。",
            json!({"type":"object","properties":{"type":{"type":"string","enum":["user","feedback","project","reference"]},"title":{"type":"string","description":"一行摘要"},"content":{"type":"string","description":"详细内容"},"agent_only":{"type":"boolean","description":"只属于当前智能体（默认所有智能体共享）"}},"required":["type","title","content"]}),
        );
        add(
            &mut defs,
            &mut map,
            "memory_update",
            "修改一条记忆（内容过时、需要补充时）。",
            json!({"type":"object","properties":{"id":{"type":"string"},"type":{"type":"string","enum":["user","feedback","project","reference"]},"title":{"type":"string"},"content":{"type":"string"}},"required":["id"]}),
        );
        add(&mut defs, &mut map, "memory_delete", "删除一条错误或已经没用的记忆。", json!({"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}));
    }
    // Skills
    if !b.skills.is_empty() {
        let names: Vec<String> = b.skills.iter().map(|s| s.name.clone()).collect();
        add(&mut defs, &mut map, "use_skill", "加载一个 Skill 的完整说明与附件清单。判断某个 Skill 用得上时先调用它，再照说明做。", json!({"type":"object","properties":{"name":{"type":"string","enum":names}},"required":["name"]}));
        add(&mut defs, &mut map, "skill_read", "读取 Skill 附件里的文本文件（参考资料、模板、脚本源码）。", json!({"type":"object","properties":{"name":{"type":"string","enum":names},"path":{"type":"string"}},"required":["name","path"]}));
    }
    // 电脑
    if b.caps.computer && !b.all_workers.is_empty() {
        let all_labels: Vec<String> = b.all_workers.iter().map(|(l, _)| l.clone()).collect();
        add(&mut defs, &mut map, "list_workers", "列出用户可用的全部电脑（worker）及在线状态、是否已在本会话引用。", json!({"type":"object","properties":{}}));
        add(
            &mut defs,
            &mut map,
            "use_worker",
            "请求在本会话引用一台还没引用的电脑（会弹给用户确认）。",
            json!({"type":"object","properties":{"worker":{"type":"string","enum":all_labels},"reason":{"type":"string","description":"为什么需要这台电脑"}},"required":["worker","reason"]}),
        );
        let ref_any = b.referenced.iter().any(|id| labels.contains_key(id));
        if ref_any {
            for (name, desc, mut params) in builtin_tools() {
                if let Some(props) = params.get_mut("properties").and_then(|p| p.as_object_mut()) {
                    props.insert("worker".into(), json!({"type": "string", "enum": all_labels, "description": "在哪台电脑上执行"}));
                }
                if let Some(req) = params.get_mut("required").and_then(|r| r.as_array_mut()) {
                    req.insert(0, json!("worker"));
                } else {
                    params["required"] = json!(["worker"]);
                }
                defs.push(func(name, desc, params));
                map.insert(name.to_string(), ToolKind::Worker(name));
            }
            add(
                &mut defs,
                &mut map,
                "upload_to_worker",
                "把用户发来的附件（或生成的图片）存到某台电脑上，之后可以在那台电脑上打开、打印、处理。不写 path 时存到那台电脑的「下载/Limon」目录。",
                json!({"type":"object","properties":{"worker":{"type":"string","enum":all_labels},"attachment_id":{"type":"string"},"path":{"type":"string","description":"保存到的完整路径（可省略）"}},"required":["worker","attachment_id"]}),
            );
            if !b.skills.is_empty() {
                let names: Vec<String> = b.skills.iter().map(|s| s.name.clone()).collect();
                add(
                    &mut defs,
                    &mut map,
                    "skill_install",
                    "把一个 Skill 的全部附件（脚本等）拷到某台电脑的 ~/.limon/skills/<名字>/，返回目录路径，之后用 run_command 执行里面的脚本。",
                    json!({"type":"object","properties":{"name":{"type":"string","enum":names},"worker":{"type":"string","enum":all_labels}},"required":["name","worker"]}),
                );
            }
        }
    }
    // 服务器 MCP
    for (i, r) in b.server_mcp.iter().enumerate() {
        if !r.config.enabled || b.disabled.contains(&r.id) {
            continue;
        }
        let Some(state) = st.mcp.state(&r.id) else { continue };
        for t in state.tools {
            let n = tool_name("mcp__", i + 1, &t.name);
            defs.push(func(&n, &format!("[插件 {}] {}", r.config.name, t.description), t.input_schema.clone()));
            map.insert(n, ToolKind::ServerMcp { mcp_id: r.id.clone(), tool: t.name.clone(), trusted: r.config.trusted, label: r.config.name.clone() });
        }
    }
    // worker 的 MCP（只看引用的、在线的，且能力允许操作电脑）
    if b.caps.computer {
        for (i, r) in b.worker_mcp.iter().enumerate() {
            let wid = r.worker_id.clone().unwrap_or_default();
            if !r.config.enabled || b.disabled.contains(&r.id) || !b.referenced.contains(&wid) || !st.worker_online(&wid) {
                continue;
            }
            let Some(status) = crate::mcp::worker_status(st, &wid, &r.id) else { continue };
            let wl = labels.get(&wid).cloned().unwrap_or_default();
            for t in status.tools {
                let n = tool_name("wmcp__", i + 1, &t.name);
                let schema = t.input_schema.clone().unwrap_or_else(|| json!({"type":"object","properties":{}}));
                defs.push(func(&n, &format!("[{wl} 上的插件 {}] {}", r.config.name, t.description), schema));
                map.insert(n, ToolKind::WorkerMcp { worker_id: wid.clone(), mcp_id: r.id.clone(), tool: t.name.clone(), trusted: r.config.trusted, label: format!("{wl} · {}", r.config.name) });
            }
        }
    }
    Registry { defs, map, workers, labels, browser_token: b.browser_token.clone(), browser_workers, location: b.location.clone() }
}

/// 工具的中文说明（显示在卡片上）。
pub fn tool_title(name: &str) -> &'static str {
    match name {
        "run_command" => "执行命令",
        "read_file" => "读取文件",
        "write_file" => "写入文件",
        "edit_file" => "修改文件",
        "list_dir" => "列出目录",
        "search_files" => "搜索文件",
        "move_path" => "移动文件",
        "delete_path" => "删除",
        "list_displays" => "列出显示器",
        "screenshot" => "截屏",
        "mouse" => "操作鼠标",
        "keyboard" => "键盘输入",
        "open" => "打开",
        "clipboard_read" => "读取剪贴板",
        "clipboard_write" => "写入剪贴板",
        "system_info" => "查看系统信息",
        "list_processes" => "查看进程",
        "kill_process" => "结束进程",
        "wait" => "等待",
        "web_fetch" => "打开网页",
        "web_search" => "联网搜索",
        "get_location" => "获取位置",
        "generate_image" => "画图",
        "list_workers" => "列出电脑",
        "use_worker" => "引用电脑",
        "upload_to_worker" => "发送文件到电脑",
        "memory_read" => "读取记忆",
        "memory_search" => "搜索记忆",
        "memory_save" => "记住",
        "memory_update" => "更新记忆",
        "memory_delete" => "删除记忆",
        "use_skill" => "使用 Skill",
        "skill_read" => "读取 Skill 附件",
        "skill_install" => "安装 Skill 到电脑",
        n => super::skill_tools::title(n).or_else(|| super::mcp_tools::title(n)).or_else(|| super::task_tools::title(n)).or_else(|| n.strip_prefix(super::browser::PREFIX).and_then(super::browser::title)).unwrap_or("调用插件"),
    }
}

/// 卡片上的摘要。
pub fn summarize(name: &str, args: &Value) -> String {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let s = match name {
        "run_command" => g("command"),
        "read_file" | "write_file" | "edit_file" | "list_dir" | "delete_path" => g("path"),
        "search_files" => format!("{} {}", g("path"), if g("glob").is_empty() { g("content_regex") } else { g("glob") }),
        "move_path" => format!("{} → {}", g("from"), g("to")),
        "mouse" => format!("{} {},{}", g("action"), args.get("x").map(|v| v.to_string()).unwrap_or_default(), args.get("y").map(|v| v.to_string()).unwrap_or_default()),
        "keyboard" => if g("keys").is_empty() { g("text") } else { g("keys") },
        "open" => g("target"),
        "web_fetch" => g("url"),
        "web_search" => g("query"),
        "get_location" => if g("precision") == "precise" { "精确位置".into() } else { "城市级".into() },
        "generate_image" => g("prompt"),
        "use_worker" => format!("{}：{}", g("worker"), g("reason")),
        "upload_to_worker" => if g("path").is_empty() { g("attachment_id") } else { g("path") },
        "kill_process" => args.get("pid").map(|v| v.to_string()).unwrap_or_default(),
        "wait" => format!("{} 秒", args.get("seconds").map(|v| v.to_string()).unwrap_or_default()),
        "memory_save" | "memory_update" => g("title"),
        "memory_search" => g("query"),
        "memory_delete" => g("id"),
        "use_skill" | "skill_install" => g("name"),
        "skill_read" => format!("{} / {}", g("name"), g("path")),
        n if super::skill_tools::handles(n) => super::skill_tools::summarize(n, args),
        n if super::mcp_tools::handles(n) => super::mcp_tools::summarize(n, args),
        n if n.starts_with("task_") => super::task_tools::summarize(n, args),
        n if n.starts_with(super::browser::PREFIX) => {
            let s = g("summary");
            if !s.is_empty() {
                s
            } else {
                ["url", "query", "text", "key", "action", "ref", "direction"].iter().map(|k| g(k)).find(|v| !v.is_empty()).unwrap_or_default()
            }
        }
        _ => {
            let t = args.to_string();
            if t == "{}" {
                String::new()
            } else {
                t
            }
        }
    };
    s.chars().take(300).collect()
}

/// 一次工具执行的结果。
#[derive(Default)]
pub struct Outcome {
    pub ok: bool,
    pub text: String,
    /// (文件名, MIME, 数据)
    pub images: Vec<(String, String, Vec<u8>)>,
    pub worker_id: Option<String>,
    /// 要在对话里显示的小字提示（「已记住：…」）
    pub notice: Option<String>,
    /// show_ui 新显示的组件
    pub ui: Option<UiBlock>,
    /// 显示了等待作答的组件：这一批工具执行完就结束这一轮
    pub stop_turn: bool,
}

impl Outcome {
    pub fn err(t: impl Into<String>) -> Self {
        Outcome { ok: false, text: t.into(), ..Default::default() }
    }
    pub fn ok(t: impl Into<String>) -> Self {
        Outcome { ok: true, text: t.into(), ..Default::default() }
    }
}

pub struct ExecCtx<'a> {
    pub st: &'a St,
    pub session_id: &'a str,
    pub run_id: &'a str,
    pub user_id: &'a str,
    /// 写审计日志用
    pub username: &'a str,
    pub permission: Permission,
    pub cancel: &'a limon_llm::tokio_util_cancel::Token,
    pub agent_id: Option<&'a str>,
    /// 本轮可用的 Skill。新建或修改后会刷新，下一步就能 use_skill
    pub skills: &'a parking_lot::Mutex<Vec<crate::skills::Row>>,
    /// 当前智能体限定的 Skill id；None 表示启用的都能用
    pub skill_only: Option<&'a [String]>,
    pub memory_source: &'a str,
    /// 定时任务自己的会话：本任务 id（docs/spec.md 8.2）
    pub task_id: Option<&'a str>,
    /// 会话的模型、关掉的 MCP（在聊天里新建定时任务时作默认值）
    pub model: &'a ModelRef,
    pub disabled_mcp: &'a [String],
}

/// 确认一次（危险操作或引用新 worker）。
async fn confirm(ctx: &ExecCtx<'_>, kind: &str, tool: &str, worker_id: Option<String>, summary: String, reason: String) -> Result<(), String> {
    let info = ConfirmInfo { id: String::new(), kind: kind.into(), tool: tool.into(), worker_id, summary, reason, expires_at: 0, ..Default::default() };
    let (ok, by) = crate::sessions::ask_confirm(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
    if ok {
        Ok(())
    } else if by == "超时" {
        Err("10 分钟内没有人确认，已放弃这一步".into())
    } else if by == "已停止" {
        Err("已停止".into())
    } else {
        Err("用户拒绝了这一步".into())
    }
}

/// 解析 worker 参数，必要时请求引用。
pub(super) async fn resolve_worker(ctx: &ExecCtx<'_>, reg: &mut Registry, label: &str, referenced: &mut Vec<String>) -> Result<WorkerInfo, String> {
    let w = reg
        .workers
        .get(label)
        .or_else(|| reg.workers.values().find(|w| w.id == label || w.name.eq_ignore_ascii_case(label)))
        .cloned()
        .ok_or_else(|| format!("没有叫「{label}」的电脑"))?;
    if !referenced.contains(&w.id) {
        confirm(ctx, "use_worker", "use_worker", Some(w.id.clone()), format!("引用电脑 {label}"), "模型需要在这台电脑上执行操作".into()).await?;
        crate::sessions::add_worker(ctx.st, ctx.session_id, &w.id).await.map_err(|e| e.message)?;
        crate::sessions::notice(ctx.st, ctx.session_id, &format!("已引用 {label}")).await;
        referenced.push(w.id.clone());
    }
    if !ctx.st.worker_online(&w.id) {
        return Err(format!("{label} 不在线"));
    }
    Ok(w)
}

pub async fn execute(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, name: &str, args: &Value) -> Outcome {
    let Some(kind) = reg.map.get(name).cloned() else { return Outcome::err(format!("没有这个工具：{name}")) };
    match kind {
        ToolKind::Server(t) => server_tool(ctx, reg, referenced, t, args).await,
        ToolKind::Worker(t) => {
            let label = args.get("worker").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let w = match resolve_worker(ctx, reg, &label, referenced).await {
                Ok(w) => w,
                Err(e) => return Outcome::err(e),
            };
            let perm = ctx.permission.min(w.max_permission);
            let r = risk::classify_tool(t, args, "", &[]);
            match risk::decide(&r, perm) {
                Err(why) => return Outcome { worker_id: Some(w.id), ..Outcome::err(format!("不允许执行：{why}")) },
                Ok(false) => {
                    let reason = match &r {
                        Risk::High(x) | Risk::Danger(x) => x.clone(),
                        _ => String::new(),
                    };
                    if let Err(e) = confirm(ctx, "danger", tool_title(t), Some(w.id.clone()), summarize(t, args), reason).await {
                        return Outcome { worker_id: Some(w.id), ..Outcome::err(e) };
                    }
                }
                Ok(true) => {}
            }
            let mut a = args.clone();
            if let Some(o) = a.as_object_mut() {
                o.remove("worker");
            }
            // 确认过的高危操作告诉 worker 已确认，避免它再拒绝
            let effective = if matches!(r, Risk::High(_)) { Permission::Full } else { perm };
            let timeout = match t {
                "run_command" => a.get("timeout_s").and_then(|v| v.as_u64()).unwrap_or(120).clamp(1, 1800) + 30,
                "wait" => 90,
                _ => 180,
            };
            let req = ToolCallReq { call_id: String::new(), tool: t.to_string(), args: a, mcp_id: None, mcp_tool: None, permission: effective };
            worker_result(ctx, &w.id, req, timeout).await
        }
        ToolKind::ServerMcp { mcp_id, tool, trusted, label } => {
            if let Err(e) = mcp_gate(ctx, ctx.permission, trusted, &label, &tool, args, None).await {
                return Outcome::err(e);
            }
            match ctx.st.mcp.call(&mcp_id, &tool, args.clone(), Duration::from_secs(300)).await {
                Ok(o) => Outcome {
                    ok: !o.is_error,
                    text: o.text,
                    images: o.images.into_iter().filter_map(|(m, d)| limon_crypto::unb64(&d).ok().map(|b| ("image.png".to_string(), m, b))).collect(),
                    ..Default::default()
                },
                Err(e) => Outcome::err(format!("插件调用失败：{e:#}")),
            }
        }
        ToolKind::WorkerMcp { worker_id, mcp_id, tool, trusted, label } => {
            let perm = reg.labels.get(&worker_id).and_then(|l| reg.workers.get(l)).map(|w| ctx.permission.min(w.max_permission)).unwrap_or(ctx.permission);
            if let Err(e) = mcp_gate(ctx, perm, trusted, &label, &tool, args, Some(worker_id.clone())).await {
                return Outcome { worker_id: Some(worker_id), ..Outcome::err(e) };
            }
            let req = ToolCallReq { call_id: String::new(), tool: "mcp".into(), args: args.clone(), mcp_id: Some(mcp_id), mcp_tool: Some(tool), permission: Permission::Full };
            worker_result(ctx, &worker_id, req, 330).await
        }
        ToolKind::Browser(t) => super::browser::dispatch(ctx, reg, t, args).await,
    }
}

async fn mcp_gate(ctx: &ExecCtx<'_>, perm: Permission, trusted: bool, label: &str, tool: &str, args: &Value, worker_id: Option<String>) -> Result<(), String> {
    match perm {
        Permission::Readonly => Err("当前是只读档位，不能调用插件".into()),
        Permission::Confirm if !trusted => confirm(ctx, "danger", &format!("插件 {label}"), worker_id, format!("{tool} {}", summarize("", args)), "调用插件".into()).await,
        _ => Ok(()),
    }
}

async fn worker_result(ctx: &ExecCtx<'_>, worker_id: &str, req: ToolCallReq, timeout_s: u64) -> Outcome {
    let r = crate::workers::call_tool(ctx.st, worker_id, req, Duration::from_secs(timeout_s), ctx.cancel).await;
    let mut images = Vec::new();
    for f in r.images.into_iter().take(8) {
        if let Ok(d) = limon_crypto::unb64(&f.data) {
            if d.len() <= 16 << 20 {
                images.push((if f.name.is_empty() { "screenshot.png".into() } else { f.name }, f.mime, d));
            }
        }
    }
    let mut text = r.text;
    if !r.meta.is_null() && r.meta.as_object().map(|o| !o.is_empty()).unwrap_or(false) {
        text.push_str(&format!("\n{}", r.meta));
    }
    Outcome { ok: r.ok, text, images, worker_id: Some(worker_id.to_string()), ..Default::default() }
}

/// 让 worker 从服务器下载一个文件到指定路径（大文件也不经 WebSocket）。
pub async fn send_file_to_worker(ctx: &ExecCtx<'_>, w: &WorkerInfo, src: crate::workers::DlSource, name: &str, sha256: &str, size: i64, path: &str) -> Outcome {
    let perm = ctx.permission.min(w.max_permission);
    if !path.is_empty() {
        let r = risk::classify_tool("write_file", &json!({"path": path}), "", &[]);
        match risk::decide(&r, perm) {
            Err(why) => return Outcome::err(why),
            Ok(false) => {
                if let Err(e) = confirm(ctx, "danger", "发送文件到电脑", Some(w.id.clone()), path.to_string(), r.reason().to_string()).await {
                    return Outcome::err(e);
                }
            }
            Ok(true) => {}
        }
    } else if perm == Permission::Readonly {
        return Outcome::err("当前是只读档位，不能往电脑上写文件");
    }
    let token = crate::workers::new_download(&w.id, src);
    let req = ToolCallReq {
        call_id: String::new(),
        tool: "download_file".into(),
        args: json!({"url": format!("/api/worker/download/{token}"), "path": path, "name": name, "sha256": sha256, "size": size}),
        mcp_id: None,
        mcp_tool: None,
        permission: perm.max(Permission::Confirm),
    };
    worker_result(ctx, &w.id, req, 900).await
}

async fn show_ui(ctx: &ExecCtx<'_>, args: &Value) -> Outcome {
    use super::ui;
    // 有的模型会把组件字段直接平铺在参数里
    let comp = match args.get("component") {
        Some(c) if c.is_object() => c.clone(),
        _ if args.get("type").is_some() => args.clone(),
        _ => return Outcome::err("缺少 component（必须是带 type 字段的对象）。改好后再调用 show_ui。"),
    };
    let interactive = match ui::validate(&comp) {
        Ok(i) => i,
        Err(e) => return Outcome::err(format!("组件不合格：{e}。改好后再调用 show_ui。")),
    };
    let key = comp.get("key").and_then(|v| v.as_str()).map(|s| s.to_string());
    if let Some(k) = &key {
        match crate::sessions::find_ui(ctx.st, ctx.session_id, None, Some(k)).await {
            Ok(Some(mut m)) => {
                let Some(u) = m.ui.as_mut() else { return Outcome::err("找不到原组件") };
                if u.answer.is_some() {
                    return Outcome::err(format!("key「{k}」的组件用户已经作答，不能再更新；要显示新内容请换一个 key"));
                }
                u.component = comp.clone();
                u.interactive = interactive;
                if let Err(e) = crate::sessions::update_message(ctx.st, &m).await {
                    return Outcome::err(e.message);
                }
                return Outcome { ok: true, text: ui::shown_text(&comp, interactive, "", true), stop_turn: interactive, ..Default::default() };
            }
            Ok(None) => {}
            Err(e) => return Outcome::err(e.message),
        }
    }
    let id = format!("ui_{}", crate::state::new_id().replace('-', ""));
    let text = ui::shown_text(&comp, interactive, &id, false);
    Outcome { ok: true, text, ui: Some(UiBlock { id, key, component: comp, interactive, ..Default::default() }), stop_turn: interactive, ..Default::default() }
}

async fn server_tool(ctx: &ExecCtx<'_>, reg: &mut Registry, referenced: &mut Vec<String>, t: &str, args: &Value) -> Outcome {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    match t {
        "show_ui" => show_ui(ctx, args).await,
        n if super::skill_tools::handles(n) => super::skill_tools::execute(ctx, n, args).await,
        n if super::mcp_tools::handles(n) => super::mcp_tools::execute(ctx, reg, referenced, n, args).await,
        n if n.starts_with("task_") => super::task_tools::execute(ctx, reg, referenced, n, args).await,
        "get_location" => super::location::execute(ctx, &reg.location, args).await,
        "web_search" => {
            let q = match crate::search::query_from_args(args) {
                Ok(q) => q,
                Err(e) => return Outcome::err(e),
            };
            if let Ok(h) = crate::sessions::history(ctx.st, ctx.session_id).await {
                if super::web::searches_this_turn(&h) > super::web::MAX_SEARCH_PER_TURN {
                    return Outcome::err(format!("这一轮已经搜了 {} 次，先根据已有结果回答，或告诉用户还缺什么", super::web::MAX_SEARCH_PER_TURN));
                }
            }
            match crate::search::search(ctx.st, &q, None).await {
                Ok(o) => Outcome::ok(crate::search::format_for_model(&q, &o)),
                Err(e) => Outcome::err(e),
            }
        }
        "web_fetch" => {
            let (url, start, max) = super::web::fetch_args(args);
            if url.is_empty() {
                return Outcome::err("缺少网址 url");
            }
            let history = crate::sessions::history(ctx.st, ctx.session_id).await.map_err(|e| e.message);
            match history {
                Ok(h) if !super::web::is_allowed(&super::web::allowed_urls(&h), &url) => Outcome::err(
                    "这个网址没有在对话里出现过（用户消息、搜索结果、打开过的网页里都没有）。为防止资料被拼进网址发出去，不能直接打开自己拼的网址：先用 web_search 搜到它，或请用户把网址发过来。",
                ),
                Ok(_) => match super::web::fetch(&url, start, max).await {
                    Ok(s) => Outcome::ok(s),
                    Err(e) => Outcome::err(e),
                },
                Err(e) => Outcome::err(e),
            }
        }
        "list_workers" => {
            let mut s = String::new();
            for (l, w) in &reg.workers {
                s.push_str(&format!(
                    "- {l}：{} {}，{}，{}{}\n",
                    w.os,
                    w.hostname,
                    if ctx.st.worker_online(&w.id) { "在线" } else { "离线" },
                    if referenced.contains(&w.id) { "已引用" } else { "未引用" },
                    if w.has_gui { "" } else { "，无图形界面" }
                ));
            }
            Outcome::ok(if s.is_empty() { "没有可用的电脑".into() } else { s })
        }
        "use_worker" => match resolve_worker(ctx, reg, &g("worker"), referenced).await {
            Ok(w) => Outcome { ok: true, text: format!("已引用 {}，现在可以在它上面执行操作", g("worker")), worker_id: Some(w.id), ..Default::default() },
            Err(e) => Outcome::err(e),
        },
        "generate_image" => {
            let Some(m) = ctx.st.settings.read().default_image_model.clone() else { return Outcome::err("管理员还没有设置画图模型") };
            let target = match crate::providers::call_target(ctx.st, &m).await {
                Ok(t) => t,
                Err(e) => return Outcome::err(e.message),
            };
            let mut refs = Vec::new();
            for id in args.get("reference_ids").and_then(|v| v.as_array()).cloned().unwrap_or_default().iter().filter_map(|v| v.as_str()).take(4) {
                if let Some((mime, _, _, _)) = owned_attachment(ctx, id).await {
                    if let Some(d) = crate::sessions::read_attachment(ctx.st, id).await {
                        refs.push((mime, d));
                    }
                }
            }
            let size = if g("size").is_empty() { "1024x1024".to_string() } else { g("size") };
            match crate::providers::generate_image(ctx.st, &target, &g("prompt"), &size, &refs).await {
                Ok(imgs) => Outcome { ok: true, text: format!("已生成 {} 张图片，已显示给用户。", imgs.len()), images: imgs.into_iter().enumerate().map(|(i, (m, d))| (format!("image-{}.png", i + 1), m, d)).collect(), ..Default::default() },
                Err(e) => Outcome::err(format!("{e:#}")),
            }
        }
        "upload_to_worker" => {
            let w = match resolve_worker(ctx, reg, &g("worker"), referenced).await {
                Ok(w) => w,
                Err(e) => return Outcome::err(e),
            };
            let Some((_, name, size, sha)) = owned_attachment(ctx, &g("attachment_id")).await else { return Outcome::err("找不到这个附件") };
            send_file_to_worker(ctx, &w, crate::workers::DlSource::Attachment(g("attachment_id")), &name, &sha, size, &g("path")).await
        }
        // ---------- 记忆 ----------
        "memory_read" => {
            let ids: Vec<String> = args.get("ids").and_then(|v| v.as_array()).cloned().unwrap_or_default().iter().filter_map(|v| v.as_str().map(|s| s.to_string())).take(20).collect();
            let mut out = String::new();
            let mut hit = Vec::new();
            for id in &ids {
                if let Ok(Some(m)) = crate::memory::get(ctx.st, ctx.user_id, id).await {
                    if m.input.agent_id.is_none() || m.input.agent_id.as_deref() == ctx.agent_id {
                        out.push_str(&format!("## {}（{}，id: {}）\n{}\n\n", m.input.title, m.input.kind, m.id, m.input.content));
                        hit.push(m.id);
                    }
                }
            }
            crate::memory::touch(ctx.st, &hit).await;
            Outcome::ok(if out.is_empty() { "没有找到这些记忆".into() } else { out })
        }
        "memory_search" => match crate::memory::search(ctx.st, ctx.user_id, ctx.agent_id, &g("query")).await {
            Ok(list) => {
                let mut out = String::new();
                for m in &list {
                    out.push_str(&format!("- [{}] {}（id: {}）：{}\n", m.input.kind, m.input.title, m.id, m.input.content.chars().take(200).collect::<String>()));
                }
                Outcome::ok(if out.is_empty() { "没有相关记忆".into() } else { out })
            }
            Err(e) => Outcome::err(e.message),
        },
        "memory_save" => {
            let agent_only = args.get("agent_only").and_then(|v| v.as_bool()).unwrap_or(false);
            let i = MemoryInput { kind: g("type"), title: g("title"), content: g("content"), agent_id: if agent_only { ctx.agent_id.map(|s| s.to_string()) } else { None }, pinned: false };
            match crate::memory::insert(ctx.st, ctx.user_id, i, ctx.memory_source, Some(ctx.session_id)).await {
                Ok(m) => Outcome { ok: true, text: format!("已保存（id: {}）", m.id), notice: Some(format!("已记住：{}", m.input.title)), ..Default::default() },
                Err(e) => Outcome::err(e.message),
            }
        }
        "memory_update" => {
            let opt = |k: &str| args.get(k).and_then(|v| v.as_str()).map(|s| s.to_string()).filter(|s| !s.is_empty());
            match crate::memory::patch(ctx.st, ctx.user_id, &g("id"), opt("type"), opt("title"), opt("content"), None, None).await {
                Ok(m) => Outcome { ok: true, text: "已更新".into(), notice: Some(format!("已更新记忆：{}", m.input.title)), ..Default::default() },
                Err(e) => Outcome::err(e.message),
            }
        }
        "memory_delete" => match crate::memory::delete(ctx.st, ctx.user_id, &g("id")).await {
            Ok(Some(m)) => Outcome { ok: true, text: "已删除".into(), notice: Some(format!("已删除记忆：{}", m.input.title)), ..Default::default() },
            Ok(None) => Outcome::err("没有这条记忆"),
            Err(e) => Outcome::err(e.message),
        },
        // ---------- Skills ----------
        "use_skill" => {
            let Some(s) = find_skill(ctx, &g("name")) else { return Outcome::err("没有这个 Skill") };
            let mut out = format!("# Skill：{}\n{}\n\n{}\n", s.name, s.description, s.body);
            if !s.files.is_empty() {
                out.push_str("\n附件：\n");
                for f in &s.files {
                    out.push_str(&format!("- {}（{} 字节）\n", f.path, f.size));
                }
                out.push_str("文本附件用 skill_read 读取；要运行脚本先用 skill_install 拷到电脑上。\n");
            }
            Outcome::ok(out)
        }
        "skill_read" => {
            let Some(s) = find_skill(ctx, &g("name")) else { return Outcome::err("没有这个 Skill") };
            match crate::skills::read_file(ctx.st, &s.id, g("path").trim_start_matches('/')).await {
                Ok(Some(d)) => {
                    if d.iter().take(8000).any(|b| *b == 0) {
                        Outcome::err("这是二进制文件，不能当文本读；需要的话用 skill_install 拷到电脑上")
                    } else {
                        let mut t = String::from_utf8_lossy(&d).into_owned();
                        if t.len() > 200 * 1024 {
                            let mut cut = 200 * 1024;
                            while !t.is_char_boundary(cut) {
                                cut -= 1;
                            }
                            t.truncate(cut);
                            t.push_str("\n…（已截断）");
                        }
                        Outcome::ok(t)
                    }
                }
                Ok(None) => Outcome::err("没有这个附件"),
                Err(e) => Outcome::err(e.message),
            }
        }
        "skill_install" => {
            let Some(s) = find_skill(ctx, &g("name")) else { return Outcome::err("没有这个 Skill") };
            let w = match resolve_worker(ctx, reg, &g("worker"), referenced).await {
                Ok(w) => w,
                Err(e) => return Outcome::err(e),
            };
            let base = if w.os == "windows" { format!("~\\.limon\\skills\\{}", s.name) } else { format!("~/.limon/skills/{}", s.name) };
            let mut done = Vec::new();
            for f in &s.files {
                let Ok(Some(d)) = crate::skills::read_file(ctx.st, &s.id, &f.path).await else { continue };
                let sha = limon_crypto::sha256_hex(&d);
                let target = if w.os == "windows" { format!("{base}\\{}", f.path.replace('/', "\\")) } else { format!("{base}/{}", f.path) };
                let r = send_file_to_worker(ctx, &w, crate::workers::DlSource::SkillFile(s.id.clone(), f.path.clone()), &f.path, &sha, d.len() as i64, &target).await;
                if !r.ok {
                    return Outcome { worker_id: Some(w.id), ..Outcome::err(format!("拷贝 {} 失败：{}", f.path, r.text)) };
                }
                done.push(f.path.clone());
            }
            Outcome { ok: true, text: format!("已把 {} 个文件拷到 {base}：{}", done.len(), done.join("、")), worker_id: Some(w.id), ..Default::default() }
        }
        _ => Outcome::err("未知工具"),
    }
}

fn find_skill(ctx: &ExecCtx<'_>, name: &str) -> Option<crate::skills::Row> {
    let name = name.trim();
    ctx.skills.lock().iter().find(|s| s.name == name).cloned()
}

/// 用户自己的附件：（MIME、名字、大小、SHA-256）。
async fn owned_attachment(ctx: &ExecCtx<'_>, id: &str) -> Option<(String, String, i64, String)> {
    let (aid, uid) = (id.to_string(), ctx.user_id.to_string());
    ctx.st
        .db
        .call(move |c| {
            use crate::db::OptionalExtension;
            c.query_row("SELECT mime, name, size, sha256 FROM attachments WHERE id = ?1 AND user_id = ?2", crate::db::params![aid, uid], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))).optional()
        })
        .await
        .ok()
        .flatten()
}
