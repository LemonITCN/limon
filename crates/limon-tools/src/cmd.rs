//! 执行命令。

use crate::{arg_str, clip, expand, fail, Ctx};
use limon_proto::worker::ToolResult;
use serde_json::Value;
use std::process::Stdio;
use std::time::Duration;
use tokio::io::AsyncReadExt;

const MAX_OUT: usize = 64 * 1024;

pub async fn run_command(ctx: &Ctx, args: &Value) -> ToolResult {
    let command = arg_str(args, "command");
    if command.trim().is_empty() {
        return fail("命令是空的");
    }
    let timeout = args.get("timeout_s").and_then(|v| v.as_u64()).unwrap_or(120).clamp(1, 1800);
    let cwd = {
        let c = arg_str(args, "cwd");
        if c.is_empty() {
            std::path::PathBuf::from(&ctx.home)
        } else {
            expand(ctx, c)
        }
    };
    if !cwd.is_dir() {
        return fail(format!("工作目录不存在：{}", cwd.display()));
    }
    let shell = arg_str(args, "shell");
    let mut cmd = build(command, shell);
    cmd.current_dir(&cwd).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
    cmd.env("LIMON", "1");
    #[cfg(windows)]
    {
        cmd.creation_flags(0x08000000);
    }
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => return fail(format!("启动失败：{e}")),
    };
    let mut out = child.stdout.take().expect("stdout");
    let mut err = child.stderr.take().expect("stderr");
    let read_out = async {
        let mut b = Vec::new();
        let _ = out.read_to_end(&mut b).await;
        b
    };
    let read_err = async {
        let mut b = Vec::new();
        let _ = err.read_to_end(&mut b).await;
        b
    };
    let r = tokio::time::timeout(Duration::from_secs(timeout), async {
        let (o, e, s) = tokio::join!(read_out, read_err, child.wait());
        (o, e, s)
    })
    .await;
    match r {
        Err(_) => {
            let _ = child.kill().await;
            fail(format!("命令执行超过 {timeout} 秒，已结束。需要长时间运行的程序请放到后台（如 nohup … &）或调大 timeout_s"))
        }
        Ok((o, e, status)) => {
            let code = status.map(|s| s.code().unwrap_or(-1)).unwrap_or(-1);
            let o = decode(&o);
            let e = decode(&e);
            let mut text = format!("退出码 {code}");
            if !o.trim().is_empty() {
                text.push_str("\n[输出]\n");
                text.push_str(o.trim_end());
            }
            if !e.trim().is_empty() {
                text.push_str("\n[错误输出]\n");
                text.push_str(e.trim_end());
            }
            if o.trim().is_empty() && e.trim().is_empty() {
                text.push_str("（没有输出）");
            }
            ToolResult { ok: code == 0, text: clip(text, MAX_OUT), ..Default::default() }
        }
    }
}

fn build(command: &str, shell: &str) -> tokio::process::Command {
    #[cfg(windows)]
    {
        match shell {
            "cmd" => {
                let mut c = tokio::process::Command::new("cmd");
                c.arg("/D").arg("/C").arg(format!("chcp 65001>nul & {command}"));
                c
            }
            "bash" | "sh" => {
                let mut c = tokio::process::Command::new(shell);
                c.arg("-c").arg(command);
                c
            }
            _ => {
                let mut c = tokio::process::Command::new("powershell");
                c.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command"]).arg(format!(
                    "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; $OutputEncoding=[System.Text.Encoding]::UTF8; {command}"
                ));
                c
            }
        }
    }
    #[cfg(not(windows))]
    {
        let sh = match shell {
            "bash" => "bash".to_string(),
            "sh" => "sh".to_string(),
            _ => std::env::var("SHELL").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| "/bin/sh".into()),
        };
        let mut c = tokio::process::Command::new(&sh);
        // 登录 shell，才能拿到用户的 PATH（Homebrew 等）
        if sh.ends_with("zsh") || sh.ends_with("bash") {
            c.arg("-lc");
        } else {
            c.arg("-c");
        }
        c.arg(command);
        c
    }
}

/// 解码命令输出：UTF-8 优先，Windows 上退回系统代码页（GBK 常见）。
fn decode(b: &[u8]) -> String {
    match std::str::from_utf8(b) {
        Ok(s) => s.to_string(),
        Err(_) => String::from_utf8_lossy(b).into_owned(),
    }
}
