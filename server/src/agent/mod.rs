//! 服务器上的 agent loop（docs/spec.md 6）。

mod files;
mod prompt;
pub mod tools;

use crate::db::params;
use crate::state::{now_ms, St};
use anyhow::{anyhow, bail, Result};
use limon_llm::tokio_util_cancel::Token;
use limon_llm::{ChatRequest, Delta};
use limon_proto::api::*;
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

const MAX_STEPS: usize = 200;
const MAX_IMAGES: usize = 6;

/// 附件提取出的文字缓存（附件内容不会变）。
fn text_cache() -> &'static Mutex<HashMap<String, Option<String>>> {
    static C: OnceLock<Mutex<HashMap<String, Option<String>>>> = OnceLock::new();
    C.get_or_init(Default::default)
}

async fn attachment_text(st: &St, a: &AttachmentInfo) -> Option<String> {
    if let Some(v) = text_cache().lock().get(&a.id) {
        return v.clone();
    }
    let data = crate::sessions::read_attachment(st, &a.id).await?;
    let (name, mime) = (a.name.clone(), a.mime.clone());
    let t = tokio::task::spawn_blocking(move || std::panic::catch_unwind(|| files::extract(&name, &mime, &data)).ok().flatten()).await.ok().flatten();
    let mut c = text_cache().lock();
    if c.len() > 500 {
        c.clear();
    }
    c.insert(a.id.clone(), t.clone());
    t
}

fn local_now() -> String {
    let tz: chrono_tz::Tz = std::env::var("TZ").ok().and_then(|s| s.parse().ok()).unwrap_or(chrono_tz::Asia::Shanghai);
    chrono::Utc::now().with_timezone(&tz).format("%Y-%m-%d %H:%M（%A）").to_string()
}

/// 把历史转成 OpenAI 格式。
async fn to_openai(st: &St, history: &[Message], vision: bool) -> Vec<Value> {
    // 最近的几张图片才发给模型
    let mut recent: HashSet<String> = HashSet::new();
    for m in history.iter().rev() {
        for a in m.attachments.iter().rev() {
            if a.mime.starts_with("image/") && recent.len() < MAX_IMAGES {
                recent.insert(a.id.clone());
            }
        }
    }
    let image_part = |data: &[u8], mime: &str| json!({"type": "image_url", "image_url": {"url": format!("data:{mime};base64,{}", limon_crypto::b64(data))}});
    let mut out: Vec<Value> = Vec::new();
    let mut pending_images: Vec<Value> = Vec::new();
    let mut open_calls: Vec<String> = Vec::new();
    let flush = |out: &mut Vec<Value>, pending: &mut Vec<Value>, open: &mut Vec<String>| {
        for id in open.drain(..) {
            out.push(json!({"role": "tool", "tool_call_id": id, "content": "（这一步没有执行完）"}));
        }
        if !pending.is_empty() {
            let mut parts = vec![json!({"type": "text", "text": "（上面工具返回的图片）"})];
            parts.append(pending);
            out.push(json!({"role": "user", "content": parts}));
        }
    };
    for m in history {
        match m.role {
            MsgRole::Compaction => {
                out.push(json!({"role": "user", "content": format!("以下是之前对话的总结（更早的内容已省略）：\n{}", m.text)}));
                out.push(json!({"role": "assistant", "content": "好的，我了解之前的情况了。"}));
            }
            MsgRole::User => {
                flush(&mut out, &mut pending_images, &mut open_calls);
                let mut text = m.text.clone();
                let mut imgs = Vec::new();
                for a in &m.attachments {
                    if a.mime.starts_with("image/") {
                        if vision && recent.contains(&a.id) {
                            if let Some(d) = crate::sessions::read_attachment(st, &a.id).await {
                                imgs.push(image_part(&d, &a.mime));
                                text.push_str(&format!("\n[图片 {}，ID {}]", a.name, a.id));
                                continue;
                            }
                        }
                        text.push_str(&format!("\n[图片：{}，ID {}{}]", a.name, a.id, if vision { "，较早的图片已省略" } else { "，当前模型不支持看图" }));
                    } else {
                        match attachment_text(st, a).await {
                            Some(t) => text.push_str(&format!("\n\n【附件 {}（ID {}）】\n{}", a.name, a.id, t)),
                            None => text.push_str(&format!("\n[附件：{}，{}，{} 字节，ID {}，无法直接读取内容，可以用 upload_to_worker 发到电脑上处理]", a.name, a.mime, a.size, a.id)),
                        }
                    }
                }
                if imgs.is_empty() {
                    out.push(json!({"role": "user", "content": text}));
                } else {
                    let mut parts = vec![json!({"type": "text", "text": text})];
                    parts.extend(imgs);
                    out.push(json!({"role": "user", "content": parts}));
                }
            }
            MsgRole::Assistant => {
                flush(&mut out, &mut pending_images, &mut open_calls);
                let mut v = json!({"role": "assistant", "content": if m.text.is_empty() { Value::Null } else { json!(m.text) }});
                if !m.tool_calls.is_empty() {
                    v["tool_calls"] = json!(m.tool_calls.iter().map(|c| json!({"id": c.id, "type": "function", "function": {"name": c.name, "arguments": c.arguments}})).collect::<Vec<_>>());
                    open_calls = m.tool_calls.iter().map(|c| c.id.clone()).collect();
                } else if m.text.is_empty() {
                    continue;
                }
                out.push(v);
            }
            MsgRole::Tool => {
                if let Some(pos) = open_calls.iter().position(|c| c == &m.tool_call_id) {
                    open_calls.remove(pos);
                } else {
                    continue; // 孤立的工具结果
                }
                let mut text = m.text.clone();
                for a in &m.attachments {
                    if vision && recent.contains(&a.id) {
                        if let Some(d) = crate::sessions::read_attachment(st, &a.id).await {
                            pending_images.push(image_part(&d, &a.mime));
                            text.push_str(&format!("\n[返回图片 {}，ID {}，见下一条]", a.name, a.id));
                            continue;
                        }
                    }
                    text.push_str(&format!("\n[返回图片 {}，ID {}{}]", a.name, a.id, if vision { "，较早的图片已省略" } else { "，当前模型不支持看图" }));
                }
                out.push(json!({"role": "tool", "tool_call_id": m.tool_call_id, "content": text}));
                if open_calls.is_empty() && !pending_images.is_empty() {
                    flush(&mut out, &mut pending_images, &mut open_calls);
                }
            }
            MsgRole::Notice => {}
        }
    }
    flush(&mut out, &mut pending_images, &mut open_calls);
    out
}

fn redact(s: &str) -> String {
    // 遮蔽 PEM 私钥与常见令牌
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find("-----BEGIN ") {
        out.push_str(&rest[..i]);
        let tail = &rest[i..];
        if tail[..tail.find('\n').unwrap_or(tail.len()).min(80)].contains("PRIVATE KEY") {
            match tail.find("-----END ").and_then(|e| tail[e..].find("-----\n").or_else(|| tail[e + 9..].find("-----").map(|x| x + 9)).map(|x| e + x + 5)) {
                Some(end) => {
                    out.push_str("[私钥已遮蔽]");
                    rest = &tail[end.min(tail.len())..];
                }
                None => {
                    out.push_str("[私钥已遮蔽]");
                    rest = "";
                }
            }
        } else {
            out.push_str("-----BEGIN ");
            rest = &tail[11..];
        }
    }
    out.push_str(rest);
    let mut res = String::with_capacity(out.len());
    for tok in out.split_inclusive(|c: char| c.is_whitespace() || c == '"' || c == '\'' || c == '=') {
        let t = tok.trim_end_matches(|c: char| c.is_whitespace() || c == '"' || c == '\'' || c == '=');
        let secret = (t.starts_with("sk-") && t.len() >= 24) || (t.starts_with("ghp_") && t.len() >= 30) || (t.starts_with("github_pat_") && t.len() >= 30) || (t.starts_with("AKIA") && t.len() == 20 && t.chars().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())) || (t.starts_with("xox") && t.len() > 20) || (t.starts_with("lmn_") && t.len() > 30);
        if secret {
            res.push_str(&format!("{}…[已遮蔽]", &t[..4]));
            res.push_str(&tok[t.len()..]);
        } else {
            res.push_str(tok);
        }
    }
    res
}

fn clip_text(mut s: String, max: usize) -> String {
    if s.len() <= max {
        return s;
    }
    let head = max * 2 / 3;
    let tail = max - head;
    let mut h = head;
    while !s.is_char_boundary(h) {
        h -= 1;
    }
    let mut t = s.len() - tail;
    while !s.is_char_boundary(t) {
        t += 1;
    }
    let omitted = t - h;
    let tail_s = s[t..].to_string();
    s.truncate(h);
    format!("{s}\n…（中间省略 {omitted} 字节）…\n{tail_s}")
}

async fn record_usage(st: &St, user_id: &str, session_id: &str, m: &ModelRef, p: i64, c: i64) {
    if p == 0 && c == 0 {
        return;
    }
    let (u, s, pr, mo, now) = (user_id.to_string(), session_id.to_string(), m.provider_id.clone(), m.model_id.clone(), now_ms());
    let _ = st.db.call(move |cn| cn.execute("INSERT INTO usage(user_id, session_id, provider_id, model_id, prompt, completion, at) VALUES(?1,?2,?3,?4,?5,?6,?7)", params![u, s, pr, mo, p, c, now])).await;
}

fn request(t: &crate::providers::CallTarget, session_id: &str, messages: Vec<Value>, tools: Vec<Value>, reasoning: bool, max_tokens: Option<u32>) -> ChatRequest {
    let mut headers = vec![];
    if t.kind == "opencode_go" {
        headers.push(("x-opencode-session".to_string(), session_id.to_string()));
    }
    ChatRequest { base_url: t.base_url.clone(), api_key: t.api_key.clone(), model: t.model_id.clone(), messages, tools, headers, max_tokens, reasoning }
}

/// 跑一轮。返回 Err 表示出错结束。
pub async fn run(st: &St, session_id: &str, run_id: &str, cancel: Token) -> Result<()> {
    let s = crate::sessions::load_session(st, session_id).await.map_err(|e| anyhow!(e.message))?.ok_or_else(|| anyhow!("会话不存在"))?;
    let uid = s.user_id.clone();
    let user = st.db.call(move |c| crate::auth::load_user(c, &uid)).await?.ok_or_else(|| anyhow!("用户不存在"))?;
    if !crate::providers::user_can_use(st, &user.id, &s.model).await.map_err(|e| anyhow!(e.message))? {
        bail!("你不能使用这个模型，请换一个");
    }
    let target = crate::providers::call_target(st, &s.model).await.map_err(|e| anyhow!(e.message))?;
    if target.info.kind == "image" {
        return run_image(st, &s, &user.id, &target).await;
    }
    let vision = target.info.vision;

    // worker 与 MCP
    let all_workers = crate::workers::user_workers(st, &user.id).await.map_err(|e| anyhow!(e.message))?;
    let labeled = tools::worker_labels(&all_workers);
    let mut referenced: Vec<String> = s.workers.iter().filter(|w| all_workers.iter().any(|a| &a.id == *w)).cloned().collect();
    let server_mcp = crate::mcp::user_server_records(st, &user.id).await.map_err(|e| anyhow!(e.message))?;
    let mut worker_mcp = Vec::new();
    for w in &all_workers {
        worker_mcp.extend(crate::mcp::worker_records(st, &w.id).await.map_err(|e| anyhow!(e.message))?);
    }
    let can_draw = st.settings.read().default_image_model.is_some();
    let ctx = tools::ExecCtx { st, session_id, run_id, user_id: &user.id, permission: s.permission, cancel: &cancel };
    let user_name = user.public().display_name;
    let mut want_title = s.title.is_empty();

    for _step in 0..MAX_STEPS {
        if cancel.is_cancelled() {
            return Ok(());
        }
        // 每步重建工具与提示词（引用的 worker、MCP 状态可能变了）
        let mut reg = tools::build(st, &tools::BuildInput { all_workers: &labeled, referenced: &referenced, server_mcp: &server_mcp, worker_mcp: &worker_mcp, disabled: &s.disabled_mcp, can_draw });
        let pctx = prompt::PromptCtx {
            user_name: &user_name,
            now: local_now(),
            referenced: labeled.iter().filter(|(_, w)| referenced.contains(&w.id)).map(|(l, w)| (l.as_str(), w)).collect(),
            others: labeled.iter().filter(|(_, w)| !referenced.contains(&w.id)).map(|(l, w)| (l.as_str(), w)).collect(),
            server_mcp: server_mcp.iter().filter(|r| r.config.enabled && !s.disabled_mcp.contains(&r.id)).map(|r| (r.config.name.clone(), String::new())).collect(),
            worker_mcp: worker_mcp
                .iter()
                .filter(|r| r.config.enabled && !s.disabled_mcp.contains(&r.id) && r.worker_id.as_ref().map(|w| referenced.contains(w)).unwrap_or(false))
                .map(|r| (reg.labels.get(r.worker_id.as_deref().unwrap_or("")).cloned().unwrap_or_default(), r.config.name.clone(), String::new()))
                .collect(),
            can_draw,
            vision,
        };
        let system = prompt::build(&pctx);
        let history = crate::sessions::history(st, session_id).await.map_err(|e| anyhow!(e.message))?;
        let mut messages = vec![json!({"role": "system", "content": system})];
        messages.extend(to_openai(st, &history, vision).await);

        // 上下文超过 75% 时压缩
        let est = limon_llm::estimate_tokens(&Value::Array(messages.clone())) + limon_llm::estimate_tokens(&Value::Array(reg.defs.clone()));
        if est > target.info.context.max(8000) * 3 / 4 && history.len() > 6 {
            compact(st, &target, session_id, &user.id, &s.model, &history, vision, &cancel).await?;
            continue;
        }

        let req = request(&target, session_id, messages, reg.defs.clone(), true, None);
        let rid = run_id.to_string();
        let sid = session_id.to_string();
        let st2 = st.clone();
        let res = limon_llm::chat_stream(&st.http, &req, &cancel, move |d| match d {
            Delta::Text(t) => st2.to_subscribers(&sid, ServerWs::Event { session_id: sid.clone(), event: SessionEvent::TextDelta { run_id: rid.clone(), text: t } }),
            Delta::Reasoning(t) => st2.to_subscribers(&sid, ServerWs::Event { session_id: sid.clone(), event: SessionEvent::ReasoningDelta { run_id: rid.clone(), text: t } }),
            Delta::ToolStart { .. } => {}
        })
        .await;
        let res = match res {
            Ok(r) => r,
            Err(_) if cancel.is_cancelled() => return Ok(()),
            Err(e) => return Err(e),
        };
        record_usage(st, &user.id, session_id, &s.model, res.prompt_tokens, res.completion_tokens).await;

        let calls: Vec<ToolCall> = res
            .tool_calls
            .iter()
            .map(|c| {
                let args: Value = serde_json::from_str(&c.arguments).unwrap_or(json!({}));
                let worker_id = args.get("worker").and_then(|v| v.as_str()).and_then(|l| reg.workers.get(l)).map(|w| w.id.clone());
                ToolCall { id: c.id.clone(), name: c.name.clone(), arguments: c.arguments.clone(), summary: format!("{}  {}", tools::tool_title(&c.name), tools::summarize(&c.name, &args)).trim().to_string(), worker_id }
            })
            .collect();
        let assistant = Message { role: MsgRole::Assistant, text: res.text.clone(), reasoning: res.reasoning.clone(), tool_calls: calls.clone(), model: Some(s.model.clone()), usage: Some(Usage { prompt: res.prompt_tokens, completion: res.completion_tokens }), ..Default::default() };
        if !(assistant.text.is_empty() && assistant.tool_calls.is_empty()) {
            crate::sessions::insert_message(st, session_id, assistant).await.map_err(|e| anyhow!(e.message))?;
        }
        if calls.is_empty() {
            if res.text.trim().is_empty() && res.finish_reason == "length" {
                bail!("模型输出被截断（达到长度上限）");
            }
            break;
        }
        for c in &calls {
            if cancel.is_cancelled() {
                return Ok(());
            }
            st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::ToolCall { run_id: run_id.to_string(), call: c.clone() } });
            let args: Value = serde_json::from_str(&c.arguments).unwrap_or(json!({}));
            let out = tools::execute(&ctx, &mut reg, &mut referenced, &c.name, &args).await;
            let text = clip_text(redact(&out.text), 64 * 1024);
            let mut attachments = Vec::new();
            for (name, mime, data) in out.images {
                if let Ok(a) = crate::sessions::save_attachment(st, &user.id, Some(session_id), &name, &mime, &data).await {
                    attachments.push(a);
                }
            }
            let summary: String = text.lines().next().unwrap_or("").chars().take(120).collect();
            st.to_subscribers(session_id, ServerWs::Event { session_id: session_id.to_string(), event: SessionEvent::ToolResult { run_id: run_id.to_string(), call_id: c.id.clone(), ok: out.ok, summary } });
            let m = Message { role: MsgRole::Tool, text, tool_call_id: c.id.clone(), tool_name: c.name.clone(), worker_id: out.worker_id.or(c.worker_id.clone()), ok: out.ok, attachments, ..Default::default() };
            crate::sessions::insert_message(st, session_id, m).await.map_err(|e| anyhow!(e.message))?;
        }
        if want_title {
            want_title = false;
            make_title(st, &target, session_id).await;
        }
    }
    if want_title {
        make_title(st, &target, session_id).await;
    }
    Ok(())
}

/// 画图模型：最后一条用户消息当提示词，带的图片当参考图。
async fn run_image(st: &St, s: &Session, user_id: &str, t: &crate::providers::CallTarget) -> Result<()> {
    let history = crate::sessions::history(st, &s.id).await.map_err(|e| anyhow!(e.message))?;
    let last = history.iter().rev().find(|m| m.role == MsgRole::User).ok_or_else(|| anyhow!("没有提示词"))?;
    anyhow::ensure!(!last.text.trim().is_empty(), "请描述要画什么");
    let mut refs = Vec::new();
    for a in last.attachments.iter().filter(|a| a.mime.starts_with("image/")).take(4) {
        if let Some(d) = crate::sessions::read_attachment(st, &a.id).await {
            refs.push((a.mime.clone(), d));
        }
    }
    let imgs = crate::providers::generate_image(st, t, &last.text, "1024x1024", &refs).await?;
    let mut attachments = Vec::new();
    for (i, (mime, data)) in imgs.into_iter().enumerate() {
        attachments.push(crate::sessions::save_attachment(st, user_id, Some(&s.id), &format!("image-{}.png", i + 1), &mime, &data).await.map_err(|e| anyhow!(e.message))?);
    }
    let m = Message { role: MsgRole::Assistant, text: String::new(), attachments, model: Some(s.model.clone()), ..Default::default() };
    crate::sessions::insert_message(st, &s.id, m).await.map_err(|e| anyhow!(e.message))?;
    if s.title.is_empty() {
        let title: String = last.text.chars().take(20).collect();
        let (sid, t2) = (s.id.clone(), title);
        let _ = st.db.call(move |c| c.execute("UPDATE sessions SET title = ?1 WHERE id = ?2 AND title = ''", params![t2, sid])).await;
        crate::sessions::push_session(st, &s.id).await;
    }
    Ok(())
}

/// 把除最后一个用户回合以外的历史总结成一段。
#[allow(clippy::too_many_arguments)]
async fn compact(st: &St, t: &crate::providers::CallTarget, session_id: &str, user_id: &str, model: &ModelRef, history: &[Message], vision: bool, cancel: &Token) -> Result<()> {
    let cut = history.iter().rposition(|m| m.role == MsgRole::User).unwrap_or(history.len());
    if cut == 0 {
        bail!("对话太长，超出了模型的上下文窗口，请新开一个会话");
    }
    let older = &history[..cut];
    let until = older.last().map(|m| m.seq).unwrap_or(0);
    let mut msgs = vec![json!({"role": "system", "content": "你负责把一段对话压缩成总结，供之后继续对话使用。保留：用户的目标与要求、已经做过的操作及结果（文件路径、命令、关键数据）、未完成的事、重要结论。用中文，条理清楚，不超过 1500 字。"})];
    msgs.extend(to_openai(st, older, false).await);
    msgs.push(json!({"role": "user", "content": "请总结以上对话。"}));
    let req = request(t, session_id, msgs, vec![], false, Some(4000));
    let r = limon_llm::chat_stream(&st.http, &req, cancel, |_| {}).await?;
    record_usage(st, user_id, session_id, model, r.prompt_tokens, r.completion_tokens).await;
    anyhow::ensure!(!r.text.trim().is_empty(), "压缩上下文失败");
    let _ = vision;
    let m = Message { role: MsgRole::Compaction, text: r.text, compacted_until: until, ..Default::default() };
    crate::sessions::insert_message(st, session_id, m).await.map_err(|e| anyhow!(e.message))?;
    crate::sessions::notice(st, session_id, "对话较长，已自动压缩较早的内容").await;
    Ok(())
}

async fn make_title(st: &St, t: &crate::providers::CallTarget, session_id: &str) {
    let Ok(history) = crate::sessions::history(st, session_id).await else { return };
    let first = history.iter().find(|m| m.role == MsgRole::User).map(|m| m.text.chars().take(500).collect::<String>()).unwrap_or_default();
    if first.trim().is_empty() {
        return;
    }
    let msgs = vec![
        json!({"role": "system", "content": "给下面这段对话起一个简短的标题：不超过 15 个字，不要标点和引号，只输出标题。"}),
        json!({"role": "user", "content": first.clone()}),
    ];
    let req = request(t, session_id, msgs, vec![], false, Some(60));
    let title = match limon_llm::chat_stream(&st.http, &req, &Token::default(), |_| {}).await {
        Ok(r) if !r.text.trim().is_empty() => r.text.trim().trim_matches(['"', '“', '”', '《', '》', '。']).chars().take(30).collect::<String>(),
        _ => first.chars().take(20).collect(),
    };
    let sid = session_id.to_string();
    let _ = st.db.call(move |c| c.execute("UPDATE sessions SET title = ?1 WHERE id = ?2 AND title = ''", params![title, sid])).await;
    crate::sessions::push_session(st, session_id).await;
}

#[cfg(test)]
mod tests {
    #[test]
    fn redacts() {
        let s = super::redact("key=sk-abcdefghijklmnopqrstuvwxyz123 ok");
        assert!(!s.contains("abcdefghijklmnop"), "{s}");
        let k = ["-----BEGIN OPENSSH ", "PRIVATE KEY-----"].concat();
        let e = ["-----END OPENSSH ", "PRIVATE KEY-----"].concat();
        let p = super::redact(&format!("a\n{k}\nAAAA\n{e}\nb"));
        assert!(p.contains("[私钥已遮蔽]") && !p.contains("AAAA"), "{p}");
    }
}
