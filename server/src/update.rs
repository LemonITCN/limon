//! 升级：服务器自升级、把 worker 与桌面客户端安装包镜像到本地供下载（docs/spec.md 10）。

use crate::error::{ApiErr, ApiResult};
use crate::state::St;
use axum::body::Body;
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::Response;
use axum::routing::get;
use axum::{Json, Router};
use limon_proto::api::{UpdateFile, UpdateLatest};
use limon_proto::release::{asset_component, parse_asset_name, parse_worker_app_name, Component};
use parking_lot::RwLock;
use serde::Deserialize;
use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

#[derive(Default)]
pub struct Mirror {
    /// 组件 → 最新版本
    latest: RwLock<HashMap<String, String>>,
    /// 已镜像的版本：文件名 → SHA-256
    files: RwLock<HashMap<String, String>>,
    version: RwLock<Option<String>>,
    notes: RwLock<String>,
    error: RwLock<String>,
}

impl Mirror {
    pub fn latest_version(&self, comp: &str) -> Option<String> {
        self.latest.read().get(comp).cloned()
    }
    pub fn last_error(&self) -> String {
        self.error.read().clone()
    }
}

pub fn routes() -> Router<St> {
    Router::new().route("/update/latest", get(latest)).route("/update/files/{version}/{name}", get(file))
}

fn mirror_dir(st: &St) -> PathBuf {
    st.data_dir.join("updates")
}

/// 定时检查。
pub async fn run(st: St) {
    tokio::time::sleep(Duration::from_secs(20)).await;
    load_existing(&st).await;
    loop {
        let hours = st.settings.read().update_check_hours;
        if hours > 0 {
            if let Err(e) = check(&st).await {
                tracing::info!("检查更新失败：{e:#}");
                *st.updates.error.write() = format!("{e:#}");
            } else {
                st.updates.error.write().clear();
            }
        }
        tokio::time::sleep(Duration::from_secs(3600 * hours.max(1) as u64)).await;
    }
}

/// 启动时读上次镜像好的版本。
async fn load_existing(st: &St) {
    let dir = mirror_dir(st);
    let Ok(mut rd) = tokio::fs::read_dir(&dir).await else { return };
    let mut best: Option<String> = None;
    while let Ok(Some(e)) = rd.next_entry().await {
        let v = e.file_name().to_string_lossy().to_string();
        if e.path().join("SHA256SUMS.txt").exists() && best.as_ref().map(|b| limon_proto::release::version_newer(&v, b)).unwrap_or(true) {
            best = Some(v);
        }
    }
    if let Some(v) = best {
        if let Ok(sums) = tokio::fs::read_to_string(dir.join(&v).join("SHA256SUMS.txt")).await {
            let map: HashMap<String, String> = limon_crypto::parse_sums(&sums).into_iter().map(|(h, n)| (n, h)).filter(|(n, _)| dir.join(&v).join(n).exists()).collect();
            set_mirror(st, &v, map, String::new());
        }
    }
}

fn set_mirror(st: &St, version: &str, files: HashMap<String, String>, notes: String) {
    let mut latest = HashMap::new();
    for n in files.keys() {
        if let Some((c, v, ..)) = parse_asset_name(n) {
            latest.insert(c.as_str().to_string(), v);
        }
    }
    *st.updates.latest.write() = latest;
    *st.updates.files.write() = files;
    *st.updates.version.write() = Some(version.to_string());
    if !notes.is_empty() {
        *st.updates.notes.write() = notes;
    }
}

/// 查新版本用的地址（官网镜像 + GitHub）。
pub fn sources(s: &crate::state::Settings) -> limon_update::Sources {
    limon_update::Sources::new(&s.update_github_repo, &s.update_portal)
}

/// 同时查官网镜像与 GitHub 的最新正式版，验签后镜像 worker 与桌面客户端的文件。
pub async fn check(st: &St) -> anyhow::Result<()> {
    let src = sources(&st.settings.read());
    let Some(rel) = limon_update::latest(&st.http, &src).await? else { return Ok(()) };
    if st.updates.version.read().as_deref() == Some(rel.version.as_str()) {
        // 服务器版本号也记一下
        st.updates.latest.write().entry("server".into()).or_insert(rel.version.clone());
        return Ok(());
    }
    let sums = rel.asset("SHA256SUMS.txt").ok_or_else(|| anyhow::anyhow!("发布里没有 SHA256SUMS.txt"))?;
    let dir = mirror_dir(st).join(&rel.version);
    tokio::fs::create_dir_all(&dir).await?;
    let mut all: HashMap<String, String> = HashMap::new();
    let mut sums_text = String::new();
    for comp in [Component::Worker, Component::Control, Component::Server] {
        let Some(sig) = rel.asset(&limon_update::sig_name(comp)) else { continue };
        let (text, sig_text, map) = limon_update::verified_sums(&st.http, sums, sig, comp).await?;
        tokio::fs::write(dir.join(limon_update::sig_name(comp)), sig_text).await?;
        sums_text = text;
        for (n, h) in map {
            if asset_component(&n) == Some(comp) {
                all.insert(n, h);
            }
        }
    }
    anyhow::ensure!(!sums_text.is_empty(), "发布没有签名");
    tokio::fs::write(dir.join("SHA256SUMS.txt"), &sums_text).await?;
    // 只镜像 worker（含有头版安装包）与桌面客户端（服务器自己升级直接从发布来源下）
    let mut mirrored = HashMap::new();
    for (name, sha) in &all {
        let want = if let Some((c, _, os, ..)) = parse_asset_name(name) {
            c == Component::Worker || (c == Component::Control && ["macos", "windows", "linux", "android"].contains(&os.as_str()))
        } else if let Some((_, os, ..)) = parse_worker_app_name(name) {
            ["macos", "windows", "linux"].contains(&os.as_str())
        } else {
            false
        };
        if !want {
            continue;
        }
        let Some(a) = rel.asset(name) else { continue };
        let dest = dir.join(name);
        if !dest.exists() {
            limon_update::download_asset(&st.http, a, &dest, sha, |_, _| {}).await?;
        }
        mirrored.insert(name.clone(), sha.clone());
    }
    // server 的版本号也记下（后台显示「有新版本」）
    for n in all.keys() {
        if let Some((Component::Server, ..)) = parse_asset_name(n) {
            mirrored.entry(n.clone()).or_insert_with(|| all[n].clone());
        }
    }
    set_mirror(st, &rel.version, mirrored, rel.notes.clone());
    tracing::info!("已镜像新版本 {}（来源 {}）", rel.version, rel.source);
    // 删掉更老的镜像，只留当前与上一个
    if let Ok(mut rd) = tokio::fs::read_dir(mirror_dir(st)).await {
        let mut vs = Vec::new();
        while let Ok(Some(e)) = rd.next_entry().await {
            vs.push(e.file_name().to_string_lossy().to_string());
        }
        vs.sort_by(|a, b| if limon_proto::release::version_newer(a, b) { std::cmp::Ordering::Greater } else { std::cmp::Ordering::Less });
        for v in vs.iter().rev().skip(2) {
            let _ = tokio::fs::remove_dir_all(mirror_dir(st).join(v)).await;
        }
    }
    Ok(())
}

#[derive(Deserialize)]
struct LatestQ {
    component: String,
}

/// 客户端令牌或 worker 签名都可以访问。
async fn authorized(st: &St, h: &HeaderMap) -> bool {
    if let Some(t) = h.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer ")) {
        return crate::auth::resolve_token(st, t.trim(), "").await.is_ok();
    }
    crate::workers::verify_worker_header(st, h).await.is_some()
}

async fn latest(State(st): State<St>, headers: HeaderMap, Query(q): Query<LatestQ>) -> ApiResult<Json<UpdateLatest>> {
    if !authorized(&st, &headers).await {
        return Err(ApiErr::unauthorized());
    }
    let Some(version) = st.updates.version.read().clone() else { return Ok(Json(UpdateLatest::default())) };
    let files: Vec<UpdateFile> = st
        .updates
        .files
        .read()
        .iter()
        .filter(|(n, _)| asset_component(n).map(|c| c.as_str() == q.component && c != Component::Server).unwrap_or(false))
        .map(|(n, h)| UpdateFile { name: n.clone(), size: std::fs::metadata(mirror_dir(&st).join(&version).join(n)).map(|m| m.len() as i64).unwrap_or(0), sha256: h.clone(), url: format!("/api/update/files/{version}/{n}") })
        .collect();
    if files.is_empty() {
        return Ok(Json(UpdateLatest::default()));
    }
    let comp = Component::parse(&q.component).unwrap_or(Component::Worker);
    Ok(Json(UpdateLatest {
        version: Some(version.clone()),
        notes: st.updates.notes.read().clone(),
        files,
        sums_url: format!("/api/update/files/{version}/SHA256SUMS.txt"),
        sig_url: format!("/api/update/files/{version}/{}", limon_update::sig_name(comp)),
    }))
}

async fn file(State(st): State<St>, headers: HeaderMap, Path((version, name)): Path<(String, String)>) -> ApiResult<Response> {
    if !authorized(&st, &headers).await {
        return Err(ApiErr::unauthorized());
    }
    if version.contains("..") || name.contains("..") || name.contains('/') || name.contains('\\') || version.contains('/') {
        return Err(ApiErr::not_found("文件"));
    }
    let p = mirror_dir(&st).join(&version).join(&name);
    let data = tokio::fs::read(&p).await.map_err(|_| ApiErr::not_found("文件"))?;
    let total = data.len();
    // 简单的 Range 支持（断点续传）
    if let Some(r) = headers.get(header::RANGE).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("bytes=")) {
        if let Some(start) = r.split('-').next().and_then(|s| s.parse::<usize>().ok()) {
            if start < total {
                return Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(header::CONTENT_TYPE, "application/octet-stream")
                    .header(header::CONTENT_RANGE, format!("bytes {start}-{}/{total}", total - 1))
                    .body(Body::from(data[start..].to_vec()))
                    .map_err(ApiErr::internal);
            }
        }
    }
    Response::builder().header(header::CONTENT_TYPE, "application/octet-stream").header(header::ACCEPT_RANGES, "bytes").body(Body::from(data)).map_err(ApiErr::internal)
}

pub struct Updated {
    pub version: String,
    pub path: PathBuf,
    /// 正在运行的这份程序不是服务那份时（比如在下载目录里运行 ./limon-server），也一并换掉：Ok(路径) 换成功，Err 换失败的说明
    pub also: Option<Result<PathBuf, String>>,
}

/// 服务器自升级：从官网镜像或 GitHub（取新的）下最新版、验签、试跑、替换。`check_only` 只查不装。
/// `verbose`：命令行用，在终端上显示查到的来源与下载进度。
pub async fn self_update(src: &limon_update::Sources, check_only: bool, verbose: bool) -> anyhow::Result<Option<Updated>> {
    use std::io::Write;
    let http = reqwest::Client::builder().user_agent(format!("Limon/{}", limon_proto::version())).connect_timeout(Duration::from_secs(15)).build()?;
    if verbose {
        eprintln!("正在检查新版本（{}）…", src.describe());
    }
    let Some(rel) = limon_update::latest(&http, src).await? else { return Ok(None) };
    if !limon_update::newer(&rel.version) {
        return Ok(None);
    }
    // 官网 current.json 要等这一版全部文件同步完才换；之前查到的新版本来自 GitHub
    let portal_lagging = rel.source == "github" && src.portal.is_some();
    if verbose && !check_only {
        if portal_lagging {
            eprintln!("发现新版本 {}。官网镜像还在同步这一版，已同步的文件从官网下，其余从 GitHub 下（国内可能很慢）", rel.version);
        } else {
            eprintln!("发现新版本 {}，从{}下载", rel.version, if rel.source == "portal" { "官网" } else { " GitHub " });
        }
    }
    let lag_hint = |e: anyhow::Error| if portal_lagging { e.context(format!("官网镜像还在同步 {}，通常发版后半小时到一小时内同步完，到时再运行一次就会走官网", rel.version)) } else { e };
    let target = crate::service::update_target().unwrap_or(std::env::current_exe()?);
    if check_only {
        return Ok(Some(Updated { version: rel.version, path: target, also: None }));
    }
    let sums = rel.asset("SHA256SUMS.txt").ok_or_else(|| anyhow::anyhow!("发布里没有 SHA256SUMS.txt"))?;
    let sig = rel.asset(&limon_update::sig_name(Component::Server)).ok_or_else(|| anyhow::anyhow!("发布里没有服务器签名"))?;
    let (_, _, map) = limon_update::verified_sums(&http, sums, sig, Component::Server).await.map_err(lag_hint)?;
    let os = limon_proto::release::current_os();
    let arch = limon_proto::release::current_arch();
    let ext: &[&str] = if cfg!(windows) { &["zip"] } else { &["tar.gz"] };
    let name = limon_update::pick(map.keys(), Component::Server, &rel.version, os, arch, ext, "").ok_or_else(|| anyhow::anyhow!("这个版本没有 {os} {arch} 的服务器安装包"))?;
    let asset = rel.asset(&name).ok_or_else(|| anyhow::anyhow!("发布里缺少 {name}"))?;
    let tmp = std::env::temp_dir().join(format!("limon-server-update-{}", rel.version));
    tokio::fs::create_dir_all(&tmp).await?;
    let archive = tmp.join(&name);
    let last = std::sync::Mutex::new(std::time::Instant::now() - Duration::from_secs(1));
    let show = |done: u64, total: u64| {
        if !verbose {
            return;
        }
        let mut l = last.lock().unwrap_or_else(|e| e.into_inner());
        if l.elapsed() < Duration::from_millis(300) && done < total {
            return;
        }
        *l = std::time::Instant::now();
        let mb = |b: u64| b as f64 / 1048576.0;
        if total > 0 {
            eprint!("\r下载 {name}  {:.1} / {:.1} MB  {:>3}%   ", mb(done), mb(total), done * 100 / total);
        } else {
            eprint!("\r下载 {name}  {:.1} MB   ", mb(done));
        }
        let _ = std::io::stderr().flush();
    };
    let r = limon_update::download_asset(&http, asset, &archive, &map[&name], show).await;
    if verbose {
        eprintln!();
    }
    r.map_err(lag_hint)?;
    let bin = if cfg!(windows) { "limon-server.exe" } else { "limon-server" };
    let new = limon_update::extract_binary(&archive, bin, &tmp.join("x"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&new, std::fs::Permissions::from_mode(0o755))?;
    }
    limon_update::try_run_version(&new, &rel.version)?;
    limon_update::replace_exe(&new, &target).map_err(|e| readonly_hint(e, &target))?;
    // 服务那份换了，用户手上运行的这份还是旧的，下次进菜单就还是旧版本（旧菜单再装服务甚至会把新版换回去），一起换掉
    let also = std::env::current_exe().ok().filter(|me| !same_path(me, &target)).map(|me| limon_update::replace_exe(&new, &me).map(|_| me.clone()).map_err(|e| format!("{}：{e}", me.display())));
    let _ = tokio::fs::remove_dir_all(&tmp).await;
    Ok(Some(Updated { version: rel.version, path: target, also }))
}

/// 旧版本装的 Linux 系统服务把程序目录设成了只读（ProtectSystem=full），服务里换不了程序：说清楚怎么办。
fn readonly_hint(e: anyhow::Error, target: &std::path::Path) -> anyhow::Error {
    let ro = e.chain().any(|c| c.downcast_ref::<std::io::Error>().map(|io| io.kind() == std::io::ErrorKind::ReadOnlyFilesystem).unwrap_or(false));
    if ro && cfg!(target_os = "linux") {
        return anyhow::anyhow!("系统服务不允许改写 {}（旧版本装服务时的限制）。请在服务器上运行一次 sudo {} install-service 重新安装服务（参数沿用上次，服务会重启），之后就能在这里升级", target.display(), target.display());
    }
    e
}

fn same_path(a: &std::path::Path, b: &std::path::Path) -> bool {
    match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
        (Ok(x), Ok(y)) => x == y,
        _ => a == b,
    }
}
