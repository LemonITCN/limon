//! 主界面骨架（docs/ui.md 2 宽屏布局）：左侧边栏（新会话、会话列表、底部四个入口）+ 右侧主区。
//! 窗口宽度 < 1000 时侧边栏收起，用顶栏按钮展开为浮层。

use crate::app::{self, app, call};
use crate::icons::{self, LIcon};
use crate::util::{self, b, i, s};
use adw::prelude::*;
use gtk::glib;
use serde_json::Value;
use std::cell::{OnceCell, RefCell};
use std::rc::{Rc, Weak};

const EMPTY_SESSIONS: &str = "还没有会话，点上面「新会话」开始";

thread_local! {
    static SPLIT: OnceCell<adw::OverlaySplitView> = const { OnceCell::new() };
}

/// 主区各页顶栏左侧的「展开侧边栏」按钮（侧边栏收起时才显示）。
pub fn sidebar_toggle() -> gtk::ToggleButton {
    let t = gtk::ToggleButton::new();
    t.set_child(Some(&LIcon::new("panelLeft", 18)));
    t.add_css_class("flat");
    t.set_tooltip_text(Some("侧边栏"));
    SPLIT.with(|s| {
        if let Some(sp) = s.get() {
            sp.bind_property("collapsed", &t, "visible").sync_create().build();
            sp.bind_property("show-sidebar", &t, "active").sync_create().bidirectional().build();
        }
    });
    t
}

pub fn page(title: &impl IsA<gtk::Widget>, content: &impl IsA<gtk::Widget>) -> (adw::ToolbarView, adw::HeaderBar) {
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    hb.pack_start(&sidebar_toggle());
    hb.set_title_widget(Some(title));
    tv.add_top_bar(&hb);
    tv.set_content(Some(content));
    (tv, hb)
}

pub struct Shell {
    pub root: adw::BreakpointBin,
    pub split: adw::OverlaySplitView,
    pub stack: gtk::Stack,
    pub sidebar: Rc<Sidebar>,
    pub chat: Rc<crate::chat::ChatPage>,
    pub workers: Rc<crate::workers::WorkersPage>,
    pub tasks: Rc<crate::tasks::TasksPage>,
    pub notifs: Rc<crate::notifs::NotifPage>,
    pub settings: Rc<crate::settings::SettingsPage>,
}

impl Shell {
    pub fn new() -> Rc<Shell> {
        let split = adw::OverlaySplitView::new();
        split.set_min_sidebar_width(260.0);
        split.set_max_sidebar_width(280.0);
        split.set_sidebar_width_fraction(0.24);
        SPLIT.with(|s| {
            let _ = s.set(split.clone());
        });
        let root = adw::BreakpointBin::new();
        root.set_width_request(360);
        root.set_height_request(420);
        root.set_child(Some(&split));
        let stack = gtk::Stack::new();
        stack.set_transition_type(gtk::StackTransitionType::Crossfade);
        let chat = crate::chat::ChatPage::new();
        // 同时满足多个断点时只生效最后一个：窄的放后面，并且同时收起会话设置面板
        let wide = adw::Breakpoint::new(adw::BreakpointCondition::parse("max-width: 1200sp").unwrap());
        wide.add_setter(&chat.panel_split, "collapsed", Some(&true.to_value()));
        root.add_breakpoint(wide);
        let narrow = adw::Breakpoint::new(adw::BreakpointCondition::parse("max-width: 1000sp").unwrap());
        narrow.add_setter(&split, "collapsed", Some(&true.to_value()));
        narrow.add_setter(&chat.panel_split, "collapsed", Some(&true.to_value()));
        root.add_breakpoint(narrow);
        let workers = crate::workers::WorkersPage::new();
        let tasks = crate::tasks::TasksPage::new();
        let notifs = crate::notifs::NotifPage::new();
        let settings = crate::settings::SettingsPage::new();
        stack.add_named(&chat.root, Some("chat"));
        stack.add_named(&workers.root, Some("workers"));
        stack.add_named(&tasks.root, Some("tasks"));
        stack.add_named(&notifs.root, Some("notifs"));
        stack.add_named(&settings.root, Some("settings"));
        split.set_content(Some(&stack));

        let sidebar = Sidebar::new();
        split.set_sidebar(Some(&sidebar.root));

        let sh = Rc::new(Shell { root, split, stack, sidebar, chat, workers, tasks, notifs, settings });
        sh.sidebar.shell.replace(Rc::downgrade(&sh));
        sh
    }

    pub fn reset(&self) {
        self.sidebar.clear();
        self.chat.reset();
        self.stack.set_visible_child_name("chat");
        app().unread.set(0);
        self.update_badge();
    }

    pub fn reload_all(self: &Rc<Self>) {
        let me = self.clone();
        app::spawn(async move {
            if let Ok(v) = app::req("GET", "/api/models", None).await {
                app().models.replace(v.as_array().cloned().unwrap_or_default());
            }
            if let Ok(v) = app::req("GET", "/api/workers", None).await {
                app().workers.replace(v.as_array().cloned().unwrap_or_default());
            }
            me.reload_agents().await;
            me.chat.refresh_composer();
            me.workers_changed();
        });
        self.sidebar.reload();
        self.notifs.reload();
        if let Some(sid) = self.chat.current_sid() {
            self.chat.open(&sid);
        } else {
            self.chat.new_session();
        }
        match self.stack.visible_child_name().as_deref() {
            Some("tasks") => self.tasks.reload(),
            Some("settings") => self.settings.reload(),
            _ => {}
        }
    }

    /// 重新取智能体列表（设置里改了智能体后也调）。
    pub async fn reload_agents(&self) {
        if let Ok(v) = app::req("GET", "/api/agents", None).await {
            app().agents.replace(v.as_array().cloned().unwrap_or_default());
        }
        if self.chat.current_sid().is_none() {
            self.chat.refresh_new();
        } else {
            self.chat.refresh_session_agent();
        }
        self.sidebar.render();
    }

    /// 用某个智能体开新会话（设置 → 智能体的「开新会话」）。
    pub fn new_session_with_agent(&self, agent: &Value) {
        self.new_session();
        self.chat.select_agent(agent.clone());
    }

    pub fn set_conn(&self, ok: bool) {
        self.sidebar.title.set_subtitle(if ok { "" } else { "正在连接服务器…" });
    }

    pub fn update_badge(&self) {
        let n = app().unread.get();
        self.sidebar.badge.set_text(&if n > 99 { "99+".to_string() } else { n.to_string() });
        self.sidebar.badge.set_visible(n > 0);
    }

    pub fn workers_changed(&self) {
        self.workers.refresh();
        self.chat.workers_changed();
        self.sidebar.render();
    }

    pub fn viewing_session(&self, sid: &str) -> bool {
        self.stack.visible_child_name().as_deref() == Some("chat") && self.chat.current_sid().as_deref() == Some(sid)
    }

    pub fn show_page(&self, name: &str) {
        self.stack.set_visible_child_name(name);
        if name != "chat" {
            self.sidebar.list.unselect_all();
        }
        match name {
            "workers" => self.workers.show(),
            "tasks" => self.tasks.reload(),
            "notifs" => self.notifs.reload(),
            "settings" => self.settings.reload(),
            _ => {}
        }
        self.sidebar.mark_nav(name);
        if self.split.is_collapsed() {
            self.split.set_show_sidebar(false);
        }
    }

    pub fn open_session(&self, sid: &str) {
        self.stack.set_visible_child_name("chat");
        self.sidebar.mark_nav("chat");
        self.chat.open(sid);
        self.sidebar.select(sid);
        if self.split.is_collapsed() {
            self.split.set_show_sidebar(false);
        }
    }

    pub fn new_session(&self) {
        self.stack.set_visible_child_name("chat");
        self.sidebar.mark_nav("chat");
        self.sidebar.list.unselect_all();
        self.chat.new_session();
        if self.split.is_collapsed() {
            self.split.set_show_sidebar(false);
        }
    }

    /// 用某台 worker 开新会话（worker 详情页的按钮）。
    pub fn new_session_with(&self, worker_id: &str) {
        self.new_session();
        self.chat.preset_workers(vec![worker_id.to_string()]);
    }
}

// ---------------- 侧边栏 ----------------

pub struct Sidebar {
    pub root: adw::ToolbarView,
    pub title: adw::WindowTitle,
    pub list: gtk::ListBox,
    nav: gtk::ListBox,
    pub badge: gtk::Label,
    sessions: RefCell<Vec<Value>>,
    loading_more: std::cell::Cell<bool>,
    no_more: std::cell::Cell<bool>,
    selected: RefCell<Option<String>>,
    shell: RefCell<Weak<Shell>>,
    rendering: std::cell::Cell<bool>,
}

fn nav_row(icon: &str, text: &str, name: &str) -> (gtk::ListBoxRow, gtk::Box) {
    let r = gtk::ListBoxRow::new();
    r.set_widget_name(name);
    let bx = gtk::Box::new(gtk::Orientation::Horizontal, 10);
    bx.set_margin_top(6);
    bx.set_margin_bottom(6);
    bx.set_margin_start(6);
    bx.set_margin_end(6);
    bx.append(&LIcon::new(icon, 18));
    let l = util::label(text, &[]);
    l.set_hexpand(true);
    bx.append(&l);
    r.set_child(Some(&bx));
    (r, bx)
}

impl Sidebar {
    fn new() -> Rc<Sidebar> {
        let root = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        let title = adw::WindowTitle::new("Limon", "");
        hb.set_title_widget(Some(&title));
        // 窗口菜单（GNOME 没有菜单栏）：新会话 Ctrl+N、设置 Ctrl+,、退出 Ctrl+Q
        let menu = gtk::gio::Menu::new();
        menu.append(Some("新会话"), Some("app.new-session"));
        menu.append(Some("设置"), Some("app.settings"));
        let sec = gtk::gio::Menu::new();
        sec.append(Some("退出"), Some("app.quit"));
        menu.append_section(None, &sec);
        let mb = gtk::MenuButton::new();
        mb.set_child(Some(&LIcon::new("menu", 18)));
        mb.add_css_class("flat");
        mb.set_tooltip_text(Some("菜单"));
        mb.set_menu_model(Some(&menu));
        hb.pack_end(&mb);
        root.add_top_bar(&hb);

        let body = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let newb = gtk::Button::new();
        newb.set_child(Some(&icons::label_box("squarePen", "新会话", 18)));
        newb.add_css_class("new-session");
        newb.set_margin_start(10);
        newb.set_margin_end(10);
        newb.set_margin_top(6);
        newb.set_margin_bottom(6);
        newb.set_tooltip_text(Some("新会话（Ctrl+N）"));
        body.append(&newb);

        let list = gtk::ListBox::new();
        list.add_css_class("navigation-sidebar");
        list.set_selection_mode(gtk::SelectionMode::Single);
        list.set_placeholder(Some(&util::empty_hint(EMPTY_SESSIONS)));
        let sc = gtk::ScrolledWindow::new();
        sc.set_hscrollbar_policy(gtk::PolicyType::Never);
        sc.set_vexpand(true);
        sc.set_child(Some(&list));
        body.append(&sc);
        body.append(&gtk::Separator::new(gtk::Orientation::Horizontal));

        let nav = gtk::ListBox::new();
        nav.add_css_class("navigation-sidebar");
        let (r1, _) = nav_row("laptop", "Worker", "workers");
        let (r2, _) = nav_row("calendarClock", "定时任务", "tasks");
        let (r3, bx3) = nav_row("bell", "通知", "notifs");
        let badge = gtk::Label::new(None);
        badge.add_css_class("badge");
        badge.set_visible(false);
        bx3.append(&badge);
        let (r4, _) = nav_row("settings", "设置", "settings");
        nav.append(&r1);
        nav.append(&r2);
        nav.append(&r3);
        nav.append(&r4);
        body.append(&nav);
        root.set_content(Some(&body));

        let sb = Rc::new(Sidebar {
            root,
            title,
            list,
            nav,
            badge,
            sessions: RefCell::new(vec![]),
            loading_more: Default::default(),
            no_more: Default::default(),
            selected: RefCell::new(None),
            shell: RefCell::new(Weak::new()),
            rendering: Default::default(),
        });

        let w = Rc::downgrade(&sb);
        newb.connect_clicked(move |_| {
            if let Some(sh) = w.upgrade().and_then(|s| s.shell.borrow().upgrade()) {
                sh.new_session();
            }
        });
        let w = Rc::downgrade(&sb);
        sb.nav.connect_row_activated(move |_, r| {
            if let Some(sh) = w.upgrade().and_then(|s| s.shell.borrow().upgrade()) {
                sh.show_page(&r.widget_name());
            }
        });
        let w = Rc::downgrade(&sb);
        sb.list.connect_row_activated(move |_, r| {
            let Some(sb) = w.upgrade() else { return };
            if sb.rendering.get() {
                return;
            }
            let sid = r.widget_name().to_string();
            let sh = sb.shell.borrow().upgrade();
            if let Some(sh) = sh {
                sh.open_session(&sid);
            }
        });
        // 分组标题
        let w = Rc::downgrade(&sb);
        sb.list.set_header_func(move |row, before| {
            let Some(sb) = w.upgrade() else { return };
            let g = sb.group_of(&row.widget_name());
            let prev = before.map(|b| sb.group_of(&b.widget_name()));
            if prev.as_deref() != Some(g.as_str()) {
                let l = util::label(&g, &["caption-heading", "dim-label", "group-title"]);
                row.set_header(Some(&l));
            } else {
                row.set_header(None::<&gtk::Widget>);
            }
        });
        // 滚到底加载更多
        let w = Rc::downgrade(&sb);
        sc.connect_edge_reached(move |_, pos| {
            if pos == gtk::PositionType::Bottom {
                if let Some(sb) = w.upgrade() {
                    sb.load_more();
                }
            }
        });
        sb
    }

    fn group_of(&self, sid: &str) -> String {
        let ss = self.sessions.borrow();
        match ss.iter().find(|x| s(x, "id") == sid) {
            Some(x) if b(x, "pinned") => "置顶".into(),
            Some(x) => util::day_group(i(x, "updated_at")).into(),
            None => String::new(),
        }
    }

    pub fn mark_nav(&self, name: &str) {
        let mut r = self.nav.first_child();
        let mut found = None;
        while let Some(w) = r {
            if let Some(row) = w.downcast_ref::<gtk::ListBoxRow>() {
                if row.widget_name() == name {
                    found = Some(row.clone());
                }
            }
            r = w.next_sibling();
        }
        match found {
            Some(row) => self.nav.select_row(Some(&row)),
            None => self.nav.unselect_all(),
        }
    }

    pub fn clear(&self) {
        self.sessions.borrow_mut().clear();
        self.selected.replace(None);
        self.render();
    }

    pub fn reload(self: &Rc<Self>) {
        let me = self.clone();
        call("GET", "/api/sessions?limit=50", None, move |v| {
            let list = v.as_array().cloned().unwrap_or_default();
            me.no_more.set(list.len() < 50);
            me.sessions.replace(list);
            me.sort();
            me.render();
        });
    }

    fn load_more(self: &Rc<Self>) {
        if self.loading_more.get() || self.no_more.get() {
            return;
        }
        let before = self.sessions.borrow().iter().filter(|x| !b(x, "pinned")).map(|x| i(x, "updated_at")).min();
        let Some(before) = before else { return };
        self.loading_more.set(true);
        let me = self.clone();
        app::spawn(async move {
            let r = app::req("GET", &format!("/api/sessions?before={before}&limit=50"), None).await;
            me.loading_more.set(false);
            if let Ok(v) = r {
                let list = v.as_array().cloned().unwrap_or_default();
                me.no_more.set(list.len() < 50);
                {
                    let mut ss = me.sessions.borrow_mut();
                    for x in list {
                        if !ss.iter().any(|y| s(y, "id") == s(&x, "id")) {
                            ss.push(x);
                        }
                    }
                }
                me.sort();
                me.render();
            }
        });
    }

    fn sort(&self) {
        self.sessions.borrow_mut().sort_by(|a, b2| b(b2, "pinned").cmp(&b(a, "pinned")).then(i(b2, "updated_at").cmp(&i(a, "updated_at"))));
    }

    pub fn upsert(&self, sess: &Value) {
        let id = s(sess, "id");
        {
            let mut ss = self.sessions.borrow_mut();
            match ss.iter_mut().find(|x| s(x, "id") == id) {
                Some(x) => *x = sess.clone(),
                None => ss.push(sess.clone()),
            }
        }
        self.sort();
        self.render();
    }

    pub fn remove(&self, sid: &str) {
        self.sessions.borrow_mut().retain(|x| s(x, "id") != sid);
        self.render();
    }

    pub fn session(&self, sid: &str) -> Option<Value> {
        self.sessions.borrow().iter().find(|x| s(x, "id") == sid).cloned()
    }

    pub fn select(&self, sid: &str) {
        self.selected.replace(Some(sid.to_string()));
        let mut r = self.list.first_child();
        while let Some(w) = r {
            if let Some(row) = w.downcast_ref::<gtk::ListBoxRow>() {
                if row.widget_name() == sid {
                    self.rendering.set(true);
                    self.list.select_row(Some(row));
                    self.rendering.set(false);
                    return;
                }
            }
            r = w.next_sibling();
        }
        self.list.unselect_all();
    }

    pub fn render(&self) {
        self.rendering.set(true);
        self.list.remove_all();
        // GTK4 的 remove_all 会把占位控件也移除，重建后要再设一次，否则没有会话时侧栏是空白
        self.list.set_placeholder(Some(&util::empty_hint(EMPTY_SESSIONS)));
        let workers = app().workers.borrow().clone();
        let ss = self.sessions.borrow().clone();
        for x in ss.iter() {
            let row = self.row(x, &workers);
            self.list.append(&row);
        }
        self.rendering.set(false);
        let sel = self.selected.borrow().clone();
        if let Some(sid) = sel {
            self.select(&sid);
        }
        self.list.invalidate_headers();
    }

    fn row(&self, x: &Value, workers: &[Value]) -> gtk::ListBoxRow {
        let sid = s(x, "id");
        let row = gtk::ListBoxRow::new();
        row.set_widget_name(&sid);
        let v = gtk::Box::new(gtk::Orientation::Vertical, 2);
        v.set_margin_top(4);
        v.set_margin_bottom(4);
        v.set_margin_start(4);
        v.set_margin_end(4);
        let top = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        match s(x, "status").as_str() {
            "running" => {
                let sp = util::spinner();
                sp.set_size_request(12, 12);
                sp.set_tooltip_text(Some("运行中"));
                top.append(&sp);
            }
            "waiting_confirm" => {
                let d = icons::dot("warn");
                d.set_tooltip_text(Some("等待确认"));
                top.append(&d);
            }
            "error" => {
                let d = icons::dot("err");
                d.set_tooltip_text(Some("出错"));
                top.append(&d);
            }
            _ => {}
        }
        // 智能体徽标：自定义智能体是它的图标色块，默认智能体（没有 agent_id）是小柠檬宝宝
        let aid = s(x, "agent_id");
        if aid.is_empty() {
            let m = crate::mascot::image(16);
            m.set_valign(gtk::Align::Center);
            m.set_tooltip_text(Some("Limon"));
            top.append(&m);
        } else if let Some(a) = app().agents.borrow().iter().find(|a| s(a, "id") == aid) {
            let bd = LIcon::badge(&s(a, "icon"), &s(a, "color"), 16);
            bd.set_tooltip_text(Some(&s(a, "name")));
            top.append(&bd);
        }
        if s(x, "source") == "task" {
            let c = LIcon::new("clock", 13);
            c.add_css_class("dim-label");
            c.set_tooltip_text(Some("定时任务"));
            top.append(&c);
        }
        let mut title = s(x, "title");
        if title.is_empty() {
            title = "新会话".into();
        }
        let t = util::label(&title, &["session-title"]);
        util::ellipsize(&t);
        t.set_hexpand(true);
        top.append(&t);
        let tm = util::label(&util::fmt_time(i(x, "updated_at")), &["caption", "dim-label"]);
        top.append(&tm);
        v.append(&top);
        let bottom = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        let ws = util::strs(x, "workers");
        for wid in ws.iter().take(2) {
            let w = workers.iter().find(|w| s(w, "id") == *wid);
            let chip = gtk::Box::new(gtk::Orientation::Horizontal, 2);
            chip.add_css_class("mini-chip");
            let ic = LIcon::new(util::os_icon(&w.map(|w| s(w, "os")).unwrap_or_default()), 11);
            chip.append(&ic);
            chip.append(&util::label(&util::short_name(&w.map(|w| s(w, "name")).unwrap_or_else(|| "Worker".into())), &["caption"]));
            bottom.append(&chip);
        }
        if ws.len() > 2 {
            bottom.append(&util::label(&format!("+{}", ws.len() - 2), &["caption", "dim-label"]));
        }
        let p = util::label(&s(x, "last_message_preview").replace('\n', " "), &["caption", "dim-label"]);
        util::ellipsize(&p);
        p.set_hexpand(true);
        bottom.append(&p);
        v.append(&bottom);
        row.set_child(Some(&v));

        // 右键菜单：置顶、重命名、删除
        let g = gtk::GestureClick::new();
        g.set_button(3);
        let sess = x.clone();
        let rw = row.clone();
        g.connect_pressed(move |_, _, px, py| session_menu(&rw, &sess, px, py));
        row.add_controller(g);
        let lp = gtk::GestureLongPress::new();
        let sess = x.clone();
        let rw = row.clone();
        lp.connect_pressed(move |_, px, py| session_menu(&rw, &sess, px, py));
        row.add_controller(lp);
        row
    }
}

fn session_menu(row: &gtk::ListBoxRow, sess: &Value, x: f64, y: f64) {
    let pop = gtk::Popover::new();
    pop.set_parent(row);
    pop.set_has_arrow(false);
    pop.set_pointing_to(Some(&gtk::gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    let bx = gtk::Box::new(gtk::Orientation::Vertical, 2);
    let pinned = b(sess, "pinned");
    let sid = s(sess, "id");
    let item = |icon: &str, text: &str| {
        let bt = gtk::Button::new();
        bt.set_child(Some(&icons::label_box(icon, text, 16)));
        bt.add_css_class("flat");
        bx.append(&bt);
        bt
    };
    let p = item("pin", if pinned { "取消置顶" } else { "置顶" });
    let r = item("pencil", "重命名");
    let d = item("trash", "删除");
    d.add_css_class("destructive-text");
    pop.set_child(Some(&bx));
    {
        let (sid, pop2) = (sid.clone(), pop.clone());
        p.connect_clicked(move |_| {
            pop2.popdown();
            call("PATCH", format!("/api/sessions/{sid}"), Some(serde_json::json!({"pinned": !pinned})), |v| {
                if v.is_object() {
                    if let Some(m) = app().main.get() {
                        m.sidebar.upsert(&v);
                    }
                }
            });
        });
    }
    {
        let (sess, pop2) = (sess.clone(), pop.clone());
        r.connect_clicked(move |_| {
            pop2.popdown();
            rename_session(&sess);
        });
    }
    {
        let (sess, pop2) = (sess.clone(), pop.clone());
        d.connect_clicked(move |_| {
            pop2.popdown();
            delete_session(&sess);
        });
    }
    pop.connect_closed(|p| {
        let p = p.clone();
        glib::idle_add_local_once(move || p.unparent());
    });
    pop.popup();
}

pub fn rename_session(sess: &Value) {
    let sid = s(sess, "id");
    let d = adw::AlertDialog::new(Some("重命名会话"), None);
    let e = gtk::Entry::new();
    e.set_text(&s(sess, "title"));
    e.set_activates_default(true);
    d.set_extra_child(Some(&e));
    d.add_responses(&[("cancel", "取消"), ("ok", "保存")]);
    d.set_response_appearance("ok", adw::ResponseAppearance::Suggested);
    d.set_default_response(Some("ok"));
    d.set_close_response("cancel");
    let e2 = e.clone();
    d.connect_response(None, move |_, r| {
        if r == "ok" {
            let t = e2.text().trim().to_string();
            if t.is_empty() {
                return;
            }
            call("PATCH", format!("/api/sessions/{sid}"), Some(serde_json::json!({"title": t})), |v| {
                if v.is_object() {
                    if let Some(m) = app().main.get() {
                        m.sidebar.upsert(&v);
                        m.chat.on_session(&v);
                    }
                }
            });
        }
    });
    d.present(Some(&app().win));
    e.grab_focus();
}

pub fn delete_session(sess: &Value) {
    let sid = s(sess, "id");
    let mut t = s(sess, "title");
    if t.is_empty() {
        t = "这个会话".into();
    }
    let d = adw::AlertDialog::new(Some("删除会话？"), Some(&format!("「{t}」的消息与附件会一起删除，不能恢复。")));
    d.add_responses(&[("cancel", "取消"), ("delete", "删除")]);
    d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r == "delete" {
            let sid = sid.clone();
            call("DELETE", format!("/api/sessions/{sid}"), None, move |_| {
                if let Some(m) = app().main.get() {
                    m.sidebar.remove(&sid);
                    if m.chat.current_sid().as_deref() == Some(sid.as_str()) {
                        m.new_session();
                    }
                }
            });
        }
    });
    d.present(Some(&app().win));
}
