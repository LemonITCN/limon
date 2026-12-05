//! 截屏、鼠标键盘、剪贴板（需要图形会话）。

use crate::{arg_str, fail, image_result, ok, Ctx, ShotInfo};
use limon_proto::worker::ToolResult;
use serde_json::{json, Value};

pub fn available() -> bool {
    #[cfg(target_os = "linux")]
    {
        std::env::var_os("DISPLAY").is_some() || std::env::var_os("WAYLAND_DISPLAY").is_some()
    }
    #[cfg(not(target_os = "linux"))]
    {
        xcap::Monitor::all().map(|m| !m.is_empty()).unwrap_or(false)
    }
}

pub async fn run(ctx: &Ctx, tool: &str, args: &Value) -> ToolResult {
    let args = args.clone();
    let last = *ctx.last_shot.lock();
    let tool = tool.to_string();
    // 这些系统接口都是阻塞的，而且 macOS 上要求在同一线程里用，放进阻塞线程
    let r = tokio::task::spawn_blocking(move || -> (ToolResult, Option<ShotInfo>) {
        match tool.as_str() {
            "list_displays" => (list_displays(), None),
            "screenshot" => screenshot(&args),
            "mouse" => (mouse(&args, last), None),
            "keyboard" => (keyboard(&args), None),
            "clipboard_read" => (clipboard_read(), None),
            "clipboard_write" => (clipboard_write(&args), None),
            _ => (fail("未知工具"), None),
        }
    })
    .await;
    match r {
        Ok((res, shot)) => {
            if let Some(s) = shot {
                *ctx.last_shot.lock() = Some(s);
            }
            res
        }
        Err(e) => fail(format!("执行失败：{e}")),
    }
}

fn monitors() -> Result<Vec<xcap::Monitor>, String> {
    let mut v = xcap::Monitor::all().map_err(|e| format!("读不到显示器：{e}（macOS 需要在「隐私与安全性 → 屏幕录制」里允许 Limon Worker）"))?;
    v.sort_by_key(|m| (!m.is_primary().unwrap_or(false), m.x().unwrap_or(0), m.y().unwrap_or(0)));
    Ok(v)
}

fn list_displays() -> ToolResult {
    match monitors() {
        Err(e) => fail(e),
        Ok(ms) => {
            let mut out = String::new();
            for (i, m) in ms.iter().enumerate() {
                out.push_str(&format!(
                    "{i}：{}{}，{}x{}，位置 ({}, {})，缩放 {}\n",
                    m.name().unwrap_or_default(),
                    if m.is_primary().unwrap_or(false) { "（主显示器）" } else { "" },
                    m.width().unwrap_or(0),
                    m.height().unwrap_or(0),
                    m.x().unwrap_or(0),
                    m.y().unwrap_or(0),
                    m.scale_factor().unwrap_or(1.0)
                ));
            }
            ok(out)
        }
    }
}

fn screenshot(args: &Value) -> (ToolResult, Option<ShotInfo>) {
    let ms = match monitors() {
        Ok(m) => m,
        Err(e) => return (fail(e), None),
    };
    let idx = args.get("display").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
    let Some(m) = ms.get(idx).or_else(|| ms.first()) else { return (fail("没有显示器"), None) };
    let img = match m.capture_image() {
        Ok(i) => i,
        Err(e) => return (fail(format!("截屏失败：{e}（macOS 需要「屏幕录制」授权）")), None),
    };
    // 逻辑尺寸（鼠标坐标系）
    let lw = m.width().unwrap_or(img.width()) as f64;
    let (ox, oy) = (m.x().unwrap_or(0) as f64, m.y().unwrap_or(0) as f64);
    let dynimg = image::DynamicImage::ImageRgba8(img);
    let small = if dynimg.width() > 1568 || dynimg.height() > 1568 { dynimg.resize(1568, 1568, image::imageops::FilterType::Triangle) } else { dynimg };
    let scale = lw / small.width() as f64;
    let mut buf = std::io::Cursor::new(Vec::new());
    if let Err(e) = small.to_rgb8().write_to(&mut buf, image::ImageFormat::Jpeg) {
        return (fail(format!("编码失败：{e}")), None);
    }
    let (w, h) = (small.width(), small.height());
    (
        image_result(format!("截图 {w}x{h}（显示器 {idx}）。之后 mouse 的坐标用这张图上的像素。"), "screenshot.jpg", "image/jpeg", &buf.into_inner(), json!({"width": w, "height": h})),
        Some(ShotInfo { origin_x: ox, origin_y: oy, scale }),
    )
}

fn to_screen(last: Option<ShotInfo>, x: f64, y: f64) -> (i32, i32) {
    match last {
        Some(s) => ((s.origin_x + x * s.scale).round() as i32, (s.origin_y + y * s.scale).round() as i32),
        None => (x.round() as i32, y.round() as i32),
    }
}

fn enigo() -> Result<enigo::Enigo, String> {
    enigo::Enigo::new(&enigo::Settings::default()).map_err(|e| format!("无法控制鼠标键盘：{e}（macOS 需要在「隐私与安全性 → 辅助功能」里允许 Limon Worker）"))
}

fn mouse(args: &Value, last: Option<ShotInfo>) -> ToolResult {
    use enigo::{Axis, Button, Coordinate, Direction, Mouse};
    let mut e = match enigo() {
        Ok(e) => e,
        Err(x) => return fail(x),
    };
    let action = arg_str(args, "action");
    let x = args.get("x").and_then(|v| v.as_f64());
    let y = args.get("y").and_then(|v| v.as_f64());
    let mv = |e: &mut enigo::Enigo, x: f64, y: f64| -> Result<(i32, i32), String> {
        let (sx, sy) = to_screen(last, x, y);
        e.move_mouse(sx, sy, Coordinate::Abs).map_err(|er| format!("移动鼠标失败：{er}"))?;
        Ok((sx, sy))
    };
    let r: Result<String, String> = (|| {
        if let (Some(x), Some(y)) = (x, y) {
            mv(&mut e, x, y)?;
            std::thread::sleep(std::time::Duration::from_millis(40));
        } else if action != "scroll" {
            return Err("请给出 x、y".into());
        }
        match action {
            "move" => Ok("已移动鼠标".into()),
            "click" => e.button(Button::Left, Direction::Click).map(|_| "已点击".into()).map_err(|x| x.to_string()),
            "double_click" => {
                e.button(Button::Left, Direction::Click).map_err(|x| x.to_string())?;
                std::thread::sleep(std::time::Duration::from_millis(60));
                e.button(Button::Left, Direction::Click).map(|_| "已双击".into()).map_err(|x| x.to_string())
            }
            "right_click" => e.button(Button::Right, Direction::Click).map(|_| "已右键点击".into()).map_err(|x| x.to_string()),
            "drag" => {
                let (tx, ty) = (args.get("to_x").and_then(|v| v.as_f64()).ok_or("请给出 to_x")?, args.get("to_y").and_then(|v| v.as_f64()).ok_or("请给出 to_y")?);
                e.button(Button::Left, Direction::Press).map_err(|x| x.to_string())?;
                std::thread::sleep(std::time::Duration::from_millis(80));
                for i in 1..=10 {
                    let f = i as f64 / 10.0;
                    let (cx, cy) = (x.unwrap_or(0.0) + (tx - x.unwrap_or(0.0)) * f, y.unwrap_or(0.0) + (ty - y.unwrap_or(0.0)) * f);
                    mv(&mut e, cx, cy)?;
                    std::thread::sleep(std::time::Duration::from_millis(20));
                }
                e.button(Button::Left, Direction::Release).map(|_| "已拖动".into()).map_err(|x| x.to_string())
            }
            "scroll" => {
                let sy = args.get("scroll_y").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let sx = args.get("scroll_x").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                if sy != 0 {
                    e.scroll(sy, Axis::Vertical).map_err(|x| x.to_string())?;
                }
                if sx != 0 {
                    e.scroll(sx, Axis::Horizontal).map_err(|x| x.to_string())?;
                }
                Ok("已滚动".into())
            }
            other => Err(format!("不支持的鼠标动作：{other}")),
        }
    })();
    match r {
        Ok(s) => ok(s),
        Err(x) => fail(x),
    }
}

fn parse_key(k: &str) -> Option<enigo::Key> {
    use enigo::Key;
    let k = k.trim().to_lowercase();
    Some(match k.as_str() {
        "cmd" | "command" | "meta" | "win" | "super" | "windows" => Key::Meta,
        "ctrl" | "control" => Key::Control,
        "alt" | "option" | "opt" => Key::Alt,
        "shift" => Key::Shift,
        "enter" | "return" => Key::Return,
        "tab" => Key::Tab,
        "esc" | "escape" => Key::Escape,
        "backspace" => Key::Backspace,
        "delete" | "del" => Key::Delete,
        "space" => Key::Space,
        "up" => Key::UpArrow,
        "down" => Key::DownArrow,
        "left" => Key::LeftArrow,
        "right" => Key::RightArrow,
        "home" => Key::Home,
        "end" => Key::End,
        "pageup" => Key::PageUp,
        "pagedown" => Key::PageDown,
        "capslock" => Key::CapsLock,
        "f1" => Key::F1,
        "f2" => Key::F2,
        "f3" => Key::F3,
        "f4" => Key::F4,
        "f5" => Key::F5,
        "f6" => Key::F6,
        "f7" => Key::F7,
        "f8" => Key::F8,
        "f9" => Key::F9,
        "f10" => Key::F10,
        "f11" => Key::F11,
        "f12" => Key::F12,
        s if s.chars().count() == 1 => Key::Unicode(s.chars().next()?),
        _ => return None,
    })
}

fn keyboard(args: &Value) -> ToolResult {
    use enigo::{Direction, Keyboard};
    let mut e = match enigo() {
        Ok(e) => e,
        Err(x) => return fail(x),
    };
    let text = arg_str(args, "text");
    let keys = arg_str(args, "keys");
    if !text.is_empty() {
        if let Err(x) = e.text(text) {
            return fail(format!("输入失败：{x}"));
        }
        return ok(format!("已输入 {} 个字", text.chars().count()));
    }
    if keys.is_empty() {
        return fail("请给出 text 或 keys");
    }
    let parts: Vec<&str> = keys.split('+').collect();
    let mut parsed = Vec::new();
    for p in &parts {
        match parse_key(p) {
            Some(k) => parsed.push(k),
            None => return fail(format!("不认识的按键：{p}")),
        }
    }
    let (mods, last) = parsed.split_at(parsed.len() - 1);
    let r: Result<(), enigo::InputError> = (|| {
        for m in mods {
            e.key(*m, Direction::Press)?;
        }
        e.key(last[0], Direction::Click)?;
        for m in mods.iter().rev() {
            e.key(*m, Direction::Release)?;
        }
        Ok(())
    })();
    match r {
        Ok(()) => ok(format!("已按下 {keys}")),
        Err(x) => fail(format!("按键失败：{x}")),
    }
}

fn clipboard_read() -> ToolResult {
    match arboard::Clipboard::new().and_then(|mut c| c.get_text()) {
        Ok(t) => ok(crate::clip(t, 64 * 1024)),
        Err(e) => fail(format!("读取剪贴板失败：{e}")),
    }
}

fn clipboard_write(args: &Value) -> ToolResult {
    match arboard::Clipboard::new().and_then(|mut c| c.set_text(arg_str(args, "text").to_string())) {
        Ok(()) => ok("已写入剪贴板"),
        Err(e) => fail(format!("写入剪贴板失败：{e}")),
    }
}
