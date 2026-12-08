//! 联网：web_search（调后台配置的搜索服务）与 web_fetch（服务器自己抓网页）。
//!
//! web_fetch 只能打开对话里出现过的网址（用户消息、搜索结果、之前抓到的网页里的链接），
//! 防止网页里藏的指令诱导模型把资料拼进网址发出去（与 Claude 的 web_fetch 同一思路）。

use limon_proto::api::{Message, MsgRole};
use parking_lot::Mutex;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, SocketAddr};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

/// 一轮（两条用户消息之间）最多搜几次。
pub const MAX_SEARCH_PER_TURN: usize = 15;
/// 一次返回的正文字数（默认 / 上限）。
const CHUNK: usize = 20_000;
const CHUNK_MAX: usize = 60_000;
/// 网页大小上限。
const MAX_BYTES: usize = 10 << 20;

// ---------------- 网址白名单 ----------------

/// 从文字里找出 http(s) 网址。
pub fn find_urls(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = text;
    while let Some(i) = rest.find("http") {
        let tail = &rest[i..];
        if !(tail.starts_with("https://") || tail.starts_with("http://")) {
            rest = &rest[i + 4..];
            continue;
        }
        let end = tail
            .char_indices()
            .find(|(_, c)| c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '`' | '|' | '\\' | '^' | '{' | '}') || (!c.is_ascii() && !c.is_alphanumeric()) || "，。、；：！？（）【】「」《》“”‘’".contains(*c))
            .map(|(j, _)| j)
            .unwrap_or(tail.len());
        let mut u = &tail[..end];
        // Markdown 链接的右括号、句末标点
        loop {
            let t = u.trim_end_matches(['.', ',', ';', ':', '!', '?', ']', '*']);
            let t = if t.ends_with(')') && t.matches('(').count() < t.matches(')').count() { &t[..t.len() - 1] } else { t };
            if t.len() == u.len() {
                break;
            }
            u = t;
        }
        if u.len() > 10 {
            out.push(u.to_string());
        }
        rest = &tail[end.max(1)..];
    }
    out
}

/// 比较用的网址：去掉 #片段，主机小写，去掉末尾的 /。
pub fn norm(u: &str) -> Option<String> {
    let mut p = url::Url::parse(u.trim()).ok()?;
    if !matches!(p.scheme(), "http" | "https") {
        return None;
    }
    p.set_fragment(None);
    let s = p.to_string();
    Some(s.trim_end_matches('/').to_string())
}

/// 对话里出现过、可以打开的网址：用户消息、web_search / web_fetch 的结果。
pub fn allowed_urls(history: &[Message]) -> HashSet<String> {
    let mut names: HashMap<&str, &str> = HashMap::new();
    for m in history {
        for c in &m.tool_calls {
            names.insert(c.id.as_str(), c.name.as_str());
        }
    }
    let mut set = HashSet::new();
    for m in history {
        let take = match m.role {
            MsgRole::User | MsgRole::Compaction => true,
            MsgRole::Tool => matches!(names.get(m.tool_call_id.as_str()), Some(&"web_search") | Some(&"web_fetch")) || names.get(m.tool_call_id.as_str()).map(|n| n.starts_with(super::browser::PREFIX)).unwrap_or(false),
            _ => false,
        };
        if take {
            for u in find_urls(&m.text) {
                if let Some(n) = norm(&u) {
                    set.insert(n);
                }
            }
        }
    }
    set
}

pub fn is_allowed(set: &HashSet<String>, url: &str) -> bool {
    let Some(n) = norm(url) else { return false };
    if set.contains(&n) {
        return true;
    }
    // http 与 https 视为同一个网址
    let alt = if let Some(r) = n.strip_prefix("http://") { format!("https://{r}") } else if let Some(r) = n.strip_prefix("https://") { format!("http://{r}") } else { return false };
    set.contains(&alt)
}

/// 这一轮（最后一条用户消息之后）已经搜了几次。
pub fn searches_this_turn(history: &[Message]) -> usize {
    let start = history.iter().rposition(|m| m.role == MsgRole::User).map(|i| i + 1).unwrap_or(0);
    history[start..].iter().flat_map(|m| m.tool_calls.iter()).filter(|c| c.name == "web_search").count()
}

// ---------------- 抓取 ----------------

struct Page {
    title: String,
    url: String,
    published: String,
    text: String,
}

fn cache() -> &'static Mutex<HashMap<String, (Instant, std::sync::Arc<Page>)>> {
    static C: OnceLock<Mutex<HashMap<String, (Instant, std::sync::Arc<Page>)>>> = OnceLock::new();
    C.get_or_init(Default::default)
}

fn public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => !(v.is_loopback() || v.is_private() || v.is_link_local() || v.is_unspecified() || v.is_broadcast() || v.is_multicast() || v.octets()[0] == 0 || v.octets()[0] == 100 && (v.octets()[1] & 0xC0) == 64 || v.octets()[0] >= 240),
        IpAddr::V6(v) => {
            if let Some(m) = v.to_ipv4_mapped() {
                return public_ip(IpAddr::V4(m));
            }
            !(v.is_loopback() || v.is_unspecified() || v.is_multicast() || (v.segments()[0] & 0xfe00) == 0xfc00 || (v.segments()[0] & 0xffc0) == 0xfe80)
        }
    }
}

/// 解析域名并确认是公网地址；返回要连的地址（固定下来，防止解析两次被换成内网地址）。
async fn resolve_public(u: &url::Url) -> Result<SocketAddr, String> {
    let host = u.host_str().ok_or("网址不对")?.trim_matches(|c| c == '[' || c == ']').to_string();
    let port = u.port_or_known_default().unwrap_or(443);
    let addrs: Vec<SocketAddr> = tokio::net::lookup_host((host.as_str(), port)).await.map_err(|_| format!("解析不到域名 {host}"))?.collect();
    if addrs.is_empty() {
        return Err(format!("解析不到域名 {host}"));
    }
    if let Some(bad) = addrs.iter().find(|a| !public_ip(a.ip())) {
        return Err(format!("不能打开内网或本机地址（{host} 指向 {}）", bad.ip()));
    }
    Ok(addrs[0])
}

/// 从 Content-Type 或 HTML 的 meta 里找字符集。
fn charset(ct: &str, head: &[u8]) -> &'static encoding_rs::Encoding {
    let from = |s: &str| -> Option<&'static encoding_rs::Encoding> {
        let l = s.to_ascii_lowercase();
        let i = l.find("charset=")?;
        let v: String = l[i + 8..].trim_start_matches(['"', '\'']).chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_').collect();
        encoding_rs::Encoding::for_label(v.as_bytes())
    };
    if let Some(e) = from(ct) {
        return e;
    }
    if head.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return encoding_rs::UTF_8;
    }
    let h = String::from_utf8_lossy(&head[..head.len().min(4096)]).to_string();
    from(&h).unwrap_or(encoding_rs::UTF_8)
}

fn to_md(html: &str) -> String {
    htmd::HtmlToMarkdown::builder()
        .skip_tags(vec!["script", "style", "noscript", "template", "svg", "canvas", "iframe", "head", "form", "button", "select", "input", "textarea"])
        .build()
        .convert(html)
        .unwrap_or_default()
}

fn html_to_page(html: &str, url: &str) -> Page {
    let read = std::panic::catch_unwind(|| {
        let cfg = dom_smoothie::Config { max_elements_to_parse: 30_000, ..Default::default() };
        dom_smoothie::Readability::new(html, Some(url), Some(cfg)).ok()?.parse().ok()
    })
    .ok()
    .flatten();
    let full = tidy(&to_md(&absolutize(html, url)));
    if let Some(a) = read {
        let md = tidy(&to_md(a.content.as_ref()));
        let (n, nf) = (md.chars().count(), full.chars().count());
        // 首页、列表页：正文提取只抓到一小段，整页更有用
        if n >= 200 && !(n < 2000 && nf > n * 4) {
            return Page { title: a.title.trim().to_string(), url: url.to_string(), published: a.published_time.unwrap_or_default(), text: md };
        }
    }
    let title = html.find("<title").and_then(|i| html[i..].find('>').map(|j| i + j + 1)).and_then(|s| html[s..].find("</title>").map(|e| html[s..s + e].trim().to_string())).unwrap_or_default();
    Page { title, url: url.to_string(), published: String::new(), text: full }
}

/// href="相对地址" 改成绝对地址，让抓到的链接还能继续打开。
fn absolutize(html: &str, base: &str) -> String {
    let Ok(base) = url::Url::parse(base) else { return html.to_string() };
    let mut out = String::with_capacity(html.len());
    let mut rest = html;
    while let Some(i) = rest.find("href=") {
        out.push_str(&rest[..i + 5]);
        let tail = &rest[i + 5..];
        let q = tail.chars().next().filter(|c| *c == '"' || *c == '\'');
        match q.and_then(|q| tail[1..].find(q).map(|e| (q, e))) {
            Some((q, e)) => {
                let v = &tail[1..1 + e];
                let abs = if v.starts_with('#') || v.starts_with("javascript:") || v.starts_with("mailto:") { v.to_string() } else { base.join(v).map(|u| u.to_string()).unwrap_or_else(|_| v.to_string()) };
                out.push(q);
                out.push_str(&abs);
                out.push(q);
                rest = &tail[2 + e..];
            }
            None => rest = tail,
        }
    }
    out.push_str(rest);
    out
}

/// 去掉图片（`![说明](地址)`，模型看不到图，只占篇幅）。
fn strip_images(md: &str) -> String {
    let mut out = String::with_capacity(md.len());
    let mut rest = md;
    while let Some(i) = rest.find("![") {
        out.push_str(&rest[..i]);
        let tail = &rest[i..];
        let end = tail.find("](").and_then(|j| tail[j..].find(')').map(|k| j + k + 1)).filter(|e| !tail[..*e].contains('\n'));
        match end {
            Some(e) => rest = &tail[e..],
            None => {
                out.push_str("![");
                rest = &tail[2..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// 去掉图片、空链接、多余空行。
fn tidy(md: &str) -> String {
    let md = strip_images(md);
    let mut out = String::with_capacity(md.len());
    let mut blank = 0;
    for line in md.lines() {
        let l = line.trim_end();
        let bare = l.trim().trim_start_matches(['*', '-', ' ']).trim();
        if l.contains("](data:") || bare.starts_with("[](") || bare == "|" || bare.starts_with("[](javascript") {
            continue;
        }
        if l.trim().is_empty() {
            blank += 1;
            if blank > 1 {
                continue;
            }
        } else {
            blank = 0;
        }
        out.push_str(l);
        out.push('\n');
    }
    out.trim().to_string()
}

async fn download(url: &str) -> Result<Page, String> {
    let mut cur = url::Url::parse(url.trim()).map_err(|_| "网址格式不对")?;
    for _ in 0..8 {
        if !matches!(cur.scheme(), "http" | "https") {
            return Err("只能打开 http / https 网址".into());
        }
        let addr = resolve_public(&cur).await?;
        let host = cur.host_str().unwrap_or("").trim_matches(|c| c == '[' || c == ']').to_string();
        let client = reqwest::Client::builder()
            .use_rustls_tls()
            .redirect(reqwest::redirect::Policy::none())
            .resolve(&host, addr)
            .user_agent(format!("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36 Limon/{}", limon_proto::version()))
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .build()
            .map_err(|e| e.to_string())?;
        let mut resp = client
            .get(cur.clone())
            .header("accept", "text/html,application/xhtml+xml,application/pdf,text/plain;q=0.9,*/*;q=0.5")
            .header("accept-language", "zh-CN,zh;q=0.9,en;q=0.8")
            .send()
            .await
            .map_err(|e| if e.is_timeout() { "网页打开超时".to_string() } else { "打不开这个网页（连接失败）".to_string() })?;
        let status = resp.status();
        if status.is_redirection() {
            let loc = resp.headers().get("location").and_then(|h| h.to_str().ok()).ok_or("重定向没有目标地址")?;
            cur = cur.join(loc).map_err(|_| "重定向地址不对")?;
            continue;
        }
        if !status.is_success() {
            return Err(format!("网页返回 {}{}", status.as_u16(), match status.as_u16() {
                401 | 403 => "（需要登录或拒绝访问）",
                404 => "（页面不存在）",
                429 => "（访问太频繁）",
                _ => "",
            }));
        }
        let ct = resp.headers().get("content-type").and_then(|h| h.to_str().ok()).unwrap_or("").to_ascii_lowercase();
        if let Some(len) = resp.content_length() {
            if len as usize > MAX_BYTES {
                return Err(format!("网页太大（{} MB）", len >> 20));
            }
        }
        let mut body = Vec::new();
        while let Some(chunk) = resp.chunk().await.map_err(|_| "读取网页失败")? {
            body.extend_from_slice(&chunk);
            if body.len() > MAX_BYTES {
                return Err("网页太大（超过 10 MB）".into());
            }
        }
        let final_url = cur.to_string();
        let is_pdf = ct.contains("pdf") || body.starts_with(b"%PDF");
        if is_pdf {
            let text = tokio::task::spawn_blocking(move || std::panic::catch_unwind(|| pdf_extract::extract_text_from_mem(&body).ok()).ok().flatten()).await.ok().flatten().ok_or("PDF 读不出文字（可能是扫描件）")?;
            let name = cur.path_segments().and_then(|mut s| s.next_back().map(|x| x.to_string())).unwrap_or_default();
            return Ok(Page { title: name, url: final_url, published: String::new(), text: tidy(&text) });
        }
        let enc = charset(&ct, &body);
        let (text, _, _) = enc.decode(&body);
        let text = text.into_owned();
        let html = ct.contains("html") || ct.contains("xml") && text.contains("<html") || (ct.is_empty() && text.trim_start().starts_with('<'));
        if html {
            return tokio::task::spawn_blocking(move || html_to_page(&text, &final_url)).await.map_err(|_| "解析网页失败".to_string());
        }
        if ct.starts_with("text/") || ct.contains("json") || ct.contains("javascript") || ct.is_empty() {
            return Ok(Page { title: String::new(), url: final_url, published: String::new(), text });
        }
        return Err(format!("这不是网页（类型 {}），可以让用户下载后发过来", ct.split(';').next().unwrap_or(&ct)));
    }
    Err("重定向次数太多".into())
}

/// 打开网页，返回给模型的文字（标题、最终网址、分段正文）。
pub async fn fetch(url: &str, start: usize, max_chars: Option<usize>) -> Result<String, String> {
    let key = norm(url).ok_or("网址格式不对")?;
    let cached = {
        let mut c = cache().lock();
        c.retain(|_, (t, _)| t.elapsed() < Duration::from_secs(600));
        c.get(&key).map(|(_, p)| p.clone())
    };
    let page = match cached {
        Some(p) => p,
        None => {
            let p = std::sync::Arc::new(download(url).await?);
            let mut c = cache().lock();
            if c.len() >= 30 {
                if let Some(old) = c.iter().min_by_key(|(_, (t, _))| *t).map(|(k, _)| k.clone()) {
                    c.remove(&old);
                }
            }
            c.insert(key, (Instant::now(), p.clone()));
            p
        }
    };
    let chars: Vec<char> = page.text.chars().collect();
    let total = chars.len();
    let n = max_chars.unwrap_or(CHUNK).clamp(1000, CHUNK_MAX);
    let a = start.min(total);
    let b = (a + n).min(total);
    let mut s = String::new();
    if !page.title.is_empty() {
        s.push_str(&format!("标题：{}\n", page.title));
    }
    s.push_str(&format!("网址：{}\n", page.url));
    if !page.published.is_empty() {
        s.push_str(&format!("发布：{}\n", page.published));
    }
    if total == 0 {
        s.push_str("\n（页面没有可读的文字，可能需要登录或靠脚本加载内容）");
        return Ok(s);
    }
    if a == 0 && b == total {
        s.push_str(&format!("共 {total} 字\n\n"));
    } else {
        s.push_str(&format!("共 {total} 字，这是第 {}–{} 字\n\n", a + 1, b));
    }
    s.extend(&chars[a..b]);
    if b < total {
        s.push_str(&format!("\n\n…（还有 {} 字，继续读用 start={b}）", total - b));
    }
    Ok(s)
}

pub fn fetch_args(args: &Value) -> (String, usize, Option<usize>) {
    let url = args.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let start = args.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
    let max = args.get("max_chars").and_then(|v| v.as_u64()).map(|v| v as usize);
    (url, start, max)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_urls_in_chinese_and_markdown() {
        let t = "看看 https://example.com/a?b=1，还有[链接](https://foo.org/x_(y)) 和 http://bar.cn/。结束";
        let u = find_urls(t);
        assert_eq!(u, vec!["https://example.com/a?b=1", "https://foo.org/x_(y)", "http://bar.cn/"]);
    }

    #[test]
    fn allow_matches_normalized() {
        let mut s = HashSet::new();
        s.insert(norm("https://Example.com/path/#top").unwrap());
        assert!(is_allowed(&s, "https://example.com/path"));
        assert!(is_allowed(&s, "http://example.com/path/"));
        assert!(!is_allowed(&s, "https://example.com/path?leak=secret"));
    }

    #[test]
    fn private_ips_blocked() {
        assert!(!public_ip("127.0.0.1".parse().unwrap()));
        assert!(!public_ip("10.1.2.3".parse().unwrap()));
        assert!(!public_ip("100.64.0.1".parse().unwrap()));
        assert!(!public_ip("::ffff:192.168.1.1".parse().unwrap()));
        assert!(public_ip("8.8.8.8".parse().unwrap()));
    }

    #[test]
    fn gbk_page_decoded() {
        let (bytes, _, _) = encoding_rs::GBK.encode("<html><head><meta charset=\"gbk\"><title>中文</title></head><body>你好</body></html>");
        let e = charset("text/html", &bytes);
        assert_eq!(e.decode(&bytes).0.contains("你好"), true);
    }

    #[test]
    fn images_removed() {
        assert_eq!(strip_images("a ![logo](/x.png) b [链接](https://a.cn) ![](y)"), "a  b [链接](https://a.cn) ");
    }

    #[test]
    fn absolutize_links() {
        let h = absolutize("<a href=\"/a/b\">x</a><a href='c'>y</a><a href=\"#top\">z</a>", "https://ex.com/dir/page");
        assert!(h.contains("https://ex.com/a/b") && h.contains("https://ex.com/dir/c") && h.contains("\"#top\""));
    }
}

#[cfg(test)]
mod live {
    /// 真网页抓取：cargo test -p limon-server live_fetch -- --ignored --nocapture
    #[tokio::test]
    #[ignore]
    async fn live_fetch() {
                for u in std::env::var("LIMON_FETCH_URLS").unwrap_or("https://www.rust-lang.org/".into()).split(',') {
            match super::fetch(u, 0, Some(1500)).await {
                Ok(s) => println!("==== {u}\n{s}\n"),
                Err(e) => println!("==== {u}\n错误：{e}\n"),
            }
        }
    }
}
