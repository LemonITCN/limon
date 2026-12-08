//! 浏览器内核：先找电脑上已装的 Chrome / Edge / Chromium，没有就下载一份 Chrome for Testing（国内镜像优先）。

use anyhow::{anyhow, bail, Context, Result};
use futures::StreamExt;
use std::path::{Path, PathBuf};
use std::time::Duration;
use tokio::io::AsyncWriteExt;

/// 电脑上已装的浏览器。
pub fn find_installed() -> Option<PathBuf> {
    let mut c: Vec<PathBuf> = Vec::new();
    #[cfg(target_os = "macos")]
    {
        let home = limon_tools::home_dir();
        for app in ["Google Chrome.app/Contents/MacOS/Google Chrome", "Microsoft Edge.app/Contents/MacOS/Microsoft Edge", "Chromium.app/Contents/MacOS/Chromium", "Brave Browser.app/Contents/MacOS/Brave Browser"] {
            c.push(PathBuf::from("/Applications").join(app));
            c.push(PathBuf::from(&home).join("Applications").join(app));
        }
    }
    #[cfg(windows)]
    {
        for base in [std::env::var("ProgramFiles").ok(), std::env::var("ProgramFiles(x86)").ok(), std::env::var("LOCALAPPDATA").ok()].into_iter().flatten() {
            c.push(PathBuf::from(&base).join("Google\\Chrome\\Application\\chrome.exe"));
            c.push(PathBuf::from(&base).join("Microsoft\\Edge\\Application\\msedge.exe"));
            c.push(PathBuf::from(&base).join("Chromium\\Application\\chrome.exe"));
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        for n in ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "microsoft-edge", "microsoft-edge-stable"] {
            for d in ["/usr/bin", "/usr/local/bin", "/snap/bin", "/opt/google/chrome"] {
                c.push(PathBuf::from(d).join(n));
            }
        }
        c.push(PathBuf::from("/opt/google/chrome/chrome"));
    }
    c.into_iter().find(|p| p.is_file())
}

/// Chrome for Testing 的平台名。
fn platform() -> Option<&'static str> {
    match (std::env::consts::OS, std::env::consts::ARCH) {
        ("macos", "aarch64") => Some("mac-arm64"),
        ("macos", "x86_64") => Some("mac-x64"),
        ("windows", "x86_64") => Some("win64"),
        ("windows", "x86") => Some("win32"),
        ("linux", "x86_64") => Some("linux64"),
        _ => None,
    }
}

fn exe_in(dir: &Path, plat: &str) -> PathBuf {
    let base = dir.join(format!("chrome-{plat}"));
    match plat {
        "mac-arm64" | "mac-x64" => base.join("Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"),
        "win64" | "win32" => base.join("chrome.exe"),
        _ => base.join("chrome"),
    }
}

fn cache_dir(data: &Path) -> PathBuf {
    data.join("browser").join("engine")
}

/// 已下载的内核。
pub fn downloaded(data: &Path) -> Option<PathBuf> {
    let plat = platform()?;
    let p = exe_in(&cache_dir(data).join("current"), plat);
    p.is_file().then_some(p)
}

/// 状态里显示的内核说明。
pub fn describe(data: &Path) -> String {
    if let Some(p) = find_installed() {
        return p.display().to_string();
    }
    if let Some(p) = downloaded(data) {
        return p.display().to_string();
    }
    if platform().is_some() {
        "第一次使用时自动下载 Chrome".into()
    } else {
        "没有找到 Chrome / Chromium，请先安装".into()
    }
}

/// 拿到可用的内核，必要时下载。
pub async fn ensure(data: &Path) -> Result<PathBuf> {
    if let Some(p) = find_installed() {
        return Ok(p);
    }
    if let Some(p) = downloaded(data) {
        return Ok(p);
    }
    download(data).await
}

async fn latest_version(http: &reqwest::Client) -> Result<String> {
    if let Ok(r) = http.get("https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions.json").send().await {
        if let Ok(v) = r.json::<serde_json::Value>().await {
            if let Some(s) = v.pointer("/channels/Stable/version").and_then(|x| x.as_str()) {
                return Ok(s.to_string());
            }
        }
    }
    // 国内镜像的目录列表：取最大的版本号
    let list: serde_json::Value = http.get("https://registry.npmmirror.com/-/binary/chrome-for-testing/").send().await?.json().await?;
    let mut best: Option<(Vec<u32>, String)> = None;
    for e in list.as_array().into_iter().flatten() {
        let name = e.get("name").and_then(|n| n.as_str()).unwrap_or("").trim_end_matches('/').to_string();
        let parts: Option<Vec<u32>> = name.split('.').map(|x| x.parse().ok()).collect();
        if let Some(p) = parts.filter(|p| p.len() == 4) {
            if best.as_ref().map(|(b, _)| p > *b).unwrap_or(true) {
                best = Some((p, name));
            }
        }
    }
    best.map(|(_, n)| n).ok_or_else(|| anyhow!("查不到 Chrome 的版本"))
}

async fn download(data: &Path) -> Result<PathBuf> {
    let plat = platform().ok_or_else(|| anyhow!("这台电脑上没有找到 Chrome / Edge / Chromium，也没有可下载的版本（{} {}），请先安装 Chromium", std::env::consts::OS, std::env::consts::ARCH))?;
    let http = reqwest::Client::builder().connect_timeout(Duration::from_secs(15)).timeout(Duration::from_secs(1800)).build()?;
    let ver = latest_version(&http).await?;
    let cache = cache_dir(data);
    tokio::fs::create_dir_all(&cache).await?;
    let zip = cache.join(format!("chrome-{plat}-{ver}.zip"));
    let urls = [
        format!("https://cdn.npmmirror.com/binaries/chrome-for-testing/{ver}/{plat}/chrome-{plat}.zip"),
        format!("https://storage.googleapis.com/chrome-for-testing-public/{ver}/{plat}/chrome-{plat}.zip"),
    ];
    let mut last = anyhow!("下载失败");
    let mut ok = false;
    for u in &urls {
        tracing::info!("下载浏览器内核：{u}");
        match fetch(&http, u, &zip).await {
            Ok(()) => {
                ok = true;
                break;
            }
            Err(e) => {
                tracing::warn!("下载 {u} 失败：{e:#}");
                last = e;
            }
        }
    }
    if !ok {
        return Err(last.context("下载 Chrome 失败"));
    }
    let tmp = cache.join(format!("unpack-{ver}"));
    let _ = tokio::fs::remove_dir_all(&tmp).await;
    tokio::fs::create_dir_all(&tmp).await?;
    unzip(&zip, &tmp).await.context("解压 Chrome 失败")?;
    let _ = tokio::fs::remove_file(&zip).await;
    if !exe_in(&tmp, plat).is_file() {
        bail!("解压后没有找到浏览器程序");
    }
    let cur = cache.join("current");
    let _ = tokio::fs::remove_dir_all(&cur).await;
    tokio::fs::rename(&tmp, &cur).await?;
    let p = exe_in(&cur, plat);
    tracing::info!("浏览器内核已下载：{}", p.display());
    Ok(p)
}

async fn fetch(http: &reqwest::Client, url: &str, to: &Path) -> Result<()> {
    let r = http.get(url).send().await?.error_for_status()?;
    let part = to.with_extension("part");
    let mut f = tokio::fs::File::create(&part).await?;
    let mut s = r.bytes_stream();
    while let Some(b) = s.next().await {
        f.write_all(&b?).await?;
    }
    f.flush().await?;
    drop(f);
    tokio::fs::rename(&part, to).await?;
    Ok(())
}

/// 用系统自带工具解压（保留符号链接与可执行权限）。
async fn unzip(zip: &Path, to: &Path) -> Result<()> {
    let run = |prog: &str, args: Vec<String>| {
        let prog = prog.to_string();
        async move {
            let mut c = tokio::process::Command::new(&prog);
            c.args(&args).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::piped());
            #[cfg(windows)]
            {
                c.creation_flags(0x0800_0000);
            }
            let o = c.output().await.with_context(|| format!("运行 {prog} 失败"))?;
            if !o.status.success() {
                bail!("{prog}：{}", String::from_utf8_lossy(&o.stderr).trim());
            }
            Ok(())
        }
    };
    let (z, d) = (zip.display().to_string(), to.display().to_string());
    #[cfg(target_os = "macos")]
    {
        run("/usr/bin/ditto", vec!["-x".into(), "-k".into(), z, d]).await
    }
    #[cfg(windows)]
    {
        run("tar", vec!["-xf".into(), z, "-C".into(), d]).await
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if run("unzip", vec!["-q".into(), "-o".into(), z.clone(), "-d".into(), d.clone()]).await.is_ok() {
            return Ok(());
        }
        run("python3", vec!["-m".into(), "zipfile".into(), "-e".into(), z, d.clone()]).await?;
        // python 的 zipfile 不保留可执行权限
        let _ = run("chmod", vec!["-R".into(), "u+x".into(), d]).await;
        Ok(())
    }
}

/// 启动浏览器，返回进程与调试地址。已有同一配置目录的浏览器在跑（上次没关掉）就直接连它。
pub async fn launch(exe: &Path, profile: &Path, headed: bool) -> Result<(Option<tokio::process::Child>, String)> {
    tokio::fs::create_dir_all(profile).await?;
    let port_file = profile.join("DevToolsActivePort");
    if let Some(url) = read_port(&port_file) {
        if probe(&url).await {
            return Ok((None, url));
        }
    }
    let _ = std::fs::remove_file(&port_file);
    let mut c = tokio::process::Command::new(exe);
    c.arg("--remote-debugging-port=0")
        .arg(format!("--user-data-dir={}", profile.display()))
        .args(["--no-first-run", "--no-default-browser-check", "--disable-default-apps", "--disable-sync", "--hide-crash-restore-bubble", "--disable-popup-blocking", "--disable-features=Translate,MediaRouter,OptimizationHints", "--window-size=1280,860", "--lang=zh-CN"]);
    #[cfg(target_os = "macos")]
    c.arg("--use-mock-keychain");
    #[cfg(all(unix, not(target_os = "macos")))]
    c.arg("--password-store=basic");
    if crate::config::is_root() {
        c.arg("--no-sandbox");
    }
    if !headed {
        c.arg("--headless=new");
    }
    c.arg("about:blank");
    c.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).kill_on_drop(true);
    #[cfg(windows)]
    {
        c.creation_flags(0x0800_0000);
    }
    let mut child = c.spawn().with_context(|| format!("启动浏览器失败：{}", exe.display()))?;
    for _ in 0..150 {
        tokio::time::sleep(Duration::from_millis(200)).await;
        if let Some(url) = read_port(&port_file) {
            return Ok((Some(child), url));
        }
        if let Ok(Some(s)) = child.try_wait() {
            bail!("浏览器启动后马上退出了（{s}）。Linux 上可能缺少系统库，可以先安装 chromium");
        }
    }
    let _ = child.kill().await;
    bail!("浏览器启动超时")
}

fn read_port(f: &Path) -> Option<String> {
    let s = std::fs::read_to_string(f).ok()?;
    let mut l = s.lines();
    let port: u16 = l.next()?.trim().parse().ok()?;
    let path = l.next()?.trim().to_string();
    Some(format!("ws://127.0.0.1:{port}{path}"))
}

async fn probe(url: &str) -> bool {
    match super::cdp::Cdp::connect(url).await {
        Ok(c) => c.call(None, "Browser.getVersion", serde_json::json!({})).await.is_ok(),
        Err(_) => false,
    }
}
