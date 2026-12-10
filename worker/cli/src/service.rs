//! 装成开机 / 登录自启（docs/spec.md 5.2）。
//! 默认（有头）：macOS LaunchAgent、Windows 登录时的计划任务、Linux `systemd --user`。
//! `--system`（无头）：macOS LaunchDaemon、Windows 开机时以 SYSTEM 运行的计划任务、Linux systemd 系统服务。

use anyhow::{bail, Context, Result};
use std::path::PathBuf;
use std::process::Command;

#[cfg_attr(windows, allow(dead_code))]
pub const LABEL: &str = "cn.lemonit.limon.worker";
#[cfg(windows)]
const TASK: &str = "Limon Worker";

fn exe() -> Result<PathBuf> {
    Ok(std::env::current_exe()?.canonicalize().unwrap_or(std::env::current_exe()?))
}

fn run(cmd: &mut Command) -> Result<String> {
    let out = cmd.output().with_context(|| format!("运行 {:?} 失败", cmd))?;
    if !out.status.success() {
        let msg = format!("{}\n{}", text(&out.stderr).trim(), text(&out.stdout).trim());
        bail!("{}", friendly(msg.trim()));
    }
    Ok(text(&out.stdout))
}

/// 系统命令的输出转成文字。Windows 的 schtasks 等按控制台代码页（中文系统是 GBK）输出，不是 UTF-8。
fn text(b: &[u8]) -> String {
    if let Ok(s) = std::str::from_utf8(b) {
        return s.to_string();
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::Globalization::{MultiByteToWideChar, CP_OEMCP};
        if b.len() < i32::MAX as usize {
            let n = unsafe { MultiByteToWideChar(CP_OEMCP, 0, b.as_ptr(), b.len() as i32, std::ptr::null_mut(), 0) };
            if n > 0 {
                let mut w = vec![0u16; n as usize];
                let n = unsafe { MultiByteToWideChar(CP_OEMCP, 0, b.as_ptr(), b.len() as i32, w.as_mut_ptr(), n) };
                if n > 0 {
                    return String::from_utf16_lossy(&w[..n as usize]);
                }
            }
        }
    }
    String::from_utf8_lossy(b).to_string()
}

/// 常见失败换成说得清的中文（原文附在后面）。
fn friendly(msg: &str) -> String {
    let m = msg.to_lowercase();
    if msg.contains("拒绝访问") || m.contains("access is denied") {
        return format!("没有权限创建计划任务（{msg}）");
    }
    if msg.is_empty() {
        return "系统命令执行失败".into();
    }
    msg.to_string()
}

#[cfg(target_os = "macos")]
fn plist_path(system: bool) -> PathBuf {
    if system {
        PathBuf::from(format!("/Library/LaunchDaemons/{LABEL}.plist"))
    } else {
        PathBuf::from(limon_tools::home_dir()).join(format!("Library/LaunchAgents/{LABEL}.plist"))
    }
}

#[cfg(all(unix, not(target_os = "macos")))]
fn unit_path(system: bool) -> PathBuf {
    if system {
        PathBuf::from("/etc/systemd/system/limon-worker.service")
    } else {
        std::env::var("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from(limon_tools::home_dir()).join(".config")).join("systemd/user/limon-worker.service")
    }
}

/// 现在装的是哪种（None = 没装）。
pub fn installed() -> Option<bool> {
    #[cfg(target_os = "macos")]
    {
        if plist_path(true).exists() {
            return Some(true);
        }
        if plist_path(false).exists() {
            return Some(false);
        }
        None
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if unit_path(true).exists() {
            return Some(true);
        }
        if unit_path(false).exists() {
            return Some(false);
        }
        None
    }
    #[cfg(windows)]
    {
        let out = Command::new("schtasks").args(["/Query", "/TN", TASK, "/XML"]).output().ok()?;
        if !out.status.success() {
            return None;
        }
        Some(text(&out.stdout).contains("S-1-5-18"))
    }
}

pub fn install(system: bool) -> Result<()> {
    if system && !crate::config::is_root() {
        bail!("--system 需要 root / 管理员权限（Linux、macOS 用 sudo）");
    }
    let exe = exe()?;
    let data = if system { crate::config::system_data_dir() } else { crate::config::user_data_dir() };
    std::fs::create_dir_all(&data)?;
    #[cfg(target_os = "macos")]
    {
        let p = plist_path(system);
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d)?;
        }
        let log = data.join("worker.log");
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>{LABEL}</string>
<key>ProgramArguments</key><array><string>{}</string><string>run</string></array>
<key>EnvironmentVariables</key><dict><key>LIMON_WORKER_DATA</key><string>{}</string><key>LIMON_SUPERVISED</key><string>1</string></dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>StandardOutPath</key><string>{}</string>
<key>StandardErrorPath</key><string>{}</string>
</dict></plist>
"#,
            xml(&exe.display().to_string()),
            xml(&data.display().to_string()),
            xml(&log.display().to_string()),
            xml(&log.display().to_string())
        );
        let _ = Command::new("launchctl").args(["unload", "-w"]).arg(&p).output();
        std::fs::write(&p, plist)?;
        run(Command::new("launchctl").args(["load", "-w"]).arg(&p))?;
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let p = unit_path(system);
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d)?;
        }
        let unit = format!(
            "[Unit]\nDescription=Limon Worker\nAfter=network-online.target\nWants=network-online.target\n\n[Service]\nExecStart={} run\nEnvironment=LIMON_WORKER_DATA={}\nEnvironment=LIMON_SUPERVISED=1\nRestart=always\nRestartSec=3\n\n[Install]\nWantedBy={}\n",
            exe.display(),
            data.display(),
            if system { "multi-user.target" } else { "default.target" }
        );
        std::fs::write(&p, unit)?;
        let ctl = |args: &[&str]| -> Result<String> {
            let mut c = Command::new("systemctl");
            if !system {
                c.arg("--user");
            }
            run(c.args(args))
        };
        ctl(&["daemon-reload"])?;
        ctl(&["enable", "--now", "limon-worker.service"])?;
        ctl(&["restart", "limon-worker.service"])?;
        if !system {
            // 用户退出登录后也保持运行
            let _ = Command::new("loginctl").args(["enable-linger"]).output();
        }
    }
    #[cfg(windows)]
    {
        // 数据目录：SYSTEM 运行时自动用系统目录，用户运行时用用户目录（config::data_dir）。
        // 用 XML 建任务：`/SC ONLOGON` 建的是「任何用户登录时」触发器，普通权限（包括没提权的管理员）建不了，
        // 会报「拒绝访问」；`/RL HIGHEST` 同样要提权。登录触发器限定为当前用户、以普通权限运行就不用提权。
        // 另外 schtasks 默认的 72 小时运行时限和用电池时不启动 / 停止都要关掉。
        let _ = &data;
        let user = format!("{}\\{}", std::env::var("USERDOMAIN").unwrap_or_default(), std::env::var("USERNAME").unwrap_or_default());
        let (trigger, principal) = if system {
            (
                "<BootTrigger><Enabled>true</Enabled></BootTrigger>".to_string(),
                "<Principal id=\"Author\"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal>".to_string(),
            )
        } else {
            (
                format!("<LogonTrigger><Enabled>true</Enabled><UserId>{}</UserId></LogonTrigger>", xml(&user)),
                format!("<Principal id=\"Author\"><UserId>{}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal>", xml(&user)),
            )
        };
        let task = format!(
            r#"<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
<RegistrationInfo><Description>Limon Worker</Description></RegistrationInfo>
<Triggers>{trigger}</Triggers>
<Principals>{principal}</Principals>
<Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><AllowHardTerminate>true</AllowHardTerminate><StartWhenAvailable>true</StartWhenAvailable><RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable><IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings><AllowStartOnDemand>true</AllowStartOnDemand><Enabled>true</Enabled><Hidden>false</Hidden><RunOnlyIfIdle>false</RunOnlyIfIdle><WakeToRun>false</WakeToRun><ExecutionTimeLimit>PT0S</ExecutionTimeLimit><Priority>7</Priority></Settings>
<Actions Context="Author"><Exec><Command>{}</Command><Arguments>run --supervised</Arguments></Exec></Actions>
</Task>
"#,
            xml(&exe.display().to_string())
        );
        // schtasks /XML 要 UTF-16 带 BOM 的文件
        let mut bytes = vec![0xFF, 0xFE];
        for u in task.encode_utf16() {
            bytes.extend_from_slice(&u.to_le_bytes());
        }
        let f = std::env::temp_dir().join(format!("limon-worker-task-{}.xml", std::process::id()));
        std::fs::write(&f, bytes)?;
        let r = run(Command::new("schtasks").args(["/Create", "/F", "/TN", TASK, "/XML"]).arg(&f));
        let _ = std::fs::remove_file(&f);
        r?;
        let _ = Command::new("schtasks").args(["/Run", "/TN", TASK]).output();
    }
    Ok(())
}

#[cfg(any(target_os = "macos", windows))]
fn xml(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

pub fn uninstall() -> Result<()> {
    let Some(system) = installed() else { bail!("没有安装服务") };
    #[cfg(target_os = "macos")]
    {
        let p = plist_path(system);
        let _ = Command::new("launchctl").args(["unload", "-w"]).arg(&p).output();
        std::fs::remove_file(&p)?;
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let mut c = Command::new("systemctl");
        if !system {
            c.arg("--user");
        }
        let _ = c.args(["disable", "--now", "limon-worker.service"]).output();
        std::fs::remove_file(unit_path(system))?;
    }
    #[cfg(windows)]
    {
        let _ = system;
        let _ = Command::new("schtasks").args(["/End", "/TN", TASK]).output();
        run(Command::new("schtasks").args(["/Delete", "/F", "/TN", TASK]))?;
    }
    Ok(())
}

pub fn control(action: &str) -> Result<()> {
    let Some(system) = installed() else { bail!("没有安装服务，先运行 limon-worker install-service") };
    #[cfg(target_os = "macos")]
    {
        let p = plist_path(system);
        match action {
            "start" => run(Command::new("launchctl").args(["load", "-w"]).arg(&p)).map(|_| ()),
            "stop" => run(Command::new("launchctl").args(["unload"]).arg(&p)).map(|_| ()),
            _ => {
                let _ = Command::new("launchctl").args(["unload"]).arg(&p).output();
                run(Command::new("launchctl").args(["load", "-w"]).arg(&p)).map(|_| ())
            }
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let mut c = Command::new("systemctl");
        if !system {
            c.arg("--user");
        }
        run(c.args([action, "limon-worker.service"])).map(|_| ())
    }
    #[cfg(windows)]
    {
        let _ = system;
        match action {
            "start" => run(Command::new("schtasks").args(["/Run", "/TN", TASK])).map(|_| ()),
            "stop" => run(Command::new("schtasks").args(["/End", "/TN", TASK])).map(|_| ()),
            _ => {
                let _ = Command::new("schtasks").args(["/End", "/TN", TASK]).output();
                run(Command::new("schtasks").args(["/Run", "/TN", TASK])).map(|_| ())
            }
        }
    }
}

/// 服务现在是不是在运行（None = 没装，或这个系统上查不到）。
pub fn active() -> Option<bool> {
    let system = installed()?;
    #[cfg(target_os = "macos")]
    {
        let domain = if system { "system".to_string() } else { format!("gui/{}", unsafe { libc::getuid() }) };
        let out = Command::new("launchctl").args(["print", &format!("{domain}/{LABEL}")]).output().ok()?;
        if !out.status.success() {
            return Some(false);
        }
        Some(text(&out.stdout).lines().any(|l| l.trim() == "state = running"))
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let mut c = Command::new("systemctl");
        if !system {
            c.arg("--user");
        }
        Some(c.args(["is-active", "--quiet", "limon-worker.service"]).status().ok()?.success())
    }
    #[cfg(windows)]
    {
        let _ = system;
        None
    }
}
