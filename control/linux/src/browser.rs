//! 内置浏览器（docs/browser.md）：会话页右侧可开合、可拖宽度的「浏览器」面板，整个 App 一个实例、最多 8 个标签页。
//! 服务器经事件流下发 browser_call，这里串行执行（排队），结果 POST /api/browser/calls/{call_id}/result。
//!
//! - 独立、长期保留的配置：自己的 NetworkSession（数据 ~/.local/share/limon/browser，缓存 ~/.cache/limon/browser，
//!   Cookie 存 cookies.sqlite），与对话区 WebView（默认会话）、系统浏览器都不共享。
//! - 页面内操作一律调共享注入脚本 control/shared/browser/agent.js（每个 frame document-start 注入），
//!   用 call_async_javascript_function 直接 await `__limonAgent.exec(j)` 的结果。
//! - 原生接管：截图、标签页、导航、逐站授权条、JS 弹窗挂起、新窗口开标签、下载、协议白名单。

use crate::app::{self, app, toast};
use crate::icons::{self, LIcon};
use crate::util::s;
use adw::prelude::*;
use base64::Engine;
use gtk::{gdk, gio, glib};
use serde_json::{json, Value};
use std::cell::{Cell, OnceCell, RefCell};
use std::collections::{HashMap, HashSet, VecDeque};
use std::rc::Rc;
use std::time::{Duration, Instant};
use webkit::prelude::*;

const AGENT_JS: &str = include_str!("../../shared/browser/agent.js");
const MAX_TABS: usize = 8;
/// 授权条最多等 5 分钟
const AUTH_WAIT: u32 = 300;
/// JS 弹窗挂起 60 秒无人处理自动取消
const DIALOG_WAIT: u32 = 60;
/// 页面脚本因为弹窗被挂住时 js() 返回的标记
const DIALOG: &str = "\u{0}dialog";
const SNAP_CHARS: i64 = 8000;

thread_local! {
    static B: OnceCell<Rc<Browser>> = const { OnceCell::new() };
}

/// 整个 App 共用的内置浏览器（第一次用时创建）。
pub fn get() -> Rc<Browser> {
    if let Some(b) = B.with(|b| b.get().cloned()) {
        return b;
    }
    let b = Browser::new();
    B.with(|x| {
        let _ = x.set(b.clone());
    });
    b
}

fn try_get() -> Option<Rc<Browser>> {
    B.with(|b| b.get().cloned())
}

/// 设备开关上报：登录后（事件流连上时）、每次重连、改开关时调用。
pub fn report() {
    let enabled = !app().cfg.borrow().browser_off;
    app::spawn(async move {
        let _ = app::req("PUT", "/api/me/browser", Some(json!({ "enabled": enabled }))).await;
    });
}

/// 事件流 browser_call。
pub fn on_call(v: &Value) {
    let id = s(v, "call_id");
    if id.is_empty() {
        return;
    }
    if app().cfg.borrow().browser_off {
        post(&id, json!({"ok": false, "text": "这台设备的内置浏览器已关闭"}));
        return;
    }
    let b = get();
    b.set_open(true);
    b.queue.borrow_mut().push_back(v.clone());
    b.pump();
}

/// 事件流 browser_cancel：中止正在等的步骤（授权条、wait_for、加载）或从队列里拿掉。
pub fn on_cancel(call_id: &str) {
    let Some(b) = try_get() else { return };
    let queued = {
        let mut q = b.queue.borrow_mut();
        let n = q.len();
        q.retain(|c| s(c, "call_id") != call_id);
        n != q.len()
    };
    if queued {
        post(call_id, json!({"ok": false, "text": "已停止"}));
        return;
    }
    let cur = b.current.borrow().clone();
    if let Some(c) = cur {
        if c.id == call_id {
            c.cancelled.set(true);
            b.deny_all_auth();
        }
    }
}

/// 清除内置浏览器数据（Cookie、缓存、存储、登录态）。
pub fn clear_data(done: impl FnOnce(bool) + 'static) {
    let b = get();
    let Some(dm) = b.ns.website_data_manager() else {
        done(false);
        return;
    };
    let (tx, rx) = async_channel::bounded::<bool>(1);
    dm.clear(webkit::WebsiteDataTypes::ALL, glib::TimeSpan(0), None::<&gio::Cancellable>, move |r| {
        let _ = tx.send_blocking(r.is_ok());
    });
    app::spawn(async move {
        let ok = rx.recv().await.unwrap_or(false);
        if ok {
            b.session_grants.borrow_mut().clear();
            for t in b.tabs.borrow().iter() {
                t.view.load_uri("about:blank");
            }
        }
        done(ok);
    });
}

fn post(call_id: &str, body: Value) {
    let path = format!("/api/browser/calls/{}/result", crate::net::encode_query(call_id));
    app::spawn(async move {
        let _ = app::req("POST", &path, Some(body)).await;
    });
}

async fn sleep(ms: u64) {
    glib::timeout_future(Duration::from_millis(ms)).await;
}

/// 站点 = 主机名去掉 www.（about:blank 等没有主机的返回空）。
pub fn site_of(uri: &str) -> String {
    let Ok(u) = glib::Uri::parse(uri, glib::UriFlags::NONE) else { return String::new() };
    let h = u.host().map(|h| h.to_lowercase()).unwrap_or_default();
    let h = h.trim_end_matches('.');
    h.strip_prefix("www.").unwrap_or(h).to_string()
}

fn scheme_of(uri: &str) -> String {
    uri.split_once(':').map(|(a, _)| a.to_ascii_lowercase()).unwrap_or_default()
}

/// 页面内导航（含子 frame）允许的协议；顶层只允许 http / https / about:blank。
fn frame_scheme_ok(uri: &str) -> bool {
    matches!(scheme_of(uri).as_str(), "http" | "https" | "about" | "data" | "blob")
}

/// 地址栏 / navigate 的网址规范化：没写协议补 https://；只允许 http、https、about:blank。
fn normalize(input: &str) -> Result<String, String> {
    let t = input.trim();
    if t.is_empty() {
        return Err("缺少网址".into());
    }
    if t == "about:blank" {
        return Ok(t.into());
    }
    let lower = t.to_ascii_lowercase();
    let u = if lower.starts_with("http://") || lower.starts_with("https://") {
        t.to_string()
    } else if t.contains("://") || (t.contains(':') && !t.contains('.') && !t.contains("localhost")) {
        return Err(format!("不支持打开 {t}：只允许 http、https 网址"));
    } else {
        format!("https://{t}")
    };
    if site_of(&u).is_empty() {
        return Err(format!("网址不对：{t}"));
    }
    Ok(u)
}

fn tool_title(tool: &str) -> &'static str {
    match tool {
        "navigate" => "打开网页",
        "tabs" => "管理标签页",
        "snapshot" => "读取页面结构",
        "find" => "查找元素",
        "get_text" => "读取页面文字",
        "screenshot" => "截图",
        "click" => "点击",
        "type" => "输入文字",
        "fill_form" => "填写表单",
        "select" => "选择选项",
        "press_key" => "按键",
        "scroll" => "滚动页面",
        "hover" => "移动鼠标",
        "wait_for" => "等待页面",
        "evaluate" => "执行脚本",
        "console" => "查看控制台",
        "dialog" => "处理弹窗",
        _ => "操作浏览器",
    }
}

fn clip(t: &str, n: usize) -> String {
    let t = t.trim();
    if t.chars().count() > n {
        format!("{}…", t.chars().take(n).collect::<String>())
    } else {
        t.to_string()
    }
}

struct PendingDialog {
    d: webkit::ScriptDialog,
    kind: webkit::ScriptDialogType,
    msg: String,
}

struct Tab {
    view: webkit::WebView,
    dialog: RefCell<Option<PendingDialog>>,
    dialog_gen: Cell<u64>,
    load_error: RefCell<Option<String>>,
}

struct Call {
    id: String,
    sid: String,
    cancelled: Cell<bool>,
    /// 执行过程中原生端发生的事（下载被取消、导航被拒绝…），拼到结果文字前面
    notes: RefCell<Vec<String>>,
}

impl Call {
    fn note(&self, t: String) {
        let mut n = self.notes.borrow_mut();
        if !n.contains(&t) {
            n.push(t);
        }
    }
}

struct AuthReq {
    site: String,
    sid: String,
    gen: u64,
    waiters: Vec<Box<dyn FnOnce(bool)>>,
}

/// 最近一张截图：图片像素 → 页面 CSS 像素
#[derive(Clone, Copy)]
struct Shot {
    ox: f64,
    oy: f64,
    ratio: f64,
    /// 整页截图：坐标是文档坐标，点击前要减去滚动位置
    doc: bool,
}

struct Out {
    text: String,
    image: Option<String>,
}

impl Out {
    fn text(t: impl Into<String>) -> Out {
        Out { text: t.into(), image: None }
    }
}

type R = Result<Out, String>;

pub struct Browser {
    pub root: gtk::Box,
    ns: webkit::NetworkSession,
    ucm: webkit::UserContentManager,
    settings: webkit::Settings,
    stack: gtk::Stack,
    tabs: RefCell<Vec<Rc<Tab>>>,
    cur: Cell<usize>,
    tab_model: gtk::StringList,
    tab_dd: gtk::DropDown,
    syncing: Cell<bool>,
    url: gtk::Entry,
    back: gtk::Button,
    fwd: gtk::Button,
    ai_bar: gtk::Box,
    ai_label: gtk::Label,
    take_btn: gtk::Button,
    auth_bar: gtk::Box,
    auth_label: gtk::Label,
    dlg_bar: gtk::Box,
    dlg_label: gtk::Label,
    dlg_entry: gtk::Entry,
    dlg_cancel: gtk::Button,
    queue: RefCell<VecDeque<Value>>,
    running: Cell<bool>,
    current: RefCell<Option<Rc<Call>>>,
    takeover: Cell<bool>,
    auths: RefCell<VecDeque<AuthReq>>,
    auth_gen: Cell<u64>,
    session_grants: RefCell<HashMap<String, HashSet<String>>>,
    once: RefCell<HashSet<String>>,
    shot: Cell<Option<Shot>>,
    /// 最近一次 AI 操作所在会话（地址栏打开的网站也算这个会话已授权）
    last_sid: RefCell<String>,
    ai_hide_gen: Cell<u64>,
}

fn bar(classes: &[&str]) -> (gtk::Box, gtk::Label) {
    let b = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    b.add_css_class("browser-bar");
    for c in classes {
        b.add_css_class(c);
    }
    let l = gtk::Label::new(None);
    l.set_xalign(0.0);
    l.set_hexpand(true);
    l.set_wrap(true);
    l.set_wrap_mode(gtk::pango::WrapMode::WordChar);
    l.set_lines(3);
    l.set_ellipsize(gtk::pango::EllipsizeMode::End);
    b.append(&l);
    b.set_visible(false);
    (b, l)
}

fn small_button(text: &str, cls: Option<&str>) -> gtk::Button {
    let bt = gtk::Button::with_label(text);
    bt.set_valign(gtk::Align::Center);
    if let Some(c) = cls {
        bt.add_css_class(c);
    }
    bt
}

impl Browser {
    fn new() -> Rc<Browser> {
        let data = glib::user_data_dir().join("limon").join("browser");
        let cache = glib::user_cache_dir().join("limon").join("browser");
        let _ = std::fs::create_dir_all(&data);
        let _ = std::fs::create_dir_all(&cache);
        let ns = webkit::NetworkSession::new(data.to_str(), cache.to_str());
        if let Some(cm) = ns.cookie_manager() {
            cm.set_persistent_storage(&data.join("cookies.sqlite").to_string_lossy(), webkit::CookiePersistentStorage::Sqlite);
        }
        ns.set_persistent_credential_storage_enabled(false);
        let ucm = webkit::UserContentManager::new();
        ucm.add_script(&webkit::UserScript::new(AGENT_JS, webkit::UserContentInjectedFrames::AllFrames, webkit::UserScriptInjectionTime::Start, &[], &[]));
        let settings = webkit::Settings::new();
        settings.set_enable_developer_extras(std::env::var_os("LIMON_DEVTOOLS").is_some());
        settings.set_javascript_can_open_windows_automatically(false);
        settings.set_media_playback_requires_user_gesture(true);
        settings.set_allow_file_access_from_file_urls(false);
        settings.set_allow_universal_access_from_file_urls(false);

        // ---- 工具栏 ----
        let root = gtk::Box::new(gtk::Orientation::Vertical, 0);
        root.add_css_class("browser-panel");
        root.set_width_request(360);
        let tb = gtk::Box::new(gtk::Orientation::Horizontal, 2);
        tb.add_css_class("browser-toolbar");
        let back = icons::button("chevronLeft", "后退");
        let fwd = icons::button("chevronRight", "前进");
        let reload = icons::button("refresh", "刷新");
        let url = gtk::Entry::new();
        url.set_hexpand(true);
        url.set_placeholder_text(Some("输入网址"));
        url.set_input_purpose(gtk::InputPurpose::Url);
        let tab_model = gtk::StringList::new(&[]);
        let tab_dd = gtk::DropDown::new(Some(tab_model.clone()), None::<gtk::Expression>);
        tab_dd.set_tooltip_text(Some("标签页"));
        tab_dd.set_valign(gtk::Align::Center);
        let new_tab = icons::button("plus", "新建标签页");
        let close_tab = icons::button("x", "关闭标签页");
        let close_panel = icons::button("panelRight", "关闭浏览器面板");
        for w in [back.upcast_ref::<gtk::Widget>(), fwd.upcast_ref(), reload.upcast_ref(), url.upcast_ref(), tab_dd.upcast_ref(), new_tab.upcast_ref(), close_tab.upcast_ref(), close_panel.upcast_ref()] {
            tb.append(w);
        }
        root.append(&tb);

        // ---- AI 正在操作 ----
        let (ai_bar, ai_label) = bar(&["ai"]);
        ai_bar.prepend(&LIcon::new("sparkle", 16));
        let stop_btn = small_button("停止", Some("destructive-action"));
        let take_btn = small_button("接管", None);
        ai_bar.append(&take_btn);
        ai_bar.append(&stop_btn);
        root.append(&ai_bar);

        // ---- 授权条 ----
        let (auth_bar, auth_label) = bar(&["auth"]);
        auth_bar.prepend(&LIcon::new("shield", 16));
        let a_once = small_button("仅这次", None);
        let a_sess = small_button("本会话", None);
        let a_always = small_button("一直允许", Some("suggested-action"));
        let a_deny = small_button("拒绝", None);
        let ab = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        ab.append(&a_once);
        ab.append(&a_sess);
        ab.append(&a_always);
        ab.append(&a_deny);
        let auth_col = gtk::Box::new(gtk::Orientation::Vertical, 6);
        auth_col.set_hexpand(true);
        auth_bar.remove(&auth_label);
        auth_col.append(&auth_label);
        auth_col.append(&ab);
        auth_bar.append(&auth_col);
        root.append(&auth_bar);

        // ---- JS 弹窗 ----
        let (dlg_bar, dlg_label) = bar(&["dialog"]);
        dlg_bar.prepend(&LIcon::new("message", 16));
        let dlg_entry = gtk::Entry::new();
        dlg_entry.set_visible(false);
        dlg_entry.set_width_chars(14);
        let dlg_ok = small_button("确定", Some("suggested-action"));
        let dlg_cancel = small_button("取消", None);
        dlg_bar.append(&dlg_entry);
        dlg_bar.append(&dlg_cancel);
        dlg_bar.append(&dlg_ok);
        root.append(&dlg_bar);

        let stack = gtk::Stack::new();
        stack.set_vexpand(true);
        stack.set_hexpand(true);
        root.append(&stack);

        let b = Rc::new(Browser {
            root,
            ns,
            ucm,
            settings,
            stack,
            tabs: RefCell::new(vec![]),
            cur: Cell::new(0),
            tab_model,
            tab_dd,
            syncing: Cell::new(false),
            url,
            back,
            fwd,
            ai_bar,
            ai_label,
            take_btn,
            auth_bar,
            auth_label,
            dlg_bar,
            dlg_label,
            dlg_entry,
            dlg_cancel,
            queue: RefCell::new(VecDeque::new()),
            running: Cell::new(false),
            current: RefCell::new(None),
            takeover: Cell::new(false),
            auths: RefCell::new(VecDeque::new()),
            auth_gen: Cell::new(0),
            session_grants: RefCell::new(HashMap::new()),
            once: RefCell::new(HashSet::new()),
            shot: Cell::new(None),
            last_sid: RefCell::new(String::new()),
            ai_hide_gen: Cell::new(0),
        });

        // 模型触发的下载取消；用户自己的下载走默认位置（下载目录）
        let w = Rc::downgrade(&b);
        b.ns.connect_download_started(move |_, d| {
            let Some(b) = w.upgrade() else { return };
            let name = d.request().and_then(|r| r.uri()).map(|u| u.to_string()).unwrap_or_default();
            if let Some(c) = b.current.borrow().clone() {
                d.cancel();
                c.note(format!("页面触发了下载（{}），模型触发的下载已取消，需要的话请用户自己在浏览器面板里下载", clip(&name, 120)));
                return;
            }
            d.connect_finished(|d| {
                if let Some(p) = d.destination() {
                    let p = glib::filename_from_uri(&p).map(|(p, _)| p.to_string_lossy().to_string()).unwrap_or_else(|_| p.to_string());
                    toast(&format!("已下载到 {p}"));
                }
            });
        });

        let w = Rc::downgrade(&b);
        b.back.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.cur_view().go_back();
            }
        });
        let w = Rc::downgrade(&b);
        b.fwd.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.cur_view().go_forward();
            }
        });
        let w = Rc::downgrade(&b);
        reload.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.cur_view().reload();
            }
        });
        let w = Rc::downgrade(&b);
        b.url.connect_activate(move |e| {
            let Some(b) = w.upgrade() else { return };
            match normalize(&e.text()) {
                Ok(u) => {
                    // 用户自己在地址栏打开的网站：浏览器整个 App 共用，本次运行期间对所有会话都算已授权
                    let site = site_of(&u);
                    if !site.is_empty() {
                        b.session_grants.borrow_mut().entry(String::new()).or_default().insert(site.clone());
                    }
                    let v = b.cur_view();
                    v.load_uri(&u);
                    v.grab_focus();
                }
                Err(m) => toast(&m),
            }
        });
        let w = Rc::downgrade(&b);
        b.tab_dd.connect_selected_notify(move |dd| {
            let Some(b) = w.upgrade() else { return };
            if !b.syncing.get() {
                b.select_tab(dd.selected() as usize);
            }
        });
        let w = Rc::downgrade(&b);
        new_tab.connect_clicked(move |_| {
            let Some(b) = w.upgrade() else { return };
            if b.tabs.borrow().len() >= MAX_TABS {
                toast("最多 8 个标签页");
                return;
            }
            b.add_tab(None);
            b.url.grab_focus();
        });
        let w = Rc::downgrade(&b);
        close_tab.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.close_tab(b.cur.get());
            }
        });
        let w = Rc::downgrade(&b);
        close_panel.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.set_open(false);
            }
        });
        let w = Rc::downgrade(&b);
        stop_btn.connect_clicked(move |_| {
            let Some(b) = w.upgrade() else { return };
            let c = b.current.borrow().clone();
            let sid = c.as_ref().map(|c| c.sid.clone()).unwrap_or_else(|| b.last_sid.borrow().clone());
            if let Some(c) = c {
                c.cancelled.set(true);
            }
            b.deny_all_auth();
            if !sid.is_empty() {
                app::call("POST", format!("/api/sessions/{sid}/cancel"), None, |_| {});
            }
        });
        let w = Rc::downgrade(&b);
        b.take_btn.clone().connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.takeover.set(!b.takeover.get());
                b.update_ai_bar(None);
            }
        });
        for (bt, choice) in [(&a_once, 1), (&a_sess, 2), (&a_always, 3), (&a_deny, 0)] {
            let w = Rc::downgrade(&b);
            bt.connect_clicked(move |_| {
                if let Some(b) = w.upgrade() {
                    b.answer_auth(choice);
                }
            });
        }
        let w = Rc::downgrade(&b);
        dlg_ok.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                let t = b.dlg_entry.text().to_string();
                b.resolve_dialog(&b.cur_tab(), true, Some(t));
            }
        });
        let w = Rc::downgrade(&b);
        b.dlg_cancel.connect_clicked(move |_| {
            if let Some(b) = w.upgrade() {
                b.resolve_dialog(&b.cur_tab(), false, None);
            }
        });
        let w = Rc::downgrade(&b);
        b.dlg_entry.connect_activate(move |e| {
            if let Some(b) = w.upgrade() {
                b.resolve_dialog(&b.cur_tab(), true, Some(e.text().to_string()));
            }
        });

        b.add_tab(None);
        b
    }

    pub fn set_open(&self, open: bool) {
        self.root.set_visible(open);
    }

    // ---------------- 标签页 ----------------

    fn cur_tab(&self) -> Rc<Tab> {
        let t = self.tabs.borrow();
        t[self.cur.get().min(t.len() - 1)].clone()
    }

    fn cur_view(&self) -> webkit::WebView {
        self.cur_tab().view.clone()
    }

    fn tab_of(&self, v: &webkit::WebView) -> Option<Rc<Tab>> {
        self.tabs.borrow().iter().find(|t| &t.view == v).cloned()
    }

    fn new_view(&self, related: Option<&webkit::WebView>) -> webkit::WebView {
        let b = webkit::WebView::builder().user_content_manager(&self.ucm).settings(&self.settings);
        let v = match related {
            Some(r) => b.related_view(r).build(),
            None => b.network_session(&self.ns).build(),
        };
        v.set_vexpand(true);
        v.set_hexpand(true);
        v
    }

    /// 加一个标签页并切过去；view 为空时新建空白页。
    fn add_tab(self: &Rc<Self>, view: Option<webkit::WebView>) -> Rc<Tab> {
        let fresh = view.is_none();
        let v = view.unwrap_or_else(|| self.new_view(None));
        let t = Rc::new(Tab { view: v.clone(), dialog: RefCell::new(None), dialog_gen: Cell::new(0), load_error: RefCell::new(None) });
        self.hook(&t);
        self.stack.add_child(&v);
        self.tabs.borrow_mut().push(t.clone());
        let n = self.tabs.borrow().len();
        self.select_tab(n - 1);
        if fresh {
            v.load_uri("about:blank");
        }
        t
    }

    fn select_tab(&self, i: usize) {
        let n = self.tabs.borrow().len();
        if i >= n {
            return;
        }
        self.cur.set(i);
        let v = self.cur_view();
        self.stack.set_visible_child(&v);
        self.sync_tabs();
        self.sync_nav();
        self.sync_dialog_bar();
    }

    fn close_tab(self: &Rc<Self>, i: usize) {
        let n = self.tabs.borrow().len();
        if i >= n {
            return;
        }
        if n == 1 {
            let t = self.cur_tab();
            self.resolve_dialog(&t, false, None);
            t.view.load_uri("about:blank");
            return;
        }
        let t = self.tabs.borrow_mut().remove(i);
        self.resolve_dialog(&t, false, None);
        self.stack.remove(&t.view);
        let cur = self.cur.get();
        let next = if cur > i { cur - 1 } else { cur.min(n - 2) };
        self.select_tab(next);
    }

    fn tab_name(t: &Tab) -> String {
        let title = t.view.title().map(|x| x.to_string()).unwrap_or_default();
        let uri = t.view.uri().map(|x| x.to_string()).unwrap_or_default();
        if !title.trim().is_empty() {
            title
        } else if uri.is_empty() || uri == "about:blank" {
            "新标签页".into()
        } else {
            uri
        }
    }

    fn sync_tabs(&self) {
        self.syncing.set(true);
        let names: Vec<String> = self.tabs.borrow().iter().map(|t| clip(&Self::tab_name(t), 20)).collect();
        let refs: Vec<&str> = names.iter().map(|x| x.as_str()).collect();
        self.tab_model.splice(0, self.tab_model.n_items(), &refs);
        self.tab_dd.set_selected(self.cur.get() as u32);
        self.syncing.set(false);
    }

    fn sync_nav(&self) {
        let v = self.cur_view();
        self.back.set_sensitive(v.can_go_back());
        self.fwd.set_sensitive(v.can_go_forward());
        if !self.url.has_focus() {
            let u = v.uri().map(|x| x.to_string()).unwrap_or_default();
            self.url.set_text(if u == "about:blank" { "" } else { &u });
        }
    }

    /// 给一个标签页的 WebView 接上信号。
    fn hook(self: &Rc<Self>, t: &Rc<Tab>) {
        let v = &t.view;
        let w = Rc::downgrade(self);
        v.connect_title_notify(move |_| {
            if let Some(b) = w.upgrade() {
                b.sync_tabs();
            }
        });
        let w = Rc::downgrade(self);
        v.connect_uri_notify(move |v| {
            if let Some(b) = w.upgrade() {
                b.sync_tabs();
                if &b.cur_view() == v {
                    b.sync_nav();
                }
            }
        });
        let (w, wt) = (Rc::downgrade(self), Rc::downgrade(t));
        v.connect_load_changed(move |v, ev| {
            if ev == webkit::LoadEvent::Started {
                if let Some(t) = wt.upgrade() {
                    t.load_error.replace(None);
                }
            }
            if let Some(b) = w.upgrade() {
                if &b.cur_view() == v {
                    b.sync_nav();
                }
            }
        });
        let wt = Rc::downgrade(t);
        v.connect_load_failed(move |_, _, uri, e| {
            if e.matches(webkit::NetworkError::Cancelled) || e.matches(webkit::PolicyError::FrameLoadInterruptedByPolicyChange) {
                return false;
            }
            if let Some(t) = wt.upgrade() {
                t.load_error.replace(Some(format!("{}（{}）", e.message(), clip(uri, 200))));
            }
            false
        });
        // 网页进程崩了：记下错误，用户刷新即可
        let wt = Rc::downgrade(t);
        v.connect_web_process_terminated(move |_, _| {
            if let Some(t) = wt.upgrade() {
                t.load_error.replace(Some("网页进程意外退出，请刷新页面".into()));
                t.dialog.replace(None);
            }
        });
        // 新窗口（target=_blank、window.open）：在内置浏览器开新标签
        let w = Rc::downgrade(self);
        v.connect_create(move |v, action| {
            let b = w.upgrade()?;
            let uri = action.request().and_then(|r| r.uri()).map(|u| u.to_string()).unwrap_or_default();
            if b.tabs.borrow().len() >= MAX_TABS {
                if !uri.is_empty() && frame_scheme_ok(&uri) {
                    v.load_uri(&uri);
                }
                return None;
            }
            let nv = b.new_view(Some(v));
            b.add_tab(Some(nv.clone()));
            Some(nv.upcast())
        });
        // window.close()
        let w = Rc::downgrade(self);
        v.connect_close(move |v| {
            if let Some(b) = w.upgrade() {
                let i = b.tabs.borrow().iter().position(|t| &t.view == v);
                if let Some(i) = i {
                    b.close_tab(i);
                }
            }
        });
        // JS 弹窗：不弹系统框，挂起显示在面板顶部
        let (w, wt) = (Rc::downgrade(self), Rc::downgrade(t));
        v.connect_script_dialog(move |_, d| {
            let (Some(b), Some(t)) = (w.upgrade(), wt.upgrade()) else { return false };
            let kind = d.dialog_type();
            if kind == webkit::ScriptDialogType::BeforeUnloadConfirm {
                d.confirm_set_confirmed(true);
                return true;
            }
            // 已有挂起的（不该发生）：先取消旧的
            if t.dialog.borrow().is_some() {
                b.resolve_dialog(&t, false, None);
            }
            let msg = d.message().map(|m| m.to_string()).unwrap_or_default();
            if kind == webkit::ScriptDialogType::Prompt {
                b.dlg_entry.set_text(&d.prompt_get_default_text().map(|x| x.to_string()).unwrap_or_default());
            }
            t.dialog.replace(Some(PendingDialog { d: d.clone(), kind, msg }));
            let g = t.dialog_gen.get() + 1;
            t.dialog_gen.set(g);
            let (w2, wt2) = (w.clone(), wt.clone());
            glib::timeout_add_seconds_local_once(DIALOG_WAIT, move || {
                if let (Some(b), Some(t)) = (w2.upgrade(), wt2.upgrade()) {
                    if t.dialog_gen.get() == g && t.dialog.borrow().is_some() {
                        b.resolve_dialog(&t, false, None);
                    }
                }
            });
            b.sync_dialog_bar();
            true
        });
        // 协议白名单、逐站授权、模型触发的下载
        let w = Rc::downgrade(self);
        v.connect_decide_policy(move |v, decision, kind| {
            let Some(b) = w.upgrade() else { return false };
            match kind {
                webkit::PolicyDecisionType::NavigationAction | webkit::PolicyDecisionType::NewWindowAction => {
                    let Some(nav) = decision.downcast_ref::<webkit::NavigationPolicyDecision>() else { return false };
                    let Some(action) = nav.navigation_action() else { return false };
                    let uri = action.request().and_then(|r| r.uri()).map(|u| u.to_string()).unwrap_or_default();
                    if uri.is_empty() || frame_scheme_ok(&uri) {
                        return false;
                    }
                    decision.ignore();
                    if let Some(c) = b.current.borrow().clone() {
                        c.note(format!("已拒绝打开 {}：只允许 http、https 网址", clip(&uri, 120)));
                    }
                    true
                }
                webkit::PolicyDecisionType::Response => {
                    let Some(r) = decision.downcast_ref::<webkit::ResponsePolicyDecision>() else { return false };
                    if !r.is_main_frame_main_resource() {
                        return false;
                    }
                    let Some(c) = b.current.borrow().clone() else { return false };
                    if &b.cur_view() != v {
                        return false;
                    }
                    let uri = r.request().and_then(|r| r.uri()).map(|u| u.to_string()).unwrap_or_default();
                    if !r.is_mime_type_supported() {
                        decision.ignore();
                        c.note(format!("页面触发了下载（{}），模型触发的下载已取消，需要的话请用户自己在浏览器面板里下载", clip(&uri, 120)));
                        return true;
                    }
                    if !matches!(scheme_of(&uri).as_str(), "http" | "https" | "about") {
                        decision.ignore();
                        c.note(format!("已拒绝打开 {}：只允许 http、https 网址", clip(&uri, 120)));
                        return true;
                    }
                    let site = site_of(&uri);
                    if site.is_empty() || b.allowed(&c.sid, &site) {
                        return false;
                    }
                    let d = decision.clone();
                    let c2 = c.clone();
                    let s2 = site.clone();
                    b.ask(&c.sid, &site, move |ok| {
                        if ok {
                            d.use_();
                        } else {
                            d.ignore();
                            c2.note(format!("用户没有允许访问 {s2}，已停在原页面"));
                        }
                    });
                    true
                }
                _ => false,
            }
        });
    }

    // ---------------- 弹窗 ----------------

    fn sync_dialog_bar(&self) {
        let t = self.cur_tab();
        let d = t.dialog.borrow();
        match d.as_ref() {
            Some(p) => {
                let kind = match p.kind {
                    webkit::ScriptDialogType::Confirm => "确认",
                    webkit::ScriptDialogType::Prompt => "输入",
                    _ => "提示",
                };
                self.dlg_label.set_text(&format!("页面{kind}：{}", clip(&p.msg, 300)));
                self.dlg_entry.set_visible(p.kind == webkit::ScriptDialogType::Prompt);
                self.dlg_cancel.set_visible(p.kind != webkit::ScriptDialogType::Alert);
                self.dlg_bar.set_visible(true);
            }
            None => self.dlg_bar.set_visible(false),
        }
    }

    fn resolve_dialog(&self, t: &Rc<Tab>, accept: bool, text: Option<String>) -> Option<String> {
        let p = t.dialog.borrow_mut().take()?;
        match p.kind {
            webkit::ScriptDialogType::Confirm | webkit::ScriptDialogType::BeforeUnloadConfirm => p.d.confirm_set_confirmed(accept),
            webkit::ScriptDialogType::Prompt if accept => p.d.prompt_set_text(&text.unwrap_or_default()),
            _ => {}
        }
        p.d.close();
        self.sync_dialog_bar();
        Some(p.msg)
    }

    fn dialog_hint(&self) -> Option<String> {
        let t = self.cur_tab();
        let d = t.dialog.borrow();
        d.as_ref().map(|p| {
            let kind = match p.kind {
                webkit::ScriptDialogType::Confirm => "confirm",
                webkit::ScriptDialogType::Prompt => "prompt",
                _ => "alert",
            };
            format!("页面有一个弹窗：{kind}「{}」，用 browser_dialog 处理", clip(&p.msg, 200))
        })
    }

    fn dialog_pending(&self, v: &webkit::WebView) -> bool {
        self.tab_of(v).map(|t| t.dialog.borrow().is_some()).unwrap_or(false)
    }

    // ---------------- 逐站授权 ----------------

    fn allowed(&self, sid: &str, site: &str) -> bool {
        if app().cfg.borrow().browser_sites.iter().any(|x| x == site) {
            return true;
        }
        if self.once.borrow().contains(site) {
            return true;
        }
        let g = self.session_grants.borrow();
        g.get(sid).map(|s| s.contains(site)).unwrap_or(false) || g.get("").map(|s| s.contains(site)).unwrap_or(false)
    }

    fn ask(self: &Rc<Self>, sid: &str, site: &str, cb: impl FnOnce(bool) + 'static) {
        if self.allowed(sid, site) {
            cb(true);
            return;
        }
        {
            let mut q = self.auths.borrow_mut();
            if let Some(r) = q.iter_mut().find(|r| r.site == site && r.sid == sid) {
                r.waiters.push(Box::new(cb));
                return;
            }
            let g = self.auth_gen.get() + 1;
            self.auth_gen.set(g);
            q.push_back(AuthReq { site: site.to_string(), sid: sid.to_string(), gen: g, waiters: vec![Box::new(cb)] });
            let w = Rc::downgrade(self);
            glib::timeout_add_seconds_local_once(AUTH_WAIT, move || {
                if let Some(b) = w.upgrade() {
                    let r = {
                        let mut q = b.auths.borrow_mut();
                        q.iter().position(|r| r.gen == g).and_then(|i| q.remove(i))
                    };
                    if let Some(r) = r {
                        for f in r.waiters {
                            f(false);
                        }
                        b.sync_auth_bar();
                    }
                }
            });
        }
        self.set_open(true);
        self.sync_auth_bar();
    }

    async fn ask_async(self: &Rc<Self>, sid: &str, site: &str) -> bool {
        let (tx, rx) = async_channel::bounded::<bool>(1);
        self.ask(sid, site, move |ok| {
            let _ = tx.try_send(ok);
        });
        rx.recv().await.unwrap_or(false)
    }

    fn sync_auth_bar(&self) {
        let q = self.auths.borrow();
        match q.front() {
            Some(r) => {
                self.auth_label.set_text(&format!("Limon 想访问 {}", r.site));
                self.auth_bar.set_visible(true);
            }
            None => self.auth_bar.set_visible(false),
        }
    }

    /// 0 拒绝，1 仅这次，2 本会话，3 一直允许
    fn answer_auth(&self, choice: u8) {
        let Some(r) = self.auths.borrow_mut().pop_front() else { return };
        match choice {
            1 => {
                self.once.borrow_mut().insert(r.site.clone());
            }
            2 => {
                self.session_grants.borrow_mut().entry(r.sid.clone()).or_default().insert(r.site.clone());
            }
            3 => {
                let a = app();
                {
                    let mut c = a.cfg.borrow_mut();
                    if !c.browser_sites.contains(&r.site) {
                        c.browser_sites.push(r.site.clone());
                    }
                }
                a.save_cfg();
            }
            _ => {}
        }
        for f in r.waiters {
            f(choice != 0);
        }
        self.sync_auth_bar();
    }

    fn deny_all_auth(&self) {
        let all: Vec<AuthReq> = self.auths.borrow_mut().drain(..).collect();
        for r in all {
            for f in r.waiters {
                f(false);
            }
        }
        self.sync_auth_bar();
    }

    // ---------------- AI 操作条 ----------------

    fn update_ai_bar(&self, doing: Option<&str>) {
        if self.takeover.get() {
            self.ai_label.set_text("你已接管浏览器，AI 暂停中");
            self.take_btn.set_label("交还");
            self.ai_bar.set_visible(true);
            return;
        }
        self.take_btn.set_label("接管");
        match doing {
            Some(t) => {
                self.ai_hide_gen.set(self.ai_hide_gen.get() + 1);
                self.ai_label.set_text(&format!("AI 正在操作：{}", clip(t, 120)));
                self.ai_bar.set_visible(true);
            }
            None if self.current.borrow().is_some() => {}
            None => self.ai_bar.set_visible(false),
        }
    }

    /// 一步做完后稍等再收起操作条（连续多步时不闪）
    fn hide_ai_bar_later(self: &Rc<Self>) {
        let g = self.ai_hide_gen.get() + 1;
        self.ai_hide_gen.set(g);
        let w = Rc::downgrade(self);
        glib::timeout_add_local_once(Duration::from_millis(1500), move || {
            if let Some(b) = w.upgrade() {
                if b.ai_hide_gen.get() == g && b.current.borrow().is_none() && !b.takeover.get() {
                    b.ai_bar.set_visible(false);
                }
            }
        });
    }

    // ---------------- 执行 browser_call ----------------

    fn pump(self: &Rc<Self>) {
        if self.running.get() {
            return;
        }
        let Some(v) = self.queue.borrow_mut().pop_front() else { return };
        self.running.set(true);
        let me = self.clone();
        app::spawn(async move {
            let id = s(&v, "call_id");
            let tool = s(&v, "tool");
            let args = if v["args"].is_object() { v["args"].clone() } else { json!({}) };
            let body = if me.takeover.get() {
                json!({"ok": false, "text": "用户正在接管浏览器，请等用户交还后再操作"})
            } else {
                let call = Rc::new(Call { id: id.clone(), sid: s(&v, "session_id"), cancelled: Cell::new(false), notes: RefCell::new(vec![]) });
                me.last_sid.replace(call.sid.clone());
                me.current.replace(Some(call.clone()));
                let summary = s(&args, "summary");
                me.update_ai_bar(Some(if summary.is_empty() { tool_title(&tool) } else { &summary }));
                let r = me.exec_tool(&call, &tool, &args).await;
                me.current.replace(None);
                me.once.borrow_mut().clear();
                me.hide_ai_bar_later();
                me.result_body(&call, &tool, r)
            };
            post(&id, body);
            me.running.set(false);
            me.pump();
        });
    }

    fn result_body(&self, call: &Call, tool: &str, r: R) -> Value {
        let notes = call.notes.borrow().join("\n");
        let (ok, mut text, image) = match r {
            Ok(o) => (true, o.text, o.image),
            Err(e) => (false, e, None),
        };
        if call.cancelled.get() && !ok {
            text = "已停止".into();
        }
        if !notes.is_empty() {
            text = format!("{notes}\n{text}");
        }
        if tool != "dialog" {
            if let Some(h) = self.dialog_hint() {
                text = format!("{}\n{h}", text.trim_end());
            }
        }
        let v = self.cur_view();
        let mut body = json!({
            "ok": ok,
            "text": text.trim().to_string(),
            "url": v.uri().map(|x| x.to_string()).unwrap_or_default(),
            "title": v.title().map(|x| x.to_string()).unwrap_or_default(),
        });
        if let Some(img) = image {
            body["image"] = json!(img);
            body["image_mime"] = json!("image/jpeg");
        }
        body
    }

    fn cancelled(&self) -> bool {
        self.current.borrow().as_ref().map(|c| c.cancelled.get()).unwrap_or(false)
    }

    /// 在页面里执行注入脚本命令，拿回 JSON。页面被 JS 弹窗挂住时返回 DIALOG。
    async fn js_on(&self, view: &webkit::WebView, cmd: &str, args: Value, limit_ms: u64) -> Result<Value, String> {
        let j = json!({ "cmd": cmd, "args": args }).to_string();
        let d = glib::VariantDict::new(None);
        d.insert_value("j", &j.to_variant());
        let fut = view.call_async_javascript_function_future("return await window.__limonAgent.exec(j);", Some(&d.end()), None, None);
        let (tx, rx) = async_channel::bounded::<Result<String, String>>(1);
        glib::spawn_future_local(async move {
            let r = fut.await.map(|v| v.to_str().to_string()).map_err(|e| e.message().to_string());
            let _ = tx.send(r).await;
        });
        let start = Instant::now();
        loop {
            match rx.try_recv() {
                Ok(Ok(t)) => return serde_json::from_str::<Value>(&t).map_err(|_| "页面返回的结果无法解析".to_string()),
                Ok(Err(e)) => {
                    if e.contains("__limonAgent") {
                        return Err("页面还没准备好，请稍后再试".into());
                    }
                    return Err(format!("页面脚本出错：{e}"));
                }
                Err(async_channel::TryRecvError::Closed) => return Err("页面脚本中断".into()),
                Err(async_channel::TryRecvError::Empty) => {}
            }
            if self.dialog_pending(view) {
                return Err(DIALOG.into());
            }
            if self.cancelled() {
                return Err("已停止".into());
            }
            if start.elapsed() > Duration::from_millis(limit_ms) {
                return Err("页面没有响应（超时）".into());
            }
            sleep(50).await;
        }
    }

    /// 执行命令；结果 ok:false 时转成 Err(原因)。
    async fn agent(&self, view: &webkit::WebView, cmd: &str, args: Value, limit_ms: u64) -> Result<Value, String> {
        let v = self.js_on(view, cmd, args, limit_ms).await?;
        if v.get("ok").and_then(|x| x.as_bool()) == Some(false) {
            let t = s(&v, "text");
            return Err(if t.is_empty() { "操作失败".into() } else { t });
        }
        Ok(v)
    }

    /// 只读命令：有挂起弹窗时直接提示先处理弹窗
    async fn read_cmd(&self, cmd: &str, args: Value) -> R {
        let v = self.cur_view();
        if self.dialog_pending(&v) {
            return Err("页面有挂起的弹窗，页面脚本暂停了，请先用 browser_dialog 处理".into());
        }
        match self.agent(&v, cmd, args, 30_000).await {
            Ok(r) => Ok(Out::text(s(&r, "text"))),
            Err(e) if e == DIALOG => Err("执行中页面弹出了弹窗，请先用 browser_dialog 处理".into()),
            Err(e) => Err(e),
        }
    }

    async fn snapshot_text(&self, view: &webkit::WebView) -> String {
        match self.agent(view, "snapshot", json!({ "max_chars": SNAP_CHARS }), 20_000).await {
            Ok(r) => s(&r, "text"),
            Err(e) if e == DIALOG => String::new(),
            Err(e) => format!("（读取页面结构失败：{e}）"),
        }
    }

    /// 等授权条有结果、等加载完成（最多 limit 毫秒，不含等授权的时间）。返回是否超时。
    async fn wait_load(&self, view: &webkit::WebView, limit_ms: u64) -> bool {
        let mut waited = 0u64;
        loop {
            if self.cancelled() || self.dialog_pending(view) {
                return false;
            }
            let auth = !self.auths.borrow().is_empty();
            if !auth && !view.is_loading() {
                return false;
            }
            if !auth {
                waited += 100;
                if waited > limit_ms {
                    return true;
                }
            }
            sleep(100).await;
        }
    }

    /// 写操作之后：等授权、加载、稳定，再取快照；地址变了在前面说明。
    async fn after_action(&self, view: &webkit::WebView, before: String, action: String) -> R {
        sleep(150).await;
        self.wait_load(view, 15_000).await;
        if self.cancelled() {
            return Err("已停止".into());
        }
        if self.dialog_pending(view) {
            return Ok(Out::text(action));
        }
        let _ = self.js_on(view, "settle", json!({ "max": 3000 }), 8_000).await;
        let snap = self.snapshot_text(view).await;
        let after = view.uri().map(|x| x.to_string()).unwrap_or_default();
        let mut t = String::new();
        if after != before {
            t.push_str(&format!("页面已跳转到 {after}\n"));
        }
        t.push_str(&action);
        if !snap.is_empty() {
            t.push('\n');
            t.push_str(&snap);
        }
        Ok(Out::text(t))
    }

    async fn act(&self, cmd: &str, args: Value) -> R {
        let view = self.cur_view();
        if self.dialog_pending(&view) {
            return Err("页面有挂起的弹窗，请先用 browser_dialog 处理".into());
        }
        let before = view.uri().map(|x| x.to_string()).unwrap_or_default();
        let action = match self.agent(&view, cmd, args, 20_000).await {
            Ok(r) => s(&r, "text"),
            Err(e) if e == DIALOG => "已执行，页面弹出了一个弹窗".into(),
            Err(e) => return Err(e),
        };
        self.after_action(&view, before, action).await
    }

    /// 截图像素 → 页面 CSS 像素（按最近一张截图的缩放比）
    async fn to_css(&self, x: f64, y: f64) -> (f64, f64) {
        let Some(m) = self.shot.get() else { return (x, y) };
        let (cx, mut cy) = (m.ox + x * m.ratio, m.oy + y * m.ratio);
        if m.doc {
            if let Ok(st) = self.agent(&self.cur_view(), "state", json!({}), 5_000).await {
                cy -= st["scroll_y"].as_f64().unwrap_or(0.0);
            }
        }
        (cx, cy)
    }

    async fn coord_args(&self, args: &Value) -> Value {
        let mut a = args.clone();
        if a.get("ref").and_then(|r| r.as_str()).map(|r| !r.is_empty()).unwrap_or(false) {
            return a;
        }
        if let (Some(x), Some(y)) = (args["x"].as_f64(), args["y"].as_f64()) {
            let (cx, cy) = self.to_css(x, y).await;
            a["x"] = json!(cx);
            a["y"] = json!(cy);
        }
        a
    }

    async fn exec_tool(self: &Rc<Self>, call: &Rc<Call>, tool: &str, args: &Value) -> R {
        match tool {
            "navigate" => self.navigate(call, args).await,
            "tabs" => self.tabs_tool(call, args).await,
            "snapshot" => self.read_cmd("snapshot", args.clone()).await,
            "find" => self.read_cmd("find", args.clone()).await,
            "get_text" => self.read_cmd("text", args.clone()).await,
            "console" => self.read_cmd("console", args.clone()).await,
            "evaluate" => self.read_cmd("evaluate", args.clone()).await,
            "screenshot" => self.screenshot(args).await,
            "click" => {
                let a = self.coord_args(args).await;
                self.act("click", a).await
            }
            "hover" => {
                let a = self.coord_args(args).await;
                self.act("hover", a).await
            }
            "type" => self.act("type", args.clone()).await,
            "fill_form" => self.act("fill", args.clone()).await,
            "select" => self.act("select", args.clone()).await,
            "press_key" => self.act("press", args.clone()).await,
            "scroll" => self.act("scroll", args.clone()).await,
            "wait_for" => self.wait_for(args).await,
            "dialog" => self.dialog_tool(args).await,
            _ => Err(format!("这个版本的 Limon 不支持 browser_{tool}")),
        }
    }

    /// 授权检查 → 打开 → 等加载 → 快照
    async fn open_url(self: &Rc<Self>, call: &Call, view: &webkit::WebView, raw: &str) -> R {
        let u = normalize(raw)?;
        let site = site_of(&u);
        if !site.is_empty() && !self.allowed(&call.sid, &site) {
            if !self.ask_async(&call.sid, &site).await {
                return Err(if call.cancelled.get() { "已停止".into() } else { format!("用户没有允许访问 {site}") });
            }
            // 「仅这次」之外的选择也让这一步的跳转直接通过
            self.once.borrow_mut().insert(site);
        }
        view.load_uri(&u);
        self.finish_load(call, view).await
    }

    async fn finish_load(&self, call: &Call, view: &webkit::WebView) -> R {
        sleep(200).await;
        let timed_out = self.wait_load(view, 30_000).await;
        if call.cancelled.get() {
            return Err("已停止".into());
        }
        if let Some(t) = self.tab_of(view) {
            if let Some(e) = t.load_error.borrow().clone() {
                return Err(format!("打开失败：{e}"));
            }
        }
        if let Some(n) = call.notes.borrow().iter().find(|n| n.contains("没有允许") || n.contains("已拒绝打开")).cloned() {
            return Err(n);
        }
        if self.dialog_pending(view) {
            return Ok(Out::text("页面已打开"));
        }
        let _ = self.js_on(view, "settle", json!({ "max": 3000 }), 8_000).await;
        let snap = self.snapshot_text(view).await;
        let mut t = String::new();
        if timed_out {
            t.push_str("页面还没完全加载完（已等 30 秒），以下是当前内容\n");
        }
        t.push_str(&snap);
        Ok(Out::text(t))
    }

    async fn navigate(self: &Rc<Self>, call: &Rc<Call>, args: &Value) -> R {
        if let Some(n) = args["tab"].as_u64() {
            let i = n.saturating_sub(1) as usize;
            if i >= self.tabs.borrow().len() {
                return Err(format!("没有标签页 {n}"));
            }
            self.select_tab(i);
        }
        if args["new_tab"].as_bool() == Some(true) {
            if self.tabs.borrow().len() >= MAX_TABS {
                return Err("最多 8 个标签页，请先关闭不用的".into());
            }
            self.add_tab(None);
        }
        let view = self.cur_view();
        let t = self.cur_tab();
        self.resolve_dialog(&t, false, None);
        let url = s(args, "url");
        let flag = |k: &str| args[k].as_bool() == Some(true) || url == k;
        if flag("back") {
            if !view.can_go_back() {
                return Err("没有可以后退的页面".into());
            }
            view.go_back();
            return self.finish_load(call, &view).await;
        }
        if flag("forward") {
            if !view.can_go_forward() {
                return Err("没有可以前进的页面".into());
            }
            view.go_forward();
            return self.finish_load(call, &view).await;
        }
        if flag("reload") {
            view.reload();
            return self.finish_load(call, &view).await;
        }
        self.open_url(call, &view, &url).await
    }

    fn tab_list(&self) -> String {
        let cur = self.cur.get();
        self.tabs
            .borrow()
            .iter()
            .enumerate()
            .map(|(i, t)| {
                let title = t.view.title().map(|x| x.to_string()).filter(|x| !x.trim().is_empty()).unwrap_or_else(|| "(无标题)".into());
                let uri = t.view.uri().map(|x| x.to_string()).unwrap_or_else(|| "about:blank".into());
                format!("[{}] {} — {}{}", i + 1, clip(&title, 80), uri, if i == cur { "（当前）" } else { "" })
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    async fn tabs_tool(self: &Rc<Self>, call: &Rc<Call>, args: &Value) -> R {
        let action = s(args, "action");
        let idx = |n: &Value| n.as_u64().map(|n| n.saturating_sub(1) as usize);
        match action.as_str() {
            "" | "list" => Ok(Out::text(self.tab_list())),
            "new" => {
                if self.tabs.borrow().len() >= MAX_TABS {
                    return Err("最多 8 个标签页，请先关闭不用的".into());
                }
                self.add_tab(None);
                let url = s(args, "url");
                if url.is_empty() {
                    return Ok(Out::text(self.tab_list()));
                }
                let view = self.cur_view();
                let r = self.open_url(call, &view, &url).await?;
                Ok(Out::text(format!("{}\n\n{}", self.tab_list(), r.text)))
            }
            "select" => {
                let Some(i) = idx(&args["tab"]).filter(|i| *i < self.tabs.borrow().len()) else { return Err("没有这个标签页".into()) };
                self.select_tab(i);
                let snap = if self.dialog_pending(&self.cur_view()) { String::new() } else { self.snapshot_text(&self.cur_view()).await };
                Ok(Out::text(format!("{}\n\n{}", self.tab_list(), snap)))
            }
            "close" => {
                let i = idx(&args["tab"]).unwrap_or(self.cur.get());
                if i >= self.tabs.borrow().len() {
                    return Err("没有这个标签页".into());
                }
                self.close_tab(i);
                Ok(Out::text(self.tab_list()))
            }
            _ => Err(format!("不支持的 action：{action}")),
        }
    }

    async fn screenshot(&self, args: &Value) -> R {
        let view = self.cur_view();
        let css_w = view.width() as f64;
        if css_w <= 0.0 || !view.is_mapped() {
            return Err("浏览器面板当前没有显示（不在会话页或面板被关闭），截不了图；请用户打开会话页的浏览器面板后再试，或改用 browser_snapshot".into());
        }
        let full = args["full_page"].as_bool() == Some(true);
        let rf = s(args, "ref");
        let mut rect: Option<(f64, f64, f64, f64)> = None;
        if !rf.is_empty() && !full {
            if self.dialog_pending(&view) {
                return Err("页面有挂起的弹窗，请先用 browser_dialog 处理".into());
            }
            let r = self.agent(&view, "rect", json!({ "ref": rf }), 10_000).await.map_err(|e| if e == DIALOG { "页面弹出了弹窗，请先用 browser_dialog 处理".to_string() } else { e })?;
            let g = |k: &str| r["rect"][k].as_f64().unwrap_or(0.0);
            rect = Some((g("left"), g("top"), g("width"), g("height")));
            sleep(200).await;
        }
        let region = if full { webkit::SnapshotRegion::FullDocument } else { webkit::SnapshotRegion::Visible };
        let tex = view.snapshot_future(region, webkit::SnapshotOptions::NONE).await.map_err(|e| format!("截图失败：{}", e.message()))?;
        #[allow(deprecated)]
        let Some(mut pb) = gdk::pixbuf_get_from_texture(&tex) else { return Err("截图失败：无法读取图像".into()) };
        // 纹理像素 / CSS 像素（整页截图时宽度同样是视口宽）
        let k = (tex.width() as f64 / css_w).max(0.1);
        let (mut ox, mut oy) = (0.0, 0.0);
        let mut desc = if full { "整页" } else { "可见区域" }.to_string();
        if let Some((l, t, w, h)) = rect {
            let x0 = (l * k).floor().max(0.0) as i32;
            let y0 = (t * k).floor().max(0.0) as i32;
            let x1 = ((l + w) * k).ceil().min(pb.width() as f64) as i32;
            let y1 = ((t + h) * k).ceil().min(pb.height() as f64) as i32;
            if x1 - x0 < 2 || y1 - y0 < 2 {
                return Err(format!("元素 {rf} 不在可见区域内，截不到"));
            }
            pb = pb.new_subpixbuf(x0, y0, x1 - x0, y1 - y0);
            ox = x0 as f64 / k;
            oy = y0 as f64 / k;
            desc = format!("元素 {rf}");
        }
        let (w, h) = (pb.width() as f64, pb.height() as f64);
        let sc = (1280.0 / w.max(h)).min(1.0);
        let (nw, nh) = (((w * sc).round() as i32).max(1), ((h * sc).round() as i32).max(1));
        let out = if sc < 1.0 { pb.scale_simple(nw, nh, gtk::gdk_pixbuf::InterpType::Bilinear).ok_or("截图缩放失败")? } else { pb };
        let jpeg = out.save_to_bufferv("jpeg", &[("quality", "80")]).map_err(|e| format!("截图编码失败：{}", e.message()))?;
        self.shot.set(Some(Shot { ox, oy, ratio: (w / k) / nw as f64, doc: full }));
        Ok(Out {
            text: format!("截图（{desc}）尺寸 {nw}×{nh}。browser_click / browser_hover 的 x、y 坐标按这张图的像素。"),
            image: Some(base64::engine::general_purpose::STANDARD.encode(jpeg)),
        })
    }

    async fn wait_for(&self, args: &Value) -> R {
        let text = s(args, "text");
        let gone = s(args, "text_gone");
        let secs = args["seconds"].as_f64().unwrap_or(if text.is_empty() && gone.is_empty() { 1.0 } else { 30.0 }).clamp(0.0, 30.0);
        let limit = Duration::from_secs_f64(secs);
        let start = Instant::now();
        if text.is_empty() && gone.is_empty() {
            while start.elapsed() < limit {
                if self.cancelled() {
                    return Err("已停止".into());
                }
                sleep(100).await;
            }
            return Ok(Out::text(format!("已等待 {secs} 秒")));
        }
        let view = self.cur_view();
        loop {
            if self.dialog_pending(&view) {
                return Err("页面弹出了弹窗，请先用 browser_dialog 处理".into());
            }
            if let Ok(r) = self.agent(&view, "has_text", json!({ "text": text, "text_gone": gone }), 5_000).await {
                let ok_text = text.is_empty() || r["found"].as_bool() == Some(true);
                let ok_gone = gone.is_empty() || r["gone"].as_bool() == Some(true);
                if ok_text && ok_gone {
                    let mut m = vec![];
                    if !text.is_empty() {
                        m.push(format!("页面已出现「{text}」"));
                    }
                    if !gone.is_empty() {
                        m.push(format!("「{gone}」已消失"));
                    }
                    return Ok(Out::text(m.join("，")));
                }
            }
            if self.cancelled() {
                return Err("已停止".into());
            }
            if start.elapsed() >= limit {
                let what = if !text.is_empty() { format!("页面上还没有出现「{text}」") } else { format!("「{gone}」还在页面上") };
                return Err(format!("等了 {secs} 秒，{what}"));
            }
            sleep(300).await;
        }
    }

    async fn dialog_tool(&self, args: &Value) -> R {
        let t = self.cur_tab();
        let accept = args["accept"].as_bool().unwrap_or(true);
        let text = args.get("prompt_text").and_then(|x| x.as_str()).map(|x| x.to_string());
        let kind = t.dialog.borrow().as_ref().map(|p| p.kind);
        let Some(kind) = kind else { return Err("现在没有挂起的弹窗".into()) };
        let before = t.view.uri().map(|x| x.to_string()).unwrap_or_default();
        let msg = self.resolve_dialog(&t, accept, text).unwrap_or_default();
        let what = match kind {
            webkit::ScriptDialogType::Alert => "已关闭提示框".to_string(),
            _ if accept => "已确定弹窗".to_string(),
            _ => "已取消弹窗".to_string(),
        };
        self.after_action(&t.view, before, format!("{what}「{}」", clip(&msg, 100))).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn site_strips_www() {
        assert_eq!(site_of("https://www.Example.com/a?b"), "example.com");
        assert_eq!(site_of("http://192.168.1.1:8080/"), "192.168.1.1");
        assert_eq!(site_of("about:blank"), "");
    }

    #[test]
    fn normalize_urls() {
        assert_eq!(normalize("example.com").unwrap(), "https://example.com");
        assert_eq!(normalize("http://a.cn/x").unwrap(), "http://a.cn/x");
        assert_eq!(normalize("localhost:3000").unwrap(), "https://localhost:3000");
        assert!(normalize("file:///etc/passwd").is_err());
        assert!(normalize("javascript:alert(1)").is_err());
        assert!(normalize("intent://x").is_err());
        assert!(!frame_scheme_ok("mailto:a@b.c"));
        assert!(frame_scheme_ok("blob:https://a/b"));
    }
}
