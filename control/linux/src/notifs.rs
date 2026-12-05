//! 通知列表（docs/ui.md 3.8）：未读加粗 + 左侧主色竖条，点进入对应会话并标为已读，「全部已读」。

use crate::app::{self, app, call};
use crate::icons::{self, LIcon};
use crate::mcp;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

pub struct NotifPage {
    pub root: adw::ToolbarView,
    list: gtk::ListBox,
    stack: gtk::Stack,
    items: RefCell<Vec<Value>>,
    no_more: Cell<bool>,
    loading: Cell<bool>,
}

fn kind_icon(k: &str) -> &'static str {
    match k {
        "task_done" => "circleCheck",
        "task_failed" => "circleX",
        "confirm" => "shieldAlert",
        "session_error" => "alert",
        _ => "bell",
    }
}

impl NotifPage {
    pub fn new() -> Rc<NotifPage> {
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
        stack.add_named(&util::empty_state("bell", "没有通知"), Some("empty"));
        let all = gtk::Button::new();
        all.set_child(Some(&icons::label_box("checkCheck", "全部已读", 16)));
        all.add_css_class("flat");
        let (root, hb) = crate::shell::page(&adw::WindowTitle::new("通知", ""), &stack);
        hb.pack_end(&all);
        let p = Rc::new(NotifPage { root, list, stack, items: RefCell::new(vec![]), no_more: Cell::new(false), loading: Cell::new(false) });
        let w = Rc::downgrade(&p);
        all.connect_clicked(move |_| {
            let w = w.clone();
            call("POST", "/api/notifications/read", Some(json!({"all": true})), move |_| {
                if let Some(p) = w.upgrade() {
                    for it in p.items.borrow_mut().iter_mut() {
                        it["read"] = Value::Bool(true);
                    }
                    p.render();
                }
                app().unread.set(0);
                if let Some(m) = app().main.get() {
                    m.update_badge();
                }
            });
        });
        let w = Rc::downgrade(&p);
        sc.connect_edge_reached(move |_, pos| {
            if pos == gtk::PositionType::Bottom {
                if let Some(p) = w.upgrade() {
                    p.load_more();
                }
            }
        });
        p
    }

    pub fn reload(self: &Rc<Self>) {
        let me = self.clone();
        call("GET", "/api/notifications?limit=50", None, move |v| {
            let items = util::arr(&v, "items");
            me.no_more.set(items.len() < 50);
            me.items.replace(items);
            app().unread.set(i(&v, "unread"));
            if let Some(m) = app().main.get() {
                m.update_badge();
            }
            me.render();
        });
    }

    fn load_more(self: &Rc<Self>) {
        if self.no_more.get() || self.loading.get() {
            return;
        }
        let Some(before) = self.items.borrow().last().map(|x| i(x, "created_at")) else { return };
        self.loading.set(true);
        let me = self.clone();
        app::spawn(async move {
            let r = app::req("GET", &format!("/api/notifications?before={before}&limit=50"), None).await;
            me.loading.set(false);
            if let Ok(v) = r {
                let items = util::arr(&v, "items");
                me.no_more.set(items.len() < 50);
                me.items.borrow_mut().extend(items);
                me.render();
            }
        });
    }

    pub fn prepend(&self, n: &Value) {
        self.items.borrow_mut().insert(0, n.clone());
        self.render();
    }

    fn render(&self) {
        self.list.remove_all();
        let items = self.items.borrow().clone();
        self.stack.set_visible_child_name(if items.is_empty() { "empty" } else { "list" });
        for n in items {
            let r = adw::ActionRow::new();
            let unread = !b(&n, "read");
            r.set_title(&mcp::glib_escape(&s(&n, "title")));
            r.set_subtitle(&mcp::glib_escape(&s(&n, "body")));
            r.set_subtitle_lines(3);
            if unread {
                r.add_css_class("unread");
            }
            let ic = LIcon::new(kind_icon(&s(&n, "kind")), 20);
            match s(&n, "kind").as_str() {
                "task_done" => ic.add_css_class("ok-fg"),
                "task_failed" | "session_error" => ic.add_css_class("err-fg"),
                "confirm" => ic.add_css_class("warn-fg"),
                _ => {}
            }
            r.add_prefix(&ic);
            r.add_suffix(&util::label(&util::fmt_time(i(&n, "created_at")), &["caption", "dim-label"]));
            r.set_activatable(true);
            let nn = n.clone();
            r.connect_activated(move |_| open(&nn));
            self.list.append(&r);
        }
    }
}

fn open(n: &Value) {
    let id = s(n, "id");
    if !b(n, "read") {
        let id2 = id.clone();
        call("POST", "/api/notifications/read", Some(json!({"ids": [id]})), move |_| {
            let a = app();
            a.unread.set((a.unread.get() - 1).max(0));
            if let Some(m) = a.main.get() {
                for it in m.notifs.items.borrow_mut().iter_mut() {
                    if s(it, "id") == id2 {
                        it["read"] = Value::Bool(true);
                    }
                }
                m.notifs.render();
                m.update_badge();
            }
        });
    }
    let sid = s(n, "session_id");
    if !sid.is_empty() {
        if let Some(m) = app().main.get() {
            m.open_session(&sid);
        }
    } else if !s(n, "task_id").is_empty() {
        if let Some(m) = app().main.get() {
            m.show_page("tasks");
        }
    }
}
