//! 去哪里找新版本：官网镜像（product.lemonit.cn）与 GitHub Releases（docs/spec.md 10）。
//!
//! 官网的启动器定时从 GitHub 同步 Release，最新版本的文件全部到齐后才写 current.json：
//!
//! ```json
//! {"schema":1,"product":"Limon","version":"0.1.0","tag":"v0.1.0","publishedAt":"…","dir":"0.1.0/","notes":"…",
//!  "files":[{"name":"SHA256SUMS.txt","size":1234}, …]}
//! ```
//!
//! 文件在 `<镜像地址><dir><文件名>`。两边同时查，取版本号大的；一样新时用官网（国内访问快），官网的文件下载失败
//! （含校验不对）时改用 GitHub 同一标签下的同名文件；一边查失败就用另一边，官网 404 当作「还没有」。
//! 两边的清单都用编进程序的同一把公钥验签，镜像只是搬运，改不了任何内容。只认正式版（v 开头、没有 `-` 后缀）。

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::cmp::Ordering;
use std::time::Duration;

/// 官网镜像默认地址（以 / 结尾）
pub const DEFAULT_PORTAL: &str = "https://product.lemonit.cn/limon/releases/";
/// 官网下载页（有头版提示新版本时打开）
pub const PORTAL_PAGE: &str = "https://product.lemonit.cn/limon/";
/// 覆盖官网镜像地址的环境变量；值为 off 时不查官网
pub const PORTAL_ENV: &str = "LIMON_UPDATE_PORTAL";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Asset {
    pub name: String,
    pub url: String,
    pub size: i64,
    /// 主地址下载失败（含校验不对）时用的备用地址：官网文件 → GitHub 同一标签下的同名文件
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fallback: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Release {
    pub version: String,
    pub tag: String,
    pub notes: String,
    /// 发布页（官网版本用 GitHub 同一标签的发布页）
    pub page: String,
    /// portal（官网）/ github
    pub source: String,
    pub assets: Vec<Asset>,
}

impl Release {
    pub fn asset(&self, name: &str) -> Option<&Asset> {
        self.assets.iter().find(|a| a.name == name)
    }
}

/// 查新版本用的地址。
#[derive(Debug, Clone)]
pub struct Sources {
    /// 官网镜像地址（以 / 结尾）；None 表示不查官网
    pub portal: Option<String>,
    /// GitHub 发布列表接口
    pub github_api: String,
    /// GitHub 文件下载前缀：`<前缀><标签>/<文件名>`
    pub github_download: String,
    /// GitHub 发布页前缀：`<前缀><标签>`
    pub github_page: String,
}

impl Sources {
    /// `repo` 形如 `LemonITCN/limon`；`portal` 是设置里的官网地址（空串表示不查官网）。环境变量 `LIMON_UPDATE_PORTAL` 优先。
    pub fn new(repo: &str, portal: &str) -> Sources {
        let env = std::env::var(PORTAL_ENV).ok();
        Sources::with_portal(repo, env.as_deref().unwrap_or(portal))
    }

    /// 不看环境变量。
    pub fn with_portal(repo: &str, portal: &str) -> Sources {
        let repo = repo.trim().trim_matches('/');
        Sources {
            portal: normalize_portal(portal),
            github_api: format!("https://api.github.com/repos/{repo}/releases?per_page=30"),
            github_download: format!("https://github.com/{repo}/releases/download/"),
            github_page: format!("https://github.com/{repo}/releases/tag/"),
        }
    }

    /// 给人看的来源说明。
    pub fn describe(&self) -> String {
        let gh = self.github_page.trim_end_matches("/releases/tag/").trim_start_matches("https://");
        match &self.portal {
            Some(p) => format!("{} 与 {gh}", p.trim_start_matches("https://")),
            None => gh.to_string(),
        }
    }
}

fn normalize_portal(v: &str) -> Option<String> {
    let v = v.trim();
    if v.is_empty() || v.eq_ignore_ascii_case("off") || v == "0" || v.eq_ignore_ascii_case("false") {
        return None;
    }
    Some(if v.ends_with('/') { v.to_string() } else { format!("{v}/") })
}

// ---------- 版本号 ----------

/// 解析「主.次.修订」（前面可带 v）。带预发布标记（-）或无法解析的返回 None：只升级到正式版。
pub fn parse_version(v: &str) -> Option<Vec<u64>> {
    let v = v.trim().trim_start_matches('v');
    let v = v.split('+').next().unwrap_or("");
    if v.is_empty() || v.contains('-') {
        return None;
    }
    v.split('.').map(|p| if p.is_empty() || p.len() > 9 || !p.bytes().all(|b| b.is_ascii_digit()) { None } else { p.parse().ok() }).collect()
}

/// 比较两个正式版版本号；无法解析的一律视为最旧。
pub fn compare(a: &str, b: &str) -> Ordering {
    match (parse_version(a), parse_version(b)) {
        (None, None) => Ordering::Equal,
        (None, _) => Ordering::Less,
        (_, None) => Ordering::Greater,
        (Some(x), Some(y)) => {
            for i in 0..x.len().max(y.len()) {
                let c = x.get(i).unwrap_or(&0).cmp(y.get(i).unwrap_or(&0));
                if c != Ordering::Equal {
                    return c;
                }
            }
            Ordering::Equal
        }
    }
}

fn safe_name(n: &str) -> bool {
    !n.is_empty() && !n.starts_with('.') && !n.contains('/') && !n.contains('\\')
}

/// 文件名、标签放进地址前做 URL 编码（只留字母数字与 . - _）。
pub fn enc(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// 只允许 https；本机 127.0.0.1 / localhost 可以 http（方便测试）。
pub fn allowed_url(u: &str) -> bool {
    match url::Url::parse(u) {
        Ok(x) => x.scheme() == "https" || (x.scheme() == "http" && matches!(x.host_str(), Some("127.0.0.1" | "localhost" | "[::1]"))),
        Err(_) => false,
    }
}

// ---------- 官网 ----------

/// 解析 current.json；预发布版当作没有（Ok(None)）。
pub fn parse_portal(v: &Value, base: &str, s: &Sources) -> Result<Option<Release>> {
    let bad = || anyhow!("官网的版本信息不正确");
    let ver = v["version"].as_str().unwrap_or("").trim_start_matches('v').to_string();
    if ver.is_empty() || ver.contains('/') || ver.contains('\\') || v["dir"].as_str() != Some(&format!("{ver}/")) {
        return Err(bad());
    }
    if ver.contains('-') {
        return Ok(None);
    }
    if parse_version(&ver).is_none() {
        return Err(bad());
    }
    let tag = v["tag"].as_str().filter(|t| !t.is_empty()).map(str::to_string).unwrap_or_else(|| format!("v{ver}"));
    if !tag.starts_with('v') || tag.trim_start_matches('v') != ver || tag.contains('/') {
        return Err(bad());
    }
    let mut rel = Release {
        version: ver.clone(),
        tag: tag.clone(),
        notes: v["notes"].as_str().unwrap_or("").to_string(),
        page: format!("{}{}", s.github_page, enc(&tag)),
        source: "portal".into(),
        assets: vec![],
    };
    for f in v["files"].as_array().into_iter().flatten() {
        let name = f["name"].as_str().unwrap_or("");
        if !safe_name(name) {
            continue;
        }
        rel.assets.push(Asset {
            name: name.to_string(),
            size: f["size"].as_i64().unwrap_or(0),
            url: format!("{base}{}/{}", enc(&ver), enc(name)),
            fallback: Some(format!("{}{}/{}", s.github_download, enc(&tag), enc(name))),
        });
    }
    Ok(Some(rel))
}

async fn check_portal(http: &reqwest::Client, s: &Sources, base: &str) -> Result<Option<Release>> {
    if !allowed_url(base) {
        bail!("官网镜像地址必须是 HTTPS：{base}");
    }
    let r = http
        .get(format!("{base}current.json"))
        .header("cache-control", "no-cache")
        .header("user-agent", format!("Limon/{}", limon_proto::version()))
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .map_err(|e| anyhow!("查官网失败：{e}"))?;
    if r.status().as_u16() == 404 {
        return Ok(None);
    }
    if !r.status().is_success() {
        bail!("查官网失败：HTTP {}", r.status());
    }
    let v: Value = r.json().await.map_err(|_| anyhow!("官网的版本信息无法解析"))?;
    parse_portal(&v, base, s)
}

// ---------- GitHub ----------

/// 从发布列表里取 v* 标签、版本号最大的正式版。
pub fn parse_github(list: &Value, s: &Sources) -> Option<Release> {
    let mut best: Option<Release> = None;
    for r in list.as_array().into_iter().flatten() {
        if r["draft"].as_bool().unwrap_or(false) || r["prerelease"].as_bool().unwrap_or(false) {
            continue;
        }
        let tag = r["tag_name"].as_str().unwrap_or("");
        if !tag.starts_with('v') || tag.contains('/') || parse_version(tag).is_none() {
            continue;
        }
        let ver = tag.trim_start_matches('v').to_string();
        if best.as_ref().is_some_and(|b| compare(&ver, &b.version) != Ordering::Greater) {
            continue;
        }
        let assets = r["assets"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|a| {
                let name = a["name"].as_str()?;
                let url = a["browser_download_url"].as_str()?;
                (safe_name(name) && allowed_url(url)).then(|| Asset { name: name.into(), size: a["size"].as_i64().unwrap_or(0), url: url.into(), fallback: None })
            })
            .collect();
        best = Some(Release {
            version: ver,
            tag: tag.to_string(),
            notes: r["body"].as_str().unwrap_or("").to_string(),
            page: r["html_url"].as_str().map(str::to_string).unwrap_or_else(|| format!("{}{}", s.github_page, enc(tag))),
            source: "github".into(),
            assets,
        });
    }
    best
}

async fn check_github(http: &reqwest::Client, s: &Sources) -> Result<Option<Release>> {
    let r = http
        .get(&s.github_api)
        .header("accept", "application/vnd.github+json")
        .header("user-agent", format!("Limon/{}", limon_proto::version()))
        .timeout(Duration::from_secs(20))
        .send()
        .await
        .map_err(|e| anyhow!("查 GitHub 失败：{e}"))?;
    if matches!(r.status().as_u16(), 403 | 429) {
        bail!("查 GitHub 失败：请求太频繁，稍后再试");
    }
    if !r.status().is_success() {
        bail!("查 GitHub 失败：HTTP {}", r.status());
    }
    let v: Value = r.json().await.map_err(|_| anyhow!("GitHub 的发布列表无法解析"))?;
    Ok(parse_github(&v, s))
}

/// 两边同时查，按规则合并。Ok(None) 表示两边都还没有正式版。
pub async fn latest(http: &reqwest::Client, s: &Sources) -> Result<Option<Release>> {
    let Some(base) = s.portal.clone() else { return check_github(http, s).await };
    let (p, g) = tokio::join!(check_portal(http, s, &base), check_github(http, s));
    if let Err(e) = &p {
        tracing::info!("查官网镜像失败，改用 GitHub：{e:#}");
    }
    Ok(merge(p, g)?.map(|r| prefer_portal_files(r, &base)))
}

/// GitHub 版本更新（官网还在同步，current.json 要等全部文件到齐才写）：官网的版本目录里已经同步好的文件
/// 先从官网下（国内 GitHub 常常连不上或极慢），官网还没有（404 等）再从 GitHub 下。清单都验签，来源不影响安全。
pub fn prefer_portal_files(mut r: Release, base: &str) -> Release {
    if r.source != "github" {
        return r;
    }
    for a in r.assets.iter_mut() {
        if a.fallback.is_none() {
            let gh = std::mem::replace(&mut a.url, format!("{base}{}/{}", enc(&r.version), enc(&a.name)));
            a.fallback = Some(gh);
        }
    }
    r
}

/// 合并两边的结果：取版本号大的；一样新时用官网，并补上 GitHub 的备用地址与官网没有的文件。
pub fn merge(portal: Result<Option<Release>>, github: Result<Option<Release>>) -> Result<Option<Release>> {
    let (p, g) = match (portal, github) {
        (Err(pe), Err(ge)) => bail!("检查新版本失败：{pe:#}；{ge:#}"),
        // 官网还没有而 GitHub 查不了：不能当成「没有新版本」
        (Ok(None), Err(ge)) => return Err(ge),
        (Ok(p), Err(_)) => return Ok(p),
        (Err(_), Ok(g)) => return Ok(g),
        (Ok(p), Ok(g)) => (p, g),
    };
    match (p, g) {
        (None, g) => Ok(g),
        (p, None) => Ok(p),
        (Some(p), Some(g)) => match compare(&g.version, &p.version) {
            Ordering::Greater => Ok(Some(g)),
            Ordering::Less => Ok(Some(p)),
            Ordering::Equal => {
                let mut p = p;
                for a in p.assets.iter_mut() {
                    if let Some(ga) = g.asset(&a.name) {
                        a.fallback = Some(ga.url.clone());
                        if a.size == 0 {
                            a.size = ga.size;
                        }
                    }
                }
                for ga in &g.assets {
                    if p.asset(&ga.name).is_none() {
                        p.assets.push(ga.clone());
                    }
                }
                p.page = g.page.clone();
                if p.notes.is_empty() {
                    p.notes = g.notes.clone();
                }
                Ok(Some(p))
            }
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn src() -> Sources {
        Sources::with_portal("LemonITCN/limon", DEFAULT_PORTAL)
    }

    fn current(ver: &str) -> Value {
        json!({"schema":1,"product":"Limon","version":ver,"tag":format!("v{ver}"),"publishedAt":"2026-12-06T00:00:00Z","dir":format!("{ver}/"),"notes":"官网说明",
            "files":[{"name":"SHA256SUMS.txt","size":1234},{"name":"limon-server-0.1.0-linux-x86_64.tar.gz","size":99},{"name":"Limon Worker 中文.zip","size":5},{"name":"../evil","size":1}]})
    }

    fn gh_list(vers: &[&str]) -> Value {
        Value::Array(
            vers.iter()
                .map(|t| {
                    json!({"tag_name":t,"draft":false,"prerelease":t.contains('-'),"body":"GitHub 说明","html_url":format!("https://github.com/LemonITCN/limon/releases/tag/{t}"),
                        "assets":[
                            {"name":"SHA256SUMS.txt","size":1234,"browser_download_url":format!("https://github.com/LemonITCN/limon/releases/download/{t}/SHA256SUMS.txt")},
                            {"name":"only-on-github.txt","size":7,"browser_download_url":format!("https://github.com/LemonITCN/limon/releases/download/{t}/only-on-github.txt")}
                        ]})
                })
                .collect(),
        )
    }

    #[test]
    fn github_更新时先从官网版本目录取文件() {
        let g = parse_github(&gh_list(&["v0.1.3"]), &src()).unwrap();
        let r = prefer_portal_files(g, DEFAULT_PORTAL);
        let a = r.asset("SHA256SUMS.txt").unwrap();
        assert_eq!(a.url, "https://product.lemonit.cn/limon/releases/0.1.3/SHA256SUMS.txt");
        assert_eq!(a.fallback.as_deref(), Some("https://github.com/LemonITCN/limon/releases/download/v0.1.3/SHA256SUMS.txt"));
        // 官网来源的不动
        let p = parse_portal(&current("0.1.5"), DEFAULT_PORTAL, &src()).unwrap().unwrap();
        let before = p.asset("SHA256SUMS.txt").unwrap().url.clone();
        assert_eq!(prefer_portal_files(p, DEFAULT_PORTAL).asset("SHA256SUMS.txt").unwrap().url, before);
    }

    #[test]
    fn 解析官网_current_json() {
        let r = parse_portal(&current("0.1.5"), DEFAULT_PORTAL, &src()).unwrap().unwrap();
        assert_eq!(r.version, "0.1.5");
        assert_eq!(r.tag, "v0.1.5");
        assert_eq!(r.source, "portal");
        assert_eq!(r.page, "https://github.com/LemonITCN/limon/releases/tag/v0.1.5");
        // 不安全的文件名被丢掉
        assert_eq!(r.assets.len(), 3);
        let s = r.asset("SHA256SUMS.txt").unwrap();
        assert_eq!(s.url, "https://product.lemonit.cn/limon/releases/0.1.5/SHA256SUMS.txt");
        assert_eq!(s.fallback.as_deref(), Some("https://github.com/LemonITCN/limon/releases/download/v0.1.5/SHA256SUMS.txt"));
        assert_eq!(s.size, 1234);
        // 文件名做 URL 编码
        let z = r.asset("Limon Worker 中文.zip").unwrap();
        assert_eq!(z.url, "https://product.lemonit.cn/limon/releases/0.1.5/Limon%20Worker%20%E4%B8%AD%E6%96%87.zip");
    }

    #[test]
    fn 官网预发布当作没有_坏数据报错() {
        let mut v = current("0.2.0-beta.1");
        assert!(parse_portal(&v, DEFAULT_PORTAL, &src()).unwrap().is_none());
        v = current("0.1.5");
        v["dir"] = json!("../");
        assert!(parse_portal(&v, DEFAULT_PORTAL, &src()).is_err());
        v = current("0.1.5");
        v["tag"] = json!("v0.1.6");
        assert!(parse_portal(&v, DEFAULT_PORTAL, &src()).is_err());
        assert!(parse_portal(&json!({}), DEFAULT_PORTAL, &src()).is_err());
    }

    #[test]
    fn github_只取正式版里最大的() {
        let r = parse_github(&gh_list(&["v0.1.3", "v0.2.0-rc.1", "v0.1.10", "nightly", "0.9.0"]), &src()).unwrap();
        assert_eq!(r.version, "0.1.10");
        assert_eq!(r.source, "github");
        assert!(r.assets.iter().all(|a| a.fallback.is_none()));
        assert!(parse_github(&gh_list(&["v1.0.0-beta"]), &src()).is_none());
    }

    #[test]
    fn 取版本号大的() {
        let p = || parse_portal(&current("0.1.5"), DEFAULT_PORTAL, &src());
        let g = |v: &str| Ok(parse_github(&gh_list(&[v]), &src()));
        let r = merge(p(), g("v0.1.6")).unwrap().unwrap();
        assert_eq!((r.version.as_str(), r.source.as_str()), ("0.1.6", "github"));
        let r = merge(p(), g("v0.1.4")).unwrap().unwrap();
        assert_eq!((r.version.as_str(), r.source.as_str()), ("0.1.5", "portal"));
        // 官网更新时备用地址仍指向 GitHub 同标签
        assert_eq!(r.asset("SHA256SUMS.txt").unwrap().fallback.as_deref(), Some("https://github.com/LemonITCN/limon/releases/download/v0.1.5/SHA256SUMS.txt"));
    }

    #[test]
    fn 一样新用官网并带备用地址() {
        let r = merge(parse_portal(&current("0.1.5"), DEFAULT_PORTAL, &src()), Ok(parse_github(&gh_list(&["v0.1.5"]), &src()))).unwrap().unwrap();
        assert_eq!(r.source, "portal");
        let s = r.asset("SHA256SUMS.txt").unwrap();
        assert!(s.url.starts_with("https://product.lemonit.cn/"));
        assert_eq!(s.fallback.as_deref(), Some("https://github.com/LemonITCN/limon/releases/download/v0.1.5/SHA256SUMS.txt"));
        // 官网没有的文件从 GitHub 补上
        assert!(r.asset("only-on-github.txt").unwrap().url.starts_with("https://github.com/"));
        assert_eq!(r.notes, "官网说明");
    }

    #[test]
    fn 一边失败用另一边_两边失败报错() {
        let p = || parse_portal(&current("0.1.5"), DEFAULT_PORTAL, &src());
        let g = || Ok(parse_github(&gh_list(&["v0.1.6"]), &src()));
        assert_eq!(merge(p(), Err(anyhow!("断网"))).unwrap().unwrap().source, "portal");
        assert_eq!(merge(Err(anyhow!("断网")), g()).unwrap().unwrap().source, "github");
        assert!(merge(Err(anyhow!("官网断")), Err(anyhow!("GitHub 断"))).is_err());
        // 官网 404（还没有）而 GitHub 查不了：报错，不能说成「已是最新」
        assert!(merge(Ok(None), Err(anyhow!("GitHub 断"))).is_err());
        // 官网 404：用 GitHub
        assert_eq!(merge(Ok(None), g()).unwrap().unwrap().version, "0.1.6");
        assert!(merge(Ok(None), Ok(None)).unwrap().is_none());
    }

    #[test]
    fn 官网地址与环境变量口径() {
        assert_eq!(Sources::with_portal("a/b", "off").portal, None);
        assert_eq!(Sources::with_portal("a/b", "").portal, None);
        assert_eq!(Sources::with_portal("a/b", "https://x.cn/r").portal.as_deref(), Some("https://x.cn/r/"));
        assert!(allowed_url("https://product.lemonit.cn/limon/releases/"));
        assert!(allowed_url("http://127.0.0.1:8080/"));
        assert!(allowed_url("http://localhost/"));
        assert!(!allowed_url("http://product.lemonit.cn/"));
        assert!(!allowed_url("http://localhost.evil.cn/"));
        assert!(!allowed_url("ftp://127.0.0.1/"));
    }

    #[test]
    fn 版本比较() {
        assert_eq!(compare("0.1.10", "0.1.9"), Ordering::Greater);
        assert_eq!(compare("v0.1.0", "0.1"), Ordering::Equal);
        assert_eq!(compare("0.2.0-rc.1", "0.1.0"), Ordering::Less);
    }

    /// 本机起一个 HTTP 服务：主地址给错内容，备用地址给对的，download_asset 要改用备用地址。
    #[tokio::test]
    async fn 主地址校验不对改用备用地址() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        tokio::spawn(async move {
            loop {
                let Ok((mut c, _)) = l.accept().await else { break };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let n = c.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let body: &[u8] = if req.starts_with("GET /good ") { b"hello limon" } else if req.starts_with("GET /bad ") { b"tampered!!!" } else { b"" };
                    let status = if body.is_empty() { "404 Not Found" } else { "200 OK" };
                    let head = format!("HTTP/1.1 {status}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n", body.len());
                    let _ = c.write_all(head.as_bytes()).await;
                    let _ = c.write_all(body).await;
                });
            }
        });
        let http = reqwest::Client::new();
        let dir = std::env::temp_dir().join(format!("limon-update-test-{}", std::process::id()));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let sha = limon_crypto::sha256_hex(b"hello limon");
        let base = format!("http://127.0.0.1:{port}");
        for primary in ["bad", "missing"] {
            let dest = dir.join(format!("{primary}.bin"));
            let a = Asset { name: "x.bin".into(), url: format!("{base}/{primary}"), size: 11, fallback: Some(format!("{base}/good")) };
            crate::download_asset(&http, &a, &dest, &sha, |_, _| {}).await.unwrap();
            assert_eq!(tokio::fs::read(&dest).await.unwrap(), b"hello limon");
        }
        // 没有备用地址时照样报错
        let a = Asset { name: "x.bin".into(), url: format!("{base}/bad"), size: 11, fallback: None };
        assert!(crate::download_asset(&http, &a, &dir.join("n.bin"), &sha, |_, _| {}).await.is_err());
        let _ = tokio::fs::remove_dir_all(&dir).await;
    }
}
