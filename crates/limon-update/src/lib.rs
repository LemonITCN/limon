//! 自升级（docs/spec.md 10）：发布清单 `SHA256SUMS.txt` + 每个组件一份 Ed25519 签名；新版本同时查官网镜像与 GitHub（见 source）。

use anyhow::{anyhow, bail, Context, Result};
use futures::StreamExt;
use limon_proto::release::{parse_asset_name, version_newer, Component};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

pub const SERVER_PUB: &str = include_str!("../keys/server.pub");
pub const WORKER_PUB: &str = include_str!("../keys/worker.pub");
pub const CONTROL_PUB: &str = include_str!("../keys/control.pub");

pub fn public_key(c: Component) -> Vec<u8> {
    let s = match c {
        Component::Server => SERVER_PUB,
        Component::Worker => WORKER_PUB,
        Component::Control => CONTROL_PUB,
    };
    limon_crypto::unb64(s.trim()).expect("内置公钥")
}

pub mod source;
pub use source::{latest, Asset, Release, Sources, DEFAULT_PORTAL, PORTAL_ENV, PORTAL_PAGE};

async fn fetch_text(http: &reqwest::Client, url: &str) -> Result<String> {
    Ok(http.get(url).header("cache-control", "no-cache").timeout(Duration::from_secs(30)).send().await?.error_for_status()?.text().await?)
}

/// 连上并拿到响应头最多等这么久；之后每段数据之间最多等 STALL（网络卡死不会无限等）。
const RESPONSE_WAIT: Duration = Duration::from_secs(30);
const STALL: Duration = Duration::from_secs(30);

async fn sums_from(http: &reqwest::Client, sums_url: &str, sig_url: &str, comp: Component) -> Result<(String, String)> {
    let sums = fetch_text(http, sums_url).await?;
    let sig = fetch_text(http, sig_url).await?;
    limon_crypto::verify_release(&public_key(comp), sums.as_bytes(), &sig).map_err(|_| anyhow!("发布签名不对，拒绝升级"))?;
    Ok((sums, sig))
}

/// 下载并验证签名清单，返回（清单原文, 签名, 文件名 → SHA-256）。
/// 主地址（官网）下载失败或验签不过时，清单与签名一起改从备用地址（GitHub）取。
pub async fn verified_sums(http: &reqwest::Client, sums: &Asset, sig: &Asset, comp: Component) -> Result<(String, String, HashMap<String, String>)> {
    let (text, sig_text) = match sums_from(http, &sums.url, &sig.url, comp).await {
        Ok(x) => x,
        Err(e) => match (&sums.fallback, &sig.fallback) {
            (Some(fs), Some(fg)) => {
                tracing::info!("从 {} 取签名清单失败（{e:#}），改用备用地址", sums.url);
                sums_from(http, fs, fg, comp).await?
            }
            _ => return Err(e),
        },
    };
    let map = limon_crypto::parse_sums(&text).into_iter().map(|(h, n)| (n, h)).collect();
    Ok((text, sig_text, map))
}

pub fn sig_name(c: Component) -> String {
    format!("SHA256SUMS.txt.{}.sig", c.as_str())
}

/// 下载一个发布文件并核对 SHA-256；主地址失败（含校验不对）时改用备用地址从头重下。
pub async fn download_asset(http: &reqwest::Client, a: &Asset, dest: &Path, sha256: &str, progress: impl Fn(u64, u64)) -> Result<()> {
    match download(http, &a.url, dest, sha256, &[], &progress).await {
        Ok(()) => Ok(()),
        Err(e) => {
            let Some(f) = &a.fallback else { return Err(e) };
            tracing::info!("从 {} 下载 {} 失败（{e:#}），改用备用地址", a.url, a.name);
            // 别接着官网下了一半的内容续传
            let _ = tokio::fs::remove_file(dest.with_extension("part")).await;
            download(http, f, dest, sha256, &[], &progress).await.with_context(|| format!("下载 {} 失败", a.name))
        }
    }
}

/// 挑这个平台的安装文件。`kind` 为空表示单文件程序（tar.gz / zip），否则按后缀。
pub fn pick<'a>(names: impl Iterator<Item = &'a String>, comp: Component, version: &str, os: &str, arch: &str, ext: &[&str], variant: &str) -> Option<String> {
    let mut best: Option<String> = None;
    for n in names {
        let Some((c, v, o, a, e)) = parse_asset_name(n) else { continue };
        if c != comp || v != version || !ext.contains(&e.as_str()) {
            continue;
        }
        let o_ok = o == os || (!variant.is_empty() && o == format!("{os}{variant}"));
        let a_ok = a == arch || a == "universal" || a.is_empty();
        if o_ok && a_ok {
            if a == arch {
                return Some(n.clone());
            }
            best = Some(n.clone());
        }
    }
    best
}

/// 下载到文件并核对 SHA-256（断点续传：`<dest>.part`）。
pub async fn download(http: &reqwest::Client, url: &str, dest: &Path, sha256: &str, headers: &[(String, String)], progress: impl Fn(u64, u64)) -> Result<()> {
    use tokio::io::AsyncWriteExt;
    let part = dest.with_extension("part");
    let have = tokio::fs::metadata(&part).await.map(|m| m.len()).unwrap_or(0);
    let mut rb = http.get(url).timeout(Duration::from_secs(3600));
    for (k, v) in headers {
        rb = rb.header(k, v);
    }
    if have > 0 {
        rb = rb.header("range", format!("bytes={have}-"));
    }
    let resp = tokio::time::timeout(RESPONSE_WAIT, rb.send()).await.map_err(|_| anyhow!("连接 {} 超时", host_of(url)))??;
    let status = resp.status();
    if !status.is_success() {
        bail!("下载失败：{status}");
    }
    let resumed = status.as_u16() == 206;
    let total = resp.content_length().unwrap_or(0) + if resumed { have } else { 0 };
    let mut f = if resumed { tokio::fs::OpenOptions::new().append(true).open(&part).await? } else { tokio::fs::File::create(&part).await? };
    let mut done = if resumed { have } else { 0 };
    let mut stream = resp.bytes_stream();
    loop {
        let c = tokio::time::timeout(STALL, stream.next()).await.map_err(|_| anyhow!("从 {} 下载 {} 秒没有数据", host_of(url), STALL.as_secs()))?;
        let Some(c) = c else { break };
        let c = c?;
        f.write_all(&c).await?;
        done += c.len() as u64;
        progress(done, total);
    }
    f.flush().await?;
    drop(f);
    let data = tokio::fs::read(&part).await?;
    if limon_crypto::sha256_hex(&data) != sha256.to_lowercase() {
        let _ = tokio::fs::remove_file(&part).await;
        bail!("下载的文件校验不对");
    }
    tokio::fs::rename(&part, dest).await?;
    Ok(())
}

pub fn host_of(url: &str) -> String {
    url::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_else(|| url.to_string())
}

/// 解开 tar.gz / zip 到目录（macOS 的 zip 用 ditto，保留 App 包的符号链接与扩展属性）。
pub fn extract_all(archive: &Path, out_dir: &Path) -> Result<()> {
    std::fs::create_dir_all(out_dir)?;
    let name = archive.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let st = if name.ends_with(".tar.gz") {
        std::process::Command::new("tar").arg("-xzf").arg(archive).arg("-C").arg(out_dir).status()?
    } else if name.ends_with(".zip") {
        #[cfg(windows)]
        let st = std::process::Command::new("powershell")
            .args(["-NoProfile", "-Command", &format!("Expand-Archive -Force -LiteralPath '{}' -DestinationPath '{}'", archive.display(), out_dir.display())])
            .status()?;
        #[cfg(target_os = "macos")]
        let st = std::process::Command::new("ditto").arg("-x").arg("-k").arg(archive).arg(out_dir).status()?;
        #[cfg(all(unix, not(target_os = "macos")))]
        let st = std::process::Command::new("unzip").arg("-o").arg("-q").arg(archive).arg("-d").arg(out_dir).status()?;
        st
    } else {
        bail!("不认识的安装包格式：{name}");
    };
    anyhow::ensure!(st.success(), "解压失败");
    Ok(())
}

/// 在目录里（含子目录）找某个文件。
pub fn find_file(dir: &Path, file_name: &str) -> Option<PathBuf> {
    walk(dir).into_iter().find(|e| e.file_name().and_then(|n| n.to_str()) == Some(file_name))
}

/// 从 tar.gz / zip 里取出程序文件。
pub fn extract_binary(archive: &Path, bin_name: &str, out_dir: &Path) -> Result<PathBuf> {
    std::fs::create_dir_all(out_dir)?;
    let name = archive.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let target = out_dir.join(bin_name);
    if name.ends_with(".tar.gz") || name.ends_with(".zip") {
        extract_all(archive, out_dir)?;
    } else {
        std::fs::copy(archive, &target)?;
    }
    // 程序可能在子目录里
    if target.exists() {
        return Ok(target);
    }
    find_file(out_dir, bin_name).ok_or_else(|| anyhow!("安装包里没有 {bin_name}"))
}

fn walk(d: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(rd) = std::fs::read_dir(d) {
        for e in rd.flatten() {
            let p = e.path();
            if p.is_dir() {
                out.extend(walk(&p));
            } else {
                out.push(p);
            }
        }
    }
    out
}

/// 用新程序替换正在运行的程序（Windows 先把旧的改名）。
pub fn replace_exe(new: &Path, target: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(new, std::fs::Permissions::from_mode(0o755))?;
        let tmp = target.with_extension("new");
        std::fs::copy(new, &tmp)?;
        std::fs::rename(&tmp, target)?;
    }
    #[cfg(windows)]
    {
        let old = target.with_extension("old");
        let _ = std::fs::remove_file(&old);
        if target.exists() {
            std::fs::rename(target, &old)?;
        }
        if let Err(e) = std::fs::copy(new, target) {
            let _ = std::fs::rename(&old, target);
            return Err(e.into());
        }
    }
    Ok(())
}

/// 试跑新程序的 `version`，确认它能启动且版本对。
pub fn try_run_version(bin: &Path, expect: &str) -> Result<()> {
    let out = std::process::Command::new(bin).arg("version").output().context("新程序启动失败")?;
    let s = String::from_utf8_lossy(&out.stdout);
    anyhow::ensure!(out.status.success() && s.contains(expect), "新程序版本不对：{}", s.trim());
    Ok(())
}

/// 有更新时返回新版本号。
pub fn newer(latest: &str) -> bool {
    version_newer(latest, limon_proto::version())
}
