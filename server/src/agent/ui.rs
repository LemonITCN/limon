//! 交互组件 show_ui：校验模型给的组件、校验用户的作答并生成摘要（docs/ui-components.md）。
//! 校验失败的错误原文会退回给模型，所以要写清楚哪一项不对、应该怎么写。

use serde_json::{json, Map, Value};

pub const COLORS: [&str; 10] = ["lemon", "green", "teal", "blue", "indigo", "purple", "pink", "red", "orange", "gray"];
const MAX_BYTES: usize = 64 * 1024;

type R<T> = Result<T, String>;

fn obj<'a>(v: &'a Value, path: &str) -> R<&'a Map<String, Value>> {
    v.as_object().ok_or_else(|| format!("{path} 应当是对象"))
}
fn arr<'a>(o: &'a Map<String, Value>, k: &str, path: &str, min: usize, max: usize) -> R<&'a Vec<Value>> {
    let a = o.get(k).and_then(|v| v.as_array()).ok_or_else(|| format!("{path}.{k} 必须是数组"))?;
    if a.len() < min || a.len() > max {
        return Err(format!("{path}.{k} 要有 {min}–{max} 项，现在是 {} 项", a.len()));
    }
    Ok(a)
}
fn req_str<'a>(o: &'a Map<String, Value>, k: &str, path: &str) -> R<&'a str> {
    let s = o.get(k).and_then(|v| v.as_str()).map(|s| s.trim()).unwrap_or("");
    if s.is_empty() {
        return Err(format!("{path}.{k} 必填（文字）"));
    }
    Ok(s)
}
fn opt_str<'a>(o: &'a Map<String, Value>, k: &str, path: &str) -> R<Option<&'a str>> {
    match o.get(k) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.as_str())),
        Some(_) => Err(format!("{path}.{k} 应当是文字")),
    }
}
fn opt_enum(o: &Map<String, Value>, k: &str, path: &str, allowed: &[&str]) -> R<()> {
    if let Some(s) = opt_str(o, k, path)? {
        if !allowed.contains(&s) {
            return Err(format!("{path}.{k} 只能是 {} 之一，现在是「{s}」", allowed.join(" / ")));
        }
    }
    Ok(())
}
fn opt_num(o: &Map<String, Value>, k: &str, path: &str) -> R<Option<f64>> {
    match o.get(k) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => v.as_f64().map(Some).ok_or_else(|| format!("{path}.{k} 应当是数字")),
    }
}
fn opt_bool(o: &Map<String, Value>, k: &str, path: &str) -> R<bool> {
    match o.get(k) {
        None | Some(Value::Null) => Ok(false),
        Some(Value::Bool(b)) => Ok(*b),
        Some(_) => Err(format!("{path}.{k} 应当是 true 或 false")),
    }
}
fn color(o: &Map<String, Value>, path: &str) -> R<()> {
    opt_enum(o, "color", path, &COLORS)
}
fn url_ok(u: &str) -> bool {
    (u.starts_with("https://") || u.starts_with("http://")) && u.len() < 2048 && !u.contains(char::is_whitespace)
}
fn is_date(s: &str) -> bool {
    let b = s.as_bytes();
    s.len() == 10 && b[4] == b'-' && b[7] == b'-' && s.chars().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit()) && {
        let m: u32 = s[5..7].parse().unwrap_or(0);
        let d: u32 = s[8..10].parse().unwrap_or(0);
        (1..=12).contains(&m) && (1..=31).contains(&d)
    }
}
fn is_time(s: &str) -> bool {
    let b = s.as_bytes();
    s.len() == 5 && b[2] == b':' && s[..2].parse::<u32>().map(|h| h < 24).unwrap_or(false) && s[3..].parse::<u32>().map(|m| m < 60).unwrap_or(false)
}
fn is_datetime(s: &str) -> bool {
    let s = s.get(..16).unwrap_or(s);
    s.len() == 16 && is_date(&s[..10]) && (s.as_bytes()[10] == b'T' || s.as_bytes()[10] == b' ') && is_time(&s[11..16])
}
fn date_or_dt(s: &str) -> bool {
    is_date(s) || is_datetime(s)
}

fn unique_values(items: &[Value], key: &str, path: &str) -> R<Vec<String>> {
    let mut seen = Vec::new();
    for (i, it) in items.iter().enumerate() {
        let o = obj(it, &format!("{path}[{i}]"))?;
        let v = req_str(o, key, &format!("{path}[{i}]"))?.to_string();
        if seen.contains(&v) {
            return Err(format!("{path}[{i}].{key}「{v}」重复了"));
        }
        seen.push(v);
    }
    Ok(seen)
}

fn buttons(o: &Map<String, Value>, path: &str) -> R<bool> {
    let Some(b) = o.get("buttons") else { return Ok(false) };
    if b.is_null() {
        return Ok(false);
    }
    let a = b.as_array().ok_or_else(|| format!("{path}.buttons 必须是数组"))?;
    if a.len() > 4 {
        return Err(format!("{path}.buttons 最多 4 个"));
    }
    unique_values(a, "value", &format!("{path}.buttons"))?;
    for (i, x) in a.iter().enumerate() {
        req_str(obj(x, "")?, "label", &format!("{path}.buttons[{i}]"))?;
    }
    Ok(!a.is_empty())
}

fn card(o: &Map<String, Value>, path: &str) -> R<bool> {
    req_str(o, "title", path)?;
    color(o, path)?;
    if let Some(Value::Array(links)) = o.get("links") {
        for (i, l) in links.iter().enumerate() {
            let lo = obj(l, &format!("{path}.links[{i}]"))?;
            let u = req_str(lo, "url", &format!("{path}.links[{i}]"))?;
            if !url_ok(u) {
                return Err(format!("{path}.links[{i}].url 必须是 http:// 或 https:// 开头的网址"));
            }
        }
    }
    if let Some(Value::Array(fs)) = o.get("fields") {
        if fs.len() > 20 {
            return Err(format!("{path}.fields 最多 20 项"));
        }
    }
    buttons(o, path)
}

/// 校验组件，返回是否为交互组件。
pub fn validate(c: &Value) -> R<bool> {
    if serde_json::to_vec(c).map(|v| v.len()).unwrap_or(usize::MAX) > MAX_BYTES {
        return Err("组件太大（超过 64 KB），请精简数据或分成几个组件".into());
    }
    let o = obj(c, "component")?;
    let t = req_str(o, "type", "component")?;
    let p = "component";
    opt_str(o, "title", p)?;
    if let Some(k) = opt_str(o, "key", p)? {
        if k.is_empty() || k.len() > 40 || !k.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
            return Err("component.key 只能用字母、数字、_、-，最长 40".into());
        }
    }
    match t {
        "choice" => {
            let opts = arr(o, "options", p, 2, 12)?;
            unique_values(opts, "value", "component.options")?;
            for (i, x) in opts.iter().enumerate() {
                req_str(obj(x, "")?, "label", &format!("component.options[{i}]"))?;
            }
            opt_bool(o, "multiple", p)?;
            opt_bool(o, "allow_other", p)?;
            if let (Some(mi), Some(ma)) = (opt_num(o, "min", p)?, opt_num(o, "max", p)?) {
                if mi > ma {
                    return Err("component.min 不能大于 max".into());
                }
            }
            Ok(true)
        }
        "form" => {
            let fields = arr(o, "fields", p, 1, 20)?;
            unique_values(fields, "name", "component.fields")?;
            for (i, f) in fields.iter().enumerate() {
                let fp = format!("component.fields[{i}]");
                let fo = obj(f, &fp)?;
                req_str(fo, "label", &fp)?;
                let kind = fo.get("kind").and_then(|v| v.as_str()).unwrap_or("text");
                const KINDS: [&str; 10] = ["text", "textarea", "number", "select", "multiselect", "date", "time", "datetime", "slider", "switch"];
                if !KINDS.contains(&kind) {
                    return Err(format!("{fp}.kind 只能是 {} 之一", KINDS.join(" / ")));
                }
                if kind == "select" || kind == "multiselect" {
                    let opts = arr(fo, "options", &fp, 1, 50)?;
                    unique_values(opts, "value", &format!("{fp}.options"))?;
                }
                if kind == "slider" && (opt_num(fo, "min", &fp)?.is_none() || opt_num(fo, "max", &fp)?.is_none()) {
                    return Err(format!("{fp} 是滑块，必须给 min 和 max"));
                }
                opt_bool(fo, "required", &fp)?;
            }
            Ok(true)
        }
        "confirm" => {
            req_str(o, "message", p)?;
            opt_bool(o, "danger", p)?;
            Ok(true)
        }
        "card" => card(o, p),
        "cards" => {
            opt_enum(o, "layout", p, &["grid", "list"])?;
            let cards = arr(o, "cards", p, 1, 12)?;
            let mut any = false;
            for (i, x) in cards.iter().enumerate() {
                any |= card(obj(x, "")?, &format!("component.cards[{i}]"))?;
            }
            Ok(any)
        }
        "stats" => {
            for (i, x) in arr(o, "items", p, 1, 8)?.iter().enumerate() {
                let ip = format!("component.items[{i}]");
                let io = obj(x, &ip)?;
                req_str(io, "label", &ip)?;
                if io.get("value").map(|v| v.is_null()).unwrap_or(true) {
                    return Err(format!("{ip}.value 必填"));
                }
                opt_enum(io, "trend", &ip, &["up", "down", "flat"])?;
            }
            Ok(false)
        }
        "kv" => {
            for (i, x) in arr(o, "items", p, 1, 50)?.iter().enumerate() {
                req_str(obj(x, "")?, "key", &format!("component.items[{i}]"))?;
            }
            Ok(false)
        }
        "callout" => {
            opt_enum(o, "level", p, &["info", "success", "warning", "error"])?;
            req_str(o, "text", p)?;
            Ok(false)
        }
        "progress" => {
            const ST: [&str; 3] = ["running", "done", "error"];
            let check = |io: &Map<String, Value>, ip: &str| -> R<()> {
                let v = opt_num(io, "value", ip)?.ok_or_else(|| format!("{ip}.value 必填（数字）"))?;
                let m = opt_num(io, "max", ip)?.unwrap_or(100.0);
                if m <= 0.0 || v < 0.0 || v > m {
                    return Err(format!("{ip}.value 要在 0 到 max（{m}）之间"));
                }
                opt_enum(io, "status", ip, &ST)
            };
            if o.get("items").is_some() {
                for (i, x) in arr(o, "items", p, 1, 20)?.iter().enumerate() {
                    let ip = format!("component.items[{i}]");
                    check(obj(x, &ip)?, &ip)?;
                }
            } else {
                check(o, p)?;
            }
            Ok(false)
        }
        "steps" => {
            opt_enum(o, "direction", p, &["horizontal", "vertical"])?;
            for (i, x) in arr(o, "steps", p, 2, 12)?.iter().enumerate() {
                let ip = format!("component.steps[{i}]");
                let io = obj(x, &ip)?;
                req_str(io, "title", &ip)?;
                opt_enum(io, "status", &ip, &["done", "active", "pending", "error", "skipped"])?;
            }
            Ok(false)
        }
        "checklist" => {
            for (i, x) in arr(o, "items", p, 1, 50)?.iter().enumerate() {
                let ip = format!("component.items[{i}]");
                let io = obj(x, &ip)?;
                req_str(io, "text", &ip)?;
                opt_bool(io, "done", &ip)?;
            }
            opt_bool(o, "interactive", p)
        }
        "timeline" => {
            for (i, x) in arr(o, "items", p, 1, 50)?.iter().enumerate() {
                let ip = format!("component.items[{i}]");
                let io = obj(x, &ip)?;
                req_str(io, "title", &ip)?;
                opt_enum(io, "status", &ip, &["done", "active", "pending", "error"])?;
            }
            Ok(false)
        }
        "table" => {
            let cols = arr(o, "columns", p, 1, 20)?;
            let keys = unique_values(cols, "key", "component.columns")?;
            for (i, x) in cols.iter().enumerate() {
                let cp = format!("component.columns[{i}]");
                let co = obj(x, &cp)?;
                req_str(co, "label", &cp)?;
                opt_enum(co, "kind", &cp, &["text", "number", "date", "datetime", "percent", "link", "tag"])?;
                opt_enum(co, "align", &cp, &["left", "center", "right"])?;
            }
            let rows = arr(o, "rows", p, 0, 500)?;
            for (i, r) in rows.iter().enumerate() {
                let ro = obj(r, &format!("component.rows[{i}]"))?;
                if let Some(k) = ro.keys().find(|k| !keys.contains(k)) {
                    return Err(format!("component.rows[{i}] 里的「{k}」不在 columns 里；行的键要和列的 key 对应"));
                }
            }
            opt_enum(o, "select", p, &["none", "single", "multiple"])?;
            if let Some(n) = opt_num(o, "page_size", p)? {
                if !(5.0..=100.0).contains(&n) {
                    return Err("component.page_size 要在 5–100 之间".into());
                }
            }
            Ok(matches!(o.get("select").and_then(|v| v.as_str()), Some("single" | "multiple")))
        }
        "chart" => {
            let kind = req_str(o, "kind", p)?;
            const K: [&str; 5] = ["bar", "line", "area", "pie", "donut"];
            if !K.contains(&kind) {
                return Err(format!("component.kind 只能是 {} 之一", K.join(" / ")));
            }
            let x = arr(o, "x", p, 1, 500)?;
            let series = arr(o, "series", p, 1, 12)?;
            for (i, s) in series.iter().enumerate() {
                let sp = format!("component.series[{i}]");
                let so = obj(s, &sp)?;
                color(so, &sp)?;
                let data = so.get("data").and_then(|v| v.as_array()).ok_or_else(|| format!("{sp}.data 必须是数字数组"))?;
                if data.len() != x.len() {
                    return Err(format!("{sp}.data 有 {} 个数，但 x 有 {} 项，要一一对应", data.len(), x.len()));
                }
                if data.iter().any(|d| !(d.is_number() || d.is_null())) {
                    return Err(format!("{sp}.data 只能是数字（缺的用 null）"));
                }
                if (kind == "pie" || kind == "donut") && data.iter().any(|d| d.as_f64().map(|n| n < 0.0).unwrap_or(false)) {
                    return Err("饼图的数据不能是负数".into());
                }
            }
            Ok(false)
        }
        "calendar" => {
            opt_enum(o, "view", p, &["month", "week", "agenda"])?;
            if let Some(d) = opt_str(o, "date", p)? {
                if !is_date(d) {
                    return Err("component.date 要写成 YYYY-MM-DD".into());
                }
            }
            for (i, e) in arr(o, "events", p, 0, 500)?.iter().enumerate() {
                let ep = format!("component.events[{i}]");
                let eo = obj(e, &ep)?;
                req_str(eo, "title", &ep)?;
                let start = req_str(eo, "start", &ep)?;
                if !date_or_dt(start) {
                    return Err(format!("{ep}.start 要写成 YYYY-MM-DD 或 YYYY-MM-DDTHH:MM"));
                }
                if let Some(end) = opt_str(eo, "end", &ep)? {
                    if !date_or_dt(end) {
                        return Err(format!("{ep}.end 要写成 YYYY-MM-DD 或 YYYY-MM-DDTHH:MM"));
                    }
                }
                color(eo, &ep)?;
            }
            opt_enum(o, "select", p, &["none", "day", "slot", "event"])?;
            for k in ["day_start", "day_end"] {
                if let Some(t) = opt_str(o, k, p)? {
                    if !is_time(t) {
                        return Err(format!("component.{k} 要写成 HH:MM"));
                    }
                }
            }
            Ok(matches!(o.get("select").and_then(|v| v.as_str()), Some("day" | "slot" | "event")))
        }
        other => Err(format!(
            "component.type「{other}」不认识；可用：choice form confirm card cards stats kv callout progress steps checklist timeline table chart calendar"
        )),
    }
}

fn title_of(c: &Value) -> String {
    c.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string()
}

fn label_of(items: &[Value], value: &str) -> Option<String> {
    items.iter().find(|x| x.get("value").and_then(|v| v.as_str()) == Some(value)).map(|x| x.get("label").and_then(|v| v.as_str()).unwrap_or(value).to_string())
}

fn cell_text(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        Value::Object(o) => o.get("label").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        other => other.to_string(),
    }
}

fn idx_list(v: &Value, key: &str, len: usize) -> R<Vec<usize>> {
    let a = v.get(key).and_then(|x| x.as_array()).ok_or_else(|| format!("作答缺少 {key}"))?;
    let mut out = Vec::new();
    for x in a {
        let i = x.as_u64().ok_or_else(|| format!("{key} 应当是序号"))? as usize;
        if i >= len {
            return Err(format!("{key} 里的序号 {i} 超出范围"));
        }
        if !out.contains(&i) {
            out.push(i);
        }
    }
    Ok(out)
}

fn weekday(d: &str) -> &'static str {
    let (y, m, day): (i32, i32, i32) = (d[..4].parse().unwrap_or(2000), d[5..7].parse().unwrap_or(1), d[8..10].parse().unwrap_or(1));
    // Zeller 同余（0 = 周六）
    let (yy, mm) = if m < 3 { (y - 1, m + 12) } else { (y, m) };
    let h = (day + 13 * (mm + 1) / 5 + yy % 100 + (yy % 100) / 4 + (yy / 100) / 4 + 5 * (yy / 100)).rem_euclid(7);
    ["周六", "周日", "周一", "周二", "周三", "周四", "周五"][h as usize]
}

fn nice_date(d: &str) -> String {
    let m: u32 = d[5..7].parse().unwrap_or(0);
    let day: u32 = d[8..10].parse().unwrap_or(0);
    format!("{m}月{day}日（{}）", weekday(d))
}

/// 校验作答，返回（规范化后的作答, 中文摘要）。
pub fn check_answer(c: &Value, v: &Value) -> R<(Value, String)> {
    let t = c.get("type").and_then(|x| x.as_str()).unwrap_or("");
    let title = title_of(c);
    let empty: Vec<Value> = Vec::new();
    match t {
        "choice" => {
            let opts = c.get("options").and_then(|x| x.as_array()).unwrap_or(&empty);
            let sel: Vec<String> = v.get("selected").and_then(|x| x.as_array()).ok_or("作答缺少 selected")?.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect();
            let other = v.get("other").and_then(|x| x.as_str()).unwrap_or("").trim().chars().take(500).collect::<String>();
            let multiple = c.get("multiple").and_then(|x| x.as_bool()).unwrap_or(false);
            let allow_other = c.get("allow_other").and_then(|x| x.as_bool()).unwrap_or(false);
            if !other.is_empty() && !allow_other {
                return Err("这道题不能填「其他」".into());
            }
            let mut labels = Vec::new();
            for s in &sel {
                labels.push(label_of(opts, s).ok_or_else(|| format!("没有选项「{s}」"))?);
            }
            let n = sel.len() + usize::from(!other.is_empty());
            if n == 0 {
                return Err("请至少选一项".into());
            }
            if !multiple && n > 1 {
                return Err("这是单选题".into());
            }
            if let Some(mi) = c.get("min").and_then(|x| x.as_u64()) {
                if (n as u64) < mi {
                    return Err(format!("至少选 {mi} 项"));
                }
            }
            if let Some(ma) = c.get("max").and_then(|x| x.as_u64()) {
                if (n as u64) > ma {
                    return Err(format!("最多选 {ma} 项"));
                }
            }
            if !other.is_empty() {
                labels.push(format!("其他：{other}"));
            }
            Ok((json!({"selected": sel, "other": other}), format!("选了：{}", labels.join("、"))))
        }
        "form" => {
            let fields = c.get("fields").and_then(|x| x.as_array()).unwrap_or(&empty);
            let vals = v.get("values").and_then(|x| x.as_object()).ok_or("作答缺少 values")?;
            let mut out = Map::new();
            let mut parts = Vec::new();
            for f in fields {
                let name = f.get("name").and_then(|x| x.as_str()).unwrap_or("");
                let label = f.get("label").and_then(|x| x.as_str()).unwrap_or(name);
                let kind = f.get("kind").and_then(|x| x.as_str()).unwrap_or("text");
                let required = f.get("required").and_then(|x| x.as_bool()).unwrap_or(false);
                let raw = vals.get(name).cloned().unwrap_or(Value::Null);
                let blank = match &raw {
                    Value::Null => true,
                    Value::String(s) => s.trim().is_empty(),
                    Value::Array(a) => a.is_empty(),
                    _ => false,
                };
                if blank {
                    if required && kind != "switch" {
                        return Err(format!("「{label}」必填"));
                    }
                    if kind == "switch" {
                        out.insert(name.into(), Value::Bool(false));
                        parts.push(format!("{label} 否"));
                    }
                    continue;
                }
                let shown = match kind {
                    "number" | "slider" => {
                        let n = raw.as_f64().or_else(|| raw.as_str().and_then(|s| s.trim().parse().ok())).ok_or_else(|| format!("「{label}」要填数字"))?;
                        if let Some(mi) = f.get("min").and_then(|x| x.as_f64()) {
                            if n < mi {
                                return Err(format!("「{label}」不能小于 {mi}"));
                            }
                        }
                        if let Some(ma) = f.get("max").and_then(|x| x.as_f64()) {
                            if n > ma {
                                return Err(format!("「{label}」不能大于 {ma}"));
                            }
                        }
                        out.insert(name.into(), json!(n));
                        if n.fract() == 0.0 { format!("{}", n as i64) } else { n.to_string() }
                    }
                    "switch" => {
                        let b = raw.as_bool().ok_or_else(|| format!("「{label}」应当是开或关"))?;
                        out.insert(name.into(), Value::Bool(b));
                        (if b { "是" } else { "否" }).to_string()
                    }
                    "select" => {
                        let s = raw.as_str().ok_or_else(|| format!("「{label}」要选一项"))?;
                        let l = label_of(f.get("options").and_then(|x| x.as_array()).unwrap_or(&empty), s).ok_or_else(|| format!("「{label}」没有选项「{s}」"))?;
                        out.insert(name.into(), json!(s));
                        l
                    }
                    "multiselect" => {
                        let a: Vec<String> = raw.as_array().ok_or_else(|| format!("「{label}」要选若干项"))?.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect();
                        let opts = f.get("options").and_then(|x| x.as_array()).unwrap_or(&empty);
                        let mut ls = Vec::new();
                        for s in &a {
                            ls.push(label_of(opts, s).ok_or_else(|| format!("「{label}」没有选项「{s}」"))?);
                        }
                        out.insert(name.into(), json!(a));
                        ls.join("、")
                    }
                    "date" | "time" | "datetime" => {
                        let s = raw.as_str().unwrap_or("").trim();
                        let ok = match kind {
                            "date" => is_date(s),
                            "time" => is_time(s),
                            _ => is_datetime(s),
                        };
                        if !ok {
                            return Err(format!("「{label}」格式不对"));
                        }
                        out.insert(name.into(), json!(s));
                        s.to_string()
                    }
                    _ => {
                        let s: String = raw.as_str().map(|s| s.to_string()).unwrap_or_else(|| raw.to_string()).chars().take(4000).collect();
                        out.insert(name.into(), json!(s));
                        s.chars().take(60).collect()
                    }
                };
                parts.push(format!("{label} {shown}"));
            }
            let head = if title.is_empty() { "提交了表单".to_string() } else { format!("提交了「{title}」") };
            Ok((json!({"values": out}), format!("{head}：{}", parts.join("；"))))
        }
        "confirm" => {
            let yes = v.get("confirmed").and_then(|x| x.as_bool()).ok_or("作答缺少 confirmed")?;
            let l = if yes { c.get("confirm_label").and_then(|x| x.as_str()).unwrap_or("确认") } else { c.get("cancel_label").and_then(|x| x.as_str()).unwrap_or("取消") };
            Ok((json!({"confirmed": yes}), format!("{}：{l}", if yes { "确认" } else { "取消" })))
        }
        "card" | "cards" => {
            let b = v.get("button").and_then(|x| x.as_str()).ok_or("作答缺少 button")?;
            let (card, idx) = if t == "card" {
                (c, 0usize)
            } else {
                let i = v.get("card").and_then(|x| x.as_u64()).ok_or("作答缺少 card")? as usize;
                (c.get("cards").and_then(|x| x.as_array()).and_then(|a| a.get(i)).ok_or("没有这张卡片")?, i)
            };
            let l = label_of(card.get("buttons").and_then(|x| x.as_array()).unwrap_or(&empty), b).ok_or_else(|| format!("没有按钮「{b}」"))?;
            Ok((json!({"button": b, "card": idx}), format!("点了：{l}（{}）", title_of(card))))
        }
        "checklist" => {
            let items = c.get("items").and_then(|x| x.as_array()).unwrap_or(&empty);
            let done = idx_list(v, "done", items.len())?;
            let names: Vec<String> = done.iter().map(|&i| items[i].get("text").and_then(|x| x.as_str()).unwrap_or("").to_string()).collect();
            let s = if names.is_empty() { "一项都没勾".to_string() } else { format!("勾选了：{}", names.join("、")) };
            Ok((json!({"done": done}), s))
        }
        "table" => {
            let rows = c.get("rows").and_then(|x| x.as_array()).unwrap_or(&empty);
            let sel = idx_list(v, "rows", rows.len())?;
            if sel.is_empty() {
                return Err("请至少选一行".into());
            }
            if c.get("select").and_then(|x| x.as_str()) == Some("single") && sel.len() > 1 {
                return Err("只能选一行".into());
            }
            let first = c.get("columns").and_then(|x| x.as_array()).and_then(|a| a.first()).and_then(|x| x.get("key")).and_then(|x| x.as_str()).unwrap_or("");
            let names: Vec<String> = sel.iter().map(|&i| cell_text(rows[i].get(first).unwrap_or(&Value::Null))).collect();
            Ok((json!({"rows": sel}), format!("选中了 {} 行：{}", sel.len(), names.join("、"))))
        }
        "calendar" => match c.get("select").and_then(|x| x.as_str()).unwrap_or("none") {
            "day" => {
                let d = v.get("date").and_then(|x| x.as_str()).filter(|d| is_date(d)).ok_or("作答缺少 date（YYYY-MM-DD）")?;
                Ok((json!({"date": d}), format!("选了：{}", nice_date(d))))
            }
            "slot" => {
                let s = v.get("start").and_then(|x| x.as_str()).filter(|d| is_datetime(d)).ok_or("作答缺少 start")?;
                let e = v.get("end").and_then(|x| x.as_str()).filter(|d| is_datetime(d)).ok_or("作答缺少 end")?;
                if e <= s {
                    return Err("结束时间要晚于开始时间".into());
                }
                let tail = if e[..10] == s[..10] { e[11..16].to_string() } else { format!("{} {}", nice_date(&e[..10]), &e[11..16]) };
                Ok((json!({"start": s, "end": e}), format!("选了：{} {}–{}", nice_date(&s[..10]), &s[11..16], tail)))
            }
            "event" => {
                let evs = c.get("events").and_then(|x| x.as_array()).unwrap_or(&empty);
                let i = v.get("event").and_then(|x| x.as_u64()).ok_or("作答缺少 event")? as usize;
                let e = evs.get(i).ok_or("没有这个事件")?;
                Ok((json!({"event": i}), format!("选了：{}", e.get("title").and_then(|x| x.as_str()).unwrap_or(""))))
            }
            _ => Err("这个日历不能选择".into()),
        },
        _ => Err("这个组件不需要作答".into()),
    }
}

/// 发给模型的组件文字说明（工具结果）。
pub fn shown_text(c: &Value, interactive: bool, ui_id: &str, updated: bool) -> String {
    let t = c.get("type").and_then(|x| x.as_str()).unwrap_or("");
    if updated {
        return format!("已更新组件（{t}）");
    }
    if interactive {
        format!("已显示组件（{t}，id {ui_id}），等待用户作答。作答会作为用户的下一条消息到达；现在结束这一轮，不要替用户作答，也不要再重复提问。")
    } else {
        format!("已显示组件（{t}，id {ui_id}）。")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn choice_and_answer() {
        let c = json!({"type": "choice", "title": "开会时间", "options": [{"value": "a", "label": "周三下午"}, {"value": "b", "label": "周四上午"}], "allow_other": true});
        assert_eq!(validate(&c), Ok(true));
        let (v, s) = check_answer(&c, &json!({"selected": ["a"]})).unwrap();
        assert_eq!(s, "选了：周三下午");
        assert_eq!(v["selected"][0], "a");
        assert!(check_answer(&c, &json!({"selected": ["a", "b"]})).is_err());
        assert!(check_answer(&c, &json!({"selected": ["x"]})).is_err());
        assert_eq!(check_answer(&c, &json!({"selected": [], "other": "周五"})).unwrap().1, "选了：其他：周五");
    }

    #[test]
    fn bad_components() {
        assert!(validate(&json!({"type": "choice", "options": [{"value": "a", "label": "A"}]})).unwrap_err().contains("2–12"));
        assert!(validate(&json!({"type": "chart", "kind": "bar", "x": ["a", "b"], "series": [{"data": [1]}]})).unwrap_err().contains("一一对应"));
        assert!(validate(&json!({"type": "table", "columns": [{"key": "a", "label": "A"}], "rows": [{"b": 1}]})).unwrap_err().contains("不在 columns"));
        assert!(validate(&json!({"type": "nope"})).unwrap_err().contains("不认识"));
        assert!(validate(&json!({"type": "calendar", "events": [{"title": "x", "start": "12/8"}]})).is_err());
        assert_eq!(validate(&json!({"type": "steps", "key": "deploy", "steps": [{"title": "a", "status": "done"}, {"title": "b"}]})), Ok(false));
    }

    #[test]
    fn form_answer() {
        let c = json!({"type": "form", "title": "出差", "fields": [{"name": "city", "label": "目的地", "required": true}, {"name": "days", "label": "天数", "kind": "number", "min": 1, "max": 30}, {"name": "hotel", "label": "订酒店", "kind": "switch"}]});
        assert_eq!(validate(&c), Ok(true));
        assert!(check_answer(&c, &json!({"values": {"days": 2}})).unwrap_err().contains("必填"));
        assert!(check_answer(&c, &json!({"values": {"city": "上海", "days": 40}})).unwrap_err().contains("不能大于"));
        let (_, s) = check_answer(&c, &json!({"values": {"city": "上海", "days": "2", "hotel": true}})).unwrap();
        assert_eq!(s, "提交了「出差」：目的地 上海；天数 2；订酒店 是");
    }

    #[test]
    fn calendar_slot() {
        let c = json!({"type": "calendar", "select": "slot", "events": []});
        assert_eq!(validate(&c), Ok(true));
        let (_, s) = check_answer(&c, &json!({"start": "2026-12-09T10:00", "end": "2026-12-09T10:30"})).unwrap();
        assert_eq!(s, "选了：12月9日（周三） 10:00–10:30");
    }
}
