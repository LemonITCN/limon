//! worker 自升级（docs/spec.md 10、docs/worker-update.md）：经服务器镜像取新版本，验 worker 发布签名，先下载好，
//! 空闲（没有正在执行的工具调用、超过 1 分钟没有新调用）时自动换上并重启；正在工作时等空闲，或由用户 / 管理员点「立即升级」。
//!
//! 按安装形式分四种：
//! - 命令行（单个 limon-worker）：换程序文件。
//! - macOS 有头版（Limon Worker.app）：整包替换 .app，有界面在运行就关掉重开。
//! - Windows 有头版（LimonWorker.exe 同目录）：把目录里的文件逐个换掉（运行中的文件先改名），界面在运行就关掉重开。
//! - Linux 有头版（deb，/usr/bin）：只下载验签，由界面用 pkexec 弹系统密码框安装（服务里弹不出密码框）。
//!
//! 其他由包管理器装的（/usr/bin 里没有界面程序）不自己升级。

use crate::conn::Shared;
use anyhow::{anyhow, bail, Context, Result};
use limon_net::ServerAddr;
use limon_proto::release::Component;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// 空闲多久后自动换上新版本。
pub const IDLE_BEFORE_INSTALL: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Kind {
    Cli,
    /// .app 包的路径
    MacApp(PathBuf),
    /// 程序目录
    WinApp(PathBuf),
    LinuxDeb,
    Managed,
}

impl Kind {
    pub fn as_str(&self) -> &'static str {
        match self {
            Kind::Cli => "cli",
            Kind::MacApp(_) => "macos_app",
            Kind::WinApp(_) => "windows_app",
            Kind::LinuxDeb => "linux_deb",
            Kind::Managed => "managed",
        }
    }
}

pub fn kind() -> Kind {
    let Ok(exe) = std::env::current_exe() else { return Kind::Managed };
    let exe = exe.canonicalize().unwrap_or(exe);
    kind_of(&exe, |p| p.exists())
}

fn kind_of(exe: &Path, exists: impl Fn(&Path) -> bool) -> Kind {
    if let Some(app) = exe.ancestors().find(|a| a.extension().map(|e| e == "app").unwrap_or(false)) {
        if exe.display().to_string().contains(".app/Contents/") {
            return Kind::MacApp(app.to_path_buf());
        }
    }
    let dir = exe.parent().map(Path::to_path_buf).unwrap_or_default();
    if exists(&dir.join("LimonWorker.exe")) {
        return Kind::WinApp(dir);
    }
    let s = exe.display().to_string();
    if s.starts_with("/usr/bin/") {
        return if exists(Path::new("/usr/bin/limon-worker-gui")) { Kind::LinuxDeb } else { Kind::Managed };
    }
    if exists(&dir.join("limon-worker-gui")) {
        return Kind::Managed;
    }
    Kind::Cli
}

pub fn managed_elsewhere() -> bool {
    kind() == Kind::Managed
}

/// 升级状态（本机控制接口 /status 的 update 字段，界面据此显示「有新版本」与「立即升级」）。
#[derive(Debug, Clone, Default, Serialize)]
pub struct UpdateStatus {
    /// ""（没有新版本）/ checking / downloading / ready（已下载好，等空闲或用户点）/ installing / failed
    pub state: String,
    /// 找到的新版本
    pub latest: Option<String>,
    pub notes: String,
    pub error: String,
    /// cli / macos_app / windows_app / linux_deb / managed
    pub kind: String,
    /// Linux 有头版：下载好的 deb（界面用 pkexec 装）
    pub package: String,
    /// Linux 有头版：用户或管理员要求立即升级（界面看到后马上装）
    pub install_requested: bool,
    /// 上次检查时间（毫秒）
    pub checked_at: i64,
    /// 正在下载的文件与进度（字节；命令行 self-update 显示进度条）
    pub file: String,
    /// 从哪下载：server（服务器镜像）/ portal（官网，失败自动换 GitHub）
    pub source: String,
    pub done: u64,
    pub total: u64,
}

/// 准备好的新版本。
#[derive(Clone)]
struct Staged {
    version: String,
    /// 命令行：新程序；macOS：新的 .app；Windows：新程序目录；Linux：deb
    path: PathBuf,
}

/// 升级完成后写给界面的记号（界面启动时读到就发系统通知「已升级到 x」，然后删掉）。
pub fn done_marker(dir: &Path) -> PathBuf {
    dir.join("update-done.json")
}

fn set(sh: &Shared, f: impl FnOnce(&mut UpdateStatus)) {
    f(&mut sh.update.lock());
}

fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// 没有正在执行的工具调用的时长（有正在执行的返回 None）。
pub fn idle_for(sh: &Shared) -> Option<Duration> {
    if !sh.running.lock().is_empty() {
        return None;
    }
    Some(sh.last_busy.lock().elapsed())
}

pub async fn run(sh: Arc<Shared>) {
    let k = kind();
    set(&sh, |u| u.kind = k.as_str().into());
    cleanup_old(&k);
    let supervised = std::env::var("LIMON_SUPERVISED").is_ok();
    let mut next_check = Instant::now() + Duration::from_secs(600);
    let mut staged: Option<Staged> = None;
    loop {
        // manual：0 定时，1 只检查（界面「检查更新」），2 立即升级（界面「立即升级」、管理员后台）
        let manual = tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(15)) => 0,
            _ = sh.check_now.notified() => 1,
            _ = sh.update_now.notified() => 2,
        };
        let auto = sh.config().map(|c| c.auto_update).unwrap_or(false) && supervised;
        if manual > 0 || (Instant::now() >= next_check && supervised) {
            next_check = Instant::now() + Duration::from_secs(3600);
            match prepare(&sh, &k, staged.as_ref()).await {
                Ok(s) => staged = s,
                Err(e) => {
                    tracing::info!("检查更新失败：{e:#}");
                    set(&sh, |u| {
                        u.state = "failed".into();
                        u.error = format!("{e:#}");
                    });
                }
            }
        }
        let Some(s) = staged.clone() else { continue };
        let idle = idle_for(&sh).map(|d| d >= IDLE_BEFORE_INSTALL).unwrap_or(false);
        if manual == 2 || (auto && idle) {
            if k == Kind::LinuxDeb {
                // 服务里弹不出密码框：交给界面装
                if manual == 2 {
                    set(&sh, |u| u.install_requested = true);
                }
                continue;
            }
            set(&sh, |u| u.state = "installing".into());
            tracing::info!("开始升级到 {}", s.version);
            match install(&sh, &k, &s) {
                Ok(()) => {
                    tracing::info!("已升级到 {}，重启", s.version);
                    restart(&k);
                }
                Err(e) => {
                    tracing::warn!("升级失败：{e:#}");
                    staged = None;
                    set(&sh, |u| {
                        u.state = "failed".into();
                        u.error = format!("{e:#}");
                    });
                }
            }
        }
    }
}

/// 服务器镜像里查到的版本。
struct FromServer {
    http: reqwest::Client,
    base: String,
    hdr: (String, String),
    latest: limon_proto::api::UpdateLatest,
}

/// 官网、GitHub 的公开发布地址（和 limon-server 默认一样；LIMON_UPDATE_PORTAL 可改官网地址或设 off 不查官网）。
fn public_sources() -> limon_update::Sources {
    limon_update::Sources::new("LemonITCN/limon", limon_update::DEFAULT_PORTAL)
}

/// 从签名清单里挑这台电脑这种安装形式要的文件。
fn pick_name(k: &Kind, map: &std::collections::HashMap<String, String>, version: &str) -> Result<String> {
    let os = limon_proto::release::current_os();
    let arch = limon_proto::release::current_arch();
    match k {
        Kind::Cli => {
            let ext: &[&str] = if cfg!(windows) { &["zip"] } else { &["tar.gz"] };
            let variant = if cfg!(feature = "gui") { "" } else { "_headless" };
            limon_update::pick(map.keys(), Component::Worker, version, os, arch, ext, variant)
        }
        _ => {
            let (want_os, ext) = match k {
                Kind::MacApp(_) => ("macos", "zip"),
                Kind::WinApp(_) => ("windows", "zip"),
                _ => ("linux", "deb"),
            };
            map.keys()
                .find(|n| {
                    limon_proto::release::parse_worker_app_name(n)
                        .map(|(v, o, a, e)| v == version && o == want_os && e == ext && (a.is_empty() || a == arch || a == "universal"))
                        .unwrap_or(false)
                })
                .cloned()
        }
    }
    .ok_or_else(|| anyhow!("发布里没有这台电脑（{os} {arch}）的 Limon Worker 安装包"))
}

/// 经服务器镜像下载（服务器转来的签名清单同样要验 worker 发布签名，私钥不在服务器上）。
async fn download_via_server(sh: &Shared, k: &Kind, s: &FromServer, version: &str, archive_dir: &Path) -> Result<PathBuf> {
    let (http, base, hdr, latest) = (&s.http, &s.base, &s.hdr, &s.latest);
    let sums = http.get(format!("{base}{}", latest.sums_url)).header(&hdr.0, &hdr.1).send().await?.error_for_status()?.text().await?;
    let sig = http.get(format!("{base}{}", latest.sig_url)).header(&hdr.0, &hdr.1).send().await?.error_for_status()?.text().await?;
    limon_crypto::verify_release(&limon_update::public_key(Component::Worker), sums.as_bytes(), &sig).map_err(|_| anyhow!("发布签名不对，拒绝升级"))?;
    let map: std::collections::HashMap<String, String> = limon_crypto::parse_sums(&sums).into_iter().map(|(h, n)| (n, h)).collect();
    let name = pick_name(k, &map, version)?;
    let file = latest.files.iter().find(|f| f.name == name).ok_or_else(|| {
        if name.starts_with("Limon-Worker-App-") {
            anyhow!("服务器没有镜像有头版安装包 {name}（服务器需要升级到支持有头版升级的版本）")
        } else {
            anyhow!("服务器没有镜像 {name}")
        }
    })?;
    let archive = archive_dir.join(&name);
    if !archive.exists() {
        set(sh, |u| {
            u.file = name.clone();
            u.source = "server".into();
        });
        limon_update::download(http, &format!("{base}{}", file.url), &archive, &map[&name], &[hdr.clone()], |done, total| {
            set(sh, |u| {
                u.done = done;
                u.total = total;
            })
        })
        .await?;
    }
    Ok(archive)
}

/// 从官网下载（官网文件失败时自动换 GitHub 同一标签下的同名文件）。
async fn download_public(sh: &Shared, k: &Kind, http: &reqwest::Client, rel: &limon_update::Release, archive_dir: &Path) -> Result<PathBuf> {
    let sums = rel.asset("SHA256SUMS.txt").ok_or_else(|| anyhow!("发布里没有 SHA256SUMS.txt"))?;
    let sig = rel.asset(&limon_update::sig_name(Component::Worker)).ok_or_else(|| anyhow!("发布里没有 worker 签名"))?;
    let (_, _, map) = limon_update::verified_sums(http, sums, sig, Component::Worker).await?;
    let name = pick_name(k, &map, &rel.version)?;
    let asset = rel.asset(&name).ok_or_else(|| anyhow!("发布里缺少 {name}"))?;
    let archive = archive_dir.join(&name);
    if !archive.exists() {
        set(sh, |u| {
            u.file = name.clone();
            u.source = "portal".into();
        });
        limon_update::download_asset(http, asset, &archive, &map[&name], |done, total| {
            set(sh, |u| {
                u.done = done;
                u.total = total;
            })
        })
        .await?;
    }
    Ok(archive)
}

/// 查新版本，有就下载验签放好；已经准备好同一版本就不重复下。
///
/// 服务器镜像、官网、GitHub 三处都查，取最新的版本；同一版本多处都有时按服务器 → 官网 → GitHub 的顺序下载，
/// 前一处下载失败换下一处（docs/worker-update.md）。服务器连不上外网时只靠它的镜像也能升级。
async fn prepare(sh: &Shared, k: &Kind, have: Option<&Staged>) -> Result<Option<Staged>> {
    if *k == Kind::Managed {
        bail!("这份 worker 由包管理器管理，请用它升级");
    }
    set(sh, |u| {
        u.state = "checking".into();
        u.error.clear();
    });
    let from_server = async {
        let c = sh.config().ok_or_else(|| anyhow!("还没有加入服务器"))?;
        let addr = ServerAddr::parse(&c.server)?;
        let http = addr.http_client(Some(Duration::from_secs(3600)))?;
        let base = addr.base_url();
        let hdr = auth_header(sh)?;
        let latest: limon_proto::api::UpdateLatest = http.get(format!("{base}/api/update/latest?component=worker")).header(&hdr.0, &hdr.1).timeout(Duration::from_secs(30)).send().await?.error_for_status()?.json().await?;
        anyhow::Ok(FromServer { http, base, hdr, latest })
    };
    let pub_http = reqwest::Client::builder().user_agent(format!("Limon/{}", limon_proto::version())).connect_timeout(Duration::from_secs(15)).build()?;
    let srcs = public_sources();
    let from_public = limon_update::latest(&pub_http, &srcs);
    let (srv, public) = tokio::join!(from_server, from_public);
    set(sh, |u| u.checked_at = now_ms());
    if let Err(e) = &srv {
        tracing::info!("经服务器查新版本失败：{e:#}");
    }
    if let Err(e) = &public {
        tracing::info!("查官网与 GitHub 失败：{e:#}");
    }
    let srv_v = srv.as_ref().ok().and_then(|s| s.latest.version.clone());
    let pub_rel = public.as_ref().ok().cloned().flatten();
    let pub_v = pub_rel.as_ref().map(|r| r.version.clone());
    if let (Err(e1), Err(e2)) = (&srv, &public) {
        bail!("查不到新版本：服务器（{e1:#}），官网与 GitHub（{e2:#}）");
    }
    // 取最新的；一样新时服务器优先
    let version = match (&srv_v, &pub_v) {
        (Some(a), Some(b)) if limon_proto::release::version_newer(b, a) => b.clone(),
        (Some(a), _) => a.clone(),
        (None, Some(b)) => b.clone(),
        (None, None) => String::new(),
    };
    if version.is_empty() || !limon_update::newer(&version) {
        set(sh, |u| {
            u.state.clear();
            u.latest = None;
        });
        return Ok(None);
    }
    if let Some(s) = have.filter(|s| s.version == version && s.path.exists()) {
        set(sh, |u| u.state = "ready".into());
        return Ok(Some(s.clone()));
    }
    let notes = match (&srv, &pub_rel) {
        (Ok(s), _) if srv_v.as_deref() == Some(version.as_str()) => s.latest.notes.clone(),
        (_, Some(r)) => r.notes.clone(),
        _ => String::new(),
    };
    set(sh, |u| {
        u.state = "downloading".into();
        u.latest = Some(version.clone());
        u.notes = notes;
        u.install_requested = false;
        u.file.clear();
        u.source.clear();
        u.done = 0;
        u.total = 0;
    });
    let tmp: PathBuf = sh.dir.join("update").join(&version);
    // 换版本时清掉别的版本的下载
    if let Ok(rd) = std::fs::read_dir(sh.dir.join("update")) {
        for e in rd.flatten() {
            if e.file_name().to_string_lossy() != version.as_str() {
                let _ = std::fs::remove_dir_all(e.path());
            }
        }
    }
    let x = tmp.join("x");
    let _ = std::fs::remove_dir_all(&x);
    tokio::fs::create_dir_all(&tmp).await?;
    // 服务器有这一版就先从服务器下，失败再走官网（官网再失败自动换 GitHub）
    let mut archive: Option<PathBuf> = None;
    let mut errs: Vec<String> = Vec::new();
    if let Ok(s) = &srv {
        if srv_v.as_deref() == Some(version.as_str()) {
            match download_via_server(sh, k, s, &version, &tmp).await {
                Ok(a) => archive = Some(a),
                Err(e) => {
                    tracing::info!("经服务器下载 {version} 失败，改从官网下：{e:#}");
                    errs.push(format!("服务器：{e:#}"));
                }
            }
        }
    }
    if archive.is_none() {
        match pub_rel.as_ref().filter(|r| r.version == version) {
            Some(r) => match download_public(sh, k, &pub_http, r, &tmp).await {
                Ok(a) => archive = Some(a),
                Err(e) => errs.push(format!("官网与 GitHub：{e:#}")),
            },
            None => errs.push("官网与 GitHub 上没有这一版".into()),
        }
    }
    let archive = archive.ok_or_else(|| anyhow!("下载 {version} 失败：{}", errs.join("；")))?;
    let bin = if cfg!(windows) { "limon-worker.exe" } else { "limon-worker" };
    let path = match k {
        Kind::Cli => {
            let new = limon_update::extract_binary(&archive, bin, &x)?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&new, std::fs::Permissions::from_mode(0o755))?;
            }
            limon_update::try_run_version(&new, &version)?;
            new
        }
        Kind::MacApp(_) => {
            limon_update::extract_all(&archive, &x)?;
            let app = std::fs::read_dir(&x)?.flatten().map(|e| e.path()).find(|p| p.extension().map(|e| e == "app").unwrap_or(false)).ok_or_else(|| anyhow!("安装包里没有 .app"))?;
            limon_update::try_run_version(&limon_update::find_file(&app, bin).ok_or_else(|| anyhow!("安装包里没有 {bin}"))?, &version)?;
            app
        }
        Kind::WinApp(_) => {
            limon_update::extract_all(&archive, &x)?;
            let gui = limon_update::find_file(&x, "LimonWorker.exe").ok_or_else(|| anyhow!("安装包里没有 LimonWorker.exe"))?;
            let d = gui.parent().unwrap_or(&x).to_path_buf();
            limon_update::try_run_version(&d.join(bin), &version)?;
            d
        }
        _ => archive.clone(),
    };
    tracing::info!("新版本 {version} 已下载并验签");
    set(sh, |u| {
        u.state = "ready".into();
        if *k == Kind::LinuxDeb {
            u.package = path.display().to_string();
        }
    });
    Ok(Some(Staged { version, path }))
}

fn write_marker(sh: &Shared, to: &str) {
    let v = serde_json::json!({"from": limon_proto::version(), "to": to, "at": now_ms()});
    let _ = std::fs::write(done_marker(&sh.dir), v.to_string());
}

fn install(sh: &Shared, k: &Kind, s: &Staged) -> Result<()> {
    match k {
        Kind::Cli => limon_update::replace_exe(&s.path, &std::env::current_exe()?),
        Kind::MacApp(app) => {
            install_mac_app(&s.path, app)?;
            write_marker(sh, &s.version);
            reopen_gui(k);
            Ok(())
        }
        Kind::WinApp(dir) => {
            let gui_running = close_gui(k);
            if let Err(e) = replace_tree(&s.path, dir) {
                if gui_running {
                    reopen_gui(k);
                }
                return Err(e);
            }
            write_marker(sh, &s.version);
            if gui_running {
                reopen_gui(k);
            }
            Ok(())
        }
        _ => bail!("这种安装方式不能自己升级"),
    }
    .map(|_| {
        let _ = std::fs::remove_dir_all(sh.dir.join("update"));
    })
}

/// 整包替换 .app：先复制到同目录的临时名，再两次改名（同一卷上是原子的），失败时换回旧的。
fn install_mac_app(new: &Path, app: &Path) -> Result<()> {
    let parent = app.parent().ok_or_else(|| anyhow!("找不到 App 所在目录"))?;
    let name = app.file_name().and_then(|n| n.to_str()).unwrap_or("Limon Worker.app");
    let tmp_new = parent.join(format!(".{name}.new"));
    let tmp_old = parent.join(format!(".{name}.old"));
    let _ = std::fs::remove_dir_all(&tmp_new);
    let _ = std::fs::remove_dir_all(&tmp_old);
    let st = std::process::Command::new("ditto").arg(new).arg(&tmp_new).status().context("复制新版本失败")?;
    if !st.success() {
        let _ = std::fs::remove_dir_all(&tmp_new);
        bail!("没有权限写入 {}，请从官网下载新版覆盖", parent.display());
    }
    std::fs::rename(app, &tmp_old).with_context(|| format!("没有权限替换 {}", app.display()))?;
    if let Err(e) = std::fs::rename(&tmp_new, app) {
        let _ = std::fs::rename(&tmp_old, app);
        let _ = std::fs::remove_dir_all(&tmp_new);
        return Err(e).context("替换 App 失败");
    }
    let _ = std::fs::remove_dir_all(&tmp_old);
    Ok(())
}

/// Windows：把新目录里的文件逐个复制过去；目标已存在的先改名为 *.old（运行中的程序和库可以改名不能覆盖），下次启动时清掉。
#[cfg_attr(not(windows), allow(dead_code))]
fn replace_tree(from: &Path, to: &Path) -> Result<()> {
    let probe = to.join(".limon-write-test");
    std::fs::write(&probe, b"").map_err(|_| anyhow!("程序目录 {} 没有写权限（装在 Program Files 等位置时），请从官网下载新版覆盖", to.display()))?;
    let _ = std::fs::remove_file(&probe);
    let mut done: Vec<(PathBuf, Option<PathBuf>)> = Vec::new();
    let r = (|| -> Result<()> {
        for f in files_under(from) {
            let rel = f.strip_prefix(from)?;
            let dest = to.join(rel);
            if let Some(d) = dest.parent() {
                std::fs::create_dir_all(d)?;
            }
            let mut old = None;
            if dest.exists() {
                let o = old_name(&dest);
                std::fs::rename(&dest, &o).with_context(|| format!("替换 {} 失败", dest.display()))?;
                old = Some(o);
            }
            done.push((dest.clone(), old));
            std::fs::copy(&f, &dest).with_context(|| format!("写入 {} 失败", dest.display()))?;
        }
        Ok(())
    })();
    if r.is_err() {
        // 换回旧文件
        for (dest, old) in done.into_iter().rev() {
            let _ = std::fs::remove_file(&dest);
            if let Some(o) = old {
                let _ = std::fs::rename(&o, &dest);
            }
        }
    }
    r
}

fn old_name(p: &Path) -> PathBuf {
    let base = format!("{}.old", p.display());
    if !Path::new(&base).exists() || std::fs::remove_file(&base).is_ok() {
        return PathBuf::from(base);
    }
    PathBuf::from(format!("{base}-{}", now_ms()))
}

fn files_under(d: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(rd) = std::fs::read_dir(d) {
        for e in rd.flatten() {
            let p = e.path();
            if p.is_dir() {
                out.extend(files_under(&p));
            } else {
                out.push(p);
            }
        }
    }
    out
}

/// 启动时清掉上次升级留下的旧文件。
fn cleanup_old(k: &Kind) {
    match k {
        Kind::WinApp(dir) => {
            for f in files_under(dir) {
                let n = f.file_name().and_then(|n| n.to_str()).unwrap_or("");
                if n.ends_with(".old") || n.contains(".old-") {
                    let _ = std::fs::remove_file(&f);
                }
            }
        }
        Kind::MacApp(app) => {
            if let (Some(parent), Some(name)) = (app.parent(), app.file_name().and_then(|n| n.to_str())) {
                let _ = std::fs::remove_dir_all(parent.join(format!(".{name}.old")));
                let _ = std::fs::remove_dir_all(parent.join(format!(".{name}.new")));
            }
        }
        _ => {}
    }
}

/// 关掉正在运行的界面，返回之前是否在运行。
fn close_gui(k: &Kind) -> bool {
    match k {
        Kind::WinApp(_) => {
            let running = std::process::Command::new("tasklist")
                .args(["/FI", "IMAGENAME eq LimonWorker.exe", "/NH"])
                .output()
                .map(|o| String::from_utf8_lossy(&o.stdout).to_ascii_lowercase().contains("limonworker.exe"))
                .unwrap_or(false);
            if running {
                let _ = std::process::Command::new("taskkill").args(["/F", "/IM", "LimonWorker.exe"]).output();
                std::thread::sleep(Duration::from_millis(800));
            }
            running
        }
        Kind::MacApp(app) => {
            let pat = app.join("Contents/MacOS/LimonWorker").display().to_string();
            let running = std::process::Command::new("pgrep").args(["-f", &pat]).output().map(|o| o.status.success()).unwrap_or(false);
            if running {
                let _ = std::process::Command::new("pkill").args(["-f", &pat]).status();
                std::thread::sleep(Duration::from_millis(800));
            }
            running
        }
        _ => false,
    }
}

/// 界面在运行就关掉、换好后在后台重新打开（不弹窗口，由界面发「已升级」通知）。
fn reopen_gui(k: &Kind) {
    match k {
        Kind::MacApp(app) => {
            // 替换前界面的程序文件已经被换走，按路径找旧进程
            if close_gui(k) {
                let _ = std::process::Command::new("open").arg("-g").arg(app).args(["--args", "--hidden"]).status();
            }
        }
        Kind::WinApp(dir) => {
            let _ = std::process::Command::new(dir.join("LimonWorker.exe")).arg("--hidden").spawn();
        }
        _ => {}
    }
}

/// 退出让服务管理器重启（launchd / systemd 会拉起；Windows 计划任务不会，先起新进程）。
fn restart(_k: &Kind) {
    #[cfg(windows)]
    {
        if let Ok(exe) = std::env::current_exe() {
            let _ = std::process::Command::new(exe).args(["run", "--supervised"]).spawn();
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

/// 没有后台服务时在当前进程里检查并升级（只用于命令行版的 `limon-worker self-update`）。
pub async fn check_and_apply(sh: &Shared) -> Result<Option<String>> {
    let k = kind();
    if k != Kind::Cli {
        bail!("worker 没有在运行：先打开「登录时启动」（limon-worker install-service），再检查更新");
    }
    match prepare(sh, &k, None).await? {
        Some(s) => {
            install(sh, &k, &s)?;
            Ok(Some(s.version))
        }
        None => Ok(None),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 真去官网 / GitHub 查最新版并挑出本机要的文件（要联网，cargo test -- --ignored）。
    #[tokio::test]
    #[ignore]
    async fn public_release_has_this_platform() {
        let http = reqwest::Client::new();
        let rel = limon_update::latest(&http, &public_sources()).await.unwrap().unwrap();
        let sums = rel.asset("SHA256SUMS.txt").unwrap();
        let sig = rel.asset(&limon_update::sig_name(Component::Worker)).unwrap();
        let (_, _, map) = limon_update::verified_sums(&http, sums, sig, Component::Worker).await.unwrap();
        let name = pick_name(&Kind::Cli, &map, &rel.version).unwrap();
        assert!(rel.asset(&name).is_some(), "{name}");
        println!("{} {} {}", rel.version, rel.source, rel.asset(&name).unwrap().url);
    }

    #[test]
    fn kinds() {
        let none = |_: &Path| false;
        assert_eq!(kind_of(Path::new("/Applications/Limon Worker.app/Contents/MacOS/limon-worker"), none), Kind::MacApp(PathBuf::from("/Applications/Limon Worker.app")));
        assert_eq!(kind_of(Path::new("/usr/bin/limon-worker"), |p: &Path| p == Path::new("/usr/bin/limon-worker-gui")), Kind::LinuxDeb);
        assert_eq!(kind_of(Path::new("/usr/bin/limon-worker"), none), Kind::Managed);
        assert_eq!(kind_of(Path::new("/opt/w/limon-worker"), |p: &Path| p == Path::new("/opt/w/LimonWorker.exe")), Kind::WinApp(PathBuf::from("/opt/w")));
        assert_eq!(kind_of(Path::new("/home/a/limon-worker"), none), Kind::Cli);
    }

    #[test]
    fn tree_replace() {
        let d = std::env::temp_dir().join(format!("limon-upd-{}", now_ms()));
        let (from, to) = (d.join("new"), d.join("app"));
        std::fs::create_dir_all(from.join("sub")).unwrap();
        std::fs::create_dir_all(&to).unwrap();
        std::fs::write(from.join("a.exe"), b"new").unwrap();
        std::fs::write(from.join("sub/b.dll"), b"new").unwrap();
        std::fs::write(to.join("a.exe"), b"old").unwrap();
        replace_tree(&from, &to).unwrap();
        assert_eq!(std::fs::read(to.join("a.exe")).unwrap(), b"new");
        assert_eq!(std::fs::read(to.join("sub/b.dll")).unwrap(), b"new");
        assert_eq!(std::fs::read(to.join("a.exe.old")).unwrap(), b"old");
        cleanup_old(&Kind::WinApp(to.clone()));
        assert!(!to.join("a.exe.old").exists());
        let _ = std::fs::remove_dir_all(&d);
    }
}
