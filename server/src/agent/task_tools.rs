//! 在聊天里建和管定时任务、任务笔记与数据表（docs/spec.md 8.1、8.2）。

use super::tools::{ExecCtx, Outcome, Registry};
use crate::tasks::{self, TaskRow};
use limon_proto::api::*;
use serde_json::{json, Value};
use std::str::FromStr;

fn schedule_schema() -> Value {
    json!({
        "type": "object",
        "description": "执行计划。cron：5 段表达式（分 时 日 月 周），如每天 9 点是 \"0 9 * * *\"、每周一 8:30 是 \"30 8 * * 1\"；interval：每隔 N 分钟（至少 5）；once：在某个时间执行一次，at 写服务器时区的本地时间 \"YYYY-MM-DD HH:MM\"",
        "properties": {
            "kind": {"type": "string", "enum": ["cron", "interval", "once"]},
            "expr": {"type": "string", "description": "kind = cron 时的表达式"},
            "tz": {"type": "string", "description": "kind = cron 时的时区，如 Asia/Shanghai，不填用服务器时区"},
            "minutes": {"type": "integer", "description": "kind = interval 时的间隔分钟数"},
            "at": {"type": "string", "description": "kind = once 时的执行时间，\"YYYY-MM-DD HH:MM\""}
        },
        "required": ["kind"]
    })
}

/// 新建 / 修改共用的字段。
fn input_props(worker_labels: &[String]) -> serde_json::Map<String, Value> {
    let workers = if worker_labels.is_empty() {
        json!({"type": "array", "items": {"type": "string"}, "description": "执行时引用的电脑（worker 名字）。要用某台电脑上的 MCP 就必须带上它。新建时不填就用当前会话引用的电脑，不需要电脑就传 []"})
    } else {
        json!({"type": "array", "items": {"type": "string", "enum": worker_labels}, "description": "执行时引用的电脑（worker 名字）。要用某台电脑上的 MCP 就必须带上它。新建时不填就用当前会话引用的电脑，不需要电脑就传 []"})
    };
    let v = json!({
        "name": {"type": "string", "description": "任务名字，简短说清做什么"},
        "prompt": {"type": "string", "description": "每次执行时交给 AI 的完整要求，要让一个不了解这段对话的 AI 也能照着做。已经做成 Skill 的，写明「先调用 use_skill，名字是 …」。会随时间增减的清单（还在追的剧、已完结要停的）不要写进这里，建成后用 task_data_put 存进数据表"},
        "schedule": schedule_schema(),
        "workers": workers,
        "permission": {"type": "string", "enum": ["readonly", "confirm", "full"], "description": "执行时的档位。没人看着时要调用 MCP、写文件或存网盘就填 full（确认卡片上会写明，用户点了才生效；电脑自身的上限更严时按更严的来）。confirm 会在插件调用和危险操作时停下来等人，无人值守会卡住。默认用当前会话的档位"},
        "missed": {"type": "string", "enum": ["catch_up", "skip"], "description": "到点时引用的电脑不在线：catch_up 等上线后补跑（默认）、skip 跳过"},
        "reuse_session": {"type": "boolean", "description": "默认 true：每次都接着同一个会话执行（能看到上次的对话；会话被用户删了，下次自动新建一个再接着用）。false：每次新建一个会话。用户没提就不要传"},
        "notify_on_success": {"type": "boolean", "description": "成功时发通知，默认 true"},
        "notify_on_failure": {"type": "boolean", "description": "失败时发通知，默认 true"},
        "enabled": {"type": "boolean", "description": "启用，默认 true；false 就是暂停"}
    });
    v.as_object().cloned().unwrap_or_default()
}

fn task_param() -> Value {
    json!({"type": "string", "description": "任务的 id 或名字"})
}

/// 注册工具。`manage`：普通会话（能管理定时任务）；`in_task`：定时任务自己的会话（笔记与数据只对本任务）。
pub fn defs(manage: bool, in_task: bool, worker_labels: &[String]) -> Vec<(&'static str, &'static str, Value)> {
    let mut out: Vec<(&'static str, &'static str, Value)> = Vec::new();
    if manage {
        out.push(("task_list", "列出用户的全部定时任务（名字、计划、启用、下次执行、上次结果）。", json!({"type": "object", "properties": {}})));
        out.push(("task_get", "查看一个定时任务的全部设置、任务笔记、数据表概况和最近几次执行。", json!({"type": "object", "properties": {"task": task_param()}, "required": ["task"]})));
        let mut p = input_props(worker_labels);
        out.push((
            "task_create",
            "新建定时任务。先跟用户聊清楚要做什么、多久做一次、用哪台电脑、结果放哪里，再调用。调用后会弹卡片给用户确认，确认了才建成；不会自动试跑，用户要试再调 task_run。每次执行都是一轮完整的 AI：能 use_skill、能调用所引用电脑上的 MCP、能读写本任务的笔记和数据表，结果会发回这个会话。prompt 里写明要先 use_skill 的名字；会变化的清单不要写进 prompt，建成后用 task_data_put 写入。没人看着时要调用插件或写文件，permission 填 full。",
            json!({"type": "object", "properties": p.clone(), "required": ["name", "prompt", "schedule"]}),
        ));
        p.insert("task".into(), task_param());
        out.push(("task_update", "修改定时任务：只传要改的字段。调用后弹卡片给用户确认（标出改前改后），确认了才生效。暂停 / 恢复用 enabled。", json!({"type": "object", "properties": p, "required": ["task"]})));
        out.push(("task_delete", "删除定时任务（连同它的笔记和数据表）。调用后弹卡片给用户确认。", json!({"type": "object", "properties": {"task": task_param()}, "required": ["task"]})));
        out.push(("task_run", "立即执行一次定时任务。只在用户要求试跑或马上执行时调用。执行结束后结果会发回任务的管理会话。", json!({"type": "object", "properties": {"task": task_param()}, "required": ["task"]})));
        out.push(("task_runs", "查看定时任务的执行记录（时间、结果、摘要、执行会话）。", json!({"type": "object", "properties": {"task": task_param(), "limit": {"type": "integer", "description": "条数，默认 10"}}, "required": ["task"]})));
    }
    if manage || in_task {
        let with_task = |mut props: serde_json::Map<String, Value>, mut req: Vec<&str>| -> Value {
            if !in_task {
                props.insert("task".into(), task_param());
                req.insert(0, "task");
            }
            json!({"type": "object", "properties": props, "required": req})
        };
        let obj = |v: Value| v.as_object().cloned().unwrap_or_default();
        out.push((
            "task_notes_write",
            if in_task { "整段改写本任务的笔记（下次执行时会放进系统提示词）。记跨次要记住的事：用户的新要求、进度、上次停在哪。最多 2 万字，写全部内容而不是只写新增的部分。" } else { "整段改写某个定时任务的笔记（任务每次执行时会读到）。先用 task_get 看现有笔记，再写全部内容。" },
            with_task(obj(json!({"content": {"type": "string", "description": "笔记的全部内容"}})), vec!["content"]),
        ));
        out.push((
            "task_data_query",
            "查任务数据表。不填 table 时列出全部表和行数；填 table 时按更新时间倒序返回行，可用 keyword 过滤（key 或内容包含）。",
            with_task(
                obj(json!({
                    "table": {"type": "string"},
                    "keyword": {"type": "string"},
                    "limit": {"type": "integer", "description": "默认 50，最多 500"},
                    "offset": {"type": "integer"}
                })),
                vec![],
            ),
        ));
        out.push((
            "task_data_put",
            "往任务数据表里写行：按 key 新增或整行替换（同表内 key 唯一，比如剧名）。表不存在会自动建。一次最多 100 行，每行的 data 是 JSON 对象。",
            with_task(
                obj(json!({
                    "table": {"type": "string", "description": "表名，如「剧集」"},
                    "rows": {"type": "array", "items": {"type": "object", "properties": {"key": {"type": "string"}, "data": {"type": "object"}}, "required": ["key", "data"]}}
                })),
                vec!["table", "rows"],
            ),
        ));
        out.push(("task_data_delete", "按 key 删掉任务数据表里的行。", with_task(obj(json!({"table": {"type": "string"}, "keys": {"type": "array", "items": {"type": "string"}}})), vec!["table", "keys"])));
    }
    out
}

pub fn title(name: &str) -> Option<&'static str> {
    Some(match name {
        "task_list" => "列出定时任务",
        "task_get" => "查看定时任务",
        "task_create" => "新建定时任务",
        "task_update" => "修改定时任务",
        "task_delete" => "删除定时任务",
        "task_run" => "执行定时任务",
        "task_runs" => "查看执行记录",
        "task_notes_write" => "写任务笔记",
        "task_data_query" => "查任务数据",
        "task_data_put" => "写任务数据",
        "task_data_delete" => "删任务数据",
        _ => return None,
    })
}

pub fn summarize(name: &str, args: &Value) -> String {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    match name {
        "task_create" => g("name"),
        "task_data_query" | "task_data_put" | "task_data_delete" => [g("task"), g("table")].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · "),
        _ => g("task"),
    }
}

// ---------------- 文字 ----------------

fn server_tz() -> chrono_tz::Tz {
    std::env::var("TZ").ok().and_then(|s| chrono_tz::Tz::from_str(&s).ok()).unwrap_or(chrono_tz::Asia::Shanghai)
}

fn fmt_time(ms: i64) -> String {
    chrono::DateTime::from_timestamp_millis(ms).map(|d| d.with_timezone(&server_tz()).format("%Y-%m-%d %H:%M").to_string()).unwrap_or_default()
}

const WEEKDAYS: [&str; 8] = ["日", "一", "二", "三", "四", "五", "六", "日"];

/// 计划的中文说明。
pub fn schedule_text(s: &Schedule) -> String {
    match s {
        Schedule::Once { at } => format!("{} 执行一次", fmt_time(*at)),
        Schedule::Interval { minutes } => {
            if minutes % 60 == 0 {
                format!("每 {} 小时", minutes / 60)
            } else {
                format!("每 {minutes} 分钟")
            }
        }
        Schedule::Cron { expr, tz } => {
            let f: Vec<&str> = expr.split_whitespace().collect();
            let tz_note = if tz.is_empty() { String::new() } else { format!("（{tz}）") };
            let hm = |m: &str, h: &str| -> Option<String> { Some(format!("{:02}:{:02}", h.parse::<u32>().ok()?, m.parse::<u32>().ok()?)) };
            let plain = match f.as_slice() {
                [m, "*", "*", "*", "*"] => m.parse::<u32>().ok().map(|m| format!("每小时第 {m} 分")),
                [m, h, "*", "*", "*"] => hm(m, h).map(|t| format!("每天 {t}")),
                [m, h, "*", "*", "1-5"] => hm(m, h).map(|t| format!("工作日 {t}")),
                [m, h, "*", "*", d] => {
                    let days: Option<Vec<&str>> = d.split(',').map(|x| x.parse::<usize>().ok().filter(|n| *n <= 7).map(|n| WEEKDAYS[n])).collect();
                    match (hm(m, h), days) {
                        (Some(t), Some(ds)) => Some(format!("每周{} {t}", ds.join("、"))),
                        _ => None,
                    }
                }
                [m, h, d, "*", "*"] => match (hm(m, h), d.parse::<u32>()) {
                    (Some(t), Ok(d)) => Some(format!("每月 {d} 日 {t}")),
                    _ => None,
                },
                _ => None,
            };
            match plain {
                Some(p) => format!("{p}{tz_note}"),
                None => format!("Cron「{expr}」{tz_note}"),
            }
        }
    }
}

fn permission_text(p: Permission) -> &'static str {
    match p {
        Permission::Readonly => "只读",
        Permission::Confirm => "危险操作要确认",
        Permission::Full => "完全信任",
    }
}

fn worker_names(reg: &Registry, ids: &[String]) -> String {
    if ids.is_empty() {
        return "不用电脑".into();
    }
    ids.iter().map(|id| reg.labels.get(id).cloned().unwrap_or_else(|| "（已不可用的电脑）".into())).collect::<Vec<_>>().join("、")
}

/// 卡片与 task_get 共用的逐项说明。
fn detail_rows(reg: &Registry, t: &TaskInput) -> Vec<(&'static str, String)> {
    vec![
        ("名字", t.name.clone()),
        ("计划", schedule_text(&t.schedule)),
        ("电脑", worker_names(reg, &t.workers)),
        ("档位", permission_text(t.permission).to_string()),
        ("模型", t.model.model_id.clone()),
        ("电脑不在线时", if t.missed == "skip" { "跳过".into() } else { "上线后补跑".into() }),
        ("会话", if t.reuse_session { "每次沿用同一个会话".into() } else { "每次新建会话".into() }),
        (
            "通知",
            match (t.notify.on_success, t.notify.on_failure) {
                (true, true) => "成功和失败都通知".into(),
                (false, true) => "只在失败时通知".into(),
                (true, false) => "只在成功时通知".into(),
                (false, false) => "不通知".into(),
            },
        ),
        ("状态", if t.enabled { "启用".into() } else { "暂停".into() }),
        ("要求", t.prompt.clone()),
    ]
}

fn run_status_text(s: &str) -> &'static str {
    match s {
        "running" => "执行中",
        "success" => "成功",
        "failed" => "失败",
        "skipped" => "跳过",
        "cancelled" => "已取消",
        _ => "未知",
    }
}

// ---------------- 参数 ----------------

fn parse_at(s: &str) -> Result<i64, String> {
    let s = s.trim();
    if let Ok(d) = chrono::DateTime::parse_from_rfc3339(s) {
        return Ok(d.timestamp_millis());
    }
    for f in ["%Y-%m-%d %H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M", "%Y-%m-%dT%H:%M:%S", "%Y/%m/%d %H:%M"] {
        if let Ok(n) = chrono::NaiveDateTime::parse_from_str(s, f) {
            use chrono::TimeZone;
            return server_tz().from_local_datetime(&n).earliest().map(|d| d.timestamp_millis()).ok_or_else(|| "这个时间在本地时区里不存在".to_string());
        }
    }
    Err(format!("执行时间「{s}」看不懂，请写成 YYYY-MM-DD HH:MM"))
}

fn parse_schedule(v: &Value) -> Result<Schedule, String> {
    let g = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    match g("kind").as_str() {
        "cron" => Ok(Schedule::Cron { expr: g("expr"), tz: g("tz") }),
        "interval" => Ok(Schedule::Interval { minutes: v.get("minutes").and_then(|x| x.as_i64().or_else(|| x.as_str().and_then(|s| s.parse().ok()))).ok_or("interval 要写 minutes")? }),
        "once" => Ok(Schedule::Once { at: parse_at(&g("at"))? }),
        _ => Err("schedule.kind 只能是 cron、interval、once".into()),
    }
}

/// 把参数里的字段套到任务设置上（新建时 base 是默认值）。
fn apply(reg: &Registry, base: &mut TaskInput, args: &Value) -> Result<(), String> {
    let s = |k: &str| args.get(k).and_then(|v| v.as_str()).map(|x| x.to_string());
    let b = |k: &str| args.get(k).and_then(|v| v.as_bool());
    if let Some(v) = s("name") {
        base.name = v;
    }
    if let Some(v) = s("prompt") {
        base.prompt = v;
    }
    if let Some(v) = args.get("schedule").filter(|v| v.is_object()) {
        base.schedule = parse_schedule(v)?;
    }
    if let Some(list) = args.get("workers").and_then(|v| v.as_array()) {
        let mut ids = Vec::new();
        for l in list.iter().filter_map(|x| x.as_str()) {
            let w = reg.workers.get(l).or_else(|| reg.workers.values().find(|w| w.id == l || w.name.eq_ignore_ascii_case(l))).ok_or_else(|| format!("没有叫「{l}」的电脑，用 list_workers 看看有哪些"))?;
            ids.push(w.id.clone());
        }
        base.workers = ids;
    }
    if let Some(v) = s("permission") {
        base.permission = serde_json::from_value(json!(v)).map_err(|_| "permission 只能是 readonly、confirm、full".to_string())?;
    }
    if let Some(v) = s("missed") {
        base.missed = v;
    }
    if let Some(v) = b("reuse_session") {
        base.reuse_session = v;
    }
    if let Some(v) = b("notify_on_success") {
        base.notify.on_success = v;
    }
    if let Some(v) = b("notify_on_failure") {
        base.notify.on_failure = v;
    }
    if let Some(v) = b("enabled") {
        base.enabled = v;
    }
    Ok(())
}

// ---------------- 执行 ----------------

/// 弹一张逐项确认卡片。`kind` 为 `task` 或 `skill`（客户端按这个画卡片）。
pub(super) async fn confirm_card(ctx: &ExecCtx<'_>, kind: &str, tool: &str, summary: String, details: Vec<ConfirmDetail>) -> Result<(), String> {
    // 不认识 details 的老客户端只显示 reason：把逐项内容也写进去
    let reason = details
        .iter()
        .map(|d| match &d.old {
            Some(o) => format!("{}：{} → {}", d.label, o, d.value),
            None => format!("{}：{}", d.label, d.value),
        })
        .collect::<Vec<_>>()
        .join("\n");
    let info = ConfirmInfo { kind: kind.into(), tool: tool.into(), summary, reason, details, ..Default::default() };
    let (ok, by) = crate::sessions::ask_confirm(ctx.st, ctx.session_id, ctx.run_id, info, ctx.cancel).await;
    if ok {
        Ok(())
    } else if by == "超时" {
        Err("10 分钟内用户没有确认，没有写入".into())
    } else if by == "已停止" {
        Err("已停止".into())
    } else {
        Err("用户拒绝了，没有写入。问问用户哪里要改".into())
    }
}

async fn confirm_task(ctx: &ExecCtx<'_>, summary: String, details: Vec<ConfirmDetail>) -> Result<(), String> {
    confirm_card(ctx, "task", "定时任务", summary, details).await
}

async fn find(ctx: &ExecCtx<'_>, args: &Value) -> Result<TaskRow, String> {
    let key = args.get("task").and_then(|v| v.as_str()).unwrap_or("").to_string();
    match tasks::find_task(ctx.st, ctx.user_id, &key).await {
        Ok(Some(t)) => Ok(t),
        Ok(None) => Err(format!("没有找到任务「{key}」（名字重复时用 id），用 task_list 看看")),
        Err(e) => Err(e.message),
    }
}

/// 数据工具要操作的任务：定时任务自己的会话里是本任务，普通会话里看 task 参数。
async fn data_target(ctx: &ExecCtx<'_>, args: &Value) -> Result<String, String> {
    match ctx.task_id {
        Some(id) => Ok(id.to_string()),
        None => find(ctx, args).await.map(|t| t.id),
    }
}

/// 管理会话不在了（被删）时换成当前会话。
async fn adopt_origin(ctx: &ExecCtx<'_>, t: &TaskRow) {
    let alive = match &t.origin_session_id {
        Some(o) => matches!(crate::sessions::load_session(ctx.st, o).await, Ok(Some(_))),
        None => false,
    };
    if !alive {
        tasks::set_origin(ctx.st, &t.id, Some(ctx.session_id)).await;
    }
}

pub async fn execute(ctx: &ExecCtx<'_>, reg: &Registry, referenced: &[String], name: &str, args: &Value) -> Outcome {
    match run(ctx, reg, referenced, name, args).await {
        Ok(o) => o,
        Err(e) => Outcome::err(e),
    }
}

async fn run(ctx: &ExecCtx<'_>, reg: &Registry, referenced: &[String], name: &str, args: &Value) -> Result<Outcome, String> {
    let st = ctx.st;
    let e = |x: crate::error::ApiErr| x.message;
    match name {
        "task_list" => {
            let list = tasks::list_tasks(st, Some(ctx.user_id)).await.map_err(e)?;
            if list.is_empty() {
                return Ok(Outcome::ok("还没有定时任务"));
            }
            let mut s = String::new();
            for t in &list {
                s.push_str(&format!(
                    "- {}（id {}）：{}，{}{}{}\n",
                    t.input.name,
                    t.id,
                    schedule_text(&t.input.schedule),
                    if t.input.enabled { "启用" } else { "暂停" },
                    t.next_run_at.map(|n| format!("，下次 {}", fmt_time(n))).unwrap_or_default(),
                    t.last_run.as_ref().map(|r| format!("，上次 {} {}", fmt_time(r.started_at), run_status_text(&r.status))).unwrap_or_default()
                ));
            }
            Ok(Outcome::ok(s))
        }
        "task_get" => {
            let row = find(ctx, args).await?;
            let t = tasks::to_api(st, row).await.map_err(e)?;
            let mut s = format!("# {}（id {}）\n", t.input.name, t.id);
            for (k, v) in detail_rows(reg, &t.input) {
                s.push_str(&format!("- {k}：{v}\n"));
            }
            if let Some(n) = t.next_run_at {
                s.push_str(&format!("- 下次执行：{}\n", fmt_time(n)));
            }
            s.push_str(&format!("\n## 任务笔记\n{}\n", if t.notes.is_empty() { "（空）" } else { &t.notes }));
            s.push_str("\n## 数据表\n");
            if t.tables.is_empty() {
                s.push_str("（没有）\n");
            }
            for tb in &t.tables {
                s.push_str(&format!("- {}：{} 行\n", tb.name, tb.rows));
            }
            let runs = tasks::list_runs(st, &t.id, 5).await.map_err(e)?;
            s.push_str("\n## 最近的执行\n");
            if runs.is_empty() {
                s.push_str("（还没执行过）\n");
            }
            for r in &runs {
                s.push_str(&format!("- {} {}", fmt_time(r.started_at), run_status_text(&r.status)));
                if !r.error.is_empty() {
                    s.push_str(&format!("：{}", r.error));
                } else if !r.summary.is_empty() {
                    s.push_str(&format!("：{}", r.summary.chars().take(200).collect::<String>()));
                }
                s.push('\n');
            }
            Ok(Outcome::ok(s))
        }
        "task_create" => {
            let mut input = TaskInput {
                name: String::new(),
                workers: referenced.iter().filter(|id| reg.labels.contains_key(*id)).cloned().collect(),
                model: ctx.model.clone(),
                prompt: String::new(),
                permission: ctx.permission,
                disabled_mcp: ctx.disabled_mcp.to_vec(),
                schedule: Schedule::Interval { minutes: 60 },
                missed: "catch_up".into(),
                reuse_session: true,
                notify: TaskNotify { on_success: true, on_failure: true },
                enabled: true,
            };
            if args.get("schedule").map(|v| !v.is_object()).unwrap_or(true) {
                return Err("缺少 schedule".into());
            }
            apply(reg, &mut input, args)?;
            tasks::check_input_for(st, ctx.user_id, &mut input).await.map_err(e)?;
            let details = detail_rows(reg, &input).into_iter().map(|(k, v)| ConfirmDetail { label: k.into(), value: v, old: None }).collect();
            confirm_task(ctx, format!("新建定时任务「{}」", input.name), details).await?;
            let t = tasks::create_task(st, ctx.user_id, input, Some(ctx.session_id.to_string())).await.map_err(e)?;
            let next = t.next_run_at.map(|n| format!("，下次执行 {}", fmt_time(n))).unwrap_or_default();
            Ok(Outcome { ok: true, text: format!("已新建（id {}）{next}。每次的结果会发回这个会话。", t.id), notice: Some(format!("已新建定时任务：{}", t.input.name)), ..Default::default() })
        }
        "task_update" => {
            let row = find(ctx, args).await?;
            let mut input = row.input.clone();
            apply(reg, &mut input, args)?;
            tasks::check_input_for(st, ctx.user_id, &mut input).await.map_err(e)?;
            let before = detail_rows(reg, &row.input);
            let after = detail_rows(reg, &input);
            let mut details = Vec::new();
            let mut changed = false;
            for ((k, old), (_, new)) in before.into_iter().zip(after) {
                if old != new {
                    changed = true;
                    details.push(ConfirmDetail { label: k.into(), value: new, old: Some(old) });
                } else if k == "名字" || k == "计划" {
                    details.push(ConfirmDetail { label: k.into(), value: new, old: None });
                }
            }
            if !changed {
                return Ok(Outcome::ok("没有要改的地方"));
            }
            confirm_task(ctx, format!("修改定时任务「{}」", row.input.name), details).await?;
            let t = tasks::update_task(st, &row, input).await.map_err(e)?;
            adopt_origin(ctx, &row).await;
            Ok(Outcome { ok: true, text: format!("已修改{}", t.next_run_at.map(|n| format!("，下次执行 {}", fmt_time(n))).unwrap_or_default()), notice: Some(format!("已修改定时任务：{}", t.input.name)), ..Default::default() })
        }
        "task_delete" => {
            let row = find(ctx, args).await?;
            let tables = tasks::data_tables(st, &row.id).await.map_err(e)?;
            let mut details = vec![
                ConfirmDetail { label: "名字".into(), value: row.input.name.clone(), old: None },
                ConfirmDetail { label: "计划".into(), value: schedule_text(&row.input.schedule), old: None },
            ];
            if !row.notes.is_empty() || !tables.is_empty() {
                let rows: i64 = tables.iter().map(|t| t.rows).sum();
                details.push(ConfirmDetail { label: "一起删掉".into(), value: format!("任务笔记、{} 张数据表共 {rows} 行", tables.len()), old: None });
            }
            confirm_task(ctx, format!("删除定时任务「{}」", row.input.name), details).await?;
            tasks::delete_task(st, &row.id).await.map_err(e)?;
            Ok(Outcome { ok: true, text: "已删除".into(), notice: Some(format!("已删除定时任务：{}", row.input.name)), ..Default::default() })
        }
        "task_run" => {
            let row = find(ctx, args).await?;
            adopt_origin(ctx, &row).await;
            let sid = tasks::execute(st, &row).await.map_err(e)?;
            Ok(Outcome { ok: true, text: format!("已开始执行（执行会话 id {sid}），结束后结果会发回任务的管理会话。"), notice: Some(format!("已开始执行定时任务：{}", row.input.name)), ..Default::default() })
        }
        "task_runs" => {
            let row = find(ctx, args).await?;
            let limit = args.get("limit").and_then(|v| v.as_i64()).unwrap_or(10);
            let runs = tasks::list_runs(st, &row.id, limit).await.map_err(e)?;
            if runs.is_empty() {
                return Ok(Outcome::ok("还没执行过"));
            }
            let mut s = String::new();
            for r in &runs {
                s.push_str(&format!("- {} {}", fmt_time(r.started_at), run_status_text(&r.status)));
                if let Some(f) = r.finished_at {
                    s.push_str(&format!("（用时 {} 秒）", (f - r.started_at).max(0) / 1000));
                }
                if let Some(sid) = &r.session_id {
                    s.push_str(&format!("，执行会话 {sid}"));
                }
                if !r.error.is_empty() {
                    s.push_str(&format!("，错误：{}", r.error));
                }
                if !r.summary.is_empty() {
                    s.push_str(&format!("，摘要：{}", r.summary.chars().take(300).collect::<String>()));
                }
                s.push('\n');
            }
            Ok(Outcome::ok(s))
        }
        "task_notes_write" => {
            let tid = data_target(ctx, args).await?;
            let content = args.get("content").and_then(|v| v.as_str()).unwrap_or("");
            tasks::set_notes(st, &tid, content).await.map_err(e)?;
            Ok(Outcome { ok: true, text: format!("笔记已保存（{} 字）", content.chars().count()), notice: ctx.task_id.is_none().then(|| "已更新任务笔记".to_string()), ..Default::default() })
        }
        "task_data_query" => {
            let tid = data_target(ctx, args).await?;
            let table = args.get("table").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            if table.is_empty() {
                let tables = tasks::data_tables(st, &tid).await.map_err(e)?;
                if tables.is_empty() {
                    return Ok(Outcome::ok("还没有数据表"));
                }
                return Ok(Outcome::ok(tables.iter().map(|t| format!("- {}：{} 行", t.name, t.rows)).collect::<Vec<_>>().join("\n")));
            }
            let kw = args.get("keyword").and_then(|v| v.as_str()).unwrap_or("");
            let limit = args.get("limit").and_then(|v| v.as_i64()).unwrap_or(50);
            let offset = args.get("offset").and_then(|v| v.as_i64()).unwrap_or(0);
            let (rows, total) = tasks::data_query(st, &tid, &table, kw, limit, offset).await.map_err(e)?;
            let mut s = format!("「{table}」共 {total} 行{}，这里是第 {} 到 {} 行：\n", if kw.is_empty() { String::new() } else { format!("（包含「{kw}」）") }, offset.max(0) + 1, offset.max(0) + rows.len() as i64);
            for r in &rows {
                s.push_str(&format!("- {}：{}\n", r.key, r.data));
            }
            Ok(Outcome::ok(s))
        }
        "task_data_put" => {
            let tid = data_target(ctx, args).await?;
            let table = args.get("table").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            let mut rows = Vec::new();
            for r in args.get("rows").and_then(|v| v.as_array()).cloned().unwrap_or_default() {
                let k = r.get("key").map(|v| v.as_str().map(|s| s.to_string()).unwrap_or_else(|| v.to_string())).unwrap_or_default();
                rows.push((k.trim().to_string(), r.get("data").cloned().unwrap_or(Value::Null)));
            }
            let n = tasks::data_put(st, &tid, &table, rows).await.map_err(e)?;
            Ok(Outcome { ok: true, text: format!("已写入「{table}」{n} 行"), notice: ctx.task_id.is_none().then(|| format!("已更新任务数据：{table}")), ..Default::default() })
        }
        "task_data_delete" => {
            let tid = data_target(ctx, args).await?;
            let table = args.get("table").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            let keys: Vec<String> = args.get("keys").and_then(|v| v.as_array()).cloned().unwrap_or_default().iter().filter_map(|v| v.as_str().map(|s| s.to_string())).collect();
            let n = tasks::data_delete(st, &tid, &table, keys).await.map_err(e)?;
            Ok(Outcome { ok: true, text: format!("已从「{table}」删掉 {n} 行"), notice: (ctx.task_id.is_none() && n > 0).then(|| format!("已删掉任务数据：{table} {n} 行")), ..Default::default() })
        }
        _ => Err("未知工具".into()),
    }
}

/// 定时任务执行时放进系统提示词的部分：任务笔记与数据表概况。
pub async fn run_prompt(st: &crate::state::St, task_id: &str) -> Option<String> {
    let t = tasks::load_task(st, task_id).await.ok().flatten()?;
    let tables = tasks::data_tables(st, task_id).await.unwrap_or_default();
    let mut s = format!("\n\n## 定时任务「{}」\n这是定时任务的一次自动执行，没有人在旁边看着，不要等用户回复；做完后最后一条回复写清这次做了什么、结果如何（会发给用户）。\n", t.input.name);
    s.push_str("本任务有自己的笔记和数据表，跨次保存：开始时先看笔记和需要的表，避免重复做过的事；结束前把新的进度、发现、用户要求的变化写回去（task_notes_write 整段改写笔记，task_data_put / task_data_delete 改表）。\n");
    s.push_str("系统提示里列出的 Skill，用得上就先 use_skill，再照说明调用本任务引用的电脑上的 MCP。\n");
    s.push_str("数据表里的行就是这次要处理的清单：表里没有的不要做；做完用 task_data_put 更新进度；已经结束、不用再处理的用 task_data_delete 删掉，以后的执行就不再管。\n");
    s.push_str(&format!("### 任务笔记\n{}\n", if t.notes.is_empty() { "（空）".to_string() } else { t.notes.clone() }));
    s.push_str("### 数据表\n");
    if tables.is_empty() {
        s.push_str("（还没有，需要时用 task_data_put 建）\n");
    }
    for tb in &tables {
        s.push_str(&format!("- {}：{} 行（用 task_data_query 查）\n", tb.name, tb.rows));
    }
    Some(s)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn schedule_texts() {
        assert_eq!(schedule_text(&Schedule::Cron { expr: "0 9 * * *".into(), tz: String::new() }), "每天 09:00");
        assert_eq!(schedule_text(&Schedule::Cron { expr: "30 8 * * 1,3".into(), tz: String::new() }), "每周一、三 08:30");
        assert_eq!(schedule_text(&Schedule::Cron { expr: "0 20 * * 1-5".into(), tz: String::new() }), "工作日 20:00");
        assert_eq!(schedule_text(&Schedule::Cron { expr: "*/5 * * * *".into(), tz: "UTC".into() }), "Cron「*/5 * * * *」（UTC）");
        assert_eq!(schedule_text(&Schedule::Interval { minutes: 120 }), "每 2 小时");
        assert_eq!(schedule_text(&Schedule::Cron { expr: "15 * * * *".into(), tz: String::new() }), "每小时第 15 分");
    }
    #[test]
    fn parse_schedules() {
        assert!(matches!(parse_schedule(&json!({"kind":"interval","minutes":30})), Ok(Schedule::Interval { minutes: 30 })));
        assert!(parse_schedule(&json!({"kind":"once","at":"2030-01-02 09:30"})).is_ok());
        assert!(parse_schedule(&json!({"kind":"once","at":"明天"})).is_err());
        assert!(parse_schedule(&json!({"kind":"weekly"})).is_err());
    }
    #[test]
    fn tool_sets() {
        let chat: Vec<&str> = defs(true, false, &[]).iter().map(|d| d.0).collect();
        assert!(chat.contains(&"task_create") && chat.contains(&"task_data_put"));
        let run: Vec<&str> = defs(false, true, &[]).iter().map(|d| d.0).collect();
        assert!(!run.contains(&"task_create") && run.contains(&"task_notes_write"));
        // 执行时数据工具不带 task 参数
        let put = defs(false, true, &[]).into_iter().find(|d| d.0 == "task_data_put").unwrap();
        assert!(put.2["properties"].get("task").is_none());
    }
}
