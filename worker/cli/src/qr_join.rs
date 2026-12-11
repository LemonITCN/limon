//! 扫码加入（docs/api.md 4.3）：终端里显示二维码，用手机 Limon 扫码确认后拿一次性注册令牌。

use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::io::Write;
use std::time::Duration;

/// 过期后最多自动刷新几次二维码
const MAX_REFRESH: u32 = 3;
const POLL_EVERY: Duration = Duration::from_millis(1500);

/// 扫码流程：返回（服务器地址含指纹，注册令牌）。
pub async fn run(server: &str, name: Option<&str>) -> Result<(String, String)> {
    let addr = limon_net::ServerAddr::parse(server)?;
    let http = addr.http_client(Some(Duration::from_secs(20)))?;
    let base = addr.base_url();
    let hostname = hostname::get().map(|h| h.to_string_lossy().to_string()).unwrap_or_default();
    let display = name.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| hostname.clone());
    let body = json!({"name": display, "platform": format!("{} {}", limon_proto::release::current_os(), limon_proto::release::current_arch()), "hostname": hostname});
    enable_ansi();
    let mut refreshed = 0;
    loop {
        let resp = http.post(format!("{base}/api/worker/qr-join")).json(&body).send().await.with_context(|| format!("连不上服务器 {base}"))?;
        if !resp.status().is_success() {
            return Err(limon_net::api_error(resp).await);
        }
        let c: Value = resp.json().await?;
        let (id, code, key) = (c["id"].as_str().unwrap_or(""), c["code"].as_str().unwrap_or(""), c["poll_key"].as_str().unwrap_or(""));
        if id.is_empty() || code.is_empty() || key.is_empty() {
            bail!("服务器返回的内容不对，请确认服务器版本支持扫码加入");
        }
        println!();
        print!("{}", render(&format!("limon://worker?id={id}&c={code}"))?);
        println!("用手机 Limon 首页右上角 + → 扫一扫");
        let _ = std::io::stdout().flush();
        let mut scanned = false;
        // 服务器上 5 分钟过期；网络一直不通时也不要无限等
        let deadline = std::time::Instant::now() + Duration::from_secs(330);
        loop {
            tokio::time::sleep(POLL_EVERY).await;
            if std::time::Instant::now() > deadline {
                break;
            }
            let r = match http.get(format!("{base}/api/worker/qr-join/{id}")).query(&[("key", key)]).send().await {
                Ok(r) if r.status().is_success() => r.json::<Value>().await.unwrap_or(Value::Null),
                Ok(r) if r.status().as_u16() == 429 => continue,
                Ok(r) => return Err(limon_net::api_error(r).await),
                // 网络偶尔抖动：继续等
                Err(_) => continue,
            };
            match r["status"].as_str().unwrap_or("") {
                "pending" => {}
                "scanned" => {
                    if !scanned {
                        scanned = true;
                        let who = r["user"]["display_name"].as_str().filter(|s| !s.is_empty()).or(r["user"]["username"].as_str()).unwrap_or("");
                        if who.is_empty() {
                            println!("已扫码，请在手机上确认");
                        } else {
                            println!("{who} 已扫码，请在手机上确认");
                        }
                    }
                }
                "approved" => {
                    let t = r["enroll_token"].as_str().unwrap_or("").to_string();
                    if t.is_empty() {
                        bail!("服务器没有返回注册令牌，请重试");
                    }
                    println!("已在手机上确认，正在加入…");
                    return Ok((addr.to_string_full(), t));
                }
                "denied" => bail!("已在手机上取消加入"),
                _ => break,
            }
        }
        refreshed += 1;
        if refreshed > MAX_REFRESH {
            bail!("二维码多次过期，请重新运行 limon-worker join --qr");
        }
        println!("二维码已过期，已自动刷新（{refreshed}/{MAX_REFRESH}）");
    }
}

/// 终端字符画二维码：Unicode 半块字符，一个字符画上下两个模块。
/// 固定白底黑码（ANSI 颜色），深色终端也能扫。
pub fn render(text: &str) -> Result<String> {
    use qrcodegen::{QrCode, QrCodeEcc};
    let qr = QrCode::encode_text(text, QrCodeEcc::Low).map_err(|_| anyhow::anyhow!("二维码内容太长"))?;
    let border = 2;
    let size = qr.size();
    let dark = |x: i32, y: i32| x >= 0 && y >= 0 && x < size && y < size && qr.get_module(x, y);
    let mut out = String::new();
    let mut y = -border;
    while y < size + border {
        // 前景黑、背景亮白：黑色模块用前景色画
        out.push_str("\x1b[30;107m");
        for x in -border..size + border {
            out.push(match (dark(x, y), dark(x, y + 1)) {
                (true, true) => '█',
                (true, false) => '▀',
                (false, true) => '▄',
                (false, false) => ' ',
            });
        }
        out.push_str("\x1b[0m\n");
        y += 2;
    }
    Ok(out)
}

/// Windows 老控制台要先打开 ANSI 转义支持。
#[cfg(windows)]
fn enable_ansi() {
    use windows_sys::Win32::System::Console::{GetConsoleMode, GetStdHandle, SetConsoleMode, ENABLE_VIRTUAL_TERMINAL_PROCESSING, STD_OUTPUT_HANDLE};
    unsafe {
        let h = GetStdHandle(STD_OUTPUT_HANDLE);
        let mut mode = 0;
        if GetConsoleMode(h, &mut mode) != 0 {
            SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        }
    }
}
#[cfg(not(windows))]
fn enable_ansi() {}

#[cfg(test)]
mod tests {
    #[test]
    fn render_qr() {
        let s = super::render("limon://worker?id=abcdefghijklmnop&c=abcdefghijklmnop").unwrap();
        assert!(s.contains('▀') || s.contains('▄'));
        assert!(s.lines().count() > 10);
    }
}
