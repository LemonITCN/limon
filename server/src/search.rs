//! 联网搜索服务商：火山引擎联网搜索（Custom 版、Global 版）、博查 Web Search、自建的 SearXNG。
//!
//! 管理员在后台添加多个服务商并排顺序，搜索时按顺序主备：前一个欠费、限流、超时、报错就自动换下一个。
//! Key 加密存储（keys 的 "search:<id>" 域）。

use crate::db::{params, OptionalExtension};
use crate::error::{ApiErr, ApiResult};
use crate::state::{now_ms, St};
use serde_json::{json, Value};
use std::time::Duration;

pub const KINDS: [&str; 4] = ["volc_custom", "volc_global", "bocha", "searxng"];

pub fn kind_label(k: &str) -> &'static str {
    match k {
        "volc_custom" => "火山引擎联网搜索（Custom 版）",
        "volc_global" => "火山引擎联网搜索（Global 版）",
        "bocha" => "博查 Web Search",
        "searxng" => "SearXNG（自建）",
        _ => "未知",
    }
}

const VOLC_CUSTOM_URL: &str = "https://open.feedcoopapi.com/search_api/web_search";
const VOLC_GLOBAL_URL: &str = "https://open.feedcoopapi.com/search_api/global_search";
const BOCHA_URL: &str = "https://api.bocha.cn/v1/web-search";

/// 一次搜索的条件（模型给的参数整理过）。
#[derive(Debug, Clone, Default)]
pub struct Query {
    pub query: String,
    /// 1–20
    pub count: usize,
    /// day / week / month / year；空 = 不限
    pub freshness: String,
    /// 只搜这些站点（域名）
    pub sites: Vec<String>,
    /// 排除这些站点
    pub exclude: Vec<String>,
}

#[derive(Debug, Clone, Default)]
pub struct Hit {
    pub title: String,
    pub url: String,
    pub site: String,
    pub published: String,
    pub content: String,
    /// 权威度（火山返回时有）
    pub authority: String,
}

pub struct Outcome {
    pub provider: String,
    pub hits: Vec<Hit>,
    /// 前面失败、换到后面服务商时的说明
    pub fallbacks: Vec<String>,
    /// 这家服务商不支持、被忽略的条件
    pub ignored: Vec<&'static str>,
}

struct Row {
    id: String,
    name: String,
    kind: String,
    key_enc: String,
    base_url: String,
}

/// 有没有启用的搜索服务商。
pub async fn available(st: &St) -> bool {
    st.db.call(|c| c.query_row("SELECT COUNT(*) FROM search_providers WHERE enabled = 1", [], |r| r.get::<_, i64>(0))).await.map(|n| n > 0).unwrap_or(false)
}

async fn enabled_rows(st: &St, only: Option<String>) -> ApiResult<Vec<Row>> {
    Ok(st
        .db
        .call(move |c| {
            let mut q = c.prepare("SELECT id, name, kind, api_key_enc, base_url FROM search_providers WHERE (?1 IS NULL AND enabled = 1) OR id = ?1 ORDER BY sort, created_at")?;
            let v = q.query_map(params![only], |r| Ok(Row { id: r.get(0)?, name: r.get(1)?, kind: r.get(2)?, key_enc: r.get(3)?, base_url: r.get(4)? }))?.collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

async fn mark(st: &St, id: &str, err: Option<String>) {
    let (id, now) = (id.to_string(), now_ms());
    let _ = st
        .db
        .call(move |c| match err {
            None => c.execute("UPDATE search_providers SET last_ok_at = ?1 WHERE id = ?2", params![now, id]),
            Some(e) => c.execute("UPDATE search_providers SET last_error = ?1, last_error_at = ?2 WHERE id = ?3", params![e, now, id]),
        })
        .await;
}

/// 按顺序主备搜索。`only` 指定只用某一家（后台「测试」用）。
pub async fn search(st: &St, q: &Query, only: Option<&str>) -> Result<Outcome, String> {
    let rows = enabled_rows(st, only.map(|s| s.to_string())).await.map_err(|e| e.message)?;
    if rows.is_empty() {
        return Err("管理员还没有配置联网搜索服务".into());
    }
    let mut fallbacks = Vec::new();
    for r in rows {
        let key = match st.keys.open(&format!("search:{}", r.id), &r.key_enc) {
            Ok(k) => k,
            Err(_) => {
                fallbacks.push(format!("{}：Key 解不开，请在后台重新填写", r.name));
                continue;
            }
        };
        let res = match r.kind.as_str() {
            "volc_custom" => volc_custom(st, &key, q).await.map(|h| (h, vec![])),
            "volc_global" => volc_global(st, &key, q).await,
            "bocha" => bocha(st, &key, q).await.map(|h| (h, vec![])),
            "searxng" => searxng(st, &r.base_url, &key, q).await,
            _ => Err("不支持的服务商类型".into()),
        };
        match res {
            Ok((hits, ignored)) => {
                mark(st, &r.id, None).await;
                return Ok(Outcome { provider: r.name, hits, fallbacks, ignored });
            }
            Err(e) => {
                tracing::warn!("联网搜索 {}（{}）失败：{e}", r.name, r.kind);
                mark(st, &r.id, Some(e.clone())).await;
                fallbacks.push(format!("{}：{e}", r.name));
            }
        }
    }
    Err(format!("所有搜索服务都失败了：{}", fallbacks.join("；")))
}

fn clip_chars(s: &str, n: usize) -> String {
    let t = s.trim();
    if t.chars().count() <= n {
        t.to_string()
    } else {
        format!("{}…", t.chars().take(n).collect::<String>())
    }
}

/// 发请求、读 JSON。网络错误与非 JSON 响应都转成中文说明。
async fn post_json(st: &St, url: &str, key: &str, body: Value) -> Result<(u16, Value), String> {
    let resp = st.http.post(url).bearer_auth(key).json(&body).timeout(Duration::from_secs(20)).send().await.map_err(|e| {
        if e.is_timeout() {
            "请求超时".to_string()
        } else if e.is_connect() {
            "连不上搜索服务".to_string()
        } else {
            "请求搜索服务失败".to_string()
        }
    })?;
    let status = resp.status().as_u16();
    let text = resp.text().await.map_err(|_| "读取搜索结果失败".to_string())?;
    let v: Value = serde_json::from_str(&text).map_err(|_| format!("搜索服务返回 {status}：{}", clip_chars(&text, 200)))?;
    Ok((status, v))
}

/// 火山的错误：ResponseMetadata.Error 或 HTTP 状态。
fn volc_error(status: u16, v: &Value) -> Option<String> {
    let e = v.pointer("/ResponseMetadata/Error").filter(|e| !e.is_null());
    let code = e.and_then(|e| e.get("Code")).map(|c| c.as_str().map(|s| s.to_string()).unwrap_or_else(|| c.to_string())).unwrap_or_default();
    let msg = e.and_then(|e| e.get("Message")).and_then(|m| m.as_str()).unwrap_or("").to_string();
    if e.is_none() && (200..300).contains(&status) {
        return None;
    }
    let human = match code.as_str() {
        "10400" | "10402" => "参数不对",
        "10403" => "Key 无效或没开通这项服务",
        "10406" => "免费额度用完了，需要开通付费",
        "10408" => "服务已停用或欠费关停",
        "10409" => "Key 类型不对（Global 版只能用按量后付费的 Key）",
        "10412" => "订阅套餐额度用完了",
        "10500" | "10501" => "服务内部错误",
        "700429" | "rate_limit_exceeded" => "请求太频繁，被限流",
        "700901" | "invalid_api_key" => "API Key 无效",
        _ if status == 401 || status == 403 => "API Key 无效或没有权限",
        _ if status == 429 => "请求太频繁，被限流",
        _ => "",
    };
    Some(match (human.is_empty(), msg.is_empty()) {
        (false, _) => format!("{human}（{code}）"),
        (true, false) => format!("{msg}（{code}）"),
        (true, true) => format!("搜索服务返回 {status}"),
    })
}

fn freshness_volc(f: &str) -> Option<&'static str> {
    Some(match f {
        "day" => "OneDay",
        "week" => "OneWeek",
        "month" => "OneMonth",
        "year" => "OneYear",
        _ => return None,
    })
}

async fn volc_custom(st: &St, key: &str, q: &Query) -> Result<Vec<Hit>, String> {
    let mut filter = json!({"NeedUrl": true});
    if let Some(t) = freshness_volc(&q.freshness) {
        filter["TimeRange"] = json!(t);
    }
    if !q.sites.is_empty() {
        filter["Sites"] = json!(q.sites.iter().take(20).cloned().collect::<Vec<_>>().join("|"));
    }
    if !q.exclude.is_empty() {
        filter["BlockHosts"] = json!(q.exclude.iter().take(5).cloned().collect::<Vec<_>>().join("|"));
    }
    let body = json!({
        "Query": q.query.chars().take(100).collect::<String>(),
        "SearchType": "web",
        "Count": q.count.clamp(1, 50),
        "Filter": filter,
        "EnableWaiting": true,
        "MaxWaitTime": 5000,
    });
    let (status, v) = post_json(st, VOLC_CUSTOM_URL, key, body).await?;
    if let Some(e) = volc_error(status, &v) {
        return Err(e);
    }
    Ok(parse_volc_custom(&v))
}

async fn volc_global(st: &St, key: &str, q: &Query) -> Result<(Vec<Hit>, Vec<&'static str>), String> {
    let mut ignored = Vec::new();
    if !q.freshness.is_empty() {
        ignored.push("时间范围");
    }
    if !q.sites.is_empty() || !q.exclude.is_empty() {
        ignored.push("站点限定");
    }
    let body = json!({
        "Query": q.query.chars().take(100).collect::<String>(),
        "SearchType": "web",
        "DocCount": q.count.clamp(1, 20),
        "MaxSnippetLength": 800,
        "MaxImageCountPerDoc": 1,
        "EnableWaiting": true,
        "MaxWaitTime": 5000,
    });
    let (status, v) = post_json(st, VOLC_GLOBAL_URL, key, body).await?;
    if let Some(e) = volc_error(status, &v) {
        return Err(e);
    }
    if let Some(code) = v.pointer("/Result/ErrorCode").and_then(|c| c.as_i64()).filter(|c| *c != 0) {
        return Err(format!("{}（{code}）", v.pointer("/Result/ErrorMsg").and_then(|m| m.as_str()).unwrap_or("搜索失败")));
    }
    Ok((parse_volc_global(&v), ignored))
}

async fn bocha(st: &St, key: &str, q: &Query) -> Result<Vec<Hit>, String> {
    let mut body = json!({
        "query": q.query,
        "count": q.count.clamp(1, 50),
        "summary": true,
        "freshness": match q.freshness.as_str() { "day" => "oneDay", "week" => "oneWeek", "month" => "oneMonth", "year" => "oneYear", _ => "noLimit" },
    });
    if !q.sites.is_empty() {
        body["include"] = json!(q.sites.iter().take(100).cloned().collect::<Vec<_>>().join("|"));
    }
    if !q.exclude.is_empty() {
        body["exclude"] = json!(q.exclude.iter().take(100).cloned().collect::<Vec<_>>().join("|"));
    }
    let (status, v) = post_json(st, BOCHA_URL, key, body).await?;
    let code = v.get("code").map(|c| c.as_i64().or_else(|| c.as_str().and_then(|s| s.parse().ok())).unwrap_or(0)).unwrap_or(status as i64);
    if !(200..300).contains(&status) || code != 200 {
        let msg = v.get("msg").or_else(|| v.get("message")).and_then(|m| m.as_str()).unwrap_or("").to_string();
        let human = match (status, code) {
            (401, _) | (_, 401) => "API Key 无效".to_string(),
            (403, _) | (_, 403) => "余额不足，需要充值".to_string(),
            (429, _) | (_, 429) => "请求太频繁，被限流".to_string(),
            _ if !msg.is_empty() => msg,
            _ => format!("搜索服务返回 {status}"),
        };
        return Err(human);
    }
    Ok(parse_bocha(&v))
}

/// 自建 SearXNG：GET <地址>/search?format=json。Key 选填，填了就放在 `Authorization: Bearer <Key>` 里（SearXNG 本身没有 Key，一般由前面的反向代理校验）。
async fn searxng(st: &St, base: &str, key: &str, q: &Query) -> Result<(Vec<Hit>, Vec<&'static str>), String> {
    let mut ignored = Vec::new();
    // SearXNG 没有站点参数：只限一个站点时在搜索词后加 site:（必应、百度、谷歌等认这个写法），其余忽略
    let mut query = q.query.clone();
    match q.sites.as_slice() {
        [] => {}
        [one] => query = format!("{query} site:{one}"),
        _ => ignored.push("多个站点限定"),
    }
    if !q.exclude.is_empty() {
        ignored.push("排除站点");
    }
    let mut params: Vec<(&str, String)> = vec![("q", query), ("format", "json".into())];
    if !q.freshness.is_empty() {
        params.push(("time_range", q.freshness.clone()));
    }
    let mut req = st.http.get(format!("{}/search", base.trim_end_matches('/'))).query(&params).timeout(Duration::from_secs(30)); // 自建实例里个别引擎会拖到 20 秒
    if !key.is_empty() {
        req = req.bearer_auth(key);
    }
    let resp = req.send().await.map_err(|e| {
        if e.is_timeout() {
            "请求超时".to_string()
        } else if e.is_connect() {
            format!("连不上 {base}")
        } else {
            "请求搜索服务失败".to_string()
        }
    })?;
    let status = resp.status().as_u16();
    let text = resp.text().await.map_err(|_| "读取搜索结果失败".to_string())?;
    match status {
        200..=299 => {}
        401 => return Err("Key 不对，被拒绝（401）".into()),
        403 => return Err("被拒绝（403）：Key 不对，或 SearXNG 没开 JSON 格式（settings.yml 的 search.formats 要加上 json）".into()),
        429 => return Err("请求太频繁，被 SearXNG 限流（429），可以在 settings.yml 关掉 server.limiter".into()),
        _ => return Err(format!("搜索服务返回 {status}：{}", clip_chars(&text, 200))),
    }
    let v: Value = serde_json::from_str(&text).map_err(|_| format!("返回的不是 JSON，地址填对了吗？{}", clip_chars(&text, 120)))?;
    let (mut hits, failed) = parse_searxng(&v);
    if hits.is_empty() && !failed.is_empty() {
        // 引擎全挂了：当失败处理，让后面的服务商接手
        return Err(format!("各搜索引擎都没有返回结果（{}）", failed.join("，")));
    }
    hits.truncate(q.count.max(1));
    Ok((hits, ignored))
}

/// 返回结果与失败的引擎（「引擎：原因」）。
fn parse_searxng(v: &Value) -> (Vec<Hit>, Vec<String>) {
    let s = |x: &Value, k: &str| x.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let hits = v
        .get("results")
        .and_then(|x| x.as_array())
        .map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .map(|x| {
            let url = s(x, "url");
            let site = url::Url::parse(&url).ok().and_then(|u| u.host_str().map(|h| h.trim_start_matches("www.").to_string())).unwrap_or_default();
            Hit { title: s(x, "title"), site, published: s(x, "publishedDate"), content: s(x, "content"), authority: String::new(), url }
        })
        .filter(|h| h.url.starts_with("http"))
        .collect();
    let failed = v
        .get("unresponsive_engines")
        .and_then(|x| x.as_array())
        .map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .filter_map(|e| {
            let p = e.as_array()?;
            Some(format!("{}：{}", p.first()?.as_str()?, p.get(1).and_then(|r| r.as_str()).unwrap_or("失败")))
        })
        .collect();
    (hits, failed)
}

/// 规范 SearXNG 地址：只要 http(s)://主机[:端口][/路径]，去掉末尾的 / 与 /search。
pub fn normalize_base_url(u: &str) -> Result<String, String> {
    let t = u.trim().trim_end_matches('/');
    let t = t.strip_suffix("/search").unwrap_or(t).trim_end_matches('/');
    let p = url::Url::parse(t).map_err(|_| "地址格式不对，要像 https://search.example.com".to_string())?;
    if !matches!(p.scheme(), "http" | "https") || p.host_str().is_none() {
        return Err("地址要以 http:// 或 https:// 开头".into());
    }
    if p.query().is_some() || p.fragment().is_some() {
        return Err("地址里不要带 ? 或 # 后面的内容".into());
    }
    Ok(t.to_string())
}

fn parse_volc_custom(v: &Value) -> Vec<Hit> {
    let arr = v.pointer("/Result/WebResults").and_then(|x| x.as_array()).cloned().unwrap_or_default();
    let s = |x: &Value, k: &str| x.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    arr
        .iter()
        .map(|x| {
            let content = [s(x, "Summary"), s(x, "Snippet")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or_default();
            Hit { title: s(x, "Title"), url: s(x, "Url"), site: s(x, "SiteName"), published: s(x, "PublishTime"), content, authority: s(x, "AuthInfoDes") }
        })
        .filter(|h| !h.url.is_empty())
        .collect()
}

fn parse_volc_global(v: &Value) -> Vec<Hit> {
    let arr = v.pointer("/Result/Documents").and_then(|x| x.as_array()).cloned().unwrap_or_default();
    let s = |x: &Value, p: &str| x.pointer(p).and_then(|v| v.as_str()).unwrap_or("").to_string();
    arr
        .iter()
        .map(|x| {
            let content = x
                .get("Snippet")
                .and_then(|a| a.as_array())
                .map(|a| a.iter().filter_map(|p| p.get("Text").and_then(|t| t.as_str())).collect::<Vec<_>>().join("\n"))
                .unwrap_or_default();
            let authority = match s(x, "/HostInfo/AuthorityLevel").as_str() {
                "very_high" => "非常权威",
                "high" => "正常权威",
                "normal" => "一般权威",
                _ => "",
            };
            Hit { title: s(x, "/Title"), url: s(x, "/Url"), site: s(x, "/HostInfo/Hostname"), published: s(x, "/DocumentInfo/PublishTime"), content, authority: authority.into() }
        })
        .filter(|h| !h.url.is_empty())
        .collect()
}

fn parse_bocha(v: &Value) -> Vec<Hit> {
    let arr = v.pointer("/data/webPages/value").and_then(|x| x.as_array()).cloned().unwrap_or_default();
    let s = |x: &Value, k: &str| x.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    arr
        .iter()
        .map(|x| {
            let content = [s(x, "summary"), s(x, "snippet")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or_default();
            let published = [s(x, "datePublished"), s(x, "dateLastCrawled").replace('Z', "+08:00")].into_iter().find(|t| !t.is_empty()).unwrap_or_default();
            Hit { title: s(x, "name"), url: s(x, "url"), site: s(x, "siteName"), published, content, authority: String::new() }
        })
        .filter(|h| !h.url.is_empty())
        .collect()
}

/// 给模型看的结果文字。每条带编号、网址，方便回答时引用。
pub fn format_for_model(q: &Query, o: &Outcome) -> String {
    let mut s = format!("搜索「{}」，共 {} 条结果（{}）。", q.query, o.hits.len(), o.provider);
    if !o.ignored.is_empty() {
        s.push_str(&format!("这个搜索服务不支持{}，已忽略。", o.ignored.join("、")));
    }
    if !o.fallbacks.is_empty() {
        s.push_str(&format!("（前面的搜索服务失败：{}）", o.fallbacks.join("；")));
    }
    s.push('\n');
    if o.hits.is_empty() {
        s.push_str("没有搜到结果，可以换个说法、去掉限定条件再搜。\n");
    }
    for (i, h) in o.hits.iter().enumerate() {
        s.push_str(&format!("\n[{}] {}\n网址：{}\n", i + 1, if h.title.is_empty() { &h.url } else { &h.title }, h.url));
        let mut meta = Vec::new();
        if !h.site.is_empty() {
            meta.push(format!("站点：{}", h.site));
        }
        if !h.published.is_empty() {
            meta.push(format!("发布：{}", h.published.chars().take(16).collect::<String>().replace('T', " ")));
        }
        if !h.authority.is_empty() {
            meta.push(format!("权威度：{}", h.authority));
        }
        if !meta.is_empty() {
            s.push_str(&meta.join("　"));
            s.push('\n');
        }
        if !h.content.trim().is_empty() {
            s.push_str(&clip_chars(&h.content, 1200));
            s.push('\n');
        }
    }
    s
}

/// 把模型给的参数整理成 Query。
pub fn query_from_args(args: &Value) -> Result<Query, String> {
    let g = |k: &str| args.get(k).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let query = g("query");
    if query.is_empty() {
        return Err("缺少搜索词 query".into());
    }
    let list = |k: &str| -> Vec<String> {
        let clean = |s: &str| s.trim().trim_start_matches("https://").trim_start_matches("http://").trim_end_matches('/').to_lowercase();
        match args.get(k) {
            Some(Value::Array(a)) => a.iter().filter_map(|v| v.as_str()).map(clean).filter(|s| !s.is_empty()).collect(),
            Some(Value::String(s)) => s.split([',', '|', ' ']).map(clean).filter(|s| !s.is_empty()).collect(),
            _ => vec![],
        }
    };
    let freshness = g("freshness");
    let freshness = if ["day", "week", "month", "year"].contains(&freshness.as_str()) { freshness } else { String::new() };
    let count = args.get("count").and_then(|v| v.as_u64()).unwrap_or(8).clamp(1, 20) as usize;
    Ok(Query { query, count, freshness, sites: list("sites"), exclude: list("exclude_sites") })
}

// ---------------- 后台管理 ----------------

pub async fn list(st: &St) -> ApiResult<Vec<Value>> {
    Ok(st
        .db
        .call(|c| {
            let mut q = c.prepare("SELECT id, name, kind, key_hint, enabled, sort, last_ok_at, last_error, last_error_at, created_at, base_url FROM search_providers ORDER BY sort, created_at")?;
            let v = q
                .query_map([], |r| {
                    let kind: String = r.get(2)?;
                    Ok(json!({
                        "id": r.get::<_, String>(0)?, "name": r.get::<_, String>(1)?, "kind_label": kind_label(&kind), "kind": kind,
                        "key_hint": r.get::<_, String>(3)?, "enabled": r.get::<_, i64>(4)? != 0, "sort": r.get::<_, i64>(5)?,
                        "last_ok_at": r.get::<_, i64>(6)?, "last_error": r.get::<_, String>(7)?, "last_error_at": r.get::<_, i64>(8)?, "created_at": r.get::<_, i64>(9)?, "base_url": r.get::<_, String>(10)?,
                    }))
                })?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(v)
        })
        .await?)
}

pub async fn add(st: &St, name: &str, kind: &str, key: &str, base_url: &str) -> ApiResult<String> {
    if !KINDS.contains(&kind) {
        return Err(ApiErr::invalid("不支持的搜索服务类型"));
    }
    // SearXNG 要地址、Key 选填；其余服务商地址固定、Key 必填
    let base_url = if kind == "searxng" { normalize_base_url(base_url).map_err(ApiErr::invalid)? } else { String::new() };
    if key.trim().is_empty() && kind != "searxng" {
        return Err(ApiErr::invalid("请填写 API Key"));
    }
    let name = if name.trim().is_empty() { kind_label(kind).to_string() } else { crate::auth::clip(name, 40) };
    let id = crate::state::new_id();
    let enc = st.keys.seal(&format!("search:{id}"), key.trim().as_bytes());
    let (id2, kind, hint, now) = (id.clone(), kind.to_string(), key_hint(key), now_ms());
    st.db
        .call(move |c| {
            let sort: i64 = c.query_row("SELECT COALESCE(MAX(sort), 0) + 1 FROM search_providers", [], |r| r.get(0))?;
            c.execute("INSERT INTO search_providers(id, name, kind, api_key_enc, key_hint, enabled, sort, created_at, base_url) VALUES(?1,?2,?3,?4,?5,1,?6,?7,?8)", params![id2, name, kind, enc, hint, sort, now, base_url])
        })
        .await?;
    Ok(id)
}

pub async fn update(st: &St, id: &str, name: Option<String>, key: Option<String>, enabled: Option<bool>, base_url: Option<String>) -> ApiResult<()> {
    let kind: Option<String> = {
        let id = id.to_string();
        st.db.call(move |c| c.query_row("SELECT kind FROM search_providers WHERE id = ?1", params![id], |r| r.get(0)).optional()).await?
    };
    let kind = kind.ok_or_else(|| ApiErr::not_found("搜索服务"))?;
    let base_url = match base_url.filter(|u| !u.trim().is_empty()) {
        Some(u) if kind == "searxng" => Some(normalize_base_url(&u).map_err(ApiErr::invalid)?),
        _ => None,
    };
    let enc = key.as_deref().map(str::trim).filter(|k| !k.is_empty()).map(|k| (st.keys.seal(&format!("search:{id}"), k.as_bytes()), key_hint(k)));
    let name = name.map(|n| crate::auth::clip(&n, 40)).filter(|n| !n.is_empty());
    let id = id.to_string();
    st.db
        .call(move |c| {
            if let Some(n) = name {
                c.execute("UPDATE search_providers SET name = ?1 WHERE id = ?2", params![n, id])?;
            }
            if let Some((e, h)) = enc {
                c.execute("UPDATE search_providers SET api_key_enc = ?1, key_hint = ?2, last_error = '' WHERE id = ?3", params![e, h, id])?;
            }
            if let Some(e) = enabled {
                c.execute("UPDATE search_providers SET enabled = ?1 WHERE id = ?2", params![e as i64, id])?;
            }
            if let Some(u) = base_url {
                c.execute("UPDATE search_providers SET base_url = ?1, last_error = '' WHERE id = ?2", params![u, id])?;
            }
            Ok(())
        })
        .await?;
    Ok(())
}

pub async fn delete(st: &St, id: &str) -> ApiResult<()> {
    let id = id.to_string();
    st.db.call(move |c| c.execute("DELETE FROM search_providers WHERE id = ?1", params![id])).await?;
    Ok(())
}

/// 按给定顺序重排（没列出的排在后面）。
pub async fn reorder(st: &St, ids: Vec<String>) -> ApiResult<()> {
    st.db
        .call(move |c| {
            let tx = c.transaction()?;
            tx.execute("UPDATE search_providers SET sort = sort + 100000", [])?;
            for (i, id) in ids.iter().enumerate() {
                tx.execute("UPDATE search_providers SET sort = ?1 WHERE id = ?2", params![i as i64, id])?;
            }
            tx.commit()
        })
        .await?;
    Ok(())
}

fn key_hint(k: &str) -> String {
    let k = k.trim();
    if k.is_empty() {
        String::new()
    } else if k.len() <= 8 || !k.is_ascii() {
        "••••".into()
    } else {
        format!("{}••••{}", &k[..4], &k[k.len() - 4..])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_volc_custom() {
        let v = json!({"ResponseMetadata": {"RequestId": "x"}, "Result": {"ResultCount": 1, "WebResults": [
            {"Id": "1", "SortId": 1, "Title": "北京攻略", "SiteName": "某站", "Url": "https://a.cn/1", "Snippet": "短", "Summary": "长摘要", "PublishTime": "2025-05-30T19:35:24+08:00", "AuthInfoDes": "正常权威", "AuthInfoLevel": 2},
            {"Id": "2", "SortId": 2, "Title": "火山如意", "SiteName": "火山如意", "Snippet": "没有网址"}
        ]}});
        assert_eq!(volc_error(200, &v), None);
        let h = parse_volc_custom(&v);
        assert_eq!(h.len(), 1);
        assert_eq!((h[0].content.as_str(), h[0].authority.as_str()), ("长摘要", "正常权威"));
    }

    #[test]
    fn volc_errors_are_human() {
        let v = json!({"ResponseMetadata": {"Error": {"CodeN": 10406, "Code": "10406", "Message": "Free quota has been exhausted."}}, "Result": null});
        assert!(volc_error(200, &v).unwrap().contains("免费额度用完"));
        let v = json!({"ResponseMetadata": {"Error": {"Code": "invalid_api_key", "Message": "invalid api key"}}});
        assert!(volc_error(401, &v).unwrap().contains("Key 无效"));
    }

    #[test]
    fn parses_volc_global() {
        let v = json!({"Result": {"TotalDocCount": 1, "ErrorCode": 0, "Documents": [
            {"Rank": 0, "Url": "https://b.com", "Title": "B", "Snippet": [{"Type": "text", "Text": "第一段"}, {"Type": "image", "Image": {}}, {"Type": "text", "Text": "第二段"}],
             "DocumentInfo": {"PublishTime": "2026-01-02"}, "HostInfo": {"Hostname": "b.com", "AuthorityLevel": "very_high"}}
        ]}});
        let h = parse_volc_global(&v);
        assert_eq!(h[0].content, "第一段\n第二段");
        assert_eq!(h[0].authority, "非常权威");
    }

    #[test]
    fn parses_bocha() {
        let v = json!({"code": 200, "msg": null, "data": {"webPages": {"value": [
            {"name": "阿里 ESG", "url": "https://c.com", "snippet": "片段", "siteName": "c.com", "dateLastCrawled": "2024-07-22T00:00:00Z"}
        ]}}});
        let h = parse_bocha(&v);
        assert_eq!((h[0].content.as_str(), h[0].published.as_str()), ("片段", "2024-07-22T00:00:00+08:00"));
    }

    #[test]
    fn parses_searxng() {
        let v = json!({"query": "x", "results": [
            {"url": "https://www.rust-lang.org/learn", "title": "Learn Rust", "content": "摘要", "engine": "bing", "publishedDate": null},
            {"url": "javascript:alert(1)", "title": "坏的"}
        ], "unresponsive_engines": [["baidu", "parsing error"], ["google", "timeout"]]});
        let (h, failed) = parse_searxng(&v);
        assert_eq!(h.len(), 1);
        assert_eq!((h[0].site.as_str(), h[0].content.as_str(), h[0].published.as_str()), ("rust-lang.org", "摘要", ""));
        assert_eq!(failed, vec!["baidu：parsing error", "google：timeout"]);
    }

    #[test]
    fn searxng_url_normalized() {
        assert_eq!(normalize_base_url(" https://s.example.com/search/ ").unwrap(), "https://s.example.com");
        assert_eq!(normalize_base_url("http://10.0.0.2:8080/searx/").unwrap(), "http://10.0.0.2:8080/searx");
        assert!(normalize_base_url("s.example.com").is_err());
        assert!(normalize_base_url("ftp://s.example.com").is_err());
        assert!(normalize_base_url("https://s.example.com/?q=1").is_err());
        assert_eq!(key_hint(""), "");
    }

    #[test]
    fn args_cleaned() {
        let q = query_from_args(&json!({"query": " 天气 ", "sites": ["https://www.gov.cn/", "x.com"], "freshness": "forever", "count": 99})).unwrap();
        assert_eq!((q.query.as_str(), q.count, q.freshness.as_str()), ("天气", 20, ""));
        assert_eq!(q.sites, vec!["www.gov.cn", "x.com"]);
    }
}
