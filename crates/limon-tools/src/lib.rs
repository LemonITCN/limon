//! worker 上的电脑控制工具（docs/spec.md 5.4）。服务器发来的工具调用在这里执行。

mod cmd;
pub mod fs;
#[cfg(feature = "gui")]
mod gui;
mod sys;

use limon_proto::worker::{InlineFile, ToolResult};
use serde_json::Value;
use std::path::PathBuf;

/// 工具执行环境。
pub struct Ctx {
    /// worker 数据目录（工具不可读写）
    pub data_dir: PathBuf,
    /// 写文件前的备份目录
    pub backup_dir: PathBuf,
    pub home: String,
    /// 最近一次截图的坐标换算
    pub last_shot: parking_lot::Mutex<Option<ShotInfo>>,
}

#[derive(Clone, Copy, Debug)]
pub struct ShotInfo {
    /// 截图左上角在全局坐标系里的位置（逻辑坐标）
    pub origin_x: f64,
    pub origin_y: f64,
    /// 截图像素 → 逻辑坐标
    pub scale: f64,
}

impl Ctx {
    pub fn new(data_dir: PathBuf) -> Self {
        let home = home_dir();
        Ctx { backup_dir: data_dir.join("backups"), data_dir, home, last_shot: parking_lot::Mutex::new(None) }
    }

    pub fn limon_dirs(&self) -> Vec<String> {
        vec![self.data_dir.display().to_string()]
    }
}

pub fn home_dir() -> String {
    std::env::var("HOME").or_else(|_| std::env::var("USERPROFILE")).unwrap_or_default()
}

/// macOS 上本进程的「屏幕录制」「辅助功能」授权（其他系统总是 true）。
pub fn permissions() -> (bool, bool) {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGPreflightScreenCaptureAccess() -> bool;
        }
        #[link(name = "ApplicationServices", kind = "framework")]
        extern "C" {
            fn AXIsProcessTrusted() -> bool;
        }
        unsafe { (CGPreflightScreenCaptureAccess(), AXIsProcessTrusted()) }
    }
    #[cfg(not(target_os = "macos"))]
    {
        (true, true)
    }
}

/// 这台机器有没有可用的图形会话。
pub fn has_gui() -> bool {
    #[cfg(not(feature = "gui"))]
    {
        false
    }
    #[cfg(feature = "gui")]
    {
        gui::available()
    }
}

pub(crate) fn ok(text: impl Into<String>) -> ToolResult {
    ToolResult { ok: true, text: text.into(), ..Default::default() }
}

pub(crate) fn fail(text: impl Into<String>) -> ToolResult {
    ToolResult { ok: false, text: text.into(), ..Default::default() }
}

pub(crate) fn image_result(text: impl Into<String>, name: &str, mime: &str, data: &[u8], meta: Value) -> ToolResult {
    ToolResult { ok: true, text: text.into(), images: vec![InlineFile { name: name.into(), mime: mime.into(), data: limon_crypto::b64(data) }], meta, ..Default::default() }
}

pub(crate) fn arg_str<'a>(args: &'a Value, k: &str) -> &'a str {
    args.get(k).and_then(|v| v.as_str()).unwrap_or("")
}

/// 执行一个内置工具（风险检查已由调用方做过）。
pub async fn run(ctx: &Ctx, tool: &str, args: &Value) -> ToolResult {
    match tool {
        "run_command" => cmd::run_command(ctx, args).await,
        "read_file" => fs::read_file(ctx, args).await,
        "write_file" => fs::write_file(ctx, args).await,
        "edit_file" => fs::edit_file(ctx, args).await,
        "list_dir" => fs::list_dir(ctx, args).await,
        "search_files" => fs::search_files(ctx, args).await,
        "move_path" => fs::move_path(ctx, args).await,
        "delete_path" => fs::delete_path(ctx, args).await,
        "fs_list" => fs::fs_list(ctx, args).await,
        "open" => {
            let t = arg_str(args, "target").to_string();
            match tokio::task::spawn_blocking(move || open::that_detached(&t)).await {
                Ok(Ok(())) => ok(format!("已打开 {}", arg_str(args, "target"))),
                Ok(Err(e)) => fail(format!("打开失败：{e}")),
                Err(e) => fail(format!("打开失败：{e}")),
            }
        }
        "system_info" => sys::system_info(ctx).await,
        "list_processes" => sys::list_processes(args).await,
        "kill_process" => sys::kill_process(args).await,
        "wait" => {
            let s = args.get("seconds").and_then(|v| v.as_f64()).unwrap_or(1.0).clamp(0.0, 60.0);
            tokio::time::sleep(std::time::Duration::from_millis((s * 1000.0) as u64)).await;
            ok(format!("已等待 {s} 秒"))
        }
        "list_displays" | "screenshot" | "mouse" | "keyboard" | "clipboard_read" | "clipboard_write" => {
            #[cfg(feature = "gui")]
            {
                if !gui::available() {
                    return fail("这台电脑当前没有图形会话（服务模式或无人登录），不能截屏和操作鼠标键盘");
                }
                gui::run(ctx, tool, args).await
            }
            #[cfg(not(feature = "gui"))]
            {
                let _ = ctx;
                fail("这个 worker 是无头版本，不支持截屏、鼠标键盘和剪贴板")
            }
        }
        _ => fail(format!("worker 不认识这个工具：{tool}")),
    }
}

/// 截取过长的输出：保留首尾。
pub(crate) fn clip(s: String, max: usize) -> String {
    if s.len() <= max {
        return s;
    }
    let head = max * 2 / 3;
    let mut h = head;
    while !s.is_char_boundary(h) {
        h -= 1;
    }
    let mut t = s.len() - (max - head);
    while !s.is_char_boundary(t) {
        t += 1;
    }
    format!("{}\n…（中间省略 {} 字节）…\n{}", &s[..h], t - h, &s[t..])
}

/// 展开 `~`；相对路径相对用户主目录（与 run_command 的默认工作目录一致，不受 worker 进程自己的当前目录影响）。
pub(crate) fn expand(ctx: &Ctx, p: &str) -> PathBuf {
    let p = p.trim();
    if p == "~" || p.is_empty() {
        return PathBuf::from(&ctx.home);
    }
    if let Some(rest) = p.strip_prefix("~/").or_else(|| p.strip_prefix("~\\")) {
        return PathBuf::from(&ctx.home).join(rest);
    }
    let pb = PathBuf::from(p);
    if pb.is_absolute() || ctx.home.is_empty() {
        pb
    } else {
        PathBuf::from(&ctx.home).join(pb)
    }
}
