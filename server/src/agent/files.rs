//! 附件转成模型能读的文字：PDF、Word、表格、文本（docs/spec.md 14）。

const MAX_TEXT: usize = 200 * 1024;

fn clip(mut s: String) -> String {
    if s.len() > MAX_TEXT {
        let mut cut = MAX_TEXT;
        while !s.is_char_boundary(cut) {
            cut -= 1;
        }
        s.truncate(cut);
        s.push_str("\n…（内容太长，已截断）");
    }
    s
}

fn is_text_mime(mime: &str, name: &str) -> bool {
    let ext = name.rsplit('.').next().unwrap_or("").to_lowercase();
    mime.starts_with("text/")
        || mime.contains("json")
        || mime.contains("xml")
        || mime.contains("javascript")
        || [
            "txt", "md", "markdown", "csv", "tsv", "json", "yaml", "yml", "toml", "ini", "conf", "log", "xml", "html", "htm", "css", "js", "ts", "tsx", "jsx", "py", "rs", "go", "java", "kt", "swift", "c", "h", "cpp", "hpp", "cs", "rb", "php", "sh", "bash", "zsh", "ps1", "bat", "sql", "vue", "svelte", "lua", "r", "m", "scala", "dart", "gradle", "properties", "env", "srt", "vtt", "svg",
        ]
        .contains(&ext.as_str())
}

/// 提取文字；不支持的格式返回 None。
pub fn extract(name: &str, mime: &str, data: &[u8]) -> Option<String> {
    let ext = name.rsplit('.').next().unwrap_or("").to_lowercase();
    if is_text_mime(mime, name) {
        return Some(clip(String::from_utf8_lossy(data).into_owned()));
    }
    if ext == "pdf" || mime == "application/pdf" {
        return pdf_extract::extract_text_from_mem(data).ok().map(clip);
    }
    if ext == "docx" {
        return docx_text(data).map(clip);
    }
    if ["xlsx", "xls", "xlsm", "ods"].contains(&ext.as_str()) {
        return sheet_text(data).map(clip);
    }
    if ext == "pptx" {
        return pptx_text(data).map(clip);
    }
    None
}

fn xml_text(xml: &str, para_tag: &str) -> String {
    // 只取 <w:t> / <a:t> 里的文字，段落结束换行
    let mut out = String::new();
    let mut rest = xml;
    while let Some(i) = rest.find('<') {
        let Some(j) = rest[i..].find('>') else { break };
        let tag = &rest[i + 1..i + j];
        let after = &rest[i + j + 1..];
        if (tag.starts_with("w:t") || tag.starts_with("a:t")) && !tag.ends_with('/') && (tag.len() == 3 || tag.as_bytes()[3] == b' ') {
            if let Some(k) = after.find('<') {
                out.push_str(&unescape(&after[..k]));
            }
        } else if tag == para_tag {
            out.push('\n');
        }
        rest = after;
    }
    out
}

fn unescape(s: &str) -> String {
    s.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&amp;", "&")
}

fn zip_entry(data: &[u8], name: &str) -> Option<String> {
    use std::io::Read;
    let mut z = zip::ZipArchive::new(std::io::Cursor::new(data)).ok()?;
    let mut f = z.by_name(name).ok()?;
    let mut s = String::new();
    f.read_to_string(&mut s).ok()?;
    Some(s)
}

fn docx_text(data: &[u8]) -> Option<String> {
    Some(xml_text(&zip_entry(data, "word/document.xml")?, "/w:p"))
}

fn pptx_text(data: &[u8]) -> Option<String> {
    let mut out = String::new();
    for i in 1..=200 {
        let Some(x) = zip_entry(data, &format!("ppt/slides/slide{i}.xml")) else { break };
        out.push_str(&format!("\n## 第 {i} 页\n"));
        out.push_str(&xml_text(&x, "/a:p"));
    }
    (!out.is_empty()).then_some(out)
}

fn sheet_text(data: &[u8]) -> Option<String> {
    use calamine::{open_workbook_auto_from_rs, Reader};
    let mut wb = open_workbook_auto_from_rs(std::io::Cursor::new(data.to_vec())).ok()?;
    let mut out = String::new();
    for name in wb.sheet_names().to_owned() {
        let Ok(range) = wb.worksheet_range(&name) else { continue };
        out.push_str(&format!("\n## 工作表 {name}\n"));
        for row in range.rows().take(2000) {
            let cells: Vec<String> = row.iter().map(|c| c.to_string().replace(['\t', '\n'], " ")).collect();
            out.push_str(&cells.join("\t"));
            out.push('\n');
        }
        if out.len() > MAX_TEXT {
            break;
        }
    }
    Some(out)
}
