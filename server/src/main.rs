//! Limon 服务器。
//!
//! 一个端口（默认 8443，TCP）：HTTPS 上是管理后台、客户端接口、事件流、worker 长连接。
//! 数据都在数据目录：server.db（SQLite）、keys/（密钥，0600）、attachments/、updates/。
//! 在终端里不带任何参数运行时进交互菜单；脚本、systemd、Docker 里不带参数照常前台运行。

mod admin;
mod agent;
mod agentdefs;
mod audit;
mod auth;
mod client;
#[cfg(windows)]
mod console_utf8;
mod db;
mod error;
mod keys;
mod logfile;
mod mcp;
mod memory;
mod menu;
mod notify;
mod providers;
mod rate;
mod retention;
mod search;
mod credentials;
mod service;
mod sessions;
mod skills;
mod state;
mod tasks;
mod proxy;
mod qr;
mod tls;
mod totp;
mod tui;
mod update;
mod web;
mod workers;
mod ws;

use anyhow::Context;
use axum::http::{header, HeaderValue};
use axum::routing::get;
use axum::Router;
use clap::{Parser, Subcommand};
use db::{params, OptionalExtension};
use parking_lot::{Mutex, RwLock};
use std::future::{Future, IntoFuture};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;
use tower_http::set_header::SetResponseHeaderLayer;

pub(crate) use state::now_ms;

/// 前台运行时的默认数据目录（相对当前目录）。
pub(crate) const LOCAL_DATA_DIR: &str = "./limon-data";

#[derive(Parser)]
#[command(name = "limon-server", version = limon_proto::version(), about = "Limon 服务器")]
pub(crate) struct Cli {
    /// 数据目录。前台运行默认为当前目录下的 limon-data；系统服务默认为 %ProgramData%\Limon\server、/var/lib/limon-server 或 /Library/Application Support/Limon/server
    #[arg(long, env = "LIMON_DATA", global = true)]
    data_dir: Option<PathBuf>,
    /// 端口，默认 8443
    #[arg(long, env = "LIMON_PORT", global = true)]
    port: Option<u16>,
    /// 监听地址，默认 ::（同时监听 IPv4 与 IPv6）
    #[arg(long, env = "LIMON_BIND", global = true)]
    bind: Option<String>,
    /// 对外的主机名或 IP（写进客户端地址与自签证书）
    #[arg(long, env = "LIMON_PUBLIC_HOST", global = true)]
    public_host: Option<String>,
    /// 使用正规证书（PEM），不传则自动生成自签证书
    #[arg(long, env = "LIMON_TLS_CERT", global = true)]
    tls_cert: Option<PathBuf>,
    #[arg(long, env = "LIMON_TLS_KEY", global = true)]
    tls_key: Option<PathBuf>,
    /// 反向代理模式：不用证书，明文 HTTP 监听，由前面的 Nginx 等终结 HTTPS（证书续期只在代理上换）。
    /// 写 --behind-proxy 或 --behind-proxy=false；打开后监听地址默认 127.0.0.1，对外端口默认 443
    #[arg(long, env = "LIMON_BEHIND_PROXY", global = true, num_args = 0..=1, require_equals = true, default_missing_value = "true", value_parser = clap::builder::BoolishValueParser::new())]
    behind_proxy: Option<bool>,
    /// 可信的反向代理（IP 或网段，逗号分隔），只采信它们发来的 X-Forwarded-For。默认 127.0.0.1,::1
    #[arg(long, env = "LIMON_TRUSTED_PROXY", global = true)]
    trusted_proxy: Option<String>,
    /// 客户端实际连接的端口（写进客户端地址与初始化网址）。反向代理模式默认 443，否则等于 --port
    #[arg(long, env = "LIMON_PUBLIC_PORT", global = true)]
    public_port: Option<u16>,
    /// 日志同时写到这个文件（超过 10 MB 轮换）。系统服务固定写数据目录下的 logs/server.log
    #[arg(long, env = "LIMON_LOG_FILE", global = true)]
    log_file: Option<PathBuf>,
    #[command(subcommand)]
    cmd: Option<Cmd>,
}

#[derive(Subcommand)]
enum Cmd {
    /// 前台运行服务器（在终端里不带任何参数运行时进交互菜单）
    Run {
        /// 标准输入关闭时优雅退出（图形界面把服务器当子进程运行时用：界面退出、管道断开，服务器跟着停）
        #[arg(long)]
        stop_on_stdin_close: bool,
    },
    /// 显示版本
    Version,
    /// 显示客户端地址与证书指纹
    Info,
    /// 安装为系统服务：开机自启、出错自动重启（需管理员 / root）。--port 等参数写进服务，再次运行可修改
    InstallService,
    /// 卸载系统服务（数据目录保留）
    UninstallService,
    /// 启动系统服务
    StartService,
    /// 停止系统服务
    StopService,
    /// 重启系统服务
    RestartService,
    /// 显示系统服务状态、客户端地址与初始化网址
    Status {
        /// 输出 JSON（给托盘应用读）
        #[arg(long)]
        json: bool,
    },
    /// 由 Windows 服务管理器启动（内部使用）
    #[command(hide = true)]
    Service,
    /// 管理员账号
    Admin {
        #[command(subcommand)]
        cmd: AdminCmd,
    },
    /// 普通用户（通常在 Web 后台管理）
    User {
        #[command(subcommand)]
        cmd: UserCmd,
    },
    /// 升级服务器程序（同时查官网镜像与 GitHub 取较新的正式版，验发布签名）。装了系统服务会自动重启它
    SelfUpdate {
        /// 只检查，不升级
        #[arg(long)]
        check: bool,
    },
}

#[derive(Subcommand)]
pub(crate) enum UserCmd {
    /// 创建用户（首次登录必须改密码）
    Create { username: String, password: String, #[arg(long)] display_name: Option<String> },
    /// 列出用户
    List,
}

#[derive(Subcommand)]
pub(crate) enum AdminCmd {
    /// 创建管理员（首次登录后台时绑定两步验证）
    Create { username: String, password: String },
    /// 重置管理员密码（同时解除两步验证并注销其登录）
    ResetPassword { username: String, password: String },
}

#[derive(Clone)]
pub(crate) struct ServeCtx {
    data_dir: PathBuf,
    port: u16,
    bind: String,
    public_host: Option<String>,
    tls_cert: Option<PathBuf>,
    tls_key: Option<PathBuf>,
    behind_proxy: bool,
    trusted_proxy: Option<String>,
    public_port: Option<u16>,
}

impl ServeCtx {
    fn tls_source(&self) -> keys::TlsSource {
        keys::TlsSource { cert_path: self.tls_cert.clone(), key_path: self.tls_key.clone(), behind_proxy: self.behind_proxy }
    }

    /// 客户端实际连接的端口。
    pub(crate) fn public_port(&self) -> u16 {
        self.public_port.filter(|p| *p != 0).unwrap_or(if self.behind_proxy { 443 } else { self.port })
    }

    fn check(&self) -> anyhow::Result<()> {
        if self.behind_proxy {
            anyhow::ensure!(self.tls_cert.is_none() && self.tls_key.is_none(), "反向代理模式由代理终结 HTTPS，不要再给 --tls-cert / --tls-key");
        }
        proxy::parse_list(self.trusted_proxy.as_deref().unwrap_or(""))?;
        Ok(())
    }
}

fn default_bind(behind_proxy: bool) -> String {
    if behind_proxy { "127.0.0.1" } else { "::" }.into()
}

fn main() {
    #[cfg(windows)]
    console_utf8::init();
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    #[cfg(windows)]
    let double_click = std::env::args_os().len() <= 1 && service::windows::launched_from_explorer();
    #[cfg(not(windows))]
    let double_click = false;
    let code = match real_main(double_click) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("错误：{e:#}");
            1
        }
    };
    if double_click && code != 0 {
        eprintln!();
        eprintln!("按回车键退出");
        let _ = std::io::stdin().read_line(&mut String::new());
    }
    std::process::exit(code);
}

pub(crate) fn init_logging(console: bool, file: Option<&Path>) -> anyhow::Result<()> {
    use std::io::IsTerminal;
    use tracing_subscriber::prelude::*;
    let filter = tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,hyper=warn,rustls=warn,lettre=warn".into());
    let console_layer = console.then(|| tracing_subscriber::fmt::layer().with_ansi(cfg!(unix) && std::io::stdout().is_terminal()));
    let file_layer = match file {
        Some(p) => {
            let f = logfile::RotatingFile::open(p).with_context(|| format!("无法打开日志文件 {}", p.display()))?;
            Some(tracing_subscriber::fmt::layer().with_ansi(false).with_writer(std::sync::Mutex::new(f)))
        }
        None => None,
    };
    let _ = tracing_subscriber::registry().with(filter).with(console_layer).with(file_layer).try_init();
    Ok(())
}

/// 打开数据库、读设置（命令行的 --public-host 覆盖设置里的）。
pub(crate) fn open_data(data_dir: &Path, public_host: Option<&str>) -> anyhow::Result<(db::Db, PathBuf, state::Settings)> {
    std::fs::create_dir_all(data_dir).with_context(|| format!("无法创建数据目录 {}", data_dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(data_dir, std::fs::Permissions::from_mode(0o700));
    }
    let db_path = data_dir.join("server.db");
    let db = db::Db::open(&db_path).with_context(|| format!("无法打开数据库 {}（系统服务的数据目录只有管理员 / root 能访问）", db_path.display()))?;
    let mut settings = state::load_settings(&db);
    if let Some(h) = public_host.filter(|h| !h.is_empty()) {
        settings.public_host = h.to_string();
    }
    Ok((db, db_path, settings))
}

pub(crate) fn resolve_manage_ctx(cli: &Cli) -> (ServeCtx, bool) {
    let svc = service::load_config();
    let (data_dir, svc) = match &cli.data_dir {
        Some(d) => {
            let same = svc.filter(|c| std::path::absolute(d).map(|a| a == c.data_dir).unwrap_or(false));
            (d.clone(), same)
        }
        None if Path::new(LOCAL_DATA_DIR).exists() => (PathBuf::from(LOCAL_DATA_DIR), None),
        None => match svc {
            Some(c) => (c.data_dir.clone(), Some(c)),
            None => (PathBuf::from(LOCAL_DATA_DIR), None),
        },
    };
    let from_service = svc.is_some();
    let svc = svc.as_ref();
    let behind_proxy = cli.behind_proxy.or(svc.map(|c| c.behind_proxy)).unwrap_or(false);
    let ctx = ServeCtx {
        data_dir,
        port: cli.port.or(svc.map(|c| c.port)).unwrap_or(limon_proto::DEFAULT_PORT),
        bind: cli.bind.clone().or(svc.and_then(|c| c.bind.clone())).unwrap_or_else(|| default_bind(behind_proxy)),
        public_host: cli.public_host.clone().or(svc.and_then(|c| c.public_host.clone())),
        tls_cert: cli.tls_cert.clone().or(svc.and_then(|c| c.tls_cert.clone())).filter(|_| !behind_proxy),
        tls_key: cli.tls_key.clone().or(svc.and_then(|c| c.tls_key.clone())).filter(|_| !behind_proxy),
        behind_proxy,
        trusted_proxy: cli.trusted_proxy.clone().or(svc.and_then(|c| c.trusted_proxy.clone())),
        public_port: cli.public_port.or(svc.and_then(|c| c.public_port)),
    };
    (ctx, from_service)
}

fn manage_ctx(cli: &Cli) -> ServeCtx {
    let (ctx, from_service) = resolve_manage_ctx(cli);
    if from_service && cli.data_dir.is_none() {
        eprintln!("（使用系统服务的数据目录 {}）", ctx.data_dir.display());
    }
    ctx
}

pub(crate) fn serve_ctx(cli: &Cli, default_dir: PathBuf) -> ServeCtx {
    ServeCtx {
        data_dir: cli.data_dir.clone().unwrap_or(default_dir),
        port: cli.port.unwrap_or(limon_proto::DEFAULT_PORT),
        bind: cli.bind.clone().unwrap_or_else(|| default_bind(cli.behind_proxy.unwrap_or(false))),
        public_host: cli.public_host.clone(),
        tls_cert: cli.tls_cert.clone(),
        tls_key: cli.tls_key.clone(),
        behind_proxy: cli.behind_proxy.unwrap_or(false),
        trusted_proxy: cli.trusted_proxy.clone(),
        public_port: cli.public_port,
    }
}

fn real_main(double_click: bool) -> anyhow::Result<()> {
    let cli = Cli::parse();
    #[cfg(unix)]
    if !matches!(cli.cmd, None | Some(Cmd::Run { .. })) {
        unsafe {
            libc::signal(libc::SIGPIPE, libc::SIG_DFL);
        }
    }
    #[cfg(windows)]
    if let Ok(exe) = std::env::current_exe() {
        let _ = std::fs::remove_file(exe.with_extension("old"));
    }
    if cli.cmd.is_none() && std::env::args_os().len() <= 1 && menu::available() {
        return menu::run(&cli);
    }
    match &cli.cmd {
        Some(Cmd::Version) => {
            println!("limon-server {}", limon_proto::version());
            return Ok(());
        }
        None | Some(Cmd::Run { .. }) => {
            init_logging(true, cli.log_file.as_deref())?;
            if double_click {
                println!("Limon 服务器 {}，在这个窗口里前台运行，关闭窗口服务器就会停止。", limon_proto::version());
                println!("要装成开机自启的系统服务，请以管理员身份打开 PowerShell，在本目录运行：");
                println!("  .\\limon-server.exe install-service --public-host <你的域名或 IP>");
                println!();
            }
            let stdin_close = matches!(cli.cmd, Some(Cmd::Run { stop_on_stdin_close: true }));
            return serve_blocking(serve_ctx(&cli, PathBuf::from(LOCAL_DATA_DIR)), async move {
                if stdin_close {
                    tokio::select! {
                        _ = shutdown_signal() => {}
                        _ = stdin_closed() => tracing::info!("标准输入已关闭，正在停止"),
                    }
                } else {
                    shutdown_signal().await
                }
            });
        }
        Some(Cmd::Service) => {
            #[cfg(not(windows))]
            anyhow::bail!("service 命令只给 Windows 服务管理器用，前台运行请用 limon-server run");
            #[cfg(windows)]
            {
                let default_dir = service::default_data_dir().unwrap_or_else(|| PathBuf::from(LOCAL_DATA_DIR));
                let ctx = serve_ctx(&cli, default_dir);
                let log = cli.log_file.clone().unwrap_or_else(|| service::log_file_in(&ctx.data_dir));
                init_logging(false, Some(&log))?;
                return service::windows::run_dispatcher(ctx);
            }
        }
        Some(Cmd::InstallService) => {
            let o = service::Overrides { data_dir: cli.data_dir.clone(), port: cli.port, bind: cli.bind.clone(), public_host: cli.public_host.clone(), tls_cert: cli.tls_cert.clone(), tls_key: cli.tls_key.clone(), behind_proxy: cli.behind_proxy, trusted_proxy: cli.trusted_proxy.clone(), public_port: cli.public_port };
            return service::install(&o);
        }
        Some(Cmd::UninstallService) => return service::uninstall(),
        Some(Cmd::StartService) => return service::control(service::Ctl::Start),
        Some(Cmd::StopService) => return service::control(service::Ctl::Stop),
        Some(Cmd::RestartService) => return service::control(service::Ctl::Restart),
        _ => {}
    }
    init_logging(true, None)?;
    let ctx = manage_ctx(&cli);
    let has_db = ctx.data_dir.join("server.db").exists();
    match &cli.cmd {
        Some(Cmd::SelfUpdate { check }) => {
            let settings = if has_db { open_data(&ctx.data_dir, None)?.2 } else { state::Settings::default() };
            let r = tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(update::self_update(&update::sources(&settings), *check, true))?;
            match r {
                None => println!("已是最新版本 {}", limon_proto::version()),
                Some(u) if *check => println!("有新版本 {}（当前 {}）。运行 limon-server self-update 升级", u.version, limon_proto::version()),
                Some(u) => {
                    println!("已升级到 {}：{}", u.version, u.path.display());
                    match &u.also {
                        Some(Ok(p)) => println!("正在运行的这份 {} 也已换成 {}。", p.display(), u.version),
                        Some(Err(e)) => println!("正在运行的这份程序没能一起换掉（{e}），它还是 {}；以后请直接运行 {}。", limon_proto::version(), u.path.display()),
                        None => {}
                    }
                    match service::restart_if_installed() {
                        Ok(true) => println!("已重启系统服务，新版本已生效。"),
                        Ok(false) => println!("请重启服务器让新版本生效。"),
                        Err(e) => println!("重启系统服务失败（{e:#}），请手动重启。"),
                    }
                }
            }
            return Ok(());
        }
        Some(Cmd::Status { json: true }) => {
            let v = service::status_json(&ctx.data_dir, &fallback_address(&ctx), admin_count(&ctx.data_dir));
            println!("{}", serde_json::to_string_pretty(&v)?);
            return Ok(());
        }
        Some(Cmd::Status { .. }) => {
            print_status(&ctx);
            return Ok(());
        }
        _ => {}
    }
    let (db, _db_path, settings) = open_data(&ctx.data_dir, ctx.public_host.as_deref())?;
    match &cli.cmd {
        Some(Cmd::Admin { cmd }) => admin_cli(&db, cmd),
        Some(Cmd::User { cmd }) => {
            let keys = keys::Keys::load(&ctx.data_dir, &settings.public_host, &ctx.tls_source())?;
            user_cli(&db, &keys, cmd)
        }
        Some(Cmd::Info) => {
            let keys = keys::Keys::load(&ctx.data_dir, &settings.public_host, &ctx.tls_source())?;
            println!("客户端地址: {}", state::client_address(&settings.public_host, ctx.public_port(), keys.self_signed.then_some(keys.fingerprint.as_str())));
            if ctx.behind_proxy {
                println!("反向代理模式：HTTPS 由前面的代理提供，服务器本身明文监听 {}:{}", ctx.bind, ctx.port);
            } else {
                println!("证书指纹: sha256-{}", keys.fingerprint);
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

/// 已完成初始化的管理员个数（数据库不存在时为 None）。
pub(crate) fn admin_count(data_dir: &Path) -> Option<i64> {
    if !data_dir.join("server.db").exists() {
        return None;
    }
    open_data(data_dir, None).ok().and_then(|(db, _, _)| db.call_sync(|c| c.query_row("SELECT COUNT(*) FROM users WHERE role = 'admin'", [], |r| r.get::<_, i64>(0))).ok())
}

pub(crate) fn fallback_address(ctx: &ServeCtx) -> String {
    match std::fs::metadata(ctx.data_dir.join("keys")) {
        Ok(_) => open_data(&ctx.data_dir, ctx.public_host.as_deref())
            .and_then(|(_, _, s)| {
                let k = keys::Keys::load(&ctx.data_dir, &s.public_host, &ctx.tls_source())?;
                Ok(state::client_address(&s.public_host, ctx.public_port(), k.self_signed.then_some(k.fingerprint.as_str())))
            })
            .unwrap_or_else(|e| format!("（{e:#}）")),
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => "（没有权限读数据目录，请以管理员 / root 身份运行）".to_string(),
        Err(_) => "（服务器还没有运行过）".to_string(),
    }
}

pub(crate) fn print_status(ctx: &ServeCtx) {
    service::print_status(&ctx.data_dir, &fallback_address(ctx), admin_count(&ctx.data_dir));
}

pub(crate) async fn shutdown_signal() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{signal, SignalKind};
        match signal(SignalKind::terminate()) {
            Ok(mut term) => {
                tokio::select! {
                    r = tokio::signal::ctrl_c() => if r.is_err() { term.recv().await; },
                    _ = term.recv() => {}
                }
            }
            Err(_) => {
                if tokio::signal::ctrl_c().await.is_err() {
                    std::future::pending::<()>().await;
                }
            }
        }
    }
    #[cfg(not(unix))]
    {
        if tokio::signal::ctrl_c().await.is_err() {
            std::future::pending::<()>().await;
        }
    }
    tracing::info!("收到停止信号，正在停止");
}

/// 标准输入读到结尾（父进程退出或主动关闭管道）时返回。
async fn stdin_closed() {
    let (tx, rx) = tokio::sync::oneshot::channel::<()>();
    std::thread::spawn(move || {
        let mut buf = [0u8; 256];
        let mut stdin = std::io::stdin().lock();
        while let Ok(n) = std::io::Read::read(&mut stdin, &mut buf) {
            if n == 0 {
                break;
            }
        }
        let _ = tx.send(());
    });
    let _ = rx.await;
}

pub(crate) fn serve_blocking(ctx: ServeCtx, shutdown: impl Future<Output = ()> + Send + 'static) -> anyhow::Result<()> {
    let (db, _db_path, settings) = open_data(&ctx.data_dir, ctx.public_host.as_deref())?;
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    let r = rt.block_on(run(ctx, db, settings, shutdown));
    rt.shutdown_timeout(Duration::from_secs(3));
    r
}

pub(crate) fn admin_cli(db: &db::Db, cmd: &AdminCmd) -> anyhow::Result<()> {
    let now = now_ms();
    match cmd {
        AdminCmd::Create { username, password } => {
            anyhow::ensure!(auth::valid_username(username), "用户名需为 3 到 32 位字母、数字或 ._-");
            anyhow::ensure!(auth::valid_password(password), "密码至少 10 位");
            let h = auth::hash_password(password)?;
            let id = state::new_id();
            db.call_sync(|c| c.execute("INSERT INTO users(id, username, display_name, role, password_hash, created_at) VALUES(?1,?2,?2,'admin',?3,?4)", params![id, username, h, now]))?;
            println!("已创建管理员 {username}，首次登录后台时需要绑定两步验证。");
        }
        AdminCmd::ResetPassword { username, password } => {
            anyhow::ensure!(auth::valid_password(password), "密码至少 10 位");
            let h = auth::hash_password(password)?;
            let n = db.call_sync(|c| {
                let id: Option<String> = c.query_row("SELECT id FROM users WHERE username = ?1 AND role = 'admin'", params![username], |r| r.get(0)).optional()?;
                let Some(id) = id else { return Ok(0) };
                c.execute("UPDATE users SET password_hash = ?1, totp_secret = NULL, totp_pending = NULL, recovery_codes = '[]', failed_logins = 0, locked_until = 0 WHERE id = ?2", params![h, id])?;
                c.execute("DELETE FROM admin_sessions WHERE user_id = ?1", params![id])?;
                c.execute("DELETE FROM tokens WHERE user_id = ?1", params![id])
            })?;
            let _ = n;
            let exists = db.call_sync(|c| c.query_row("SELECT 1 FROM users WHERE username = ?1 AND role = 'admin'", params![username], |r| r.get::<_, i64>(0)).optional())?;
            anyhow::ensure!(exists.is_some(), "管理员 {username} 不存在");
            println!("已重置管理员 {username} 的密码，并解除了两步验证，下次登录需重新绑定。");
        }
    }
    Ok(())
}

pub(crate) fn user_cli(db: &db::Db, _keys: &keys::Keys, cmd: &UserCmd) -> anyhow::Result<()> {
    match cmd {
        UserCmd::Create { username, password, display_name } => {
            anyhow::ensure!(auth::valid_username(username), "用户名需为 3 到 32 位字母、数字或 ._-");
            anyhow::ensure!(auth::valid_password(password), "密码至少 10 位");
            let h = auth::hash_password(password)?;
            let id = state::new_id();
            let dn = display_name.clone().unwrap_or_default();
            let now = now_ms();
            db.call_sync(|c| c.execute("INSERT INTO users(id, username, display_name, password_hash, must_change_password, created_at) VALUES(?1,?2,?3,?4,1,?5)", params![id, username, dn, h, now]))?;
            println!("已创建用户 {username}，首次登录时需要改密码。");
        }
        UserCmd::List => {
            let rows: Vec<(String, String, String, i64)> = db.call_sync(|c| {
                let mut s = c.prepare("SELECT username, display_name, role, disabled FROM users ORDER BY created_at")?;
                let v = s.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?.collect::<Result<Vec<_>, _>>()?;
                Ok(v)
            })?;
            for (u, d, role, dis) in rows {
                println!("{u}\t{d}\t{role}{}", if dis != 0 { "\t(已停用)" } else { "" });
            }
        }
    }
    Ok(())
}

fn bind_tcp(bind: &str, port: u16) -> anyhow::Result<std::net::TcpListener> {
    use socket2::{Domain, Protocol, Socket, Type};
    let ip: std::net::IpAddr = bind.parse()?;
    let addr = SocketAddr::new(ip, port);
    let domain = if ip.is_ipv6() { Domain::IPV6 } else { Domain::IPV4 };
    let tcp = Socket::new(domain, Type::STREAM, Some(Protocol::TCP))?;
    if ip.is_ipv6() {
        let _ = tcp.set_only_v6(false);
    }
    tcp.set_reuse_address(true)?;
    tcp.bind(&addr.into())?;
    tcp.listen(1024)?;
    tcp.set_nonblocking(true)?;
    Ok(tcp.into())
}

async fn run(ctx: ServeCtx, db: db::Db, settings: state::Settings, shutdown: impl Future<Output = ()> + Send + 'static) -> anyhow::Result<()> {
    ctx.check()?;
    let trusted = Arc::new(proxy::parse_list(ctx.trusted_proxy.as_deref().unwrap_or(""))?);
    let keys = keys::Keys::load(&ctx.data_dir, &settings.public_host, &ctx.tls_source())?;
    let tcp_std = bind_tcp(&ctx.bind, ctx.port)
        .or_else(|e| {
            // 只有默认的双栈才退回 IPv4；指定了地址（尤其反向代理模式的 127.0.0.1）绝不擅自改成对外监听
            if ctx.bind != "::" {
                return Err(e);
            }
            tracing::warn!("双栈监听失败（{e}），改为只监听 IPv4");
            bind_tcp("0.0.0.0", ctx.port)
        })
        .with_context(|| format!("无法监听端口 {}（是不是已经有服务器在运行？）", ctx.port))?;
    let tcp = tokio::net::TcpListener::from_std(tcp_std)?;

    // 还没有完成初始化的管理员：生成（或沿用）初始化令牌
    let admins: i64 = db.call(|c| c.query_row("SELECT COUNT(*) FROM users WHERE role = 'admin' AND totp_secret IS NOT NULL", [], |r| r.get(0))).await?;
    let token_path = ctx.data_dir.join("keys").join("setup.token");
    let setup_token = if admins == 0 {
        let t = std::fs::read_to_string(&token_path).ok().map(|s| s.trim().to_string()).filter(|s| s.len() >= 20).unwrap_or_else(|| limon_crypto::random_token(18));
        keys::write_secret(&token_path, t.as_bytes())?;
        Some(t)
    } else {
        None
    };

    let http = reqwest::Client::builder()
        .use_rustls_tls()
        .user_agent(format!("Limon/{}", limon_proto::version()))
        .connect_timeout(Duration::from_secs(15))
        .redirect(reqwest::redirect::Policy::limited(5))
        .build()?;

    let st_cell: Arc<std::sync::OnceLock<state::St>> = Arc::new(std::sync::OnceLock::new());
    let cell2 = st_cell.clone();
    let mcp = limon_mcp::Manager::new(http.clone(), move || {
        let _ = &cell2;
    });

    let st: state::St = Arc::new(state::AppState {
        db,
        data_dir: ctx.data_dir.clone(),
        keys,
        settings: RwLock::new(settings),
        port: ctx.port,
        public_port: ctx.public_port(),
        behind_proxy: ctx.behind_proxy,
        http,
        setup_token: Mutex::new(setup_token.clone()),
        workers: Default::default(),
        clients: Default::default(),
        tool_calls: Default::default(),
        worker_mcp: Default::default(),
        mcp,
        runs: Default::default(),
        confirms: Default::default(),
        browser_waits: Default::default(),
        location_waits: Default::default(),
        browser_refs: Default::default(),
        worker_browser: Default::default(),
        worker_site_grants: Default::default(),
        tickets: Default::default(),
        unlock_nonces: Default::default(),
        rate: Default::default(),
        updates: Default::default(),
        next_id: Default::default(),
    });
    let _ = st_cell.set(st.clone());

    sessions::recover_after_restart(&st).await;
    mcp::reload_server(&st).await;
    tokio::spawn(tasks::run(st.clone()));
    tokio::spawn(retention::run(st.clone()));
    tokio::spawn(update::run(st.clone()));
    tokio::spawn(memory::run_background(st.clone()));

    let csp = "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; script-src 'self'; connect-src 'self'; font-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";
    let api = Router::new()
        .merge(auth::routes())
        .merge(client::routes())
        .merge(tasks::routes())
        .merge(admin::routes())
        .merge(workers::routes())
        .merge(update::routes())
        .merge(agentdefs::routes())
        .merge(skills::routes())
        .merge(memory::routes())
        .route("/ws", get(ws::handler));
    let app = Router::new()
        .nest("/api", api)
        .fallback(web::static_handler)
        // 渲染器页面（web.rs）自带一套更宽的安全头，其余一律用这套
        .layer(SetResponseHeaderLayer::if_not_present(header::CONTENT_SECURITY_POLICY, HeaderValue::from_static(csp)))
        .layer(SetResponseHeaderLayer::overriding(header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff")))
        .layer(SetResponseHeaderLayer::if_not_present(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY")))
        .layer(SetResponseHeaderLayer::overriding(header::REFERRER_POLICY, HeaderValue::from_static("no-referrer")))
        .layer(SetResponseHeaderLayer::overriding(header::STRICT_TRANSPORT_SECURITY, HeaderValue::from_static("max-age=31536000")))
        .layer(axum::extract::DefaultBodyLimit::max(1 << 20))
        .with_state(st.clone());
    let app = if ctx.behind_proxy { app.layer(axum::middleware::from_fn_with_state(trusted, proxy::real_ip)) } else { app };

    let setup_url = setup_token.map(|t| format!("{}/admin/setup#{}", st.web_origin(), t));
    tracing::info!("Limon 服务器 {} 已启动，端口 {}，数据目录 {}", limon_proto::version(), ctx.port, ctx.data_dir.display());
    if ctx.behind_proxy {
        tracing::info!("反向代理模式：明文 HTTP 监听 {}:{}，HTTPS 由前面的代理提供（对外端口 {}）", ctx.bind, ctx.port, ctx.public_port());
        if !tcp.local_addr().map(|a| a.ip().is_loopback()).unwrap_or(false) {
            tracing::warn!("反向代理模式监听的不是本机回环地址，明文端口 {} 别对外网开放（防火墙只放行代理所在机器）", ctx.port);
        }
    }
    tracing::info!("客户端填写的服务器地址：{}", st.client_address());
    if let Some(u) = &setup_url {
        if st.keys.self_signed {
            tracing::info!("尚未创建管理员。请打开 {u} 完成初始化（浏览器会提示自签证书，确认指纹 {} 后继续）", st.keys.fingerprint);
        } else {
            tracing::info!("尚未创建管理员。请打开 {u} 完成初始化");
        }
    }
    let run_info = service::RunInfo { pid: std::process::id(), version: limon_proto::version().into(), started_at: now_ms(), address: st.client_address(), setup_url };
    if let Err(e) = service::write_run_info(&ctx.data_dir, &run_info) {
        tracing::warn!("写运行信息失败：{e}");
    }
    service::write_public_run_info(&ctx.data_dir, &run_info);

    let stop = tokio_util::sync::CancellationToken::new();
    let stop2 = stop.clone();
    tokio::spawn(async move {
        shutdown.await;
        stop2.cancel();
    });
    let stop3 = stop.clone();
    let graceful = async move { stop3.cancelled().await };
    let serve: std::pin::Pin<Box<dyn Future<Output = std::io::Result<()>> + Send>> = match st.keys.tls.clone() {
        Some(cfg) => Box::pin(axum::serve(tls::TlsListener::new(tcp, cfg)?, app.into_make_service_with_connect_info::<tls::PeerAddr>()).with_graceful_shutdown(graceful).into_future()),
        None => Box::pin(axum::serve(tls::PlainListener::new(tcp), app.into_make_service_with_connect_info::<tls::PeerAddr>()).with_graceful_shutdown(graceful).into_future()),
    };
    tokio::select! {
        r = serve => r?,
        _ = async {
            stop.cancelled().await;
            tokio::time::sleep(Duration::from_secs(5)).await;
        } => {}
    }
    tracing::info!("服务器已停止");
    Ok(())
}
