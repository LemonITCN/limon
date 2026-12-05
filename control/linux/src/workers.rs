//! Worker 列表与详情（含 MCP 增删改，docs/ui.md 3.3、3.4）。

use crate::app::{self, app, call};
use crate::icons::{self, LIcon};
use crate::mcp;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use serde_json::Value;
use std::cell::RefCell;
use std::rc::Rc;

pub struct WorkersPage {
    pub root: adw::ToolbarView,
    nav: adw::NavigationView,
    list: gtk::ListBox,
    stack: gtk::Stack,
    /// 打开着的详情页：worker ID、内容容器、MCP 列表
    detail: RefCell<Option<(String, adw::Bin, gtk::ListBox)>>,
}

impl WorkersPage {
    pub fn new() -> Rc<WorkersPage> {
        let nav = adw::NavigationView::new();
        let list = gtk::ListBox::new();
        list.add_css_class("boxed-list");
        list.set_selection_mode(gtk::SelectionMode::None);
        let clamp = adw::Clamp::new();
        clamp.set_maximum_size(760);
        clamp.set_child(Some(&list));
        clamp.set_margin_top(18);
        clamp.set_valign(gtk::Align::Start);
        clamp.set_margin_bottom(18);
        clamp.set_margin_start(12);
        clamp.set_margin_end(12);
        let sc = gtk::ScrolledWindow::new();
        sc.set_hscrollbar_policy(gtk::PolicyType::Never);
        sc.set_child(Some(&clamp));
        let stack = gtk::Stack::new();
        stack.add_named(&sc, Some("list"));
        stack.add_named(&util::empty_state("laptop", "还没有分配给你的 Worker"), Some("empty"));
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        hb.set_show_back_button(false);
        let refresh = icons::button("refresh", "刷新");
        hb.pack_end(&refresh);
        hb.set_title_widget(Some(&adw::WindowTitle::new("Worker", "")));
        tv.add_top_bar(&hb);
        tv.set_content(Some(&stack));
        let list_page = adw::NavigationPage::new(&tv, "Worker");
        list_page.set_tag(Some("list"));
        nav.add(&list_page);
        let root = adw::ToolbarView::new();
        root.set_content(Some(&nav));
        hb.pack_start(&crate::shell::sidebar_toggle());

        let p = Rc::new(WorkersPage { root, nav, list, stack, detail: RefCell::new(None) });
        let w = Rc::downgrade(&p);
        refresh.connect_clicked(move |_| {
            if let Some(p) = w.upgrade() {
                p.show();
            }
        });
        let w = Rc::downgrade(&p);
        p.list.connect_row_activated(move |_, r| {
            if let Some(p) = w.upgrade() {
                p.open(&r.widget_name());
            }
        });
        let w = Rc::downgrade(&p);
        p.nav.connect_popped(move |_, _| {
            if let Some(p) = w.upgrade() {
                p.detail.replace(None);
            }
        });
        p
    }

    /// 进入页面时刷新。
    pub fn show(self: &Rc<Self>) {
        let me = self.clone();
        call("GET", "/api/workers", None, move |v| {
            app().workers.replace(v.as_array().cloned().unwrap_or_default());
            me.refresh();
            if let Some(m) = app().main.get() {
                m.chat.workers_changed();
            }
        });
    }

    pub fn refresh(self: &Rc<Self>) {
        self.list.remove_all();
        let ws = app().workers.borrow().clone();
        self.stack.set_visible_child_name(if ws.is_empty() { "empty" } else { "list" });
        for w in ws.iter() {
            let r = adw::ActionRow::new();
            r.set_widget_name(&s(w, "id"));
            r.set_activatable(true);
            r.set_title(&mcp::glib_escape(&s(w, "name")));
            let online = b(w, "online");
            let status = if online { "在线".to_string() } else { format!("离线 · 最后在线 {}", util::fmt_time(i(w, "last_seen"))) };
            r.set_subtitle(&mcp::glib_escape(&format!("{status}\n{} · {}", util::os_label(&s(w, "os")), s(w, "hostname"))));
            r.set_subtitle_lines(2);
            let ic = LIcon::new(util::os_icon(&s(w, "os")), 22);
            r.add_prefix(&ic);
            let d = icons::dot(if online { "ok" } else { "off" });
            r.add_prefix(&d);
            let n = i(w, "mcp_count");
            if n > 0 {
                r.add_suffix(&util::label(&format!("{n} 个 MCP"), &["caption", "dim-label"]));
            }
            r.add_suffix(&LIcon::new("chevronRight", 16));
            self.list.append(&r);
        }
        // 打开着的详情页跟着更新
        let cur = self.detail.borrow().as_ref().map(|(id, _, _)| id.clone());
        if let Some(id) = cur {
            self.render_detail(&id);
        }
    }

    fn open(self: &Rc<Self>, id: &str) {
        let w = app().workers.borrow().iter().find(|w| s(w, "id") == id).cloned().unwrap_or(Value::Null);
        let bin = adw::Bin::new();
        let np = adw::NavigationPage::new(&wrap_page(&bin, &s(&w, "name")), &s(&w, "name"));
        self.detail.replace(Some((id.to_string(), bin, gtk::ListBox::new())));
        self.render_detail(id);
        self.nav.push(&np);
    }

    fn render_detail(self: &Rc<Self>, id: &str) {
        let Some((_, bin, _)) = self.detail.borrow().clone() else { return };
        let page = adw::PreferencesPage::new();
        let w = app().workers.borrow().iter().find(|w| s(w, "id") == id).cloned().unwrap_or(Value::Null);
        let g = adw::PreferencesGroup::new();
        g.set_title("信息");
        let row = |t: &str, v: &str| {
            let r = adw::ActionRow::new();
            r.set_title(t);
            r.set_subtitle(&mcp::glib_escape(v));
            r.add_css_class("property");
            r
        };
        let online = b(&w, "online");
        g.add(&row("状态", &if online { "在线".to_string() } else { format!("离线 · 最后在线 {}", util::fmt_time(i(&w, "last_seen"))) }));
        g.add(&row("主机名", &s(&w, "hostname")));
        g.add(&row("系统 / 架构", &format!("{} / {}", util::os_label(&s(&w, "os")), s(&w, "arch"))));
        let mut ver = s(&w, "version");
        if let Some(u) = w.get("update_version").and_then(|x| x.as_str()) {
            ver = format!("{ver}（可升级到 {u}）");
        }
        g.add(&row("版本", &ver));
        g.add(&row("图形界面", if b(&w, "has_gui") { "有" } else { "没有（不能截屏和操作鼠标键盘）" }));
        g.add(&row("权限上限", util::perm_label(&s(&w, "max_permission"))));
        let start = gtk::Button::new();
        start.set_child(Some(&icons::label_box("squarePen", "用它开新会话", 16)));
        start.add_css_class("suggested-action");
        start.add_css_class("pill");
        start.set_halign(gtk::Align::Start);
        start.set_margin_top(12);
        let wid = id.to_string();
        start.connect_clicked(move |_| {
            if let Some(m) = app().main.get() {
                m.new_session_with(&wid);
            }
        });
        g.add(&start);
        page.add(&g);

        let gm = adw::PreferencesGroup::new();
        gm.set_title("MCP 服务器");
        let add = gtk::Button::new();
        add.set_child(Some(&icons::label_box("plus", "添加", 14)));
        add.add_css_class("flat");
        gm.set_header_suffix(Some(&add));
        let list = gtk::ListBox::new();
        list.add_css_class("boxed-list");
        list.set_selection_mode(gtk::SelectionMode::None);
        gm.add(&list);
        page.add(&gm);
        let wid = id.to_string();
        let me = self.clone();
        add.connect_clicked(move |_| {
            let (wid, me) = (wid.clone(), me.clone());
            mcp::edit_dialog(None, false, move |v| {
                let me = me.clone();
                let id = wid.clone();
                call("POST", format!("/api/workers/{wid}/mcp"), Some(v), move |_| me.load_mcp(&id));
            });
        });
        bin.set_child(Some(&page));
        if let Some(d) = self.detail.borrow_mut().as_mut() {
            d.2 = list;
        }
        self.load_mcp(id);
    }

    fn load_mcp(self: &Rc<Self>, wid: &str) {
        let me = self.clone();
        let wid = wid.to_string();
        app::spawn(async move {
            let Ok(v) = app::req("GET", &format!("/api/workers/{wid}/mcp"), None).await else { return };
            let Some((cur, _, new)) = me.detail.borrow().clone() else { return };
            if cur != wid {
                return;
            }
            new.remove_all();
            let list = v.as_array().cloned().unwrap_or_default();
            if list.is_empty() {
                let r = adw::ActionRow::new();
                r.set_title("还没有 MCP 服务器");
                r.add_css_class("dim-label");
                new.append(&r);
            }
            for m in list {
                let mid = s(&m, "id");
                let (me1, w1, m1, id1) = (me.clone(), wid.clone(), m.clone(), mid.clone());
                let toggle: Rc<dyn Fn(bool)> = Rc::new(move |on| {
                    let (me2, w2) = (me1.clone(), w1.clone());
                    call("PUT", format!("/api/workers/{w1}/mcp/{id1}"), Some(mcp::to_input(&m1, on)), move |_| me2.load_mcp(&w2));
                });
                let (me1, w1, m1, id1) = (me.clone(), wid.clone(), m.clone(), mid.clone());
                let edit: Rc<dyn Fn()> = Rc::new(move || {
                    let (me2, w2, id2) = (me1.clone(), w1.clone(), id1.clone());
                    mcp::edit_dialog(Some(&m1), false, move |v| {
                        let (me3, w3) = (me2.clone(), w2.clone());
                        call("PUT", format!("/api/workers/{w2}/mcp/{id2}"), Some(v), move |_| me3.load_mcp(&w3));
                    });
                });
                let (me1, w1, id1, n1) = (me.clone(), wid.clone(), mid.clone(), s(&m, "name"));
                let del: Rc<dyn Fn()> = Rc::new(move || {
                    let (me2, w2, id2) = (me1.clone(), w1.clone(), id1.clone());
                    mcp::confirm_delete(&n1, move || {
                        let (me3, w3) = (me2.clone(), w2.clone());
                        call("DELETE", format!("/api/workers/{w2}/mcp/{id2}"), None, move |_| me3.load_mcp(&w3));
                    });
                });
                new.append(&mcp::row(&m, Some(toggle), Some(edit), Some(del)));
            }
        });
    }
}

pub fn wrap_page(content: &impl IsA<gtk::Widget>, title: &str) -> adw::ToolbarView {
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    hb.set_title_widget(Some(&adw::WindowTitle::new(title, "")));
    tv.add_top_bar(&hb);
    tv.set_content(Some(content));
    tv
}
