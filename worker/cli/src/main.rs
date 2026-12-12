//! Limon Worker（docs/spec.md 5）：受服务器指挥控制本机、以本机身份调用本机 MCP。

mod browser;
mod config;
mod conn;
mod control;
mod qr_join;
mod service;
mod update;

use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand};
use config::Config;
use limon_proto::api::{KeyValue, McpServerInput, McpTransport, Permission};
use serde_json::{json, Value};
use std::io::{BufRead, IsTerminal, Write};

#[derive(Parser)]
#[command(name = "limon-worker", version = limon_proto::version(), about = "Limon Worker：让 Limon 服务器指挥这台电脑干活")]
struct Cli {
    #[command(subcommand)]
    cmd: Option<Cmd>,
}

#[derive(Subcommand)]
enum Cmd {
    /// 加入服务器：带注册码（管理后台生成）直接加入；不带注册码或加 --qr 时显示二维码，用手机 Limon 扫码确认加入
    Join {
        /// 注册码（limon-join: 开头）；加 --qr 时这里写服务器地址（可带 #sha256- 证书指纹），不写会提示输入
        code: Option<String>,
        /// 扫码加入：用手机 Limon 首页右上角 + → 扫一扫
        #[arg(long)]
        qr: bool,
        /// 这台电脑在 Limon 里显示的名字（默认主机名）
        #[arg(long)]
        name: Option<String>,
    },
    /// 退出服务器（清除本地凭据）
    Leave,
    /// 前台运行
    Run {
        /// 由自启服务拉起（Windows 上会脱离控制台窗口）
        #[arg(long, hide = true)]
        supervised: bool,
    },
    /// 查看状态
    Status {
        #[arg(long)]
        json: bool,
    },
    /// 装成自启服务（默认在当前用户登录后运行，能截屏和操作鼠标键盘；--system 为开机以 root / SYSTEM 运行的无头服务）
    InstallService {
        #[arg(long)]
        system: bool,
    },
    /// 卸载服务
    UninstallService,
    /// 启动服务
    StartService,
    /// 停止服务
    StopService,
    /// 重启服务
    RestartService,
    /// 本机的 MCP 服务器
    Mcp {
        #[command(subcommand)]
        cmd: McpCmd,
    },
    /// 内置浏览器：status / enable / disable / show-window on|off / sites / remove-site <网站> / clear-data
    Browser {
        #[command(subcommand)]
        cmd: BrowserCmd,
    },
    /// 设本机允许的最高权限：full（完全信任）/ confirm（危险操作需确认）/ readonly（只读）
    Permission { level: String },
    /// 查看最近的日志
    Logs,
    /// 立即检查并升级（--check 只检查：有新版本先下载好，空闲时按自动升级规则换上）
    SelfUpdate {
        #[arg(long)]
        check: bool,
    },
    /// 自动升级：on / off（默认 on；空闲超过 1 分钟时自动换上新版本）
    AutoUpdate { on_off: String },
    /// 显示版本
    Version,
}

#[derive(Subcommand)]
enum BrowserCmd {
    /// 查看状态
    Status,
    /// 允许 AI 使用浏览器
    Enable,
    /// 不允许 AI 使用浏览器
    Disable,
    /// 显示浏览器窗口：on / off
    ShowWindow { on_off: String },
    /// 列出「一直允许」的网站
    Sites,
    /// 删除一个「一直允许」的网站
    RemoveSite { site: String },
    /// 清除浏览器数据（登录状态、缓存）
    ClearData,
}

#[derive(Subcommand)]
enum McpCmd {
    /// 列出
    List {
        #[arg(long)]
        json: bool,
    },
    /// 添加：stdio 方式写命令与参数（limon-worker mcp add files -- npx -y @modelcontextprotocol/server-filesystem ~/Documents），HTTP 方式用 --url
    Add {
        name: String,
        #[arg(long)]
        url: Option<String>,
        /// 环境变量 KEY=VALUE，可多次
        #[arg(long = "env")]
        env: Vec<String>,
        /// HTTP 请求头 KEY=VALUE，可多次
        #[arg(long = "header")]
        header: Vec<String>,
        #[arg(long)]
        cwd: Option<String>,
        /// 信任：确认档下调用它不用确认
        #[arg(long)]
        trusted: bool,
        #[arg(last = true)]
        command: Vec<String>,
    },
    /// 修改（按名字或 ID 找，参数同 add；没写的保持原样，写了命令就整体替换命令与参数）
    Edit {
        name: String,
        #[arg(long = "rename")]
        new_name: Option<String>,
        #[arg(long)]
        url: Option<String>,
        #[arg(long = "env")]
        env: Vec<String>,
        #[arg(long = "header")]
        header: Vec<String>,
        #[arg(long)]
        cwd: Option<String>,
        #[arg(long)]
        trusted: Option<bool>,
        #[arg(last = true)]
        command: Vec<String>,
    },
    /// 删除（按名字或 ID）
    Rm { name: String },
    Enable { name: String },
    Disable { name: String },
}

fn main() {
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    if let Err(e) = real_main() {
        eprintln!("错误：{e:#}");
        std::process::exit(1);
    }
}

fn init_log(dir: &std::path::Path, to_file: bool) {
    use tracing_subscriber::prelude::*;
    let filter = tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,hyper=warn,rustls=warn".into());
    let console = tracing_subscriber::fmt::layer().with_ansi(cfg!(unix) && std::io::stdout().is_terminal());
    let file = to_file.then(|| {
        let _ = std::fs::create_dir_all(dir);
        let p = dir.join("worker.log");
        // 简单轮换：超过 10 MB 改名
        if std::fs::metadata(&p).map(|m| m.len() > 10 << 20).unwrap_or(false) {
            let _ = std::fs::rename(&p, dir.join("worker.log.1"));
        }
        std::fs::OpenOptions::new().create(true).append(true).open(p).ok()
    });
    let file_layer = file.flatten().map(|f| tracing_subscriber::fmt::layer().with_ansi(false).with_writer(std::sync::Mutex::new(f)));
    let _ = tracing_subscriber::registry().with(filter).with(console).with(file_layer).try_init();
}

/// Windows 计划任务拉起的控制台程序会在桌面弹黑窗口，关掉它进程就退出；被服务拉起时直接脱离控制台。
#[cfg(windows)]
fn detach_console() {
    unsafe {
        windows_sys::Win32::System::Console::FreeConsole();
    }
}
#[cfg(not(windows))]
fn detach_console() {}

fn rt() -> Result<tokio::runtime::Runtime> {
    Ok(tokio::runtime::Builder::new_multi_thread().enable_all().build()?)
}

fn real_main() -> Result<()> {
    let cli = Cli::parse();
    let dir = config::data_dir();
    // 装的是开机自启服务（root，数据在系统目录）时，不带 sudo 运行会用另一份用户目录，看到的是另一台 worker
    if service::installed() == Some(true) && !config::is_root() && cfg!(unix) && !Config::path(&dir).exists() && !matches!(cli.cmd, Some(Cmd::Version)) {
        bail!("这台电脑装的是开机自启的服务，数据在 {}，请加 sudo 运行（sudo limon-worker …）", config::system_data_dir().display());
    }
    match cli.cmd {
        None if std::io::stdin().is_terminal() && std::env::args_os().len() <= 1 => menu(&dir),
        None | Some(Cmd::Run { .. }) => {
            if matches!(cli.cmd, Some(Cmd::Run { supervised: true })) {
                std::env::set_var("LIMON_SUPERVISED", "1");
                detach_console();
            }
            init_log(&dir, std::env::var("LIMON_SUPERVISED").is_ok());
            rt()?.block_on(run(dir))
        }
        Some(Cmd::Version) => {
            println!("limon-worker {}", limon_proto::version());
            Ok(())
        }
        Some(Cmd::Join { code, qr, name }) => match code.filter(|c| !c.trim().is_empty()) {
            Some(c) if !qr => rt()?.block_on(join(&dir, &c, name)),
            addr => {
                confirm_rejoin(&dir)?;
                let server = match addr {
                    Some(a) => a,
                    None => ask_server()?,
                };
                let (server, token) = rt()?.block_on(qr_join::run(&server, name.as_deref()))?;
                rt()?.block_on(enroll(&dir, &server, token, None))
            }
        },
        Some(Cmd::Leave) => {
            let _ = service::uninstall();
            let _ = std::fs::remove_file(Config::path(&dir));
            let _ = std::fs::remove_file(dir.join("mcp.json"));
            println!("已退出服务器，本地凭据已清除。管理员可在后台删除这台 worker。");
            Ok(())
        }
        Some(Cmd::Status { json: as_json }) => {
            let v = status_value(&dir);
            if as_json {
                println!("{}", serde_json::to_string_pretty(&v)?);
            } else {
                print_status(&v);
            }
            Ok(())
        }
        Some(Cmd::InstallService { system }) => {
            if Config::load(&dir).map(|c| !c.joined()).unwrap_or(true) && !system {
                eprintln!("提示：还没有加入服务器，服务装好后会一直等待加入（运行 limon-worker join <注册码>）。");
            }
            service::install(system)?;
            println!("已安装并启动服务（{}）。", if system { "开机自启，无头" } else { "登录后自启" });
            if Config::load(&dir).is_some_and(|c| c.joined()) {
                wait_ready(&dir);
            }
            Ok(())
        }
        Some(Cmd::UninstallService) => {
            service::uninstall()?;
            println!("已卸载服务。");
            Ok(())
        }
        Some(Cmd::StartService) | Some(Cmd::RestartService) => {
            let restart = matches!(cli.cmd, Some(Cmd::RestartService));
            service::control(if restart { "restart" } else { "start" })?;
            println!("已{}服务。", if restart { "重启" } else { "启动" });
            if Config::load(&dir).is_some_and(|c| c.joined()) {
                wait_ready(&dir);
            }
            Ok(())
        }
        Some(Cmd::StopService) => {
            service::control("stop")?;
            println!("已停止服务（开机后仍会自动启动；不想要就卸载服务）。");
            Ok(())
        }
        Some(Cmd::Permission { level }) => {
            let p = Permission::parse(&level).context("档位只能是 full、confirm、readonly")?;
            match rt()?.block_on(control::call(&dir, "PUT", "/permission", Some(json!({"permission": p})))) {
                Ok(_) => {}
                Err(_) => {
                    let mut c = Config::load(&dir).context("还没有加入服务器")?;
                    c.local_max_permission = p;
                    c.save(&dir)?;
                }
            }
            println!("本机最高权限已设为「{}」。", p.label());
            Ok(())
        }
        Some(Cmd::Mcp { cmd }) => mcp_cmd(&dir, cmd),
        Some(Cmd::Browser { cmd }) => browser_cmd(&dir, cmd),
        Some(Cmd::Logs) => {
            let p = dir.join("worker.log");
            let t = std::fs::read_to_string(&p).unwrap_or_default();
            let lines: Vec<&str> = t.lines().collect();
            for l in &lines[lines.len().saturating_sub(80)..] {
                println!("{l}");
            }
            Ok(())
        }
        Some(Cmd::AutoUpdate { on_off }) => {
            let on = match on_off.as_str() {
                "on" | "true" | "1" => true,
                "off" | "false" | "0" => false,
                _ => bail!("只能是 on 或 off"),
            };
            let mut c = Config::load(&dir).context("还没有加入服务器")?;
            c.auto_update = on;
            c.save(&dir)?;
            println!("自动升级已{}。", if on { "打开" } else { "关闭" });
            Ok(())
        }
        Some(Cmd::SelfUpdate { check }) => {
            if update::managed_elsewhere() {
                bail!("这份 worker 由包管理器管理，请用它升级");
            }
            // 后台服务在跑：交给它升级（它要换自己的程序并重启），这里跟着显示进度，等它换好再报版本
            let before = rt()?.block_on(control::call(&dir, "GET", "/status", None)).ok();
            match rt()?.block_on(control::call(&dir, "POST", "/update", Some(json!({"check": check})))) {
                Ok(_) => rt()?.block_on(follow_update(&dir, check, before))?,
                Err(_) if check => bail!("worker 没有在运行：先打开「登录时启动」（limon-worker install-service），再检查更新"),
                Err(_) => {
                    let sh = conn::new_shared(dir.clone());
                    match rt()?.block_on(update::check_and_apply(&sh))? {
                        Some(v) => println!("已升级到 {v}。"),
                        None => println!("已是最新版本 {}。", limon_proto::version()),
                    }
                }
            }
            Ok(())
        }
    }
}

/// 跟着后台服务的升级进度在终端上显示：检查 → 下载（进度条）→ 安装 → 服务重启后报新版本。
async fn follow_update(dir: &std::path::Path, check: bool, before: Option<serde_json::Value>) -> Result<()> {
    use std::io::Write;
    use std::time::{Duration, Instant};
    let old = before.as_ref().and_then(|v| v["version"].as_str()).unwrap_or(limon_proto::version()).to_string();
    let t0 = before.as_ref().and_then(|v| v["update"]["checked_at"].as_i64()).unwrap_or(0);
    match Config::load(dir).map(|c| c.server) {
        Some(s) if !s.is_empty() => eprintln!("正在检查新版本（服务器 {}、官网、GitHub）…", s.split('#').next().unwrap_or(&s)),
        _ => eprintln!("正在检查新版本…"),
    }
    let start = Instant::now();
    let mut started = false; // 已经看到这次检查开始（不是上回留下的状态）
    let mut shown_found = false;
    let mut progress = false;
    let mut installing = false;
    let mut last_draw = Instant::now() - Duration::from_secs(1);
    let end_line = |p: &mut bool| {
        if *p {
            eprintln!();
            *p = false;
        }
    };
    loop {
        if start.elapsed() > Duration::from_secs(1800) {
            end_line(&mut progress);
            bail!("等了 30 分钟还没升级完，稍后用 limon-worker status 查看");
        }
        tokio::time::sleep(Duration::from_millis(300)).await;
        let v = match control::call(dir, "GET", "/status", None).await {
            Ok(v) => v,
            // 安装时服务会退出重启：等它回来
            Err(_) if installing => continue,
            Err(e) => {
                end_line(&mut progress);
                return Err(e);
            }
        };
        let ver = v["version"].as_str().unwrap_or("").to_string();
        if ver != old && !ver.is_empty() {
            end_line(&mut progress);
            println!("已升级到 {ver}（原来是 {old}）。");
            return Ok(());
        }
        let u = &v["update"];
        let state = u["state"].as_str().unwrap_or("");
        if !started {
            started = matches!(state, "checking" | "downloading" | "installing") || u["checked_at"].as_i64().unwrap_or(0) > t0;
            if !started {
                continue;
            }
        }
        let latest = u["latest"].as_str().unwrap_or("");
        match state {
            "checking" => {}
            "downloading" => {
                if !shown_found && !latest.is_empty() && !u["source"].as_str().unwrap_or("").is_empty() {
                    let from = if u["source"].as_str() == Some("server") { "服务器" } else { "官网（不行再换 GitHub）" };
                    eprintln!("发现新版本 {latest}，从{from}下载");
                    shown_found = true;
                }
                let (done, total) = (u["done"].as_u64().unwrap_or(0), u["total"].as_u64().unwrap_or(0));
                let file = u["file"].as_str().unwrap_or("");
                if !file.is_empty() && last_draw.elapsed() >= Duration::from_millis(300) {
                    last_draw = Instant::now();
                    let mb = |b: u64| b as f64 / 1048576.0;
                    if total > 0 {
                        eprint!("\r下载 {file}  {:.1} / {:.1} MB  {:>3}%   ", mb(done), mb(total), done * 100 / total);
                    } else {
                        eprint!("\r下载 {file}  {:.1} MB   ", mb(done));
                    }
                    let _ = std::io::stderr().flush();
                    progress = true;
                }
            }
            "ready" => {
                end_line(&mut progress);
                if check {
                    println!("有新版本 {latest}（当前 {old}），已下载并验签好。运行 limon-worker self-update 升级");
                    return Ok(());
                }
                if u["kind"].as_str() == Some("linux_deb") {
                    println!("新版本 {latest} 已下载好，请在 Limon Worker 界面里按提示输入系统密码安装");
                    return Ok(());
                }
            }
            "installing" => {
                end_line(&mut progress);
                if !installing {
                    eprintln!("已下载并验签，正在安装并重启服务…");
                    installing = true;
                }
            }
            "failed" => {
                end_line(&mut progress);
                bail!("升级失败：{}", u["error"].as_str().unwrap_or(""));
            }
            _ => {
                // 检查完没有新版本
                end_line(&mut progress);
                println!("已是最新版本 {old}。");
                return Ok(());
            }
        }
    }
}

async fn run(dir: std::path::PathBuf) -> Result<()> {
    let sh = conn::new_shared(dir);
    tracing::info!("Limon Worker {} 启动，数据目录 {}", limon_proto::version(), sh.dir.display());
    let sh2 = sh.clone();
    tokio::spawn(async move {
        if let Err(e) = control::serve(sh2).await {
            tracing::warn!("本机控制接口启动失败：{e:#}");
        }
    });
    tokio::spawn(update::run(sh.clone()));
    let sh3 = sh.clone();
    tokio::spawn(async move {
        loop {
            limon_tools::fs::sweep_backups(&sh3.tools).await;
            tokio::time::sleep(std::time::Duration::from_secs(6 * 3600)).await;
        }
    });
    tokio::select! {
        _ = conn::run_forever(sh.clone()) => {}
        _ = tokio::signal::ctrl_c() => tracing::info!("收到停止信号"),
    }
    let _ = std::fs::remove_file(sh.dir.join("control.json"));
    Ok(())
}

/// 已经加入过时先确认要不要换成新身份。
fn confirm_rejoin(dir: &std::path::Path) -> Result<()> {
    if let Some(old) = Config::load(dir).filter(|c| c.joined()) {
        println!("这台电脑已经加入了 {}，在 Limon 里叫「{}」。", old.server.split('#').next().unwrap_or(&old.server), old.name);
        println!("重新加入会换成新的身份（注册码只能用一次，原来那台 worker 要在管理后台删掉）。");
        if !std::io::stdin().is_terminal() || !confirm("继续重新加入？")? {
            bail!("没有重新加入");
        }
    }
    Ok(())
}

/// 交互式问服务器地址（扫码加入用）。
fn ask_server() -> Result<String> {
    if !std::io::stdin().is_terminal() {
        bail!("请写上服务器地址：limon-worker join --qr <服务器地址>");
    }
    print!("服务器地址（例如 limon.example.com:8443，自签证书可带 #sha256- 指纹）：");
    std::io::stdout().flush()?;
    let mut s = String::new();
    std::io::stdin().lock().read_line(&mut s)?;
    let s = s.trim().to_string();
    if s.is_empty() {
        bail!("没有填服务器地址");
    }
    Ok(s)
}

async fn join(dir: &std::path::Path, code: &str, name: Option<String>) -> Result<()> {
    let (server, token) = config::parse_join_code(code)?;
    confirm_rejoin(dir)?;
    enroll(dir, &server, token, name).await
}

/// 用一次性注册令牌加入服务器，保存凭据并重启服务。
async fn enroll(dir: &std::path::Path, server: &str, token: String, name: Option<String>) -> Result<()> {
    let addr = limon_net::ServerAddr::parse(server)?;
    let key = limon_crypto::SignKey::generate();
    let hostname = hostname::get().map(|h| h.to_string_lossy().to_string()).unwrap_or_default();
    let req = limon_proto::worker::EnrollReq {
        token,
        name: name.unwrap_or_default(),
        hostname,
        os: limon_proto::release::current_os().into(),
        arch: limon_proto::release::current_arch().into(),
        sign_pub: limon_crypto::b64(&key.public()),
    };
    let http = addr.http_client(Some(std::time::Duration::from_secs(30)))?;
    let resp = http.post(format!("{}/api/worker/enroll", addr.base_url())).json(&req).send().await.with_context(|| format!("连不上服务器 {}", addr.base_url()))?;
    if !resp.status().is_success() {
        return Err(limon_net::api_error(resp).await);
    }
    let r: limon_proto::worker::EnrollResp = resp.json().await?;
    let old = Config::load(dir);
    let cfg = Config {
        server: addr.to_string_full(),
        worker_id: r.worker_id,
        name: r.name.clone(),
        sign_key: limon_crypto::b64(&key.to_bytes()),
        local_max_permission: old.as_ref().map(|c| c.local_max_permission).unwrap_or_default(),
        auto_update: true,
        browser: old.as_ref().map(|c| c.browser.clone()).unwrap_or_default(),
    };
    cfg.save(dir)?;
    let _ = std::fs::remove_file(dir.join("mcp.json"));
    println!("已加入服务器，这台电脑在 Limon 里叫「{}」。", r.name);
    if service::installed().is_some() {
        match service::control("restart") {
            Ok(()) => {
                println!("已重启服务。");
                wait_ready(dir);
            }
            Err(e) => println!("重启服务失败：{e:#}\n用 limon-worker restart-service 再试（开机自启的服务要 sudo）。"),
        }
    } else {
        println!("下一步：运行 limon-worker install-service 装成登录自启（或 limon-worker run 前台运行）。");
    }
    Ok(())
}

fn status_value(dir: &std::path::Path) -> Value {
    let running = rt().ok().and_then(|r| r.block_on(control::call(dir, "GET", "/status", None)).ok());
    let cfg = Config::load(dir);
    json!({
        "version": limon_proto::version(),
        "joined": cfg.as_ref().map(|c| c.joined()).unwrap_or(false),
        "server": cfg.as_ref().map(|c| c.server.clone()),
        "name": cfg.as_ref().map(|c| c.name.clone()),
        "local_max_permission": cfg.as_ref().map(|c| c.local_max_permission),
        "auto_update": cfg.as_ref().map(|c| c.auto_update).unwrap_or(true),
        "install_kind": update::kind().as_str(),
        "service": service::installed().map(|s| if s { "system" } else { "user" }),
        "service_active": service::active(),
        // 控制接口已经开过（服务启动过一会儿了）；这时还连不上就是服务没有响应
        "control_up": config::load_control(dir).is_some_and(|c| pid_alive(c.pid)),
        "running": running.is_some(),
        "live": running,
        "data_dir": dir.display().to_string(),
        "has_gui": limon_tools::has_gui(),
        "permissions": {"screen_recording": limon_tools::permissions().0, "accessibility": limon_tools::permissions().1},
    })
}

fn print_status(v: &Value) {
    println!("Limon Worker {}", v["version"].as_str().unwrap_or(""));
    if !v["joined"].as_bool().unwrap_or(false) {
        println!("  还没有加入服务器：运行 limon-worker join <注册码>，或 limon-worker join --qr 用手机扫码加入");
    } else {
        println!("  名字：{}", v["name"].as_str().unwrap_or(""));
        println!("  服务器：{}", v["server"].as_str().unwrap_or(""));
        let p = v["local_max_permission"].as_str().and_then(Permission::parse).unwrap_or_default();
        println!("  本机最高权限：{}", p.label());
    }
    println!("  服务：{}", match v["service"].as_str() { Some("system") => "已安装（开机自启，无头）", Some(_) => "已安装（登录后自启）", None => "未安装" });
    println!("  运行状态：{}", run_state(v));
    if let Some(m) = v.get("live").and_then(|l| l["mcp"].as_array()) {
        for x in m {
            println!("  MCP {}：{}{}", x["name"].as_str().unwrap_or(""), x["state"].as_str().unwrap_or(""), x["error"].as_str().filter(|e| !e.is_empty()).map(|e| format!("（{e}）")).unwrap_or_default());
        }
    }
    println!("  图形会话：{}", if v["has_gui"].as_bool().unwrap_or(false) { "有" } else { "没有（不能截屏和操作鼠标键盘）" });
    println!("  数据目录：{}", v["data_dir"].as_str().unwrap_or(""));
}

fn pid_alive(pid: u32) -> bool {
    #[cfg(unix)]
    {
        unsafe { libc::kill(pid as i32, 0) == 0 }
    }
    #[cfg(not(unix))]
    {
        let _ = pid;
        true
    }
}

/// 运行状态：本机控制接口连得上就看连接结果；连不上再问系统的服务管理器（刚启动时控制接口还没开）。
fn run_state(v: &Value) -> String {
    if let Some(l) = v.get("live").filter(|l| !l.is_null()) {
        let s = &l["status"];
        let err = s["last_error"].as_str().unwrap_or("");
        return if s["connected"].as_bool().unwrap_or(false) {
            "运行中，已连接服务器".into()
        } else if !v["joined"].as_bool().unwrap_or(false) {
            "运行中，等待加入服务器".into()
        } else if err.is_empty() {
            "运行中，正在连接服务器…".into()
        } else {
            format!("运行中，连不上服务器（{err}）")
        };
    }
    match (v["service"].as_str(), v["service_active"].as_bool()) {
        (Some(_), Some(true)) if v["control_up"].as_bool() == Some(true) => "服务在运行但没有响应（重启服务试试，并把最近日志发给开发者）".into(),
        (Some(_), Some(true)) => "服务正在启动…".into(),
        (Some(_), Some(false)) => "已停止".into(),
        (Some(_), None) => "没有运行".into(),
        (None, _) => "没有运行（还没装成服务）".into(),
    }
}

/// 启动、重启、加入之后等服务连上服务器再报告（最多 20 秒）
fn wait_ready(dir: &std::path::Path) {
    print!("等待服务连接服务器");
    let _ = std::io::stdout().flush();
    let end = std::time::Instant::now() + std::time::Duration::from_secs(20);
    let mut last = String::new();
    while std::time::Instant::now() < end {
        std::thread::sleep(std::time::Duration::from_millis(1000));
        let v = status_value(dir);
        last = run_state(&v);
        if v["live"]["status"]["connected"].as_bool() == Some(true) {
            println!("\n已连接服务器 {}。", v["server"].as_str().unwrap_or("").split('#').next().unwrap_or(""));
            return;
        }
        if v["service_active"].as_bool() == Some(false) {
            break;
        }
        print!(".");
        let _ = std::io::stdout().flush();
    }
    println!("\n还没有连上：{last}。稍后在菜单里看「运行状态」，或选「查看最近日志」找原因。");
}

fn confirm(prompt: &str) -> Result<bool> {
    print!("{prompt}（y/N）");
    std::io::stdout().flush()?;
    let mut c = String::new();
    std::io::stdin().lock().read_line(&mut c)?;
    Ok(matches!(c.trim(), "y" | "Y" | "yes"))
}

fn kv(list: &[String]) -> Result<Vec<KeyValue>> {
    list.iter()
        .map(|s| {
            let (k, v) = s.split_once('=').ok_or_else(|| anyhow::anyhow!("格式要 KEY=VALUE：{s}"))?;
            Ok(KeyValue { key: k.trim().into(), value: v.into() })
        })
        .collect()
}

fn browser_cmd(dir: &std::path::Path, cmd: BrowserCmd) -> Result<()> {
    let rt = rt()?;
    let live = |method: &str, path: &str, body: Option<Value>| rt.block_on(control::call(dir, method, path, body)).ok();
    // 服务没在运行时直接改配置文件
    let edit = |f: &dyn Fn(&mut config::BrowserCfg)| -> Result<()> {
        let mut c = Config::load(dir).context("还没有加入服务器")?;
        f(&mut c.browser);
        c.save(dir)
    };
    match cmd {
        BrowserCmd::Status => {
            let cfg = Config::load(dir).map(|c| c.browser).unwrap_or_default();
            let v = live("GET", "/browser", None);
            let engine = v.as_ref().and_then(|v| v["status"]["engine"].as_str().map(|s| s.to_string())).unwrap_or_else(|| browser::engine::describe(dir));
            let running = v.as_ref().and_then(|v| v["status"]["running"].as_bool()).unwrap_or(false);
            println!("内置浏览器");
            println!("  允许 AI 使用：{}", if cfg.enabled { "是" } else { "否" });
            println!("  显示窗口：{}", if cfg.headed { "是" } else { "否（后台运行）" });
            println!("  内核：{engine}");
            println!("  正在运行：{}", if running { "是" } else { "否" });
            println!("  一直允许的网站：{}", if cfg.always_sites.is_empty() { "无".to_string() } else { cfg.always_sites.join("、") });
            println!("  配置目录：{}", dir.join("browser").join("profile").display());
        }
        BrowserCmd::Enable | BrowserCmd::Disable => {
            let on = matches!(cmd, BrowserCmd::Enable);
            if live("PUT", "/browser", Some(json!({"enabled": on}))).is_none() {
                edit(&|b| b.enabled = on)?;
            }
            println!("已{} AI 使用浏览器。", if on { "允许" } else { "关闭" });
        }
        BrowserCmd::ShowWindow { on_off } => {
            let on = match on_off.as_str() {
                "on" | "yes" | "true" | "1" => true,
                "off" | "no" | "false" | "0" => false,
                _ => bail!("只能写 on 或 off"),
            };
            if live("PUT", "/browser", Some(json!({"headed": on}))).is_none() {
                edit(&|b| b.headed = on)?;
            }
            println!("{}", if on { "已设为显示浏览器窗口（下次打开浏览器时生效）。" } else { "已设为后台运行。" });
        }
        BrowserCmd::Sites => {
            let cfg = Config::load(dir).map(|c| c.browser).unwrap_or_default();
            if cfg.always_sites.is_empty() {
                println!("还没有「一直允许」的网站。");
            }
            for s in cfg.always_sites {
                println!("{s}");
            }
        }
        BrowserCmd::RemoveSite { site } => {
            let path = format!("/browser/sites/{}", site.replace('/', "%2F"));
            if live("DELETE", &path, None).is_none() {
                edit(&|b| b.always_sites.retain(|s| *s != site))?;
            }
            println!("已删除 {site}。");
        }
        BrowserCmd::ClearData => {
            if live("POST", "/browser/clear", None).is_none() {
                let p = dir.join("browser").join("profile");
                if p.exists() {
                    std::fs::remove_dir_all(&p).context("清除失败（浏览器可能还开着）")?;
                }
            }
            println!("已清除浏览器数据。");
        }
    }
    Ok(())
}

fn mcp_cmd(dir: &std::path::Path, cmd: McpCmd) -> Result<()> {
    let rt = rt()?;
    let list = || -> Vec<limon_proto::worker::McpServerFull> { config::load_mcp_cache(dir) };
    let find = |name: &str| list().into_iter().find(|m| m.id == name || m.config.name == name);
    let send = |method: &str, path: &str, body: Option<Value>, op: config::PendingOp| -> Result<()> {
        match rt.block_on(control::call(dir, method, path, body)) {
            Ok(_) => println!("已提交，服务器确认后生效（limon-worker mcp list 查看）。"),
            Err(_) => {
                let mut p = config::load_pending(dir);
                p.push(op);
                config::save_pending(dir, &p);
                println!("worker 服务没在运行，已记下，下次连上服务器时同步。");
            }
        }
        Ok(())
    };
    match cmd {
        McpCmd::List { json: as_json } => {
            let live = rt.block_on(control::call(dir, "GET", "/status", None)).ok();
            if as_json {
                let offline: Vec<Value> = list()
                    .into_iter()
                    .map(|m| {
                        let mut v = serde_json::to_value(&m.config).unwrap_or(json!({}));
                        v["id"] = json!(m.id);
                        v["state"] = json!("not_running");
                        v
                    })
                    .collect();
                println!("{}", serde_json::to_string_pretty(&live.map(|l| l["mcp"].clone()).unwrap_or_else(|| json!(offline)))?);
                return Ok(());
            }
            let items = list();
            if items.is_empty() {
                println!("还没有 MCP 服务器。");
            }
            let states: std::collections::HashMap<String, Value> = live.and_then(|l| l["mcp"].as_array().cloned()).unwrap_or_default().into_iter().map(|x| (x["id"].as_str().unwrap_or("").to_string(), x)).collect();
            for m in items {
                let st = states.get(&m.id);
                let target = if m.config.transport == McpTransport::Http { m.config.url.clone() } else { format!("{} {}", m.config.command, m.config.args.join(" ")) };
                println!("{}{}  {}  {}", m.config.name, if m.config.enabled { "" } else { "（已停用）" }, st.and_then(|s| s["state"].as_str()).unwrap_or("未运行"), target);
            }
            Ok(())
        }
        McpCmd::Add { name, url, env, header, cwd, trusted, command } => {
            let m = match url {
                Some(u) => McpServerInput { name, enabled: true, trusted, transport: McpTransport::Http, url: u, headers: kv(&header)?, ..Default::default() },
                None => {
                    let (c, args) = command.split_first().ok_or_else(|| anyhow::anyhow!("请在 -- 后面写命令，或用 --url"))?;
                    McpServerInput { name, enabled: true, trusted, transport: McpTransport::Stdio, command: c.clone(), args: args.to_vec(), env: kv(&env)?, cwd: cwd.unwrap_or_default(), ..Default::default() }
                }
            };
            send("POST", "/mcp", Some(serde_json::to_value(&m)?), config::PendingOp::Upsert { id: None, server: m })
        }
        McpCmd::Edit { name, new_name, url, env, header, cwd, trusted, command } => {
            let mut m = find(&name).ok_or_else(|| anyhow::anyhow!("没有叫 {name} 的 MCP"))?;
            if let Some(n) = new_name {
                m.config.name = n;
            }
            if let Some(u) = url {
                m.config.transport = McpTransport::Http;
                m.config.url = u;
            }
            if let Some((c, args)) = command.split_first() {
                m.config.transport = McpTransport::Stdio;
                m.config.command = c.clone();
                m.config.args = args.to_vec();
            }
            if !env.is_empty() {
                m.config.env = kv(&env)?;
            }
            if !header.is_empty() {
                m.config.headers = kv(&header)?;
            }
            if let Some(c) = cwd {
                m.config.cwd = c;
            }
            if let Some(t) = trusted {
                m.config.trusted = t;
            }
            send("PUT", &format!("/mcp/{}", m.id), Some(serde_json::to_value(&m.config)?), config::PendingOp::Upsert { id: Some(m.id.clone()), server: m.config })
        }
        McpCmd::Rm { name } => {
            let m = find(&name).ok_or_else(|| anyhow::anyhow!("没有叫 {name} 的 MCP"))?;
            send("DELETE", &format!("/mcp/{}", m.id), None, config::PendingOp::Delete { id: m.id.clone() })
        }
        McpCmd::Enable { name } => toggle(dir, &rt, find(&name), true, &name),
        McpCmd::Disable { name } => toggle(dir, &rt, find(&name), false, &name),
    }
}

fn toggle(dir: &std::path::Path, rt: &tokio::runtime::Runtime, m: Option<limon_proto::worker::McpServerFull>, enabled: bool, name: &str) -> Result<()> {
    let mut m = m.ok_or_else(|| anyhow::anyhow!("没有叫 {name} 的 MCP"))?;
    m.config.enabled = enabled;
    match rt.block_on(control::call(dir, "PUT", &format!("/mcp/{}", m.id), Some(serde_json::to_value(&m.config)?))) {
        Ok(_) => println!("已{}。", if enabled { "启用" } else { "停用" }),
        Err(_) => {
            let mut p = config::load_pending(dir);
            p.push(config::PendingOp::Upsert { id: Some(m.id), server: m.config });
            config::save_pending(dir, &p);
            println!("worker 服务没在运行，已记下，下次连上服务器时同步。");
        }
    }
    Ok(())
}

/// 终端里不带参数运行：简单的数字菜单。
fn menu(dir: &std::path::Path) -> Result<()> {
    let stdin = std::io::stdin();
    loop {
        let v = status_value(dir);
        println!();
        print_status(&v);
        if v["service"].as_str() == Some("system") && !config::is_root() && cfg!(unix) {
            println!("  提示：开机自启的服务以 root 运行，它的状态和设置要用 sudo limon-worker 打开菜单查看");
        }
        println!();
        let joined = v["joined"].as_bool().unwrap_or(false);
        let svc = v["service"].as_str();
        let system = svc == Some("system");
        let running = v["running"].as_bool().unwrap_or(false) || v["service_active"].as_bool() == Some(true);
        let mut items: Vec<(&str, &str)> = Vec::new();
        if !joined {
            items.push(("join", "加入服务器（粘贴注册码）"));
            items.push(("qr-join", "扫码加入（用手机 Limon 扫一扫）"));
        }
        match svc {
            None => {
                if v["has_gui"].as_bool().unwrap_or(false) {
                    items.push(("install", "装成登录自启的服务（能截屏、操作鼠标键盘）"));
                }
                items.push(("install-system", "装成开机自启的无头服务（需要 root / 管理员）"));
            }
            Some(_) => {
                if running {
                    items.push(("restart", "重启服务"));
                    items.push(("stop", "停止服务"));
                } else {
                    items.push(("start", "启动服务"));
                }
                items.push(("uninstall", "卸载服务"));
            }
        }
        if joined {
            items.push(("perm", "设置本机最高权限"));
            items.push(("mcp", "查看 MCP 服务器"));
        }
        items.push(("logs", "查看最近日志"));
        items.push(("update", "检查更新"));
        if joined {
            items.push(("leave", "退出服务器"));
        }
        for (i, (_, t)) in items.iter().enumerate() {
            println!("  {}. {t}", i + 1);
        }
        println!("  0. 退出");
        print!("选择：");
        std::io::stdout().flush()?;
        let mut line = String::new();
        if stdin.lock().read_line(&mut line)? == 0 {
            return Ok(());
        }
        let n: usize = match line.trim().parse() {
            Ok(n) => n,
            Err(_) => continue,
        };
        if n == 0 {
            return Ok(());
        }
        let Some((k, _)) = items.get(n - 1) else { continue };
        println!();
        let exe = std::env::current_exe()?;
        // 开机自启的服务归 root 管：不是 root 时用 sudo 跑子命令（终端里输入密码）
        let call = |args: &[&str], as_root: bool| -> bool {
            let mut c = if as_root && !config::is_root() && cfg!(unix) {
                let mut c = std::process::Command::new("sudo");
                c.arg(&exe);
                c
            } else {
                std::process::Command::new(&exe)
            };
            c.args(args).status().is_ok_and(|s| s.success())
        };
        match *k {
            "join" => {
                print!("注册码：");
                std::io::stdout().flush()?;
                let mut c = String::new();
                stdin.lock().read_line(&mut c)?;
                if c.trim().is_empty() {
                    continue;
                }
                call(&["join", c.trim()], system);
            }
            "qr-join" => {
                call(&["join", "--qr"], system);
            }
            "install" => {
                call(&["install-service"], false);
            }
            "install-system" => {
                call(&["install-service", "--system"], true);
            }
            "start" => {
                call(&["start-service"], system);
            }
            "restart" => {
                call(&["restart-service"], system);
            }
            "stop" => {
                call(&["stop-service"], system);
            }
            "uninstall" => {
                if confirm("卸载服务？卸载后这台电脑不再自动运行 worker，加入的服务器信息保留")? {
                    call(&["uninstall-service"], system);
                } else {
                    continue;
                }
            }
            "perm" => {
                print!("1. 完全信任  2. 危险操作需确认  3. 只读：");
                std::io::stdout().flush()?;
                let mut c = String::new();
                stdin.lock().read_line(&mut c)?;
                let l = match c.trim() {
                    "1" => "full",
                    "2" => "confirm",
                    "3" => "readonly",
                    _ => continue,
                };
                call(&["permission", l], system);
            }
            "mcp" => {
                call(&["mcp", "list"], system);
            }
            "logs" => {
                call(&["logs"], system);
            }
            "update" => {
                call(&["self-update"], system);
            }
            "leave" => {
                if confirm("退出服务器？会清除本机凭据并卸载服务，之后要用新的注册码重新加入")? {
                    call(&["leave"], system);
                } else {
                    continue;
                }
            }
            _ => {}
        }
        print!("\n按回车返回菜单");
        std::io::stdout().flush()?;
        let mut c = String::new();
        if stdin.lock().read_line(&mut c)? == 0 {
            return Ok(());
        }
    }
}
