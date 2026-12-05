//! 自升级（docs/spec.md 10）：发布清单 `SHA256SUMS.txt` + 每个组件一份 Ed25519 签名。

use anyhow::{anyhow, bail, Context, Result};
use futures::StreamExt;
use limon_proto::release::{parse_asset_name, version_newer, Component};
use serde::{Deserialize, Serialize};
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

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Asset {
    pub name: String,
    pub url: String,
    pub size: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Release {
    pub version: String,
    pub notes: String,
    pub assets: Vec<Asset>,
}

impl Release {
    pub fn asset(&self, name: &str) -> Option<&Asset> {
        self.assets.iter().find(|a| a.name == name)
    }
}

/// GitHub 最新发布。
pub async fn github_latest(http: &reqwest::Client, repo: &str) -> Result<Release> {
    let v: serde_json::Value = http
        .get(format!("https://api.github.com/repos/{repo}/releases/latest"))
        .header("accept", "application/vnd.github+json")
        .header("user-agent", format!("Limon/{}", limon_proto::version()))
        .timeout(Duration::from_secs(30))
        .send()
        .await?
        .error_for_status()
        .context("查 GitHub 发布失败")?
        .json()
        .await?;
    let tag = v.get("tag_name").and_then(|x| x.as_str()).ok_or_else(|| anyhow!("发布没有版本号"))?;
    let assets = v
        .get("assets")
        .and_then(|x| x.as_array())
        .cloned()
        .unwrap_or_default()
        .iter()
        .filter_map(|a| Some(Asset { name: a.get("name")?.as_str()?.to_string(), url: a.get("browser_download_url")?.as_str()?.to_string(), size: a.get("size").and_then(|x| x.as_i64()).unwrap_or(0) }))
        .collect();
    Ok(Release { version: tag.trim_start_matches('v').to_string(), notes: v.get("body").and_then(|x| x.as_str()).unwrap_or("").to_string(), assets })
}

/// 下载并验证签名清单，返回 文件名 → SHA-256。
pub async fn verified_sums(http: &reqwest::Client, sums_url: &str, sig_url: &str, comp: Component) -> Result<(String, String, HashMap<String, String>)> {
    let sums = http.get(sums_url).timeout(Duration::from_secs(60)).send().await?.error_for_status()?.text().await?;
    let sig = http.get(sig_url).timeout(Duration::from_secs(60)).send().await?.error_for_status()?.text().await?;
    limon_crypto::verify_release(&public_key(comp), sums.as_bytes(), &sig).map_err(|_| anyhow!("发布签名不对，拒绝升级"))?;
    let map = limon_crypto::parse_sums(&sums).into_iter().map(|(h, n)| (n, h)).collect();
    Ok((sums, sig, map))
}

pub fn sig_name(c: Component) -> String {
    format!("SHA256SUMS.txt.{}.sig", c.as_str())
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
    let resp = rb.send().await?;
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
        let c = tokio::time::timeout(Duration::from_secs(60), stream.next()).await.map_err(|_| anyhow!("下载 60 秒没有数据"))?;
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

/// 从 tar.gz / zip 里取出程序文件。
pub fn extract_binary(archive: &Path, bin_name: &str, out_dir: &Path) -> Result<PathBuf> {
    std::fs::create_dir_all(out_dir)?;
    let name = archive.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let target = out_dir.join(bin_name);
    if name.ends_with(".tar.gz") {
        let st = std::process::Command::new("tar").arg("-xzf").arg(archive).arg("-C").arg(out_dir).status()?;
        anyhow::ensure!(st.success(), "解压失败");
    } else if name.ends_with(".zip") {
        #[cfg(windows)]
        let st = std::process::Command::new("powershell")
            .args(["-NoProfile", "-Command", &format!("Expand-Archive -Force -LiteralPath '{}' -DestinationPath '{}'", archive.display(), out_dir.display())])
            .status()?;
        #[cfg(not(windows))]
        let st = std::process::Command::new("unzip").arg("-o").arg("-q").arg(archive).arg("-d").arg(out_dir).status()?;
        anyhow::ensure!(st.success(), "解压失败");
    } else {
        std::fs::copy(archive, &target)?;
    }
    // 程序可能在子目录里
    if target.exists() {
        return Ok(target);
    }
    for e in walk(out_dir) {
        if e.file_name().and_then(|n| n.to_str()) == Some(bin_name) {
            return Ok(e);
        }
    }
    bail!("安装包里没有 {bin_name}")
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
