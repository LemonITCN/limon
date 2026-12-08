//! 大模型供应商：OpenCode Go、火山引擎方舟；拉模型列表、手动模型、用户可用模型、取调用配置（docs/spec.md 7）。

use crate::db::{params, OptionalExtension};
use crate::error::{ApiErr, ApiResult};
use crate::state::{now_ms, St};
use limon_proto::api::{ModelInfo, ModelRef};
use serde_json::Value;

pub const OPENCODE_GO_MODELS: &str = "https://opencode.ai/zen/go/v1/models";
pub const OPENCODE_GO_INFERENCE: &str = "https://opencode.ai/inference/go/openai/v1";
pub const VOLCENGINE_BASE: &str = "https://ark.cn-beijing.volces.com/api/v3";

pub const KINDS: [&str; 2] = ["opencode_go", "volcengine"];

pub fn kind_label(k: &str) -> &'static str {
    match k {
        "opencode_go" => "OpenCode Go",
        "volcengine" => "火山引擎方舟",
        _ => "未知",
    }
}

pub fn default_base(kind: &str) -> &'static str {
    match kind {
        "volcengine" => VOLCENGINE_BASE,
        _ => OPENCODE_GO_INFERENCE,
    }
}

pub struct FetchedModel {
    pub id: String,
    pub name: String,
    pub base_url: String,
    pub vision: bool,
    pub context: i64,
    pub reasoning: bool,
    pub efforts: Vec<String>,
    pub supported: bool,
    pub mtype: &'static str,
}

/// 按名字猜火山引擎模型的能力。
fn guess_volc(id: &str) -> (bool, &'static str) {
    let l = id.to_lowercase();
    let image = l.contains("seedream") || l.contains("seededit") || l.contains("t2i") || l.contains("i2i");
    let vision = l.contains("vision") || l.contains("-vl") || l.contains("seed-1-6") || l.contains("seed-1.6") || l.contains("seed-2") || l.contains("seed-1-8");
    (vision, if image { "image" } else { "chat" })
}

/// OpenCode Go 模型列表的推理能力：`capabilities.reasoning.supported` 与可调档位 `effort`
/// （如 ["low","high","max"]，按低到高排；只有一档的不算可调）。老格式只有顶层 `reasoning: true`。
pub fn reasoning_caps(m: &Value) -> (bool, Vec<String>) {
    let caps = m.pointer("/capabilities/reasoning");
    let supported = caps.and_then(|c| c.get("supported")).and_then(|x| x.as_bool()).or_else(|| m.get("reasoning").and_then(|x| x.as_bool())).unwrap_or(false);
    let mut efforts: Vec<String> = caps.and_then(|c| c.get("effort")).and_then(|x| x.as_array()).map(|a| a.iter().filter_map(|x| x.as_str()).map(|s| s.to_string()).collect()).unwrap_or_default();
    efforts.sort_by_key(|e| effort_rank(e));
    efforts.dedup();
    if !supported || efforts.len() < 2 {
        efforts.clear();
    }
    (supported, efforts)
}

/// 档位由低到高；不认识的名字排最后（保持原顺序）。
pub fn effort_rank(e: &str) -> usize {
    ["none", "minimal", "low", "medium", "high", "xhigh", "max"].iter().position(|x| *x == e).unwrap_or(99)
}

/// 拉模型列表。
pub async fn fetch_models(st: &St, kind: &str, base_url: &str, key: &str) -> anyhow::Result<Vec<FetchedModel>> {
    match kind {
        "opencode_go" => {
            // 端到端测试把模型列表指到本机假服务（scripts/e2e.py）
            let url = std::env::var("LIMON_TEST_OPENCODE_MODELS").unwrap_or_else(|_| OPENCODE_GO_MODELS.to_string());
            let resp = st.http.get(url).bearer_auth(key).header("x-opencode-session", "limon-models").timeout(std::time::Duration::from_secs(30)).send().await?;
            let status = resp.status();
            let text = resp.text().await?;
            anyhow::ensure!(status.is_success(), "OpenCode 返回 {status}：{}", text.chars().take(300).collect::<String>());
            let v: Value = serde_json::from_str(&text)?;
            let arr = v.get("data").and_then(|d| d.as_array()).or_else(|| v.as_array()).cloned().unwrap_or_default();
            let mut out = Vec::new();
            for m in arr {
                let Some(id) = m.get("id").and_then(|x| x.as_str()) else { continue };
                let name = m.get("name").and_then(|x| x.as_str()).unwrap_or(id).to_string();
                let chat = m.pointer("/api/chat-completions/base_url").and_then(|x| x.as_str()).map(|s| s.to_string());
                let has_api = m.get("api").is_some();
                let base_url = chat.unwrap_or_else(|| if has_api { String::new() } else { OPENCODE_GO_INFERENCE.to_string() });
                let input = m.pointer("/modalities/input").and_then(|x| x.as_array()).cloned().unwrap_or_default();
                let vision = input.iter().any(|x| x.as_str().map(|s| s.starts_with("image")).unwrap_or(false));
                let context = m.pointer("/limit/context").or_else(|| m.get("context_length")).or_else(|| m.get("context_window")).and_then(|x| x.as_i64()).unwrap_or(128_000);
                let (reasoning, efforts) = reasoning_caps(&m);
                out.push(FetchedModel { id: id.to_string(), name, supported: !base_url.is_empty(), base_url, vision, context, reasoning, efforts, mtype: "chat" });
            }
            Ok(out)
        }
        "volcengine" => {
            let base = if base_url.is_empty() { VOLCENGINE_BASE } else { base_url };
            let resp = st.http.get(format!("{}/models", base.trim_end_matches('/'))).bearer_auth(key).timeout(std::time::Duration::from_secs(30)).send().await?;
            let status = resp.status();
            let text = resp.text().await?;
            anyhow::ensure!(status.is_success(), "方舟没有提供模型列表（{status}），请在下面手动添加模型 ID");
            let v: Value = serde_json::from_str(&text)?;
            let arr = v.get("data").and_then(|d| d.as_array()).cloned().unwrap_or_default();
            let mut out = Vec::new();
            for m in arr {
                let Some(id) = m.get("id").and_then(|x| x.as_str()) else { continue };
                let (vision, mtype) = guess_volc(id);
                out.push(FetchedModel { id: id.to_string(), name: id.to_string(), base_url: base.to_string(), vision, context: 128_000, reasoning: false, efforts: vec![], supported: true, mtype });
            }
            Ok(out)
        }
        _ => anyhow::bail!("暂不支持的供应商类型"),
    }
}

/// 刷新某供应商的模型：新模型默认禁用，已有的保留启用状态，消失的删除（手动添加的保留）。
pub async fn refresh(st: &St, provider_id: &str) -> ApiResult<usize> {
    let pid = provider_id.to_string();
    let row: Option<(String, String, String)> = st.db.call(move |c| c.query_row("SELECT kind, base_url, api_key_enc FROM providers WHERE id = ?1", params![pid], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()).await?;
    let (kind, base, enc) = row.ok_or_else(|| ApiErr::not_found("供应商"))?;
    let key = st.keys.open(&format!("providers:{provider_id}"), &enc).map_err(ApiErr::internal)?;
    let pid = provider_id.to_string();
    match fetch_models(st, &kind, &base, &key).await {
        Ok(models) => {
            let n = models.len();
            let now = now_ms();
            st.db
                .call(move |c| {
                    let tx = c.transaction()?;
                    let ids: Vec<String> = models.iter().map(|m| m.id.clone()).collect();
                    {
                        let mut q = tx.prepare("SELECT model_id FROM provider_models WHERE provider_id = ?1 AND manual = 0")?;
                        let old: Vec<String> = q.query_map(params![pid], |r| r.get(0))?.collect::<Result<_, _>>()?;
                        for o in old.iter().filter(|o| !ids.contains(o)) {
                            tx.execute("DELETE FROM provider_models WHERE provider_id = ?1 AND model_id = ?2", params![pid, o])?;
                        }
                    }
                    for (i, m) in models.iter().enumerate() {
                        tx.execute(
                            "INSERT INTO provider_models(provider_id, model_id, name, base_url, vision, context, reasoning, supported, enabled, mtype, sort, efforts) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,0,?9,?10,?11)
                             ON CONFLICT(provider_id, model_id) DO UPDATE SET name = CASE WHEN provider_models.manual = 1 THEN provider_models.name ELSE excluded.name END,
                               base_url = excluded.base_url, supported = excluded.supported, sort = excluded.sort,
                               vision = CASE WHEN provider_models.manual = 1 OR provider_models.manual_edit = 1 THEN provider_models.vision ELSE excluded.vision END,
                               context = CASE WHEN provider_models.manual = 1 OR provider_models.manual_edit = 1 THEN provider_models.context ELSE excluded.context END,
                               reasoning = excluded.reasoning, efforts = excluded.efforts,
                               mtype = CASE WHEN provider_models.manual = 1 OR provider_models.manual_edit = 1 THEN provider_models.mtype ELSE excluded.mtype END,
                               enabled = CASE WHEN excluded.supported = 0 THEN 0 ELSE provider_models.enabled END",
                            params![pid, m.id, m.name, m.base_url, m.vision as i64, m.context, m.reasoning as i64, m.supported as i64, m.mtype, i as i64, serde_json::to_string(&m.efforts).unwrap_or_default()],
                        )?;
                    }
                    tx.execute("UPDATE providers SET refreshed_at = ?1, refresh_error = '' WHERE id = ?2", params![now, pid])?;
                    tx.commit()
                })
                .await?;
            Ok(n)
        }
        Err(e) => {
            let msg = format!("{e:#}");
            let m2 = msg.clone();
            st.db.call(move |c| c.execute("UPDATE providers SET refresh_error = ?1 WHERE id = ?2", params![m2, pid])).await?;
            Err(ApiErr::invalid(format!("拉取模型列表失败：{msg}")))
        }
    }
}

const MODEL_SELECT: &str = "SELECT p.id, p.name, m.model_id, m.name, m.vision, m.context, m.reasoning, m.mtype, m.efforts FROM provider_models m JOIN providers p ON p.id = m.provider_id";

fn model_row(r: &r2d2_sqlite::rusqlite::Row) -> r2d2_sqlite::rusqlite::Result<ModelInfo> {
    Ok(ModelInfo { provider_id: r.get(0)?, provider_name: r.get(1)?, model_id: r.get(2)?, name: r.get(3)?, vision: r.get::<_, i64>(4)? != 0, context: r.get(5)?, reasoning: r.get::<_, i64>(6)? != 0, kind: r.get(7)?, efforts: serde_json::from_str(&r.get::<_, String>(8)?).unwrap_or_default() })
}

/// 用户可用的模型（启用的模型 ∩ 用户授权）。
pub async fn user_models(st: &St, user_id: &str) -> ApiResult<Vec<ModelInfo>> {
    let uid = user_id.to_string();
    Ok(st
        .db
        .call(move |c| {
            let all: i64 = c.query_row("SELECT models_all FROM users WHERE id = ?1", params![uid], |r| r.get(0))?;
            let sql = if all != 0 {
                format!("{MODEL_SELECT} WHERE m.enabled = 1 AND m.supported = 1 AND ?1 = ?1 ORDER BY p.created_at, m.sort, m.model_id")
            } else {
                format!("{MODEL_SELECT} JOIN user_models um ON um.provider_id = m.provider_id AND um.model_id = m.model_id AND um.user_id = ?1 WHERE m.enabled = 1 AND m.supported = 1 ORDER BY p.created_at, m.sort, m.model_id")
            };
            let mut q = c.prepare(&sql)?;
            let v = q.query_map(params![uid], model_row)?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

pub async fn user_can_use(st: &St, user_id: &str, m: &ModelRef) -> ApiResult<bool> {
    Ok(user_models(st, user_id).await?.iter().any(|x| x.provider_id == m.provider_id && x.model_id == m.model_id))
}

pub async fn model_info(st: &St, m: &ModelRef) -> Option<ModelInfo> {
    let (p, mo) = (m.provider_id.clone(), m.model_id.clone());
    st.db.call(move |c| c.query_row(&format!("{MODEL_SELECT} WHERE m.provider_id = ?1 AND m.model_id = ?2"), params![p, mo], model_row).optional()).await.ok().flatten()
}

pub async fn model_name(st: &St, m: &ModelRef) -> String {
    model_info(st, m).await.map(|i| i.name).unwrap_or_else(|| m.model_id.clone())
}

/// 调用一个模型需要的全部信息（含解开的 Key）。
pub struct CallTarget {
    pub kind: String,
    pub base_url: String,
    pub api_key: String,
    pub model_id: String,
    pub info: ModelInfo,
}

pub async fn call_target(st: &St, m: &ModelRef) -> ApiResult<CallTarget> {
    call_target_ex(st, m, false).await
}

/// `allow_disabled`：管理员测试模型时，停用的模型也能调。
pub async fn call_target_ex(st: &St, m: &ModelRef, allow_disabled: bool) -> ApiResult<CallTarget> {
    let (p, mo) = (m.provider_id.clone(), m.model_id.clone());
    let row: Option<(String, String, String, String, i64)> = st
        .db
        .call(move |c| {
            c.query_row(
                "SELECT p.kind, p.api_key_enc, p.base_url, m.base_url, m.enabled FROM provider_models m JOIN providers p ON p.id = m.provider_id WHERE m.provider_id = ?1 AND m.model_id = ?2",
                params![p, mo],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .optional()
        })
        .await?;
    let (kind, enc, pbase, mbase, enabled) = row.ok_or_else(|| ApiErr::invalid("这个模型已经不存在，请换一个模型"))?;
    if enabled == 0 && !allow_disabled {
        return Err(ApiErr::invalid("这个模型已被管理员停用，请换一个模型"));
    }
    let api_key = st.keys.open(&format!("providers:{}", m.provider_id), &enc).map_err(ApiErr::internal)?;
    let base_url = if !mbase.is_empty() { mbase } else if !pbase.is_empty() { pbase } else { default_base(&kind).to_string() };
    let info = model_info(st, m).await.ok_or_else(|| ApiErr::invalid("模型不存在"))?;
    Ok(CallTarget { kind, base_url, api_key, model_id: m.model_id.clone(), info })
}

/// 管理员「测试」：发一句很短的话，看模型能不能用（账号地区限制、套餐不含、接口不兼容等都会在这里暴露）。
pub async fn test_model(st: &St, m: &ModelRef) -> ApiResult<serde_json::Value> {
    use serde_json::json;
    let t = call_target_ex(st, m, true).await?;
    if t.info.kind == "image" {
        return Ok(json!({"ok": true, "skipped": true, "message": "画图模型不做对话测试"}));
    }
    let req = limon_llm::ChatRequest {
        base_url: t.base_url.clone(),
        api_key: t.api_key.clone(),
        model: t.model_id.clone(),
        messages: vec![json!({"role": "user", "content": "Reply with the single word: OK"})],
        tools: vec![],
        headers: if t.kind == "opencode_go" { vec![("x-opencode-session".into(), "limon-model-test".into())] } else { vec![] },
        max_tokens: Some(64),
        reasoning: false,
        effort: None,
    };
    let started = std::time::Instant::now();
    let r = tokio::time::timeout(std::time::Duration::from_secs(60), limon_llm::chat_stream(&st.http, &req, &limon_llm::tokio_util_cancel::Token::default(), |_| {})).await;
    let ms = started.elapsed().as_millis() as u64;
    Ok(match r {
        Ok(Ok(v)) => json!({"ok": true, "latency_ms": ms, "reply": v.text.chars().take(200).collect::<String>()}),
        Ok(Err(e)) => json!({"ok": false, "latency_ms": ms, "error": format!("{e:#}").chars().take(600).collect::<String>()}),
        Err(_) => json!({"ok": false, "latency_ms": ms, "error": "60 秒没有响应"}),
    })
}

/// 调用画图模型（OpenAI 兼容 /images/generations），返回图片字节与 MIME。
pub async fn generate_image(st: &St, t: &CallTarget, prompt: &str, size: &str, refs: &[(String, Vec<u8>)]) -> anyhow::Result<Vec<(String, Vec<u8>)>> {
    use serde_json::json;
    let mut body = json!({"model": t.model_id, "prompt": prompt, "response_format": "b64_json", "watermark": false});
    if !size.is_empty() {
        body["size"] = json!(size);
    }
    if !refs.is_empty() {
        let imgs: Vec<String> = refs.iter().map(|(mime, d)| format!("data:{mime};base64,{}", limon_crypto::b64(d))).collect();
        body["image"] = if imgs.len() == 1 { json!(imgs[0]) } else { json!(imgs) };
    }
    let mut rb = st.http.post(format!("{}/images/generations", t.base_url.trim_end_matches('/'))).bearer_auth(&t.api_key).json(&body).timeout(std::time::Duration::from_secs(300));
    if t.kind == "opencode_go" {
        rb = rb.header("x-opencode-session", "limon-image");
    }
    let resp = rb.send().await?;
    let status = resp.status();
    let text = resp.text().await?;
    anyhow::ensure!(status.is_success(), "画图失败（{status}）：{}", text.chars().take(400).collect::<String>());
    let v: Value = serde_json::from_str(&text)?;
    let mut out = Vec::new();
    for d in v.get("data").and_then(|x| x.as_array()).cloned().unwrap_or_default() {
        if let Some(b) = d.get("b64_json").and_then(|x| x.as_str()) {
            out.push(("image/png".to_string(), limon_crypto::unb64(b)?));
        } else if let Some(u) = d.get("url").and_then(|x| x.as_str()) {
            let r = st.http.get(u).timeout(std::time::Duration::from_secs(120)).send().await?;
            let mime = r.headers().get("content-type").and_then(|h| h.to_str().ok()).unwrap_or("image/png").to_string();
            out.push((mime, r.bytes().await?.to_vec()));
        }
    }
    anyhow::ensure!(!out.is_empty(), "画图模型没有返回图片");
    Ok(out)
}

#[cfg(test)]
mod effort_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reasoning_caps_from_opencode_list() {
        let m = json!({"capabilities": {"reasoning": {"supported": true, "effort": ["max", "low", "high"]}}});
        assert_eq!(reasoning_caps(&m), (true, vec!["low".to_string(), "high".into(), "max".into()]));
        // 只有一档 = 不能调
        let m = json!({"capabilities": {"reasoning": {"supported": true, "effort": ["max"]}}});
        assert_eq!(reasoning_caps(&m), (true, vec![]));
        // 只能开关、没有档位
        let m = json!({"capabilities": {"reasoning": {"supported": true, "toggle": true}}});
        assert_eq!(reasoning_caps(&m), (true, vec![]));
        let m = json!({"capabilities": {"reasoning": {"supported": false, "effort": ["low", "high"]}}});
        assert_eq!(reasoning_caps(&m), (false, vec![]));
        // 老格式
        assert_eq!(reasoning_caps(&json!({"reasoning": true})), (true, vec![]));
    }
}
