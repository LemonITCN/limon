//! worker 自升级（docs/spec.md 10）：经服务器镜像取新版本，验 worker 发布签名，试跑后替换并重启。
//! 装在桌面应用里（macOS .app、Windows 带界面的目录）或由包管理器装的（/usr/bin），由桌面应用 / 包管理器负责升级。

use crate::conn::Shared;
use anyhow::{anyhow, bail, Result};
use limon_net::ServerAddr;
use limon_proto::release::Component;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

pub fn managed_elsewhere() -> bool {
    let Ok(exe) = std::env::current_exe() else { return true };
    let s = exe.display().to_string();
    if s.contains(".app/Contents/") || s.starts_with("/usr/bin/") {
        return true;
    }
    exe.parent().map(|d| d.join("LimonWorker.exe").exists() || d.join("limon-worker-gui").exists()).unwrap_or(false)
}

pub async fn run(sh: Arc<Shared>) {
    tokio::time::sleep(Duration::from_secs(600)).await;
    loop {
        let auto = sh.config().map(|c| c.auto_update).unwrap_or(false);
        if auto && std::env::var("LIMON_SUPERVISED").is_ok() {
            match check_and_apply(&sh).await {
                Ok(Some(v)) => {
                    tracing::info!("已升级到 {v}，重启");
                    restart();
                }
                Ok(None) => {}
                Err(e) => tracing::info!("自动升级失败：{e:#}"),
            }
        }
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(3600)) => {}
            _ = sh.update_now.notified() => {
                match check_and_apply(&sh).await {
                    Ok(Some(v)) => { tracing::info!("已升级到 {v}，重启"); restart(); }
                    Ok(None) => tracing::info!("已是最新版本"),
                    Err(e) => tracing::warn!("升级失败：{e:#}"),
                }
            }
        }
    }
}

/// 退出让服务管理器重启（launchd / systemd 会拉起；Windows 计划任务不会，先起新进程）。
fn restart() {
    #[cfg(windows)]
    {
        if let Ok(exe) = std::env::current_exe() {
            let _ = std::process::Command::new(exe).arg("run").spawn();
        }
    }
    std::process::exit(75);
}

pub fn auth_header(sh: &Shared) -> Result<(String, String)> {
    let c = sh.config().ok_or_else(|| anyhow!("还没有加入服务器"))?;
    let key = limon_crypto::SignKey::from_b64(&c.sign_key)?;
    let ts = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as i64;
    let sig = key.sign(&limon_proto::worker::http_auth_message(&c.worker_id, ts));
    Ok(("x-limon-worker".into(), format!("{}.{ts}.{}", c.worker_id, limon_crypto::b64url(&sig))))
}

/// 有新版本就装上，返回新版本号。
pub async fn check_and_apply(sh: &Shared) -> Result<Option<String>> {
    if managed_elsewhere() {
        bail!("这份 worker 由桌面应用或包管理器管理，请用它们升级");
    }
    let c = sh.config().ok_or_else(|| anyhow!("还没有加入服务器"))?;
    let addr = ServerAddr::parse(&c.server)?;
    let http = addr.http_client(Some(Duration::from_secs(3600)))?;
    let base = addr.base_url();
    let hdr = auth_header(sh)?;
    let latest: limon_proto::api::UpdateLatest = http.get(format!("{base}/api/update/latest?component=worker")).header(&hdr.0, &hdr.1).send().await?.error_for_status()?.json().await?;
    let Some(version) = latest.version else { return Ok(None) };
    if !limon_update::newer(&version) {
        return Ok(None);
    }
    // 验签名清单（经服务器转来，但签名私钥不在服务器上）
    let sums = http.get(format!("{base}{}", latest.sums_url)).header(&hdr.0, &hdr.1).send().await?.error_for_status()?.text().await?;
    let sig = http.get(format!("{base}{}", latest.sig_url)).header(&hdr.0, &hdr.1).send().await?.error_for_status()?.text().await?;
    limon_crypto::verify_release(&limon_update::public_key(Component::Worker), sums.as_bytes(), &sig).map_err(|_| anyhow!("发布签名不对，拒绝升级"))?;
    let map: std::collections::HashMap<String, String> = limon_crypto::parse_sums(&sums).into_iter().map(|(h, n)| (n, h)).collect();
    let os = limon_proto::release::current_os();
    let arch = limon_proto::release::current_arch();
    let ext: &[&str] = if cfg!(windows) { &["zip"] } else { &["tar.gz"] };
    let variant = if cfg!(feature = "gui") { "" } else { "_headless" };
    let name = limon_update::pick(map.keys(), Component::Worker, &version, os, arch, ext, variant).ok_or_else(|| anyhow!("没有 {os} {arch} 的 worker 安装包"))?;
    let file = latest.files.iter().find(|f| f.name == name).ok_or_else(|| anyhow!("服务器没有镜像 {name}"))?;
    let tmp: PathBuf = sh.dir.join("update").join(&version);
    tokio::fs::create_dir_all(&tmp).await?;
    let archive = tmp.join(&name);
    limon_update::download(&http, &format!("{base}{}", file.url), &archive, &map[&name], &[hdr.clone()], |_, _| {}).await?;
    let bin = if cfg!(windows) { "limon-worker.exe" } else { "limon-worker" };
    let new = limon_update::extract_binary(&archive, bin, &tmp.join("x"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&new, std::fs::Permissions::from_mode(0o755))?;
    }
    limon_update::try_run_version(&new, &version)?;
    limon_update::replace_exe(&new, &std::env::current_exe()?)?;
    let _ = tokio::fs::remove_dir_all(&tmp).await;
    Ok(Some(version))
}
