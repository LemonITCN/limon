//! 登录（含验证码第二步、改密码）与解锁页（docs/ui.md 3.1、3.2）。Linux 没有统一的生物识别，解锁只用验证码。

use crate::app::{self, app, client_name, platform_body, spawn, toast, ApiError};
use crate::icons::LIcon;
use crate::util::{self, b, s};
use adw::prelude::*;
use gtk::glib;
use limon_client::LimonClient;
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::Arc;

fn logo(size: i32) -> gtk::Image {
    let img = gtk::Image::from_icon_name(app::APP_ID);
    img.set_pixel_size(size);
    if let Some(t) = brand_texture() {
        img.set_paintable(Some(&t));
    }
    img
}

/// 内置的应用图标（没装到系统图标主题时也能显示）。
pub fn brand_texture() -> Option<gtk::gdk::Texture> {
    gtk::gdk::Texture::from_bytes(&glib::Bytes::from_static(include_bytes!("../../../assets/brand/limon-256.png"))).ok()
}

fn card() -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 14);
    b.set_valign(gtk::Align::Center);
    b.set_halign(gtk::Align::Center);
    b.set_width_request(340);
    b.set_margin_top(24);
    b.set_margin_bottom(24);
    b.set_margin_start(16);
    b.set_margin_end(16);
    b
}

fn error_label() -> gtk::Label {
    let l = gtk::Label::new(None);
    l.add_css_class("error");
    l.set_wrap(true);
    l.set_xalign(0.0);
    l.set_visible(false);
    l
}

fn set_err(l: &gtk::Label, msg: &str) {
    l.set_text(msg);
    l.set_visible(!msg.is_empty());
}

fn code_entry() -> gtk::Entry {
    let e = gtk::Entry::new();
    e.set_max_length(6);
    e.set_input_purpose(gtk::InputPurpose::Digits);
    gtk::prelude::EditableExt::set_alignment(&e, 0.5);
    e.add_css_class("code-entry");
    e.set_placeholder_text(Some("6 位验证码"));
    e
}

pub struct Login {
    pub root: gtk::Stack,
    server: gtk::Entry,
    history: gtk::MenuButton,
    user: gtk::Entry,
    pass: gtk::PasswordEntry,
    btn: gtk::Button,
    err: gtk::Label,
    // 第二步
    code: gtk::Entry,
    recovery: gtk::Entry,
    use_recovery: Cell<bool>,
    code_box: gtk::Box,
    recovery_box: gtk::Box,
    code_err: gtk::Label,
    code_btn: gtk::Button,
    // 改密码
    old_pw: gtk::PasswordEntry,
    new_pw: gtk::PasswordEntry,
    new_pw2: gtk::PasswordEntry,
    pw_err: gtk::Label,
    pw_btn: gtk::Button,
    old_row: gtk::Box,
    // 状态
    pending: RefCell<Option<(Arc<LimonClient>, String)>>,
    last_password: RefCell<String>,
}

fn field(title: &str, w: &impl IsA<gtk::Widget>) -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 6);
    b.append(&util::label(title, &["caption-heading", "dim-label"]));
    b.append(w);
    b
}

impl Login {
    pub fn new() -> Rc<Login> {
        let root = gtk::Stack::new();
        root.set_transition_type(gtk::StackTransitionType::SlideLeftRight);

        // ---- 第一步 ----
        let c = card();
        c.append(&logo(72));
        let t = util::label("登录 Limon", &["title-1"]);
        t.set_xalign(0.5);
        c.append(&t);
        let server = gtk::Entry::new();
        server.set_placeholder_text(Some("host:port#sha256-…"));
        server.set_hexpand(true);
        let history = gtk::MenuButton::new();
        history.set_child(Some(&LIcon::new("clock", 16)));
        history.set_tooltip_text(Some("最近用过的服务器"));
        let srow = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        srow.append(&server);
        srow.append(&history);
        let shead = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        shead.append(&util::label("服务器地址", &["caption-heading", "dim-label"]));
        shead.append(&util::info_button("管理员在管理后台「服务器信息」里给出的客户端地址，形如 limon.example.com:8443#sha256-…，# 后面是证书指纹。"));
        let sfield = gtk::Box::new(gtk::Orientation::Vertical, 6);
        sfield.append(&shead);
        sfield.append(&srow);
        c.append(&sfield);
        let user = gtk::Entry::new();
        c.append(&field("用户名", &user));
        let pass = gtk::PasswordEntry::new();
        pass.set_show_peek_icon(true);
        c.append(&field("密码", &pass));
        let err = error_label();
        c.append(&err);
        let btn = gtk::Button::with_label("登录");
        btn.add_css_class("suggested-action");
        btn.add_css_class("pill");
        c.append(&btn);
        root.add_named(&wrap(&c), Some("form"));

        // ---- 第二步：验证码 ----
        let c2 = card();
        let i2 = LIcon::new("shield", 48);
        c2.append(&i2);
        let t2 = util::label("两步验证", &["title-2"]);
        t2.set_xalign(0.5);
        c2.append(&t2);
        let code_box = gtk::Box::new(gtk::Orientation::Vertical, 8);
        let code = code_entry();
        code_box.append(&code);
        c2.append(&code_box);
        let recovery_box = gtk::Box::new(gtk::Orientation::Vertical, 8);
        let recovery = gtk::Entry::new();
        recovery.set_placeholder_text(Some("恢复码"));
        recovery_box.append(&recovery);
        recovery_box.set_visible(false);
        c2.append(&recovery_box);
        let code_err = error_label();
        c2.append(&code_err);
        let code_btn = gtk::Button::with_label("验证");
        code_btn.add_css_class("suggested-action");
        code_btn.add_css_class("pill");
        c2.append(&code_btn);
        let links = gtk::Box::new(gtk::Orientation::Horizontal, 12);
        links.set_halign(gtk::Align::Center);
        let toggle = gtk::Button::with_label("使用恢复码");
        toggle.add_css_class("flat");
        let back = gtk::Button::with_label("返回");
        back.add_css_class("flat");
        links.append(&toggle);
        links.append(&back);
        c2.append(&links);
        root.add_named(&wrap(&c2), Some("totp"));

        // ---- 改密码 ----
        let c3 = card();
        c3.append(&LIcon::new("lock", 48));
        let t3 = util::label("请修改密码", &["title-2"]);
        t3.set_xalign(0.5);
        c3.append(&t3);
        let old_pw = gtk::PasswordEntry::new();
        old_pw.set_show_peek_icon(true);
        let old_row = field("当前密码", &old_pw);
        c3.append(&old_row);
        let new_pw = gtk::PasswordEntry::new();
        new_pw.set_show_peek_icon(true);
        c3.append(&field("新密码（至少 10 位）", &new_pw));
        let new_pw2 = gtk::PasswordEntry::new();
        new_pw2.set_show_peek_icon(true);
        c3.append(&field("再输一次", &new_pw2));
        let pw_err = error_label();
        c3.append(&pw_err);
        let pw_btn = gtk::Button::with_label("修改并登录");
        pw_btn.add_css_class("suggested-action");
        pw_btn.add_css_class("pill");
        c3.append(&pw_btn);
        let out = gtk::Button::with_label("退出登录");
        out.add_css_class("flat");
        c3.append(&out);
        root.add_named(&wrap(&c3), Some("password"));

        let l = Rc::new(Login {
            root,
            server,
            history,
            user,
            pass,
            btn,
            err,
            code,
            recovery,
            use_recovery: Cell::new(false),
            code_box,
            recovery_box,
            code_err,
            code_btn,
            old_pw,
            new_pw,
            new_pw2,
            pw_err,
            pw_btn,
            old_row,
            pending: RefCell::new(None),
            last_password: RefCell::new(String::new()),
        });

        let w = Rc::downgrade(&l);
        let go = move || {
            if let Some(l) = w.upgrade() {
                l.submit();
            }
        };
        let g = go.clone();
        l.btn.connect_clicked(move |_| g());
        let g = go.clone();
        l.pass.connect_activate(move |_| g());
        let w = Rc::downgrade(&l);
        l.user.connect_activate(move |_| {
            if let Some(l) = w.upgrade() {
                l.pass.grab_focus();
            }
        });
        let w = Rc::downgrade(&l);
        l.server.connect_activate(move |_| {
            if let Some(l) = w.upgrade() {
                l.user.grab_focus();
            }
        });

        let w = Rc::downgrade(&l);
        l.code.connect_changed(move |e| {
            let t: String = e.text().chars().filter(|c| c.is_ascii_digit()).collect();
            if t != e.text().as_str() {
                e.set_text(&t);
                return;
            }
            if t.len() == 6 {
                if let Some(l) = w.upgrade() {
                    l.submit_code();
                }
            }
        });
        let w = Rc::downgrade(&l);
        l.code_btn.connect_clicked(move |_| {
            if let Some(l) = w.upgrade() {
                l.submit_code();
            }
        });
        let w = Rc::downgrade(&l);
        l.recovery.connect_activate(move |_| {
            if let Some(l) = w.upgrade() {
                l.submit_code();
            }
        });
        let w = Rc::downgrade(&l);
        toggle.connect_clicked(move |b| {
            if let Some(l) = w.upgrade() {
                let r = !l.use_recovery.get();
                l.use_recovery.set(r);
                l.code_box.set_visible(!r);
                l.recovery_box.set_visible(r);
                b.set_label(if r { "使用验证码" } else { "使用恢复码" });
                if r {
                    l.recovery.grab_focus();
                } else {
                    l.code.grab_focus();
                }
            }
        });
        let w = Rc::downgrade(&l);
        back.connect_clicked(move |_| {
            if let Some(l) = w.upgrade() {
                l.root.set_visible_child_name("form");
            }
        });
        let w = Rc::downgrade(&l);
        l.pw_btn.connect_clicked(move |_| {
            if let Some(l) = w.upgrade() {
                l.submit_password();
            }
        });
        out.connect_clicked(|_| app().logout());
        l
    }

    pub fn reset(&self) {
        let cfg = app().cfg.borrow().clone();
        if self.server.text().is_empty() {
            self.server.set_text(cfg.history.first().map(|s| s.as_str()).unwrap_or(&cfg.server));
        }
        if self.user.text().is_empty() {
            self.user.set_text(&cfg.username);
        }
        self.pass.set_text("");
        set_err(&self.err, "");
        self.btn.set_sensitive(true);
        // 地址历史
        let menu = gtk::gio::Menu::new();
        let pop = gtk::Popover::new();
        let list = gtk::Box::new(gtk::Orientation::Vertical, 2);
        for h in cfg.history.iter() {
            let b = gtk::Button::with_label(h);
            b.add_css_class("flat");
            if let Some(l) = b.child().and_downcast::<gtk::Label>() {
                l.set_xalign(0.0);
                l.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
                l.set_max_width_chars(40);
            }
            let e = self.server.clone();
            let p = pop.clone();
            let h = h.clone();
            b.connect_clicked(move |_| {
                e.set_text(&h);
                p.popdown();
            });
            list.append(&b);
        }
        let _ = menu;
        pop.set_child(Some(&list));
        self.history.set_popover(Some(&pop));
        self.history.set_visible(!cfg.history.is_empty());
        self.root.set_visible_child_name("form");
    }

    pub fn focus(&self) {
        if self.server.text().is_empty() {
            self.server.grab_focus();
        } else if self.user.text().is_empty() {
            self.user.grab_focus();
        } else {
            self.pass.grab_focus();
        }
    }

    fn busy(&self, b: &gtk::Button, on: bool, text: &str) {
        b.set_sensitive(!on);
        if on {
            let bx = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            bx.set_halign(gtk::Align::Center);
            bx.append(&util::spinner());
            bx.append(&gtk::Label::new(Some(text)));
            b.set_child(Some(&bx));
        } else {
            b.set_label(text);
        }
    }

    fn submit(self: &Rc<Self>) {
        let addr = self.server.text().trim().to_string();
        let user = self.user.text().trim().to_string();
        let pass = self.pass.text().to_string();
        if addr.is_empty() || user.is_empty() || pass.is_empty() {
            set_err(&self.err, "请填写服务器地址、用户名和密码");
            return;
        }
        let addr = match limon_client::normalize_server_address(addr) {
            Ok(a) => a,
            Err(e) => {
                set_err(&self.err, &e.to_string());
                return;
            }
        };
        let client = match LimonClient::new(addr, client_name()) {
            Ok(c) => c,
            Err(e) => {
                set_err(&self.err, &e.to_string());
                return;
            }
        };
        set_err(&self.err, "");
        self.busy(&self.btn, true, "正在登录");
        self.last_password.replace(pass.clone());
        let me = self.clone();
        spawn(async move {
            let r = client.request("POST".into(), "/api/auth/login".into(), Some(platform_body(&user, &pass).to_string())).await;
            me.busy(&me.btn, false, "登录");
            match r {
                Ok(t) => me.on_result(client, &user, serde_json::from_str(&t).unwrap_or(Value::Null)).await,
                Err(e) => set_err(&me.err, &ApiError::from(e).message),
            }
        });
    }

    async fn on_result(self: &Rc<Self>, client: Arc<LimonClient>, user: &str, r: Value) {
        if b(&r, "need_totp") {
            self.pending.replace(Some((client, s(&r, "ticket"))));
            self.code.set_text("");
            self.recovery.set_text("");
            set_err(&self.code_err, "");
            self.root.set_visible_child_name("totp");
            self.code.grab_focus();
            return;
        }
        let token = s(&r, "token");
        if token.is_empty() {
            set_err(&self.err, "服务器返回的数据不对");
            return;
        }
        let a = app();
        a.save_login(client, &token, user).await;
        if b(&r, "must_change_password") {
            self.show_change_password();
            return;
        }
        match app::req("GET", "/api/me", None).await {
            Ok(m) => a.after_auth(m),
            Err(e) => set_err(&self.err, &e.message),
        }
    }

    fn submit_code(self: &Rc<Self>) {
        let code = if self.use_recovery.get() { self.recovery.text().trim().to_string() } else { self.code.text().to_string() };
        if code.is_empty() {
            return;
        }
        let Some((client, ticket)) = self.pending.borrow().clone() else {
            self.root.set_visible_child_name("form");
            return;
        };
        self.busy(&self.code_btn, true, "正在验证");
        let me = self.clone();
        let user = self.user.text().trim().to_string();
        spawn(async move {
            let r = client.request("POST".into(), "/api/auth/login/totp".into(), Some(json!({"ticket": ticket, "code": code}).to_string())).await;
            me.busy(&me.code_btn, false, "验证");
            match r {
                Ok(t) => me.on_result(client, &user, serde_json::from_str(&t).unwrap_or(Value::Null)).await,
                Err(e) => {
                    let e = ApiError::from(e);
                    set_err(&me.code_err, &e.message);
                    me.code.set_text("");
                    // 票据过期：回第一步
                    if e.code == "unauthorized" || e.message.contains("过期") {
                        me.root.set_visible_child_name("form");
                        set_err(&me.err, &e.message);
                    }
                }
            }
        });
    }

    pub fn show_change_password(&self) {
        let known = !self.last_password.borrow().is_empty();
        self.old_pw.set_text(&self.last_password.borrow());
        self.old_row.set_visible(!known);
        self.new_pw.set_text("");
        self.new_pw2.set_text("");
        set_err(&self.pw_err, "");
        self.root.set_visible_child_name("password");
        self.new_pw.grab_focus();
    }

    fn submit_password(self: &Rc<Self>) {
        let old = self.old_pw.text().to_string();
        let n1 = self.new_pw.text().to_string();
        if n1.chars().count() < 10 {
            set_err(&self.pw_err, "新密码至少 10 位");
            return;
        }
        if n1 != self.new_pw2.text().as_str() {
            set_err(&self.pw_err, "两次输入的新密码不一致");
            return;
        }
        self.busy(&self.pw_btn, true, "正在修改");
        let me = self.clone();
        spawn(async move {
            let r = app::req("POST", "/api/me/password", Some(json!({"old_password": old, "new_password": n1}))).await;
            me.busy(&me.pw_btn, false, "修改并登录");
            match r {
                Ok(_) => {
                    // 改密码会注销全部令牌：用新密码重新登录
                    toast("密码已修改");
                    me.pass.set_text(&n1);
                    me.root.set_visible_child_name("form");
                    me.submit();
                }
                Err(e) => set_err(&me.pw_err, &e.message),
            }
        });
    }
}

fn wrap(w: &impl IsA<gtk::Widget>) -> gtk::Widget {
    let sc = gtk::ScrolledWindow::new();
    sc.set_hscrollbar_policy(gtk::PolicyType::Never);
    sc.set_child(Some(w));
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    hb.set_show_title(false);
    tv.add_top_bar(&hb);
    tv.set_content(Some(&sc));
    tv.upcast()
}

// ---------------- 解锁 ----------------

pub struct Unlock {
    pub root: gtk::Widget,
    name: gtk::Label,
    code: gtk::Entry,
    err: gtk::Label,
}

impl Unlock {
    pub fn new() -> Rc<Unlock> {
        let c = card();
        c.append(&logo(72));
        let name = util::label("", &["title-2"]);
        name.set_xalign(0.5);
        c.append(&name);
        let hint = util::label("输入验证器里的 6 位验证码解锁", &["dim-label"]);
        hint.set_xalign(0.5);
        c.append(&hint);
        let code = code_entry();
        c.append(&code);
        let err = error_label();
        c.append(&err);
        let out = gtk::Button::with_label("退出登录");
        out.add_css_class("flat");
        out.set_halign(gtk::Align::Center);
        c.append(&out);
        let u = Rc::new(Unlock { root: wrap(&c), name, code, err });
        let w = Rc::downgrade(&u);
        u.code.connect_changed(move |e| {
            let t: String = e.text().chars().filter(|c| c.is_ascii_digit()).collect();
            if t != e.text().as_str() {
                e.set_text(&t);
                return;
            }
            if t.len() == 6 {
                if let Some(u) = w.upgrade() {
                    u.submit(t);
                }
            }
        });
        out.connect_clicked(|_| app().logout());
        u
    }

    pub fn reset(&self, me: &Value) {
        let u = &me["user"];
        let mut n = s(u, "display_name");
        if n.is_empty() {
            n = s(u, "username");
        }
        self.name.set_text(&n);
        self.code.set_text("");
        self.code.set_sensitive(true);
        set_err(&self.err, "");
    }

    pub fn focus(&self) {
        self.code.grab_focus();
    }

    fn submit(self: &Rc<Self>, code: String) {
        self.code.set_sensitive(false);
        let me = self.clone();
        spawn(async move {
            let r = match app::client() {
                Some(c) => c.request("POST".into(), "/api/auth/unlock".into(), Some(json!({"code": code}).to_string())).await.map_err(ApiError::from),
                None => Err(ApiError { status: 0, code: "unauthorized".into(), message: "还没有登录".into() }),
            };
            me.code.set_sensitive(true);
            match r {
                Ok(_) => match app::req("GET", "/api/me", None).await {
                    Ok(m) => app().after_auth(m),
                    Err(e) => set_err(&me.err, &e.message),
                },
                Err(e) if e.code == "unauthorized" => app().signed_out(Some("登录已失效，请重新登录")),
                Err(e) => {
                    set_err(&me.err, &e.message);
                    me.code.set_text("");
                    me.code.grab_focus();
                }
            }
        });
    }
}
