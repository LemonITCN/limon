//! worker 文件浏览器（docs/ui.md 6.2）：先选电脑（只列在线的，会话已引用的在前）→ 驱动器 → 逐级进入；
//! 可多选文件与文件夹，也可「选择当前文件夹」。结果是 `[{worker_id, path, is_dir}]`。

use crate::app::{self, app};
use crate::icons::LIcon;
use crate::net::encode_query;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::rc::Rc;

struct Browser {
    dialog: adw::Dialog,
    nav: adw::NavigationView,
    on_pick: Box<dyn Fn(Vec<Value>)>,
    /// 当前电脑
    worker: RefCell<Value>,
    /// 已选的：(路径, 是否文件夹)
    picked: RefCell<Vec<(String, bool)>>,
    add_btn: gtk::Button,
}

pub fn open(referenced: Vec<String>, on_pick: impl Fn(Vec<Value>) + 'static) {
    let dialog = adw::Dialog::new();
    dialog.set_title("从电脑选择");
    dialog.set_content_width(640);
    dialog.set_content_height(620);
    let nav = adw::NavigationView::new();
    dialog.set_child(Some(&nav));
    let add_btn = gtk::Button::with_label("添加");
    add_btn.add_css_class("suggested-action");
    add_btn.set_sensitive(false);
    let br = Rc::new(Browser { dialog: dialog.clone(), nav, on_pick: Box::new(on_pick), worker: RefCell::new(Value::Null), picked: RefCell::new(vec![]), add_btn });
    let b2 = br.clone();
    br.add_btn.connect_clicked(move |_| b2.finish());

    // 第一步：选电脑
    let mut ws: Vec<Value> = app().workers.borrow().iter().filter(|w| b(w, "online")).cloned().collect();
    ws.sort_by_key(|w| if referenced.contains(&s(w, "id")) { 0 } else { 1 });
    let list = gtk::ListBox::new();
    list.add_css_class("boxed-list");
    list.set_selection_mode(gtk::SelectionMode::None);
    list.set_valign(gtk::Align::Start);
    if ws.is_empty() {
        let r = adw::ActionRow::new();
        r.set_title("没有在线的电脑");
        list.append(&r);
    }
    for w in ws {
        let r = adw::ActionRow::new();
        r.set_title(&crate::mcp::glib_escape(&s(&w, "name")));
        let mut sub = format!("{} · {}", util::os_label(&s(&w, "os")), s(&w, "hostname"));
        if referenced.contains(&s(&w, "id")) {
            sub += " · 已引用";
        }
        r.set_subtitle(&crate::mcp::glib_escape(&sub));
        r.add_prefix(&LIcon::new(util::os_icon(&s(&w, "os")), 22));
        r.add_suffix(&LIcon::new("chevronRight", 16));
        r.set_activatable(true);
        let b3 = br.clone();
        r.connect_activated(move |_| {
            b3.worker.replace(w.clone());
            b3.picked.borrow_mut().clear();
            b3.update_add();
            b3.push_dir(String::new());
        });
        list.append(&r);
    }
    let clamp = adw::Clamp::new();
    clamp.set_child(Some(&list));
    clamp.set_margin_top(12);
    clamp.set_margin_bottom(12);
    clamp.set_margin_start(12);
    clamp.set_margin_end(12);
    let sc = gtk::ScrolledWindow::new();
    sc.set_child(Some(&clamp));
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    hb.set_title_widget(Some(&adw::WindowTitle::new("选择电脑", "")));
    tv.add_top_bar(&hb);
    tv.set_content(Some(&sc));
    br.nav.add(&adw::NavigationPage::new(&tv, "选择电脑"));
    dialog.present(Some(&app().win));
}

impl Browser {
    fn update_add(&self) {
        let n = self.picked.borrow().len();
        self.add_btn.set_label(&if n > 0 { format!("添加（{n}）") } else { "添加".into() });
        self.add_btn.set_sensitive(n > 0);
    }

    fn finish(&self) {
        let wid = s(&self.worker.borrow(), "id");
        let v: Vec<Value> = self.picked.borrow().iter().map(|(p, d)| json!({"worker_id": wid, "path": p, "is_dir": d})).collect();
        if !v.is_empty() {
            (self.on_pick)(v);
        }
        self.dialog.close();
    }

    fn toggle(&self, path: &str, is_dir: bool, on: bool) {
        let mut p = self.picked.borrow_mut();
        p.retain(|(x, _)| x != path);
        if on {
            p.push((path.to_string(), is_dir));
        }
        drop(p);
        self.update_add();
    }

    /// 进入一个目录（空串 = 驱动器列表）。
    fn push_dir(self: &Rc<Self>, path: String) {
        let w = self.worker.borrow().clone();
        let wid = s(&w, "id");
        let title = if path.is_empty() { s(&w, "name") } else { path.rsplit(['/', '\\']).find(|x| !x.is_empty()).unwrap_or(&path).to_string() };
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        hb.set_title_widget(Some(&adw::WindowTitle::new(&title, if path.is_empty() { "驱动器" } else { &path })));
        hb.pack_end(&self.reparent_add());
        tv.add_top_bar(&hb);
        let body = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let stack = gtk::Stack::new();
        let sp = util::spinner();
        sp.set_size_request(32, 32);
        sp.set_valign(gtk::Align::Center);
        stack.add_named(&sp, Some("loading"));
        let list = gtk::ListBox::new();
        list.add_css_class("boxed-list");
        list.set_selection_mode(gtk::SelectionMode::None);
        list.set_valign(gtk::Align::Start);
        let clamp = adw::Clamp::new();
        clamp.set_child(Some(&list));
        clamp.set_margin_top(12);
        clamp.set_margin_bottom(12);
        clamp.set_margin_start(12);
        clamp.set_margin_end(12);
        let sc = gtk::ScrolledWindow::new();
        sc.set_child(Some(&clamp));
        sc.set_vexpand(true);
        stack.add_named(&sc, Some("list"));
        let err = util::label("", &["error"]);
        err.set_wrap(true);
        err.set_halign(gtk::Align::Center);
        stack.add_named(&err, Some("error"));
        body.append(&stack);
        // 底部：选择当前文件夹
        if !path.is_empty() {
            let bar = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            bar.set_margin_top(6);
            bar.set_margin_bottom(6);
            bar.set_margin_start(12);
            bar.set_margin_end(12);
            let cur = gtk::CheckButton::with_label("选择当前文件夹");
            cur.set_active(self.picked.borrow().iter().any(|(p, _)| *p == path));
            let (me, p2) = (self.clone(), path.clone());
            cur.connect_toggled(move |c| me.toggle(&p2, true, c.is_active()));
            bar.append(&cur);
            body.append(&bar);
        }
        tv.set_content(Some(&body));
        let np = adw::NavigationPage::new(&tv, &title);
        // 返回到这一页时把「添加」按钮挪回来、刷新勾选
        let (me, hb2) = (self.clone(), hb.clone());
        np.connect_showing(move |_| {
            let btn = me.reparent_add();
            hb2.pack_end(&btn);
        });
        self.nav.push(&np);

        let me = self.clone();
        app::spawn(async move {
            let q = if path.is_empty() { String::new() } else { format!("?path={}", encode_query(&path)) };
            match app::req("GET", &format!("/api/workers/{wid}/fs{q}"), None).await {
                Ok(v) => {
                    let mut entries = util::arr(&v, "entries");
                    entries.sort_by(|a, c| b(c, "is_dir").cmp(&b(a, "is_dir")).then(s(a, "name").to_lowercase().cmp(&s(c, "name").to_lowercase())));
                    // 驱动器页：主目录在最前
                    let home = s(&v, "home");
                    if path.is_empty() && !home.is_empty() {
                        entries.retain(|e| s(e, "path") != home);
                        entries.insert(0, json!({"name": "主目录", "path": home, "is_dir": true, "is_drive": true}));
                    }
                    if entries.is_empty() {
                        let r = adw::ActionRow::new();
                        r.set_title("空文件夹");
                        list.append(&r);
                    }
                    for e in entries {
                        list.append(&me.entry_row(&e));
                    }
                    if b(&v, "truncated") {
                        let r = adw::ActionRow::new();
                        r.set_title("文件太多，只显示了一部分");
                        r.add_css_class("dim-label");
                        list.append(&r);
                    }
                    stack.set_visible_child_name("list");
                }
                Err(e) => {
                    err.set_text(&e.message);
                    stack.set_visible_child_name("error");
                }
            }
        });
    }

    /// 「添加」按钮只有一个，切页时挪到当前页的顶栏。
    fn reparent_add(&self) -> gtk::Button {
        if let Some(p) = self.add_btn.parent() {
            if let Some(hb) = p.ancestor(adw::HeaderBar::static_type()).and_downcast::<adw::HeaderBar>() {
                hb.remove(&self.add_btn);
            }
        }
        self.add_btn.clone()
    }

    fn entry_row(self: &Rc<Self>, e: &Value) -> adw::ActionRow {
        let r = adw::ActionRow::new();
        let path = s(e, "path");
        let is_dir = b(e, "is_dir");
        r.set_title(&crate::mcp::glib_escape(&s(e, "name")));
        let mut sub = vec![];
        if b(e, "is_drive") {
            sub.push(path.clone());
        } else {
            if !is_dir {
                sub.push(util::fmt_size(i(e, "size")));
            }
            let m = i(e, "modified");
            if m > 0 {
                sub.push(util::fmt_time(m));
            }
        }
        if !sub.is_empty() {
            r.set_subtitle(&crate::mcp::glib_escape(&sub.join(" · ")));
        }
        let cb = gtk::CheckButton::new();
        cb.set_valign(gtk::Align::Center);
        cb.set_active(self.picked.borrow().iter().any(|(p, _)| *p == path));
        let (me, p2) = (self.clone(), path.clone());
        cb.connect_toggled(move |c| me.toggle(&p2, is_dir, c.is_active()));
        r.add_prefix(&cb);
        r.add_prefix(&LIcon::new(if b(e, "is_drive") { "hard-drive" } else if is_dir { "folder" } else { "file" }, 20));
        if is_dir {
            r.add_suffix(&LIcon::new("chevronRight", 16));
            r.set_activatable(true);
            let me = self.clone();
            r.connect_activated(move |_| me.push_dir(path.clone()));
        } else {
            r.set_activatable_widget(Some(&cb));
        }
        r
    }
}
