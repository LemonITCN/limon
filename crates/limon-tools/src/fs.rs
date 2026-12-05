//! 文件工具。

use crate::{arg_str, clip, expand, fail, image_result, ok, Ctx};
use limon_proto::worker::ToolResult;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

const MAX_READ: usize = 256 * 1024;

fn is_image(p: &Path) -> Option<&'static str> {
    match p.extension().and_then(|e| e.to_str()).map(|e| e.to_lowercase()).as_deref() {
        Some("png") => Some("image/png"),
        Some("jpg") | Some("jpeg") => Some("image/jpeg"),
        Some("gif") => Some("image/gif"),
        Some("webp") => Some("image/webp"),
        Some("bmp") => Some("image/bmp"),
        _ => None,
    }
}

pub async fn read_file(ctx: &Ctx, args: &Value) -> ToolResult {
    let p = expand(ctx, arg_str(args, "path"));
    let meta = match tokio::fs::metadata(&p).await {
        Ok(m) => m,
        Err(e) => return fail(format!("读不了 {}：{e}", p.display())),
    };
    if meta.is_dir() {
        return fail(format!("{} 是目录，请用 list_dir", p.display()));
    }
    if let Some(mime) = is_image(&p) {
        if meta.len() > 30 << 20 {
            return fail("图片太大（超过 30 MB）");
        }
        let data = match tokio::fs::read(&p).await {
            Ok(d) => d,
            Err(e) => return fail(format!("读取失败：{e}")),
        };
        // 太大的图片缩小再给模型
        let (data, mime) = tokio::task::spawn_blocking(move || shrink(&data, mime)).await.unwrap_or_else(|_| (Vec::new(), "image/png"));
        if data.is_empty() {
            return fail("图片解码失败");
        }
        return image_result(format!("图片 {}（{} 字节）", p.display(), meta.len()), p.file_name().and_then(|n| n.to_str()).unwrap_or("image"), mime, &data, json!({}));
    }
    let data = match tokio::fs::read(&p).await {
        Ok(d) => d,
        Err(e) => return fail(format!("读取失败：{e}")),
    };
    if data.iter().take(8000).any(|b| *b == 0) {
        return fail(format!("{} 是二进制文件（{} 字节），不能当文本读", p.display(), data.len()));
    }
    let text = String::from_utf8_lossy(&data);
    let offset = args.get("offset").and_then(|v| v.as_u64()).unwrap_or(1).max(1) as usize;
    let limit = args.get("limit").and_then(|v| v.as_u64()).unwrap_or(2000).clamp(1, 20000) as usize;
    let total = text.lines().count();
    let mut out = String::new();
    for (i, l) in text.lines().enumerate().skip(offset - 1).take(limit) {
        out.push_str(&format!("{:>6}\t{}\n", i + 1, l));
        if out.len() > MAX_READ {
            out.push_str("…（超过 256 KB，后面的请用 offset 继续读）\n");
            break;
        }
    }
    let end = (offset - 1 + limit).min(total);
    if end < total {
        out.push_str(&format!("（共 {total} 行，这里是 {offset}–{end} 行）"));
    }
    ok(if out.is_empty() { "（空文件）".into() } else { out })
}

fn shrink(data: &[u8], mime: &'static str) -> (Vec<u8>, &'static str) {
    let Ok(img) = image::load_from_memory(data) else { return (Vec::new(), mime) };
    if img.width() <= 1568 && img.height() <= 1568 && data.len() < 4 << 20 && mime != "image/bmp" {
        return (data.to_vec(), mime);
    }
    let img = img.resize(1568, 1568, image::imageops::FilterType::Triangle);
    let mut out = std::io::Cursor::new(Vec::new());
    if img.to_rgb8().write_to(&mut out, image::ImageFormat::Jpeg).is_err() {
        return (Vec::new(), mime);
    }
    (out.into_inner(), "image/jpeg")
}

/// 改写前把旧文件备份（保留 7 天）。
async fn backup(ctx: &Ctx, p: &Path) {
    if !p.is_file() {
        return;
    }
    let ts = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let name: String = p.display().to_string().chars().map(|c| if c.is_alphanumeric() || c == '.' || c == '-' { c } else { '_' }).collect();
    let dest = ctx.backup_dir.join(format!("{ts}")).join(&name[name.len().saturating_sub(180)..]);
    if let Some(d) = dest.parent() {
        let _ = tokio::fs::create_dir_all(d).await;
    }
    let _ = tokio::fs::copy(p, dest).await;
}

/// 清理 7 天前的备份。
pub async fn sweep_backups(ctx: &Ctx) {
    let Ok(mut rd) = tokio::fs::read_dir(&ctx.backup_dir).await else { return };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    while let Ok(Some(e)) = rd.next_entry().await {
        if let Ok(ts) = e.file_name().to_string_lossy().parse::<u64>() {
            if now.saturating_sub(ts) > 7 * 86400 {
                let _ = tokio::fs::remove_dir_all(e.path()).await;
            }
        }
    }
}

pub async fn write_file(ctx: &Ctx, args: &Value) -> ToolResult {
    let p = expand(ctx, arg_str(args, "path"));
    let data: Vec<u8> = if let Some(b) = args.get("content_b64").and_then(|v| v.as_str()) {
        match limon_crypto::unb64(b) {
            Ok(d) => d,
            Err(_) => return fail("内容不是合法的 base64"),
        }
    } else {
        arg_str(args, "content").as_bytes().to_vec()
    };
    if let Some(d) = p.parent() {
        if let Err(e) = tokio::fs::create_dir_all(d).await {
            return fail(format!("建目录失败：{e}"));
        }
    }
    let existed = p.exists();
    backup(ctx, &p).await;
    match tokio::fs::write(&p, &data).await {
        Ok(()) => ok(format!("已{} {}（{} 字节）", if existed { "覆盖" } else { "写入" }, p.display(), data.len())),
        Err(e) => fail(format!("写入失败：{e}")),
    }
}

pub async fn edit_file(ctx: &Ctx, args: &Value) -> ToolResult {
    let p = expand(ctx, arg_str(args, "path"));
    let old = arg_str(args, "old_text");
    let new = arg_str(args, "new_text");
    if old.is_empty() {
        return fail("old_text 不能为空");
    }
    let text = match tokio::fs::read_to_string(&p).await {
        Ok(t) => t,
        Err(e) => return fail(format!("读不了 {}：{e}", p.display())),
    };
    let n = text.matches(old).count();
    let all = args.get("replace_all").and_then(|v| v.as_bool()).unwrap_or(false);
    if n == 0 {
        return fail("文件里找不到 old_text（注意空格、缩进和换行要完全一致）");
    }
    if n > 1 && !all {
        return fail(format!("old_text 在文件里出现了 {n} 次，请多带一些上下文让它唯一，或设 replace_all"));
    }
    let out = if all { text.replace(old, new) } else { text.replacen(old, new, 1) };
    backup(ctx, &p).await;
    match tokio::fs::write(&p, out).await {
        Ok(()) => ok(format!("已修改 {}（替换 {} 处）", p.display(), if all { n } else { 1 })),
        Err(e) => fail(format!("写入失败：{e}")),
    }
}

fn fmt_size(n: u64) -> String {
    if n >= 1 << 30 {
        format!("{:.1} GB", n as f64 / (1u64 << 30) as f64)
    } else if n >= 1 << 20 {
        format!("{:.1} MB", n as f64 / (1u64 << 20) as f64)
    } else if n >= 1024 {
        format!("{:.1} KB", n as f64 / 1024.0)
    } else {
        format!("{n} B")
    }
}

fn fmt_time(t: std::time::SystemTime) -> String {
    let secs = t.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    let days = secs / 86400;
    // 简单的 UTC 日期
    let (y, m, d) = civil(days);
    format!("{y:04}-{m:02}-{d:02}")
}

fn civil(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

pub async fn list_dir(ctx: &Ctx, args: &Value) -> ToolResult {
    let p = expand(ctx, arg_str(args, "path"));
    let mut rd = match tokio::fs::read_dir(&p).await {
        Ok(r) => r,
        Err(e) => return fail(format!("打不开 {}：{e}", p.display())),
    };
    let mut items = Vec::new();
    while let Ok(Some(e)) = rd.next_entry().await {
        let name = e.file_name().to_string_lossy().to_string();
        let meta = e.metadata().await.ok();
        let is_dir = meta.as_ref().map(|m| m.is_dir()).unwrap_or(false);
        let size = meta.as_ref().map(|m| m.len()).unwrap_or(0);
        let modified = meta.as_ref().and_then(|m| m.modified().ok()).map(fmt_time).unwrap_or_default();
        items.push((is_dir, name, size, modified));
        if items.len() >= 2000 {
            break;
        }
    }
    items.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.to_lowercase().cmp(&b.1.to_lowercase())));
    let mut out = format!("{}（{} 项{}）\n", p.display(), items.len(), if items.len() >= 2000 { "，只列前 2000 项" } else { "" });
    for (d, n, s, m) in items {
        if d {
            out.push_str(&format!("[目录] {n}/  {m}\n"));
        } else {
            out.push_str(&format!("       {n}  {}  {m}\n", fmt_size(s)));
        }
    }
    ok(clip(out, 64 * 1024))
}

pub async fn search_files(ctx: &Ctx, args: &Value) -> ToolResult {
    let root = expand(ctx, arg_str(args, "path"));
    let glob = arg_str(args, "glob").to_string();
    let re = arg_str(args, "content_regex").to_string();
    let max = args.get("max_results").and_then(|v| v.as_u64()).unwrap_or(200).clamp(1, 2000) as usize;
    let data_dir = ctx.data_dir.clone();
    let r = tokio::task::spawn_blocking(move || -> Result<String, String> {
        let matcher = if glob.is_empty() { None } else { Some(globset::Glob::new(&glob).map_err(|e| format!("glob 不对：{e}"))?.compile_matcher()) };
        let regex = if re.is_empty() { None } else { Some(regex::Regex::new(&re).map_err(|e| format!("正则不对：{e}"))?) };
        let mut out = Vec::new();
        let started = std::time::Instant::now();
        for e in ignore::WalkBuilder::new(&root).hidden(false).git_ignore(true).build().flatten() {
            if started.elapsed().as_secs() > 60 {
                out.push("…（搜索超过 60 秒，结果不完整）".to_string());
                break;
            }
            let p = e.path();
            if p.starts_with(&data_dir) || !e.file_type().map(|t| t.is_file()).unwrap_or(false) {
                continue;
            }
            if let Some(m) = &matcher {
                let rel = p.strip_prefix(&root).unwrap_or(p);
                if !m.is_match(rel) && !m.is_match(p.file_name().unwrap_or_default()) {
                    continue;
                }
            }
            match &regex {
                None => out.push(p.display().to_string()),
                Some(r) => {
                    if e.metadata().map(|m| m.len() > 5 << 20).unwrap_or(true) {
                        continue;
                    }
                    let Ok(t) = std::fs::read_to_string(p) else { continue };
                    for (i, l) in t.lines().enumerate() {
                        if r.is_match(l) {
                            out.push(format!("{}:{}: {}", p.display(), i + 1, l.chars().take(300).collect::<String>()));
                            if out.len() >= max {
                                break;
                            }
                        }
                    }
                }
            }
            if out.len() >= max {
                out.push(format!("…（只显示前 {max} 条）"));
                break;
            }
        }
        Ok(if out.is_empty() { "没有找到".into() } else { out.join("\n") })
    })
    .await;
    match r {
        Ok(Ok(s)) => ok(clip(s, 64 * 1024)),
        Ok(Err(e)) => fail(e),
        Err(e) => fail(format!("搜索失败：{e}")),
    }
}

pub async fn move_path(ctx: &Ctx, args: &Value) -> ToolResult {
    let from = expand(ctx, arg_str(args, "from"));
    let to = expand(ctx, arg_str(args, "to"));
    if !from.exists() {
        return fail(format!("{} 不存在", from.display()));
    }
    let to: PathBuf = if to.is_dir() { to.join(from.file_name().unwrap_or_default()) } else { to };
    if to.exists() {
        return fail(format!("{} 已存在，不会覆盖", to.display()));
    }
    if let Some(d) = to.parent() {
        let _ = tokio::fs::create_dir_all(d).await;
    }
    match tokio::fs::rename(&from, &to).await {
        Ok(()) => ok(format!("已移动到 {}", to.display())),
        Err(_) => {
            // 跨磁盘：只支持文件复制后删除
            if from.is_file() {
                match tokio::fs::copy(&from, &to).await {
                    Ok(_) => {
                        let _ = tokio::fs::remove_file(&from).await;
                        ok(format!("已移动到 {}", to.display()))
                    }
                    Err(e) => fail(format!("移动失败：{e}")),
                }
            } else {
                fail("跨磁盘移动目录请用 run_command")
            }
        }
    }
}

pub async fn delete_path(ctx: &Ctx, args: &Value) -> ToolResult {
    let p = expand(ctx, arg_str(args, "path"));
    if !p.exists() {
        return fail(format!("{} 不存在", p.display()));
    }
    let p2 = p.clone();
    match tokio::task::spawn_blocking(move || trash::delete(&p2)).await {
        Ok(Ok(())) => ok(format!("已把 {} 移到回收站 / 废纸篓", p.display())),
        _ => {
            // 没有回收站（服务器、无头 Linux）：文件先备份再删
            if p.is_file() {
                backup(ctx, &p).await;
                match tokio::fs::remove_file(&p).await {
                    Ok(()) => ok(format!("已删除 {}（7 天内可从备份恢复）", p.display())),
                    Err(e) => fail(format!("删除失败：{e}")),
                }
            } else {
                match tokio::fs::remove_dir_all(&p).await {
                    Ok(()) => ok(format!("已删除目录 {}", p.display())),
                    Err(e) => fail(format!("删除失败：{e}")),
                }
            }
        }
    }
}

/// 驱动器 / 挂载点（浏览器的根）。
fn drives(ctx: &Ctx) -> Vec<limon_proto::api::FsEntry> {
    use limon_proto::api::FsEntry;
    let mut v = Vec::new();
    let mut add = |name: String, path: String| {
        if !v.iter().any(|e: &FsEntry| e.path == path) {
            v.push(FsEntry { name, path, is_dir: true, is_drive: true, ..Default::default() });
        }
    };
    if !ctx.home.is_empty() {
        add("主目录".into(), ctx.home.clone());
    }
    #[cfg(windows)]
    {
        for l in b'A'..=b'Z' {
            let p = format!("{}:\\", l as char);
            if std::path::Path::new(&p).exists() {
                add(format!("{}:", l as char), p);
            }
        }
    }
    #[cfg(not(windows))]
    {
        add("/".into(), "/".into());
        let disks = sysinfo::Disks::new_with_refreshed_list();
        for d in disks.list() {
            let m = d.mount_point().display().to_string();
            let skip = m.starts_with("/System/Volumes") || m.starts_with("/proc") || m.starts_with("/sys") || m.starts_with("/run") || m.starts_with("/dev") || m.starts_with("/snap") || m.starts_with("/boot") || m == "/";
            if !skip {
                let name = d.name().to_string_lossy().to_string();
                add(if name.is_empty() { m.clone() } else { format!("{name}（{m}）") }, m);
            }
        }
    }
    v
}

/// 给客户端的文件浏览器用：path 为空时列驱动器，否则列目录（文件夹在前）。返回 JSON 文本。
pub async fn fs_list(ctx: &Ctx, args: &Value) -> ToolResult {
    use limon_proto::api::{FsEntry, FsListing};
    let path = arg_str(args, "path").trim().to_string();
    if path.is_empty() {
        let l = FsListing { path: String::new(), parent: None, entries: drives(ctx), truncated: false, home: ctx.home.clone() };
        return ok(serde_json::to_string(&l).unwrap_or_default());
    }
    let p = expand(ctx, &path);
    if p.starts_with(&ctx.data_dir) {
        return fail("不能浏览 Limon 自己的数据目录");
    }
    let mut rd = match tokio::fs::read_dir(&p).await {
        Ok(r) => r,
        Err(e) => return fail(format!("打不开 {}：{e}", p.display())),
    };
    let mut entries = Vec::new();
    let mut truncated = false;
    while let Ok(Some(e)) = rd.next_entry().await {
        if entries.len() >= 5000 {
            truncated = true;
            break;
        }
        let full = e.path();
        if full.starts_with(&ctx.data_dir) {
            continue;
        }
        let meta = e.metadata().await.ok();
        let modified = meta.as_ref().and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis() as i64).unwrap_or(0);
        entries.push(FsEntry {
            name: e.file_name().to_string_lossy().to_string(),
            path: full.display().to_string(),
            is_dir: meta.as_ref().map(|m| m.is_dir()).unwrap_or(false),
            size: meta.as_ref().map(|m| m.len() as i64).unwrap_or(0),
            modified,
            is_drive: false,
        });
    }
    entries.sort_by(|a, b| b.is_dir.cmp(&a.is_dir).then(a.name.to_lowercase().cmp(&b.name.to_lowercase())));
    let parent = p.parent().map(|x| x.display().to_string()).filter(|x| !x.is_empty() && *x != p.display().to_string());
    let l = FsListing { path: p.display().to_string(), parent, entries, truncated, home: ctx.home.clone() };
    ok(serde_json::to_string(&l).unwrap_or_default())
}

/// 不写路径时文件存到哪：「下载/Limon/<名字>」，重名加序号。
pub fn default_download_path(ctx: &Ctx, name: &str) -> PathBuf {
    let safe: String = name.chars().map(|c| if matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') || c.is_control() { '_' } else { c }).collect();
    let safe = if safe.trim().is_empty() { "file".to_string() } else { safe };
    let dir = PathBuf::from(&ctx.home).join("Downloads").join("Limon");
    let mut p = dir.join(&safe);
    let (stem, ext) = match safe.rsplit_once('.') {
        Some((s, e)) if !s.is_empty() => (s.to_string(), format!(".{e}")),
        _ => (safe.clone(), String::new()),
    };
    let mut i = 2;
    while p.exists() {
        p = dir.join(format!("{stem} ({i}){ext}"));
        i += 1;
    }
    p
}
