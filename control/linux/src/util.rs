//! 小工具：时间格式（docs/ui.md 5）、JSON 取值、常用控件、本地设置、系统钥匙串。

use chrono::{Datelike, Local, TimeZone};
use gtk::{glib, prelude::*};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;

// ---------------- JSON ----------------

pub fn s(v: &Value, k: &str) -> String {
    match v.get(k) {
        Some(Value::String(x)) => x.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

pub fn i(v: &Value, k: &str) -> i64 {
    v.get(k).and_then(|x| x.as_i64()).unwrap_or(0)
}

pub fn b(v: &Value, k: &str) -> bool {
    v.get(k).and_then(|x| x.as_bool()).unwrap_or(false)
}

pub fn arr(v: &Value, k: &str) -> Vec<Value> {
    v.get(k).and_then(|x| x.as_array()).cloned().unwrap_or_default()
}

pub fn strs(v: &Value, k: &str) -> Vec<String> {
    arr(v, k).iter().filter_map(|x| x.as_str().map(String::from)).collect()
}

// ---------------- 时间 ----------------

/// 今天 `HH:mm`，昨天「昨天 HH:mm」，今年 `M月d日`，更早 `yyyy年M月d日`。
pub fn fmt_time(ms: i64) -> String {
    if ms <= 0 {
        return String::new();
    }
    let Some(t) = Local.timestamp_millis_opt(ms).single() else { return String::new() };
    let now = Local::now();
    let today = now.date_naive();
    let d = t.date_naive();
    if d == today {
        t.format("%H:%M").to_string()
    } else if Some(d) == today.pred_opt() {
        format!("昨天 {}", t.format("%H:%M"))
    } else if d.year() == today.year() {
        format!("{}月{}日", d.month(), d.day())
    } else {
        format!("{}年{}月{}日", d.year(), d.month(), d.day())
    }
}

/// 带时分的完整时间（任务的下次执行、执行记录）。
pub fn fmt_datetime(ms: i64) -> String {
    if ms <= 0 {
        return String::new();
    }
    let Some(t) = Local.timestamp_millis_opt(ms).single() else { return String::new() };
    let now = Local::now();
    if t.date_naive() == now.date_naive() {
        format!("今天 {}", t.format("%H:%M"))
    } else if Some(t.date_naive()) == now.date_naive().succ_opt() {
        format!("明天 {}", t.format("%H:%M"))
    } else if t.year() == now.year() {
        format!("{}月{}日 {}", t.month(), t.day(), t.format("%H:%M"))
    } else {
        format!("{}年{}月{}日 {}", t.year(), t.month(), t.day(), t.format("%H:%M"))
    }
}

/// 会话列表分组：今天 / 昨天 / 7 天内 / 更早。
pub fn day_group(ms: i64) -> &'static str {
    let Some(t) = Local.timestamp_millis_opt(ms).single() else { return "更早" };
    let today = Local::now().date_naive();
    let days = (today - t.date_naive()).num_days();
    match days {
        i64::MIN..=0 => "今天",
        1 => "昨天",
        2..=6 => "7 天内",
        _ => "更早",
    }
}

pub fn fmt_size(n: i64) -> String {
    let f = n as f64;
    if n < 1024 {
        format!("{n} B")
    } else if f < 1024.0 * 1024.0 {
        format!("{:.1} KB", f / 1024.0)
    } else if f < 1024.0 * 1024.0 * 1024.0 {
        format!("{:.1} MB", f / 1024.0 / 1024.0)
    } else {
        format!("{:.1} GB", f / 1024.0 / 1024.0 / 1024.0)
    }
}

pub fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

// ---------------- 文案 ----------------

pub fn perm_label(p: &str) -> &'static str {
    match p {
        "full" => "完全信任",
        "readonly" => "只读",
        _ => "危险操作需确认",
    }
}

pub fn perm_short(p: &str) -> &'static str {
    match p {
        "full" => "完全信任",
        "readonly" => "只读",
        _ => "需确认",
    }
}

pub fn perm_icon(p: &str) -> &'static str {
    match p {
        "full" => "shield",
        "readonly" => "eye",
        _ => "shieldAlert",
    }
}

pub fn os_icon(os: &str) -> &'static str {
    let o = os.to_lowercase();
    if o.contains("mac") || o.contains("darwin") {
        "laptop"
    } else if o.contains("win") {
        "monitor"
    } else {
        "terminal"
    }
}

pub fn os_label(os: &str) -> String {
    let o = os.to_lowercase();
    if o.contains("mac") || o.contains("darwin") {
        "macOS".into()
    } else if o.contains("win") {
        "Windows".into()
    } else if o.contains("linux") {
        "Linux".into()
    } else {
        os.to_string()
    }
}

/// 名字缩写（会话列表里的 worker 小标签）。
pub fn short_name(n: &str) -> String {
    let c: Vec<char> = n.chars().collect();
    if c.len() <= 6 {
        n.to_string()
    } else {
        c[..5].iter().collect::<String>() + "…"
    }
}

// ---------------- 控件 ----------------

pub fn label(text: &str, classes: &[&str]) -> gtk::Label {
    let l = gtk::Label::new(Some(text));
    l.set_xalign(0.0);
    for c in classes {
        l.add_css_class(c);
    }
    l
}

pub fn ellipsize(l: &gtk::Label) {
    l.set_ellipsize(gtk::pango::EllipsizeMode::End);
    l.set_single_line_mode(true);
}

pub fn clear_box(b: &gtk::Box) {
    while let Some(c) = b.first_child() {
        b.remove(&c);
    }
}

pub fn spinner() -> gtk::Spinner {
    let s = gtk::Spinner::new();
    s.start();
    s
}

/// 一个占满的空状态页：柠檬宝宝 + 一句话。
pub fn empty_state(title: &str) -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 14);
    b.add_css_class("empty-state");
    b.set_valign(gtk::Align::Center);
    b.set_halign(gtk::Align::Center);
    b.set_vexpand(true);
    b.set_margin_start(16);
    b.set_margin_end(16);
    b.append(&crate::mascot::image(80));
    let l = label(title, &["dim-label"]);
    l.set_xalign(0.5);
    l.set_wrap(true);
    l.set_justify(gtk::Justification::Center);
    b.append(&l);
    b
}

/// 列表里的小号空状态（侧栏会话列表这类窄处）。
pub fn empty_hint(title: &str) -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 10);
    b.add_css_class("empty-state");
    b.set_valign(gtk::Align::Center);
    b.set_halign(gtk::Align::Center);
    b.set_margin_top(32);
    b.set_margin_bottom(32);
    b.set_margin_start(12);
    b.set_margin_end(12);
    b.append(&crate::mascot::image(48));
    let l = label(title, &["dim-label", "caption"]);
    l.set_xalign(0.5);
    l.set_wrap(true);
    l.set_max_width_chars(16);
    l.set_justify(gtk::Justification::Center);
    b.append(&l);
    b
}

pub fn copy_text(text: &str) {
    if let Some(d) = gtk::gdk::Display::default() {
        d.clipboard().set_text(text);
    }
}

pub fn open_uri(uri: &str) {
    let l = gtk::UriLauncher::new(uri);
    l.launch(crate::app::try_window().as_ref(), gtk::gio::Cancellable::NONE, |_| {});
}

/// (i) 图标：点开弹出说明（docs/ui.md：说明不堆在界面上）。
pub fn info_button(text: &str) -> gtk::MenuButton {
    let m = gtk::MenuButton::new();
    m.set_child(Some(&crate::icons::LIcon::new("info", 16)));
    m.add_css_class("flat");
    m.add_css_class("circular");
    m.set_valign(gtk::Align::Center);
    let pop = gtk::Popover::new();
    let l = gtk::Label::new(Some(text));
    l.set_wrap(true);
    l.set_max_width_chars(36);
    l.set_margin_top(8);
    l.set_margin_bottom(8);
    l.set_margin_start(8);
    l.set_margin_end(8);
    l.set_xalign(0.0);
    pop.set_child(Some(&l));
    m.set_popover(Some(&pop));
    m
}

// ---------------- 本地设置 ----------------

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(default)]
pub struct Config {
    /// 当前登录的服务器地址（规范化后的）
    pub server: String,
    pub username: String,
    /// 最近 5 个服务器地址
    pub history: Vec<String>,
    /// system / light / dark
    pub theme: String,
    /// enter / ctrl
    pub send_key: String,
    pub notify_off: bool,
    pub last_model: Option<Value>,
    pub last_workers: Vec<String>,
    pub last_permission: String,
    /// 每台服务器上次跳过提示的版本
    pub skipped_update: String,
    /// 内置浏览器开关（存设备本地，默认打开，所以存「关」）
    pub browser_off: bool,
    /// 内置浏览器「一直允许」的网站
    pub browser_sites: Vec<String>,
    /// 「允许 AI 获取位置」开关（存设备本地，默认打开，所以存「关」）
    pub location_off: bool,
}

pub fn config_dir() -> PathBuf {
    glib::user_config_dir().join("limon")
}

impl Config {
    pub fn load() -> Config {
        std::fs::read(config_dir().join("config.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }

    pub fn save(&self) {
        let d = config_dir();
        let _ = std::fs::create_dir_all(&d);
        let p = d.join("config.json");
        let tmp = d.join("config.json.tmp");
        if let Ok(b) = serde_json::to_vec_pretty(self) {
            if std::fs::write(&tmp, b).is_ok() {
                let _ = std::fs::rename(tmp, p);
            }
        }
    }

    pub fn remember_server(&mut self, s: &str) {
        self.history.retain(|x| x != s);
        self.history.insert(0, s.to_string());
        self.history.truncate(5);
    }
}

// ---------------- 系统钥匙串（Secret Service） ----------------

fn attrs(server: &str) -> HashMap<&'static str, String> {
    HashMap::from([("application", "cn.lemonit.Limon".to_string()), ("server", server.to_string())])
}

/// 在独立线程上跑一个 tokio 运行时执行钥匙串操作（oo7 走 D-Bus，需要 tokio）。
async fn keyring<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    gtk::gio::spawn_blocking(f).await.expect("钥匙串线程异常")
}

fn rt() -> Option<tokio::runtime::Runtime> {
    tokio::runtime::Builder::new_current_thread().enable_all().build().ok()
}

pub async fn token_load(server: &str) -> Option<String> {
    let a = attrs(server);
    keyring(move || {
        rt()?.block_on(async move {
            let k = oo7::Keyring::new().await.ok()?;
            let _ = k.unlock().await;
            let items = k.search_items(&a).await.ok()?;
            let it = items.first()?;
            let sec = it.secret().await.ok()?;
            String::from_utf8(sec.as_bytes().to_vec()).ok()
        })
    })
    .await
}

/// 存令牌；钥匙串不可用时返回 false（只在这次运行里有效）。
pub async fn token_save(server: &str, token: &str) -> bool {
    let a = attrs(server);
    let t = token.to_string();
    keyring(move || {
        let Some(rt) = rt() else { return false };
        rt.block_on(async move {
            let Ok(k) = oo7::Keyring::new().await else { return false };
            let _ = k.unlock().await;
            k.create_item("Limon 登录令牌", &a, t.as_bytes(), true).await.is_ok()
        })
    })
    .await
}

pub async fn token_delete(server: &str) {
    let a = attrs(server);
    keyring(move || {
        if let Some(rt) = rt() {
            rt.block_on(async move {
                if let Ok(k) = oo7::Keyring::new().await {
                    let _ = k.delete(&a).await;
                }
            });
        }
    })
    .await
}
