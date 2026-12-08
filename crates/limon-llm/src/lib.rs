//! OpenAI 兼容 `/chat/completions` 流式调用：文字、推理、工具调用、用量。

use anyhow::{anyhow, bail, Result};
use futures::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::time::Duration;

#[derive(Debug, Clone)]
pub struct ChatRequest {
    pub base_url: String,
    pub api_key: String,
    pub model: String,
    /// OpenAI 格式的消息
    pub messages: Vec<Value>,
    /// OpenAI 格式的工具定义
    pub tools: Vec<Value>,
    /// 额外请求头（如 x-opencode-session）
    pub headers: Vec<(String, String)>,
    pub max_tokens: Option<u32>,
    /// false 时请求关闭推理
    pub reasoning: bool,
    /// 思考等级（模型自己的档位名，如 low / high / max）；None = 用模型默认
    pub effort: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ToolCallOut {
    pub id: String,
    pub name: String,
    pub arguments: String,
}

#[derive(Debug, Clone, Default)]
pub struct ChatResult {
    pub text: String,
    pub reasoning: String,
    pub tool_calls: Vec<ToolCallOut>,
    pub prompt_tokens: i64,
    pub completion_tokens: i64,
    pub finish_reason: String,
}

#[derive(Debug, Clone)]
pub enum Delta {
    Text(String),
    Reasoning(String),
    /// 某个工具调用的名字刚确定（用于提前显示「正在调用 x」）
    ToolStart { index: usize, id: String, name: String },
}

/// 发起一次流式对话。`on_delta` 收到增量；连接在还没有任何输出前出错时自动重试 2 次。
pub async fn chat_stream(client: &reqwest::Client, req: &ChatRequest, cancel: &tokio_util_cancel::Token, mut on_delta: impl FnMut(Delta) + Send) -> Result<ChatResult> {
    let mut attempt = 0;
    loop {
        let mut emitted = false;
        let r = chat_once(client, req, cancel, &mut |d| {
            emitted = true;
            on_delta(d)
        })
        .await;
        match r {
            Ok(v) => return Ok(v),
            Err(e) if !emitted && attempt < 2 && !cancel.is_cancelled() && retryable(&e) => {
                attempt += 1;
                tracing::warn!("大模型请求失败，{}s 后重试：{e:#}", attempt * 2);
                tokio::time::sleep(Duration::from_secs(attempt * 2)).await;
            }
            Err(e) => return Err(e),
        }
    }
}

fn retryable(e: &anyhow::Error) -> bool {
    let s = format!("{e:#}");
    !(s.contains("401") || s.contains("403") || s.contains("400") || s.contains("404"))
}

/// 极简取消令牌（不引入 tokio-util）。
pub mod tokio_util_cancel {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use tokio::sync::Notify;

    #[derive(Clone, Default)]
    pub struct Token(Arc<(AtomicBool, Notify)>);

    impl Token {
        pub fn cancel(&self) {
            self.0 .0.store(true, Ordering::SeqCst);
            self.0 .1.notify_waiters();
        }
        pub fn is_cancelled(&self) -> bool {
            self.0 .0.load(Ordering::SeqCst)
        }
        pub async fn cancelled(&self) {
            loop {
                let n = self.0 .1.notified();
                if self.is_cancelled() {
                    return;
                }
                n.await;
            }
        }
    }
}

async fn chat_once(client: &reqwest::Client, req: &ChatRequest, cancel: &tokio_util_cancel::Token, on_delta: &mut (dyn FnMut(Delta) + Send)) -> Result<ChatResult> {
    let mut body = json!({
        "model": req.model,
        "messages": req.messages,
        "stream": true,
        "stream_options": {"include_usage": true},
    });
    if !req.tools.is_empty() {
        body["tools"] = Value::Array(req.tools.clone());
        body["tool_choice"] = json!("auto");
    }
    if let Some(m) = req.max_tokens {
        body["max_tokens"] = json!(m);
    }
    if !req.reasoning {
        body["reasoning"] = json!({"enabled": false});
        body["thinking"] = json!({"type": "disabled"});
    } else if let Some(e) = req.effort.as_deref().filter(|e| !e.is_empty()) {
        body["reasoning_effort"] = json!(e);
    }
    let url = format!("{}/chat/completions", req.base_url.trim_end_matches('/'));
    let mut rb = client.post(&url).bearer_auth(&req.api_key).json(&body).timeout(Duration::from_secs(600));
    for (k, v) in &req.headers {
        rb = rb.header(k, v);
    }
    let resp = tokio::select! {
        r = rb.send() => r?,
        _ = cancel.cancelled() => bail!("已取消"),
    };
    let status = resp.status();
    if !status.is_success() {
        let t = resp.text().await.unwrap_or_default();
        bail!("大模型返回 {status}：{}", t.chars().take(500).collect::<String>());
    }
    let mut out = ChatResult::default();
    let mut calls: Vec<ToolCallOut> = Vec::new();
    let mut buf = String::new();
    let mut stream = resp.bytes_stream();
    let idle = Duration::from_secs(180);
    loop {
        let chunk = tokio::select! {
            c = tokio::time::timeout(idle, stream.next()) => match c {
                Err(_) => bail!("大模型 {} 秒没有返回数据", idle.as_secs()),
                Ok(None) => break,
                Ok(Some(c)) => c.map_err(|e| anyhow!("读取大模型返回中断：{e}"))?,
            },
            _ = cancel.cancelled() => bail!("已取消"),
        };
        buf.push_str(&String::from_utf8_lossy(&chunk));
        while let Some(pos) = buf.find('\n') {
            let line = buf[..pos].trim().to_string();
            buf.drain(..=pos);
            let Some(data) = line.strip_prefix("data:") else { continue };
            let data = data.trim();
            if data == "[DONE]" {
                continue;
            }
            let Ok(v) = serde_json::from_str::<Value>(data) else { continue };
            if let Some(err) = v.get("error") {
                bail!("大模型出错：{}", err.get("message").and_then(|m| m.as_str()).unwrap_or(&err.to_string()));
            }
            if let Some(u) = v.get("usage").filter(|u| !u.is_null()) {
                out.prompt_tokens = u.get("prompt_tokens").and_then(|x| x.as_i64()).unwrap_or(out.prompt_tokens);
                out.completion_tokens = u.get("completion_tokens").and_then(|x| x.as_i64()).unwrap_or(out.completion_tokens);
            }
            let Some(choice) = v.get("choices").and_then(|c| c.get(0)) else { continue };
            if let Some(f) = choice.get("finish_reason").and_then(|f| f.as_str()) {
                out.finish_reason = f.to_string();
            }
            let Some(d) = choice.get("delta") else { continue };
            for key in ["reasoning", "reasoning_content"] {
                if let Some(r) = d.get(key).and_then(|x| x.as_str()).filter(|s| !s.is_empty()) {
                    out.reasoning.push_str(r);
                    on_delta(Delta::Reasoning(r.to_string()));
                }
            }
            if let Some(t) = d.get("content").and_then(|x| x.as_str()).filter(|s| !s.is_empty()) {
                out.text.push_str(t);
                on_delta(Delta::Text(t.to_string()));
            }
            if let Some(tcs) = d.get("tool_calls").and_then(|x| x.as_array()) {
                for tc in tcs {
                    let idx = tc.get("index").and_then(|x| x.as_u64()).unwrap_or(calls.len() as u64) as usize;
                    while calls.len() <= idx {
                        calls.push(ToolCallOut::default());
                    }
                    let c = &mut calls[idx];
                    if let Some(id) = tc.get("id").and_then(|x| x.as_str()).filter(|s| !s.is_empty()) {
                        c.id = id.to_string();
                    }
                    if let Some(f) = tc.get("function") {
                        if let Some(n) = f.get("name").and_then(|x| x.as_str()).filter(|s| !s.is_empty()) {
                            let first = c.name.is_empty();
                            c.name.push_str(n);
                            if first {
                                on_delta(Delta::ToolStart { index: idx, id: c.id.clone(), name: c.name.clone() });
                            }
                        }
                        if let Some(a) = f.get("arguments").and_then(|x| x.as_str()) {
                            c.arguments.push_str(a);
                        }
                    }
                }
            }
        }
    }
    for (i, c) in calls.iter_mut().enumerate() {
        if c.id.is_empty() {
            c.id = format!("call_{i}_{}", out.completion_tokens);
        }
        if c.arguments.trim().is_empty() {
            c.arguments = "{}".into();
        }
    }
    out.tool_calls = calls.into_iter().filter(|c| !c.name.is_empty()).collect();
    out.text = clean_text(&out.text);
    Ok(out)
}

/// 有的模型偶尔把 `</tool_call>` 之类标记吐进正文。
pub fn clean_text(s: &str) -> String {
    let mut t = s.to_string();
    for tag in ["</tool_call>", "<tool_call>", "<|tool_call_end|>", "<|im_end|>"] {
        t = t.replace(tag, "");
    }
    t.trim_end().to_string()
}

/// 粗估 token 数（中英文混合，按字符数折算）。
pub fn estimate_tokens(v: &Value) -> i64 {
    let s = v.to_string();
    let mut n = 0i64;
    for ch in s.chars() {
        n += if ch.is_ascii() { 1 } else { 3 };
    }
    n / 3 + 1
}

#[cfg(test)]
mod tests {
    #[test]
    fn clean() {
        assert_eq!(super::clean_text("好的</tool_call>\n"), "好的");
    }
}
