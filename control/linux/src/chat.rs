//! 会话页（docs/ui.md 3.6）：顶栏、对话区（共用渲染器）、输入区（worker 标签、附件、模型 / MCP / 档位、发送停止），
//! 宽度 ≥ 1200 时可打开右侧「会话设置」面板。

use crate::app::{self, app, call, spawn, toast};
use crate::icons::{self, LIcon};
use crate::util::{self, b, s};
use crate::web::Renderer;
use adw::prelude::*;
use base64::Engine;
use gtk::{gdk, gio, glib};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

pub struct ChatPage {
    pub root: adw::ToolbarView,
    title: gtk::Label,
    title_btn: gtk::Button,
    menu_btn: gtk::MenuButton,
    pub panel_split: adw::OverlaySplitView,
    panel: gtk::Box,
    web: Rc<Renderer>,
    examples: gtk::Box,
    chips: gtk::FlowBox,
    attach_row: gtk::Box,
    text: gtk::TextView,
    send: gtk::Button,
    send_icon: LIcon,
    model_btn: gtk::MenuButton,
    model_lbl: gtk::Label,
    mcp_btn: gtk::MenuButton,
    mcp_lbl: gtk::Label,
    perm_btn: gtk::MenuButton,
    perm_icon: LIcon,
    perm_lbl: gtk::Label,
    add_worker: gtk::MenuButton,
    sid: RefCell<Option<String>>,
    session: RefCell<Value>,
    messages: RefCell<Vec<Value>>,
    sel_workers: RefCell<Vec<String>>,
    model: RefCell<Value>,
    permission: RefCell<String>,
    disabled_mcp: RefCell<Vec<String>>,
    attachments: RefCell<Vec<(Value, Option<gdk::Texture>)>>,
    uploading: Cell<u32>,
    busy: Cell<bool>,
    gen: Cell<u64>,
}

fn section_title(t: &str) -> gtk::Label {
    let l = util::label(t, &["caption-heading", "dim-label"]);
    l.set_margin_top(8);
    l.set_margin_start(6);
    l
}

fn pick_row(icon: Option<&str>, title: &str, sub: &str, checked: bool) -> gtk::Button {
    let bt = gtk::Button::new();
    bt.add_css_class("flat");
    bt.add_css_class("pick-row");
    let bx = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    if let Some(i) = icon {
        bx.append(&LIcon::new(i, 16));
    }
    let v = gtk::Box::new(gtk::Orientation::Vertical, 0);
    v.set_hexpand(true);
    let t = util::label(title, &[]);
    util::ellipsize(&t);
    v.append(&t);
    if !sub.is_empty() {
        v.append(&util::label(sub, &["caption", "dim-label"]));
    }
    bx.append(&v);
    let c = LIcon::new("check", 16);
    c.set_opacity(if checked { 1.0 } else { 0.0 });
    bx.append(&c);
    bt.set_child(Some(&bx));
    bt
}

impl ChatPage {
    pub fn new() -> Rc<ChatPage> {
        // ---- 顶栏 ----
        let title = gtk::Label::new(Some("新会话"));
        title.add_css_class("heading");
        title.set_ellipsize(gtk::pango::EllipsizeMode::End);
        let title_btn = gtk::Button::new();
        title_btn.set_child(Some(&title));
        title_btn.add_css_class("flat");
        title_btn.set_tooltip_text(Some("重命名"));

        let web = Renderer::new();
        let overlay = gtk::Overlay::new();
        overlay.set_child(Some(&web.view));
        let examples = gtk::Box::new(gtk::Orientation::Vertical, 10);
        examples.set_valign(gtk::Align::Center);
        examples.set_halign(gtk::Align::Center);
        examples.add_css_class("examples");
        overlay.add_overlay(&examples);

        // ---- 输入区 ----
        let composer = gtk::Box::new(gtk::Orientation::Vertical, 6);
        composer.add_css_class("composer");
        let chips = gtk::FlowBox::new();
        chips.set_selection_mode(gtk::SelectionMode::None);
        chips.set_max_children_per_line(30);
        chips.set_column_spacing(6);
        chips.set_row_spacing(4);
        chips.set_homogeneous(false);
        composer.append(&chips);
        let attach_row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        attach_row.set_visible(false);
        composer.append(&attach_row);

        let input = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        input.add_css_class("input-box");
        let plus = icons::button("plus", "添加图片");
        plus.set_valign(gtk::Align::End);
        input.append(&plus);
        let text = gtk::TextView::new();
        text.set_wrap_mode(gtk::WrapMode::WordChar);
        text.set_accepts_tab(false);
        text.set_top_margin(8);
        text.set_bottom_margin(8);
        text.add_css_class("message-input");
        let tsc = gtk::ScrolledWindow::new();
        tsc.set_child(Some(&text));
        tsc.set_hscrollbar_policy(gtk::PolicyType::Never);
        tsc.set_propagate_natural_height(true);
        tsc.set_max_content_height(8 * 22 + 16);
        tsc.set_hexpand(true);
        let placeholder = util::label("给 Limon 发消息", &["dim-label", "placeholder"]);
        placeholder.set_can_target(false);
        placeholder.set_valign(gtk::Align::Start);
        placeholder.set_margin_top(8);
        placeholder.set_margin_start(4);
        let tov = gtk::Overlay::new();
        tov.set_child(Some(&tsc));
        tov.add_overlay(&placeholder);
        tov.set_hexpand(true);
        input.append(&tov);
        let send_icon = LIcon::new("arrowUp", 18);
        let send = gtk::Button::new();
        send.set_child(Some(&send_icon));
        send.add_css_class("circular");
        send.add_css_class("suggested-action");
        send.add_css_class("send-btn");
        send.set_valign(gtk::Align::End);
        send.set_tooltip_text(Some("发送"));
        input.append(&send);
        composer.append(&input);

        let tools = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        let model_lbl = gtk::Label::new(Some("模型"));
        model_lbl.set_ellipsize(gtk::pango::EllipsizeMode::End);
        model_lbl.set_max_width_chars(24);
        let model_btn = gtk::MenuButton::new();
        let mb = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        mb.append(&LIcon::new("sparkle", 15));
        mb.append(&model_lbl);
        mb.append(&LIcon::new("chevronDown", 12));
        model_btn.set_child(Some(&mb));
        model_btn.add_css_class("flat");
        model_btn.set_tooltip_text(Some("模型"));
        tools.append(&model_btn);
        let mcp_lbl = gtk::Label::new(Some("MCP"));
        let mcp_btn = gtk::MenuButton::new();
        let xb = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        xb.append(&LIcon::new("puzzle", 15));
        xb.append(&mcp_lbl);
        mcp_btn.set_child(Some(&xb));
        mcp_btn.add_css_class("flat");
        mcp_btn.set_tooltip_text(Some("MCP"));
        tools.append(&mcp_btn);
        let perm_icon = LIcon::new("shieldAlert", 15);
        let perm_lbl = gtk::Label::new(Some("需确认"));
        let perm_btn = gtk::MenuButton::new();
        let pb = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        pb.append(&perm_icon);
        pb.append(&perm_lbl);
        perm_btn.set_child(Some(&pb));
        perm_btn.add_css_class("flat");
        perm_btn.set_tooltip_text(Some("权限档位"));
        tools.append(&perm_btn);
        composer.append(&tools);

        let content = gtk::Box::new(gtk::Orientation::Vertical, 0);
        content.append(&overlay);
        let clamp = adw::Clamp::new();
        clamp.set_maximum_size(860);
        clamp.set_tightening_threshold(600);
        clamp.set_child(Some(&composer));
        content.append(&clamp);

        // ---- 会话设置面板 ----
        let panel = gtk::Box::new(gtk::Orientation::Vertical, 4);
        panel.add_css_class("session-panel");
        let psc = gtk::ScrolledWindow::new();
        psc.set_hscrollbar_policy(gtk::PolicyType::Never);
        psc.set_child(Some(&panel));
        psc.set_width_request(300);
        let panel_split = adw::OverlaySplitView::new();
        panel_split.set_sidebar_position(gtk::PackType::End);
        panel_split.set_content(Some(&content));
        panel_split.set_sidebar(Some(&psc));
        panel_split.set_show_sidebar(false);
        panel_split.set_max_sidebar_width(320.0);

        let settings_btn = gtk::ToggleButton::new();
        settings_btn.set_child(Some(&LIcon::new("sliders", 18)));
        settings_btn.add_css_class("flat");
        settings_btn.set_tooltip_text(Some("会话设置"));
        panel_split.bind_property("show-sidebar", &settings_btn, "active").sync_create().bidirectional().build();
        let menu_btn = gtk::MenuButton::new();
        menu_btn.set_child(Some(&LIcon::new("more", 18)));
        menu_btn.add_css_class("flat");
        menu_btn.set_tooltip_text(Some("更多"));

        let (root, hb) = crate::shell::page(&title_btn, &panel_split);
        hb.pack_end(&menu_btn);
        hb.pack_end(&settings_btn);

        let add_worker = gtk::MenuButton::new();
        add_worker.set_child(Some(&icons::label_box("plus", "Worker", 14)));
        add_worker.add_css_class("flat");
        add_worker.add_css_class("chip-add");

        let p = Rc::new(ChatPage {
            root,
            title,
            title_btn,
            menu_btn,
            panel_split,
            panel,
            web,
            examples,
            chips,
            attach_row,
            text,
            send,
            send_icon,
            model_btn,
            model_lbl,
            mcp_btn,
            mcp_lbl,
            perm_btn,
            perm_icon,
            perm_lbl,
            add_worker,
            sid: RefCell::new(None),
            session: RefCell::new(Value::Null),
            messages: RefCell::new(vec![]),
            sel_workers: RefCell::new(vec![]),
            model: RefCell::new(Value::Null),
            permission: RefCell::new("confirm".into()),
            disabled_mcp: RefCell::new(vec![]),
            attachments: RefCell::new(vec![]),
            uploading: Cell::new(0),
            busy: Cell::new(false),
            gen: Cell::new(0),
        });
        p.wire(&plus, &placeholder, &content);
        p
    }

    fn wire(self: &Rc<Self>, plus: &gtk::Button, placeholder: &gtk::Label, drop_area: &gtk::Box) {
        let w = Rc::downgrade(self);
        self.web.on_message(move |m| {
            if let Some(p) = w.upgrade() {
                p.on_web(m);
            }
        });
        let w = Rc::downgrade(self);
        adw::StyleManager::default().connect_dark_notify(move |_| {
            if let Some(p) = w.upgrade() {
                p.push_theme();
            }
        });
        let w = Rc::downgrade(self);
        self.title_btn.connect_clicked(move |_| {
            if let Some(p) = w.upgrade() {
                if p.sid.borrow().is_some() {
                    crate::shell::rename_session(&p.session.borrow());
                }
            }
        });
        // 「...」菜单
        let w = Rc::downgrade(self);
        self.menu_btn.set_create_popup_func(move |mb| {
            let Some(p) = w.upgrade() else { return };
            let pop = gtk::Popover::new();
            let bx = gtk::Box::new(gtk::Orientation::Vertical, 2);
            let has = p.sid.borrow().is_some();
            let r = gtk::Button::new();
            r.set_child(Some(&icons::label_box("pencil", "重命名", 16)));
            r.add_css_class("flat");
            r.set_sensitive(has);
            let d = gtk::Button::new();
            d.set_child(Some(&icons::label_box("trash", "删除会话", 16)));
            d.add_css_class("flat");
            d.add_css_class("destructive-text");
            d.set_sensitive(has);
            bx.append(&r);
            bx.append(&d);
            pop.set_child(Some(&bx));
            let (p1, pop1) = (p.clone(), pop.clone());
            r.connect_clicked(move |_| {
                pop1.popdown();
                crate::shell::rename_session(&p1.session.borrow());
            });
            let (p2, pop2) = (p.clone(), pop.clone());
            d.connect_clicked(move |_| {
                pop2.popdown();
                crate::shell::delete_session(&p2.session.borrow());
            });
            mb.set_popover(Some(&pop));
        });
        let w = Rc::downgrade(self);
        self.panel_split.connect_show_sidebar_notify(move |sp| {
            if sp.shows_sidebar() {
                if let Some(p) = w.upgrade() {
                    p.render_panel();
                }
            }
        });

        // 模型 / MCP / 档位 / worker 弹出框
        let w = Rc::downgrade(self);
        self.model_btn.set_create_popup_func(move |mb| {
            let Some(p) = w.upgrade() else { return };
            let pop = gtk::Popover::new();
            let pop2 = pop.clone();
            let list = p.model_list(Rc::new(move || pop2.popdown()));
            pop.set_child(Some(&scroll_pop(&list, 420)));
            mb.set_popover(Some(&pop));
        });
        let w = Rc::downgrade(self);
        self.perm_btn.set_create_popup_func(move |mb| {
            let Some(p) = w.upgrade() else { return };
            let pop = gtk::Popover::new();
            let pop2 = pop.clone();
            pop.set_child(Some(&p.perm_list(Rc::new(move || pop2.popdown()))));
            mb.set_popover(Some(&pop));
        });
        let w = Rc::downgrade(self);
        self.mcp_btn.set_create_popup_func(move |mb| {
            let Some(p) = w.upgrade() else { return };
            let pop = gtk::Popover::new();
            let holder = gtk::Box::new(gtk::Orientation::Vertical, 0);
            holder.set_size_request(300, -1);
            holder.append(&util::spinner());
            pop.set_child(Some(&scroll_pop(&holder, 460)));
            p.fill_mcp_list(&holder);
            mb.set_popover(Some(&pop));
        });
        let w = Rc::downgrade(self);
        self.add_worker.set_create_popup_func(move |mb| {
            let Some(p) = w.upgrade() else { return };
            let pop = gtk::Popover::new();
            pop.set_child(Some(&scroll_pop(&p.worker_list(), 420)));
            mb.set_popover(Some(&pop));
        });

        // 输入框
        let buf = self.text.buffer();
        let (w, ph) = (Rc::downgrade(self), placeholder.clone());
        buf.connect_changed(move |bf| {
            ph.set_visible(bf.char_count() == 0);
            if let Some(p) = w.upgrade() {
                p.update_send();
            }
        });
        // 打 @ 弹出 worker 选择
        let w = Rc::downgrade(self);
        buf.connect_insert_text(move |bf, it, t| {
            if t != "@" {
                return;
            }
            let mut prev = *it;
            let at_start = !prev.backward_char() || prev.char().is_whitespace();
            if !at_start {
                return;
            }
            let Some(p) = w.upgrade() else { return };
            let bf = bf.clone();
            glib::idle_add_local_once(move || {
                // 去掉刚输入的 @
                let mut end = bf.iter_at_mark(&bf.get_insert());
                let mut start = end;
                if start.backward_char() && start.char() == '@' {
                    bf.delete(&mut start, &mut end);
                }
                p.add_worker.popup();
            });
        });
        let key = gtk::EventControllerKey::new();
        key.set_propagation_phase(gtk::PropagationPhase::Capture);
        let w = Rc::downgrade(self);
        key.connect_key_pressed(move |_, k, _, m| {
            if !matches!(k, gdk::Key::Return | gdk::Key::KP_Enter) {
                return glib::Propagation::Proceed;
            }
            let Some(p) = w.upgrade() else { return glib::Propagation::Proceed };
            let ctrl = m.contains(gdk::ModifierType::CONTROL_MASK);
            let shift = m.contains(gdk::ModifierType::SHIFT_MASK);
            let ctrl_mode = app().cfg.borrow().send_key == "ctrl";
            if shift || (ctrl_mode && !ctrl) {
                return glib::Propagation::Proceed;
            }
            p.on_send();
            glib::Propagation::Stop
        });
        self.text.add_controller(key);
        // 粘贴图片
        let w = Rc::downgrade(self);
        self.text.connect_paste_clipboard(move |tv| {
            let Some(p) = w.upgrade() else { return };
            let cb = tv.clipboard();
            let f = cb.formats();
            if f.contains_type(gdk::Texture::static_type()) && !f.contain_mime_type("text/plain") {
                tv.stop_signal_emission_by_name("paste-clipboard");
                spawn(async move {
                    if let Ok(Some(t)) = cb.read_texture_future().await {
                        let png = t.save_to_png_bytes();
                        p.upload_bytes("粘贴的图片.png".into(), "image/png".into(), png.to_vec(), Some(t));
                    }
                });
            } else if f.contains_type(gdk::FileList::static_type()) && !f.contain_mime_type("text/plain") {
                tv.stop_signal_emission_by_name("paste-clipboard");
                spawn(async move {
                    if let Ok(v) = cb.read_value_future(gdk::FileList::static_type(), glib::Priority::DEFAULT).await {
                        if let Ok(fl) = v.get::<gdk::FileList>() {
                            for f in fl.files() {
                                p.upload_file(f);
                            }
                        }
                    }
                });
            }
        });
        // 拖放图片
        let drop = gtk::DropTarget::new(gdk::FileList::static_type(), gdk::DragAction::COPY);
        let w = Rc::downgrade(self);
        drop.connect_drop(move |_, v, _, _| {
            let Some(p) = w.upgrade() else { return false };
            let Ok(fl) = v.get::<gdk::FileList>() else { return false };
            for f in fl.files() {
                p.upload_file(f);
            }
            true
        });
        drop_area.add_controller(drop);

        let w = Rc::downgrade(self);
        plus.connect_clicked(move |_| {
            let Some(p) = w.upgrade() else { return };
            let fd = gtk::FileDialog::new();
            fd.set_title("添加图片");
            let filter = gtk::FileFilter::new();
            filter.set_name(Some("图片"));
            filter.add_mime_type("image/*");
            let fs = gio::ListStore::new::<gtk::FileFilter>();
            fs.append(&filter);
            fd.set_filters(Some(&fs));
            fd.open_multiple(Some(&app().win), gio::Cancellable::NONE, move |r| {
                if let Ok(files) = r {
                    for i in 0..files.n_items() {
                        if let Some(f) = files.item(i).and_downcast::<gio::File>() {
                            p.upload_file(f);
                        }
                    }
                }
            });
        });
        let w = Rc::downgrade(self);
        self.send.connect_clicked(move |_| {
            if let Some(p) = w.upgrade() {
                if p.busy.get() && p.is_empty() {
                    p.stop();
                } else {
                    p.on_send();
                }
            }
        });
    }

    pub fn current_sid(&self) -> Option<String> {
        self.sid.borrow().clone()
    }

    pub fn reset(&self) {
        if let (Some(c), Some(sid)) = (app::client(), self.sid.borrow().clone()) {
            c.unsubscribe(sid);
        }
        self.sid.replace(None);
        self.session.replace(Value::Null);
        self.messages.borrow_mut().clear();
        self.attachments.borrow_mut().clear();
        self.web.call("clear", &[]);
    }

    // ---------------- 渲染器 ----------------

    fn push_theme(&self) {
        let dark = adw::StyleManager::default().is_dark();
        self.web.call("setTheme", &[json!({"dark": dark, "platform": "linux", "fontSize": 14, "compact": false})]);
    }

    fn push_workers(&self) {
        let map: serde_json::Map<String, Value> = app().workers.borrow().iter().map(|w| (s(w, "id"), Value::String(s(w, "name")))).collect();
        self.web.call("setWorkers", &[Value::Object(map)]);
    }

    /// 网页就绪（或重新加载）后全量推一遍。
    fn push_all(&self) {
        self.push_theme();
        self.push_workers();
        if self.sid.borrow().is_some() {
            let msgs = Value::Array(self.messages.borrow().clone());
            self.web.call("setMessages", &[msgs, Value::Bool(false)]);
            let pc = self.session.borrow().get("pending_confirm").cloned().unwrap_or(Value::Null);
            self.web.call("setPendingConfirm", &[pc]);
            self.web.call("setBusy", &[Value::Bool(self.busy.get())]);
            self.web.call("scrollToBottom", &[]);
        } else {
            self.web.call("clear", &[]);
        }
    }

    fn on_web(self: &Rc<Self>, m: Value) {
        match s(&m, "type").as_str() {
            "ready" => self.push_all(),
            "needImage" => {
                let id = s(&m, "id");
                let thumb = b(&m, "thumb");
                let me = self.clone();
                spawn(async move {
                    let path = format!("/api/attachments/{id}{}", if thumb { "?thumb=1" } else { "" });
                    if let Ok(bytes) = app::download(&path).await {
                        let mime = sniff_mime(&bytes);
                        let url = format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(&bytes));
                        me.web.call("setImage", &[Value::String(id), Value::String(url)]);
                    }
                });
            }
            "openImage" => crate::viewer::open_image(&s(&m, "id"), &s(&m, "name")),
            "download" => crate::viewer::save_attachment(&s(&m, "id"), &s(&m, "name")),
            "confirm" => {
                let Some(sid) = self.current_sid() else { return };
                call("POST", format!("/api/sessions/{sid}/confirm"), Some(json!({"confirm_id": s(&m, "id"), "approve": b(&m, "approve")})), |_| {});
            }
            "retry" => {
                let last = self.messages.borrow().iter().rev().find(|x| s(x, "role") == "user").cloned();
                if let (Some(last), Some(sid)) = (last, self.current_sid()) {
                    let ids: Vec<Value> = util::arr(&last, "attachments").iter().map(|a| Value::String(s(a, "id"))).collect();
                    let me = self.clone();
                    call("POST", format!("/api/sessions/{sid}/messages"), Some(json!({"text": s(&last, "text"), "attachments": ids})), move |v| me.upsert_message(&v));
                }
            }
            "loadMore" => self.web.call("prependMessages", &[Value::Array(vec![]), Value::Bool(false)]),
            "copy" => {
                util::copy_text(&s(&m, "text"));
                toast("已复制");
            }
            "openLink" => {
                let u = s(&m, "url");
                if u.starts_with("http://") || u.starts_with("https://") {
                    util::open_uri(&u);
                }
            }
            _ => {}
        }
    }

    fn upsert_message(&self, m: &Value) {
        if !m.is_object() {
            return;
        }
        let id = s(m, "id");
        {
            let mut ms = self.messages.borrow_mut();
            match ms.iter_mut().find(|x| s(x, "id") == id) {
                Some(x) => *x = m.clone(),
                None => ms.push(m.clone()),
            }
        }
        self.examples.set_visible(false);
        self.web.call("upsertMessage", std::slice::from_ref(m));
    }

    // ---------------- 打开 / 新建 ----------------

    pub fn open(self: &Rc<Self>, sid: &str) {
        let g = self.gen.get() + 1;
        self.gen.set(g);
        let c = app::client();
        if let (Some(c), Some(old)) = (c.as_ref(), self.sid.borrow().clone()) {
            if old != sid {
                c.unsubscribe(old);
            }
        }
        self.sid.replace(Some(sid.to_string()));
        if let Some(c) = c {
            c.subscribe(sid.to_string());
        }
        self.examples.set_visible(false);
        self.clear_attachments();
        if let Some(sess) = app().main.get().and_then(|m| m.sidebar.session(sid)) {
            self.apply_session(&sess, true);
        }
        self.messages.borrow_mut().clear();
        self.web.call("setMessages", &[Value::Array(vec![]), Value::Bool(false)]);
        let me = self.clone();
        let sid = sid.to_string();
        spawn(async move {
            let sess = app::req("GET", &format!("/api/sessions/{sid}"), None).await;
            let sess = match sess {
                Ok(v) => v,
                Err(e) => {
                    e.show();
                    return;
                }
            };
            // 消息按 seq 分页取全
            let mut all: Vec<Value> = vec![];
            let mut after = 0i64;
            loop {
                let Ok(v) = app::req("GET", &format!("/api/sessions/{sid}/messages?after_seq={after}&limit=500"), None).await else { break };
                let page = v.as_array().cloned().unwrap_or_default();
                let n = page.len();
                if let Some(last) = page.last() {
                    after = util::i(last, "seq");
                }
                all.extend(page);
                if n < 500 {
                    break;
                }
            }
            if me.gen.get() != g {
                return;
            }
            me.messages.replace(all);
            me.apply_session(&sess, true);
            me.push_all();
            me.refresh_mcp_count();
        });
    }

    fn apply_session(self: &Rc<Self>, sess: &Value, composer: bool) {
        self.session.replace(sess.clone());
        let t = s(sess, "title");
        self.title.set_text(if t.is_empty() { "新会话" } else { &t });
        let st = s(sess, "status");
        let busy = st == "running" || st == "waiting_confirm";
        if busy != self.busy.get() {
            self.busy.set(busy);
            self.web.call("setBusy", &[Value::Bool(busy)]);
        }
        if composer {
            self.sel_workers.replace(util::strs(sess, "workers"));
            self.model.replace(sess["model"].clone());
            self.permission.replace(s(sess, "permission"));
            self.disabled_mcp.replace(util::strs(sess, "disabled_mcp"));
            self.refresh_composer();
        }
        self.update_send();
    }

    pub fn new_session(self: &Rc<Self>) {
        self.gen.set(self.gen.get() + 1);
        if let (Some(c), Some(old)) = (app::client(), self.sid.borrow().clone()) {
            c.unsubscribe(old);
        }
        self.sid.replace(None);
        self.session.replace(Value::Null);
        self.messages.borrow_mut().clear();
        self.busy.set(false);
        self.title.set_text("新会话");
        self.web.call("clear", &[]);
        // 模型与引用的 worker 沿用上次的
        let cfg = app().cfg.borrow().clone();
        let known: Vec<String> = app().workers.borrow().iter().map(|w| s(w, "id")).collect();
        self.sel_workers.replace(cfg.last_workers.into_iter().filter(|w| known.is_empty() || known.contains(w)).collect());
        self.model.replace(cfg.last_model.unwrap_or(Value::Null));
        self.permission.replace(if cfg.last_permission.is_empty() { "confirm".into() } else { cfg.last_permission });
        self.disabled_mcp.replace(vec![]);
        self.refresh_composer();
        self.render_examples();
        self.update_send();
        self.text.grab_focus();
    }

    pub fn preset_workers(self: &Rc<Self>, ws: Vec<String>) {
        self.sel_workers.replace(ws);
        self.refresh_composer();
        self.render_examples();
    }

    pub fn on_session(self: &Rc<Self>, sess: &Value) {
        if self.current_sid().as_deref() == Some(s(sess, "id").as_str()) {
            self.apply_session(sess, false);
            // 引用的 worker 被模型（use_worker）改了
            let ws = util::strs(sess, "workers");
            if ws != *self.sel_workers.borrow() {
                self.sel_workers.replace(ws);
                self.render_chips();
            }
        }
    }

    pub fn on_event(&self, sid: &str, ev: &Value) {
        if self.current_sid().as_deref() != Some(sid) {
            return;
        }
        match s(ev, "kind").as_str() {
            "message" => self.upsert_message(&ev["message"]),
            "run_started" => {
                self.busy.set(true);
                self.web.call("event", std::slice::from_ref(ev));
                self.web.call("setBusy", &[Value::Bool(true)]);
            }
            "run_finished" => {
                self.busy.set(false);
                self.web.call("event", std::slice::from_ref(ev));
                self.web.call("setBusy", &[Value::Bool(false)]);
            }
            _ => self.web.call("event", std::slice::from_ref(ev)),
        }
        self.update_send();
    }

    pub fn workers_changed(self: &Rc<Self>) {
        self.push_workers();
        self.render_chips();
        if self.sid.borrow().is_none() {
            self.render_examples();
        }
    }

    // ---------------- 输入区 ----------------

    pub fn refresh_composer(self: &Rc<Self>) {
        // 没选模型时用第一个可用的
        let models = app().models.borrow().clone();
        let cur = self.model.borrow().clone();
        let valid = models.iter().any(|m| s(m, "provider_id") == s(&cur, "provider_id") && s(m, "model_id") == s(&cur, "model_id"));
        if !valid && self.sid.borrow().is_none() {
            if let Some(m) = models.first() {
                self.model.replace(json!({"provider_id": s(m, "provider_id"), "model_id": s(m, "model_id")}));
            }
        }
        let cur = self.model.borrow().clone();
        let name = models.iter().find(|m| s(m, "provider_id") == s(&cur, "provider_id") && s(m, "model_id") == s(&cur, "model_id")).map(|m| s(m, "name")).filter(|n| !n.is_empty()).unwrap_or_else(|| {
            let id = s(&cur, "model_id");
            if id.is_empty() {
                "选择模型".into()
            } else {
                id
            }
        });
        self.model_lbl.set_text(&name);
        let p = self.permission.borrow().clone();
        self.perm_icon.set_name(util::perm_icon(&p));
        self.perm_lbl.set_text(util::perm_short(&p));
        self.render_chips();
        if self.sid.borrow().is_none() {
            self.refresh_mcp_count();
        }
        if self.panel_split.shows_sidebar() {
            self.render_panel();
        }
    }

    fn render_chips(&self) {
        while let Some(c) = self.chips.first_child() {
            if let Some(fc) = c.downcast_ref::<gtk::FlowBoxChild>() {
                fc.set_child(None::<&gtk::Widget>);
            }
            self.chips.remove(&c);
        }
        let workers = app().workers.borrow().clone();
        for wid in self.sel_workers.borrow().iter() {
            let w = workers.iter().find(|x| s(x, "id") == *wid).cloned().unwrap_or(Value::Null);
            let online = b(&w, "online");
            let chip = gtk::Box::new(gtk::Orientation::Horizontal, 4);
            chip.add_css_class("chip");
            if !online {
                chip.add_css_class("offline");
            }
            chip.append(&LIcon::new(util::os_icon(&s(&w, "os")), 14));
            let name = s(&w, "name");
            chip.append(&gtk::Label::new(Some(if name.is_empty() { "Worker" } else { &name })));
            chip.append(&icons::dot(if online { "ok" } else { "off" }));
            if !online {
                chip.append(&util::label("离线", &["caption", "dim-label"]));
            }
            let x = gtk::Button::new();
            x.set_child(Some(&LIcon::new("x", 12)));
            x.add_css_class("flat");
            x.add_css_class("chip-x");
            x.set_tooltip_text(Some("不再引用"));
            let id = wid.clone();
            x.connect_clicked(move |_| {
                if let Some(m) = app().main.get() {
                    m.chat.toggle_worker(&id);
                }
            });
            chip.append(&x);
            let fc = gtk::FlowBoxChild::new();
            fc.set_child(Some(&chip));
            fc.set_focusable(false);
            self.chips.append(&fc);
        }
        let fc = gtk::FlowBoxChild::new();
        if let Some(p) = self.add_worker.parent() {
            if let Some(old) = p.downcast_ref::<gtk::FlowBoxChild>() {
                old.set_child(None::<&gtk::Widget>);
            }
        }
        fc.set_child(Some(&self.add_worker));
        fc.set_focusable(false);
        self.chips.append(&fc);
    }

    fn toggle_worker(self: &Rc<Self>, id: &str) {
        let mut ws = self.sel_workers.borrow().clone();
        if let Some(pos) = ws.iter().position(|x| x == id) {
            ws.remove(pos);
        } else {
            ws.push(id.to_string());
        }
        self.sel_workers.replace(ws.clone());
        self.render_chips();
        if let Some(sid) = self.current_sid() {
            let me = self.clone();
            call("PATCH", format!("/api/sessions/{sid}"), Some(json!({"workers": ws})), move |v| {
                if v.is_object() {
                    me.apply_session(&v, false);
                    if let Some(m) = app().main.get() {
                        m.sidebar.upsert(&v);
                    }
                }
                me.refresh_mcp_count();
            });
        } else {
            self.render_examples();
            self.refresh_mcp_count();
        }
        if self.panel_split.shows_sidebar() {
            self.render_panel();
        }
    }

    fn worker_list(self: &Rc<Self>) -> gtk::Box {
        let bx = gtk::Box::new(gtk::Orientation::Vertical, 2);
        bx.set_size_request(280, -1);
        let ws = app().workers.borrow().clone();
        if ws.is_empty() {
            let l = util::label("还没有分配给你的 Worker", &["dim-label"]);
            l.set_margin_top(12);
            l.set_margin_bottom(12);
            l.set_margin_start(8);
            bx.append(&l);
        }
        let sel = self.sel_workers.borrow().clone();
        for w in ws {
            let id = s(&w, "id");
            let sub = if b(&w, "online") { "在线".to_string() } else { format!("离线 · 最后在线 {}", util::fmt_time(util::i(&w, "last_seen"))) };
            let row = pick_row(Some(util::os_icon(&s(&w, "os"))), &s(&w, "name"), &sub, sel.contains(&id));
            let (me, bxw) = (self.clone(), bx.downgrade());
            row.connect_clicked(move |r| {
                me.toggle_worker(&id);
                let on = me.sel_workers.borrow().contains(&id);
                if let Some(c) = r.child().and_then(|c| c.last_child()) {
                    c.set_opacity(if on { 1.0 } else { 0.0 });
                }
                let _ = bxw.upgrade();
            });
            bx.append(&row);
        }
        bx
    }

    fn model_list(self: &Rc<Self>, done: Rc<dyn Fn()>) -> gtk::Box {
        let bx = gtk::Box::new(gtk::Orientation::Vertical, 2);
        bx.set_size_request(280, -1);
        let models = app().models.borrow().clone();
        if models.is_empty() {
            bx.append(&util::label("没有可用的模型，请联系管理员", &["dim-label"]));
        }
        let cur = self.model.borrow().clone();
        let mut last_provider = String::new();
        for m in models {
            let pn = s(&m, "provider_name");
            if pn != last_provider {
                bx.append(&section_title(&pn));
                last_provider = pn;
            }
            let checked = s(&m, "provider_id") == s(&cur, "provider_id") && s(&m, "model_id") == s(&cur, "model_id");
            let mut name = s(&m, "name");
            if name.is_empty() {
                name = s(&m, "model_id");
            }
            let row = pick_row(None, &name, "", checked);
            if b(&m, "vision") {
                if let Some(bx2) = row.child().and_downcast::<gtk::Box>() {
                    let tag = util::label("看图", &["tag"]);
                    tag.set_valign(gtk::Align::Center);
                    bx2.insert_child_after(&tag, bx2.first_child().as_ref());
                }
            }
            let (me, d) = (self.clone(), done.clone());
            let mref = json!({"provider_id": s(&m, "provider_id"), "model_id": s(&m, "model_id")});
            row.connect_clicked(move |_| {
                d();
                me.set_model(mref.clone());
            });
            bx.append(&row);
        }
        bx
    }

    fn set_model(self: &Rc<Self>, m: Value) {
        self.model.replace(m.clone());
        self.refresh_composer();
        if let Some(sid) = self.current_sid() {
            let me = self.clone();
            call("PATCH", format!("/api/sessions/{sid}"), Some(json!({"model": m})), move |v| {
                if v.is_object() {
                    me.apply_session(&v, false);
                }
            });
        }
        app().cfg.borrow_mut().last_model = Some(m);
        app().save_cfg();
    }

    fn perm_list(self: &Rc<Self>, done: Rc<dyn Fn()>) -> gtk::Box {
        let bx = gtk::Box::new(gtk::Orientation::Vertical, 2);
        bx.set_size_request(240, -1);
        let cur = self.permission.borrow().clone();
        for p in ["full", "confirm", "readonly"] {
            let row = pick_row(Some(util::perm_icon(p)), util::perm_label(p), "", cur == p);
            let (me, d) = (self.clone(), done.clone());
            row.connect_clicked(move |_| {
                d();
                me.set_permission(p);
            });
            bx.append(&row);
        }
        bx
    }

    fn set_permission(self: &Rc<Self>, p: &str) {
        let old = self.permission.replace(p.to_string());
        self.refresh_composer();
        if let Some(sid) = self.current_sid() {
            let me = self.clone();
            let p2 = p.to_string();
            spawn(async move {
                match app::req("PATCH", &format!("/api/sessions/{sid}"), Some(json!({"permission": p2}))).await {
                    Ok(v) if v.is_object() => {
                        me.apply_session(&v, false);
                        me.permission.replace(s(&v, "permission"));
                        me.refresh_composer();
                    }
                    Ok(_) => {}
                    Err(e) => {
                        e.show();
                        me.permission.replace(old);
                        me.refresh_composer();
                    }
                }
            });
        }
        app().cfg.borrow_mut().last_permission = p.to_string();
        app().save_cfg();
    }

    /// 取这个会话（或新会话）可选的全部 MCP，按「服务器」与每台 worker 分组。
    async fn load_mcp(&self) -> Vec<(String, Vec<Value>)> {
        let workers = app().workers.borrow().clone();
        let wname = |id: &str| workers.iter().find(|w| s(w, "id") == id).map(|w| s(w, "name")).unwrap_or_else(|| "Worker".into());
        let mut items: Vec<Value> = vec![];
        if let Some(sid) = self.current_sid() {
            if let Ok(v) = app::req("GET", &format!("/api/sessions/{sid}/mcp"), None).await {
                items = v.as_array().cloned().unwrap_or_default();
            }
        } else {
            let disabled = self.disabled_mcp.borrow().clone();
            if let Ok(v) = app::req("GET", "/api/mcp", None).await {
                items.extend(v.as_array().cloned().unwrap_or_default());
            }
            let wids = self.sel_workers.borrow().clone();
            for wid in wids {
                if let Ok(v) = app::req("GET", &format!("/api/workers/{wid}/mcp"), None).await {
                    items.extend(v.as_array().cloned().unwrap_or_default());
                }
            }
            for it in items.iter_mut() {
                let on = b(it, "enabled") && !disabled.contains(&s(it, "id"));
                it["enabled_in_session"] = Value::Bool(on);
            }
        }
        let mut groups: Vec<(String, Vec<Value>)> = vec![];
        for it in items {
            let g = if s(&it, "scope") == "worker" { wname(&s(&it, "worker_id")) } else { "服务器".to_string() };
            match groups.iter_mut().find(|(n, _)| *n == g) {
                Some((_, v)) => v.push(it),
                None => groups.push((g, vec![it])),
            }
        }
        groups.sort_by_key(|(n, _)| if n == "服务器" { 0 } else { 1 });
        groups
    }

    fn refresh_mcp_count(self: &Rc<Self>) {
        let me = self.clone();
        spawn(async move {
            let groups = me.load_mcp().await;
            let n: usize = groups.iter().map(|(_, v)| v.iter().filter(|x| b(x, "enabled_in_session")).count()).sum();
            me.mcp_lbl.set_text(&if n > 0 { format!("MCP {n}") } else { "MCP".into() });
        });
    }

    fn fill_mcp_list(self: &Rc<Self>, holder: &gtk::Box) {
        let me = self.clone();
        let holder = holder.clone();
        spawn(async move {
            let groups = me.load_mcp().await;
            util::clear_box(&holder);
            if groups.is_empty() {
                let l = util::label("没有可用的 MCP", &["dim-label"]);
                l.set_margin_top(12);
                l.set_margin_bottom(12);
                l.set_margin_start(8);
                holder.append(&l);
            }
            for (g, items) in groups {
                holder.append(&section_title(&g));
                for it in items {
                    let row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
                    row.add_css_class("pick-row");
                    let st = s(&it["status"], "state");
                    row.append(&icons::dot(match st.as_str() {
                        "connected" => "ok",
                        "error" => "err",
                        "connecting" => "warn",
                        _ => "off",
                    }));
                    let v = gtk::Box::new(gtk::Orientation::Vertical, 0);
                    v.set_hexpand(true);
                    let t = util::label(&s(&it, "name"), &[]);
                    util::ellipsize(&t);
                    v.append(&t);
                    let tools = util::arr(&it["status"], "tools").len();
                    let sub = if st == "error" { s(&it["status"], "error") } else { format!("{tools} 个工具") };
                    let sl = util::label(&sub, &["caption", "dim-label"]);
                    util::ellipsize(&sl);
                    v.append(&sl);
                    row.append(&v);
                    let sw = gtk::Switch::new();
                    sw.set_valign(gtk::Align::Center);
                    sw.set_active(b(&it, "enabled_in_session"));
                    sw.set_sensitive(b(&it, "enabled"));
                    let (me2, id) = (me.clone(), s(&it, "id"));
                    sw.connect_state_set(move |_, on| {
                        me2.set_mcp(&id, on);
                        glib::Propagation::Proceed
                    });
                    row.append(&sw);
                    holder.append(&row);
                }
            }
        });
    }

    fn set_mcp(self: &Rc<Self>, id: &str, on: bool) {
        let mut d = self.disabled_mcp.borrow().clone();
        d.retain(|x| x != id);
        if !on {
            d.push(id.to_string());
        }
        self.disabled_mcp.replace(d.clone());
        if let Some(sid) = self.current_sid() {
            let me = self.clone();
            call("PATCH", format!("/api/sessions/{sid}"), Some(json!({"disabled_mcp": d})), move |v| {
                if v.is_object() {
                    me.apply_session(&v, false);
                    me.disabled_mcp.replace(util::strs(&v, "disabled_mcp"));
                }
                me.refresh_mcp_count();
            });
        } else {
            self.refresh_mcp_count();
        }
    }

    fn render_panel(self: &Rc<Self>) {
        util::clear_box(&self.panel);
        let head = util::label("会话设置", &["heading"]);
        head.set_margin_start(6);
        head.set_margin_top(6);
        self.panel.append(&head);
        self.panel.append(&section_title("引用的 Worker"));
        self.panel.append(&self.worker_list());
        self.panel.append(&section_title("模型"));
        self.panel.append(&self.model_list(Rc::new(|| {})));
        self.panel.append(&section_title("权限档位"));
        self.panel.append(&self.perm_list(Rc::new(|| {})));
        self.panel.append(&section_title("MCP"));
        let holder = gtk::Box::new(gtk::Orientation::Vertical, 0);
        self.panel.append(&holder);
        self.fill_mcp_list(&holder);
    }

    fn render_examples(self: &Rc<Self>) {
        util::clear_box(&self.examples);
        if self.sid.borrow().is_some() {
            self.examples.set_visible(false);
            return;
        }
        let logo = gtk::Image::new();
        if let Some(t) = crate::login::brand_texture() {
            logo.set_paintable(Some(&t));
        }
        logo.set_pixel_size(56);
        logo.set_margin_bottom(8);
        self.examples.append(&logo);
        let with_worker = !self.sel_workers.borrow().is_empty();
        let list: [&str; 3] = if with_worker { ["看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹"] } else { ["用简单的话解释一下什么是向量数据库", "帮我写一封请假邮件，语气正式一点", "用表格对比 Rust 和 Go 的特点"] };
        for t in list {
            let bt = gtk::Button::with_label(t);
            bt.add_css_class("example");
            let me = self.clone();
            bt.connect_clicked(move |_| {
                me.text.buffer().set_text(t);
                me.text.grab_focus();
            });
            self.examples.append(&bt);
        }
        self.examples.set_visible(true);
    }

    // ---------------- 附件 ----------------

    fn upload_file(self: &Rc<Self>, f: gio::File) {
        let me = self.clone();
        spawn(async move {
            let name = f.basename().map(|p| p.to_string_lossy().to_string()).unwrap_or_else(|| "图片".into());
            match f.load_contents_future().await {
                Ok((bytes, _)) => {
                    let mime = sniff_mime(&bytes);
                    if !mime.starts_with("image/") {
                        toast("只能添加图片");
                        return;
                    }
                    if bytes.len() > 10 << 20 {
                        toast("图片不能超过 10 MB");
                        return;
                    }
                    let tex = gdk::Texture::from_bytes(&glib::Bytes::from(&bytes[..])).ok();
                    me.upload_bytes(name, mime.into(), bytes.to_vec(), tex);
                }
                Err(e) => toast(&format!("读取文件失败：{e}")),
            }
        });
    }

    fn upload_bytes(self: &Rc<Self>, name: String, mime: String, data: Vec<u8>, tex: Option<gdk::Texture>) {
        self.uploading.set(self.uploading.get() + 1);
        self.render_attachments();
        let me = self.clone();
        spawn(async move {
            let r = app::upload(&name, &mime, data).await;
            me.uploading.set(me.uploading.get().saturating_sub(1));
            match r {
                Ok(v) if v.is_object() => me.attachments.borrow_mut().push((v, tex)),
                Ok(_) => {}
                Err(e) => e.show(),
            }
            me.render_attachments();
            me.update_send();
        });
    }

    fn clear_attachments(&self) {
        self.attachments.borrow_mut().clear();
        self.render_attachments();
    }

    fn render_attachments(&self) {
        util::clear_box(&self.attach_row);
        let list = self.attachments.borrow().clone();
        for (i, (a, tex)) in list.iter().enumerate() {
            let ov = gtk::Overlay::new();
            let pic = gtk::Picture::new();
            pic.set_size_request(56, 56);
            pic.set_content_fit(gtk::ContentFit::Cover);
            pic.add_css_class("thumb");
            if let Some(t) = tex {
                pic.set_paintable(Some(t));
            }
            pic.set_tooltip_text(Some(&s(a, "name")));
            ov.set_child(Some(&pic));
            let x = gtk::Button::new();
            x.set_child(Some(&LIcon::new("x", 12)));
            x.add_css_class("circular");
            x.add_css_class("osd");
            x.add_css_class("thumb-x");
            x.set_halign(gtk::Align::End);
            x.set_valign(gtk::Align::Start);
            x.connect_clicked(move |_| {
                if let Some(m) = app().main.get() {
                    let c = &m.chat;
                    if i < c.attachments.borrow().len() {
                        c.attachments.borrow_mut().remove(i);
                    }
                    c.render_attachments();
                    c.update_send();
                }
            });
            ov.add_overlay(&x);
            self.attach_row.append(&ov);
        }
        if self.uploading.get() > 0 {
            let sp = util::spinner();
            sp.set_size_request(24, 24);
            sp.set_tooltip_text(Some("正在上传"));
            self.attach_row.append(&sp);
        }
        self.attach_row.set_visible(!list.is_empty() || self.uploading.get() > 0);
    }

    // ---------------- 发送 ----------------

    fn text_value(&self) -> String {
        let b = self.text.buffer();
        b.text(&b.start_iter(), &b.end_iter(), false).to_string()
    }

    fn is_empty(&self) -> bool {
        self.text_value().trim().is_empty() && self.attachments.borrow().is_empty()
    }

    fn update_send(&self) {
        let empty = self.is_empty();
        if self.busy.get() && empty {
            self.send_icon.set_name("square");
            self.send.set_tooltip_text(Some("停止"));
            self.send.set_sensitive(true);
            self.send.remove_css_class("suggested-action");
            self.send.add_css_class("stop-btn");
        } else {
            self.send_icon.set_name("arrowUp");
            self.send.set_tooltip_text(Some("发送"));
            self.send.set_sensitive(!empty);
            self.send.add_css_class("suggested-action");
            self.send.remove_css_class("stop-btn");
        }
    }

    fn stop(&self) {
        if let Some(sid) = self.current_sid() {
            call("POST", format!("/api/sessions/{sid}/cancel"), None, |_| {});
        }
    }

    fn on_send(self: &Rc<Self>) {
        let text = self.text_value().trim().to_string();
        let atts: Vec<Value> = self.attachments.borrow().iter().map(|(a, _)| Value::String(s(a, "id"))).collect();
        if text.is_empty() && atts.is_empty() {
            return;
        }
        if self.uploading.get() > 0 {
            toast("图片还在上传");
            return;
        }
        let model = self.model.borrow().clone();
        if s(&model, "model_id").is_empty() {
            toast("没有可用的模型，请联系管理员");
            return;
        }
        self.text.buffer().set_text("");
        self.clear_attachments();
        self.update_send();
        let me = self.clone();
        spawn(async move {
            let sid = match me.current_sid() {
                Some(s) => s,
                None => {
                    let body = json!({"model": model, "permission": me.permission.borrow().clone(), "workers": me.sel_workers.borrow().clone(), "disabled_mcp": me.disabled_mcp.borrow().clone()});
                    {
                        let a = app();
                        let mut c = a.cfg.borrow_mut();
                        c.last_model = Some(model.clone());
                        c.last_workers = me.sel_workers.borrow().clone();
                        c.last_permission = me.permission.borrow().clone();
                    }
                    app().save_cfg();
                    match app::req("POST", "/api/sessions", Some(body)).await {
                        Ok(sess) => {
                            let sid = s(&sess, "id");
                            me.sid.replace(Some(sid.clone()));
                            me.messages.borrow_mut().clear();
                            me.apply_session(&sess, false);
                            me.examples.set_visible(false);
                            me.web.call("setMessages", &[Value::Array(vec![]), Value::Bool(false)]);
                            if let Some(c) = app::client() {
                                c.subscribe(sid.clone());
                            }
                            if let Some(m) = app().main.get() {
                                m.sidebar.upsert(&sess);
                                m.sidebar.select(&sid);
                            }
                            sid
                        }
                        Err(e) => {
                            e.show();
                            me.text.buffer().set_text(&text);
                            return;
                        }
                    }
                }
            };
            match app::req("POST", &format!("/api/sessions/{sid}/messages"), Some(json!({"text": text, "attachments": atts}))).await {
                Ok(m) => {
                    if me.current_sid().as_deref() == Some(sid.as_str()) {
                        me.upsert_message(&m);
                        me.web.call("scrollToBottom", &[]);
                    }
                }
                Err(e) => {
                    e.show();
                    if me.text_value().is_empty() {
                        me.text.buffer().set_text(&text);
                    }
                }
            }
        });
    }
}

fn scroll_pop(w: &impl IsA<gtk::Widget>, max_h: i32) -> gtk::ScrolledWindow {
    let sc = gtk::ScrolledWindow::new();
    sc.set_hscrollbar_policy(gtk::PolicyType::Never);
    sc.set_propagate_natural_height(true);
    sc.set_propagate_natural_width(true);
    sc.set_max_content_height(max_h);
    sc.set_child(Some(w));
    sc
}

pub fn sniff_mime(b: &[u8]) -> &'static str {
    if b.starts_with(&[0x89, b'P', b'N', b'G']) {
        "image/png"
    } else if b.starts_with(&[0xFF, 0xD8, 0xFF]) {
        "image/jpeg"
    } else if b.starts_with(b"GIF8") {
        "image/gif"
    } else if b.len() > 12 && &b[0..4] == b"RIFF" && &b[8..12] == b"WEBP" {
        "image/webp"
    } else if b.starts_with(b"BM") {
        "image/bmp"
    } else {
        "application/octet-stream"
    }
}
