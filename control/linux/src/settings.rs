//! 设置（docs/ui.md 3.9）：账号、安全（两步验证、验证时机、登录的设备）、MCP 插件、通知、外观、关于、退出登录。

use crate::app::{self, app, call, toast};
use crate::icons::{self, LIcon};
use crate::mcp;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use serde_json::{json, Value};
use std::rc::Rc;

pub struct SettingsPage {
    pub root: adw::ToolbarView,
    bin: adw::Bin,
    pub nav: adw::NavigationView,
}

fn prop_row(title: &str, value: &str) -> adw::ActionRow {
    let r = adw::ActionRow::new();
    r.set_title(title);
    r.set_subtitle(&mcp::glib_escape(value));
    r.add_css_class("property");
    r
}

impl SettingsPage {
    pub fn new() -> Rc<SettingsPage> {
        let bin = adw::Bin::new();
        // 设置首页 + 智能体 / Skills / 记忆 / 指令 子页面（导航栈）
        let nav = adw::NavigationView::new();
        let (home, _) = crate::shell::page(&adw::WindowTitle::new("设置", ""), &bin);
        nav.add(&adw::NavigationPage::new(&home, "设置"));
        let root = adw::ToolbarView::new();
        root.set_content(Some(&nav));
        Rc::new(SettingsPage { root, bin, nav })
    }

    pub fn reload(self: &Rc<Self>) {
        let me = self.clone();
        app::spawn(async move {
            let Ok(m) = app::req("GET", "/api/me", None).await else { return };
            app().me.replace(m.clone());
            let tokens = app::req("GET", "/api/me/tokens", None).await.unwrap_or(Value::Null);
            let prefs = app::req("GET", "/api/me/notify-prefs", None).await.unwrap_or(Value::Null);
            let mcps = app::req("GET", "/api/mcp", None).await.unwrap_or(Value::Null);
            let info = app::req("GET", "/api/info", None).await.unwrap_or(Value::Null);
            let creds = app::req("GET", "/api/me/credentials", None).await.unwrap_or(Value::Null);
            me.render(&m, &tokens, &prefs, &mcps, &info, &creds);
        });
    }

    fn render(self: &Rc<Self>, me_v: &Value, tokens: &Value, prefs: &Value, mcps: &Value, info: &Value, creds: &Value) {
        let page = adw::PreferencesPage::new();
        let user = &me_v["user"];
        let sec = &me_v["security"];

        // ---- 智能体、Skills、记忆、指令（docs/ui.md 6.3） ----
        let gx = adw::PreferencesGroup::new();
        for (icon, title, sub, key) in [("bot", "智能体", "预设的角色：提示词、能力、默认模型与电脑", "agents"), ("book-open", "Skills", "按需加载的专业知识与操作步骤", "skills"), ("brain", "记忆", "Limon 记住的关于你的事", "memory"), ("file-text", "指令", "每次对话都会带上的个人要求", "instructions")] {
            let r = adw::ActionRow::new();
            r.set_title(title);
            r.set_subtitle(sub);
            r.add_prefix(&LIcon::new(icon, 20));
            r.add_suffix(&LIcon::new("chevronRight", 16));
            r.set_activatable(true);
            let nav = self.nav.clone();
            r.connect_activated(move |_| crate::personal::open(&nav, key));
            gx.add(&r);
        }
        page.add(&gx);

        // ---- 账号 ----
        let g = adw::PreferencesGroup::new();
        g.set_title("账号");
        let dn = adw::EntryRow::new();
        dn.set_title("显示名");
        dn.set_text(&s(user, "display_name"));
        dn.set_show_apply_button(true);
        dn.connect_apply(|e| {
            call("PATCH", "/api/me", Some(json!({"display_name": e.text().trim()})), |_| toast("已保存"));
        });
        g.add(&dn);
        g.add(&prop_row("用户名", &s(user, "username")));
        let em = adw::EntryRow::new();
        em.set_title("邮箱");
        em.set_text(&s(user, "email"));
        em.set_show_apply_button(true);
        em.connect_apply(|e| {
            call("PATCH", "/api/me", Some(json!({"email": e.text().trim()})), |_| toast("已保存"));
        });
        g.add(&em);
        let pw = adw::ActionRow::new();
        pw.set_title("修改密码");
        pw.set_activatable(true);
        pw.add_suffix(&LIcon::new("chevronRight", 16));
        pw.connect_activated(|_| change_password_dialog());
        g.add(&pw);
        page.add(&g);

        // ---- 安全 ----
        let gs = adw::PreferencesGroup::new();
        gs.set_title("安全");
        let totp = adw::ActionRow::new();
        totp.set_title("两步验证");
        let enabled = b(sec, "totp_enabled");
        totp.set_subtitle(if enabled { "已启用" } else { "未启用" });
        let tb = gtk::Button::with_label(if enabled { "停用" } else { "启用" });
        tb.set_valign(gtk::Align::Center);
        if !enabled {
            tb.add_css_class("suggested-action");
        }
        let sp = self.clone();
        tb.connect_clicked(move |_| {
            if enabled {
                disable_totp(sp.clone());
            } else {
                enable_totp(sp.clone());
            }
        });
        totp.add_suffix(&tb);
        gs.add(&totp);
        let mode = adw::ComboRow::new();
        mode.set_title("验证时机");
        mode.set_model(Some(&gtk::StringList::new(&["关闭", "登录时", "每次进入 App"])));
        let cur_mode = s(sec, "twofa_mode");
        mode.set_selected(match cur_mode.as_str() {
            "login" => 1,
            "launch" => 2,
            _ => 0,
        });
        mode.set_sensitive(enabled);
        gs.add(&mode);
        let method = adw::ComboRow::new();
        method.set_title("进入 App 的验证方式");
        method.set_model(Some(&gtk::StringList::new(&["验证码", "生物识别"])));
        method.set_selected(0);
        method.set_sensitive(false);
        method.set_subtitle("这台设备不支持生物识别，只能用验证码");
        method.set_visible(cur_mode == "launch");
        gs.add(&method);
        let lock = adw::ComboRow::new();
        lock.set_title("离开多久后要重新验证");
        let opts = [60i64, 300, 900, 3600];
        lock.set_model(Some(&gtk::StringList::new(&["1 分钟", "5 分钟", "15 分钟", "60 分钟"])));
        lock.set_selected(opts.iter().position(|x| *x == i(sec, "lock_after_s")).unwrap_or(1) as u32);
        lock.set_visible(cur_mode == "launch");
        gs.add(&lock);
        let save_sec = {
            let (mode, lock, method) = (mode.clone(), lock.clone(), method.clone());
            let sp = self.clone();
            move || {
                let m = ["off", "login", "launch"][mode.selected().min(2) as usize];
                method.set_visible(m == "launch");
                lock.set_visible(m == "launch");
                let body = json!({"twofa_mode": m, "launch_method": "totp", "lock_after_s": opts[lock.selected().min(3) as usize]});
                let sp = sp.clone();
                app::spawn(async move {
                    if let Err(e) = app::req("PUT", "/api/me/security", Some(body)).await {
                        e.show();
                        sp.reload();
                    }
                });
            }
        };
        let f = save_sec.clone();
        mode.connect_selected_notify(move |_| f());
        let f = save_sec.clone();
        lock.connect_selected_notify(move |_| f());
        page.add(&gs);

        // ---- 登录的设备 ----
        let gd = adw::PreferencesGroup::new();
        gd.set_title("登录的设备");
        for t in tokens.as_array().cloned().unwrap_or_default() {
            let r = adw::ActionRow::new();
            let cur = b(&t, "current");
            r.set_title(&mcp::glib_escape(&format!("{}{}", s(&t, "device_name"), if cur { "（本机）" } else { "" })));
            r.set_subtitle(&mcp::glib_escape(&format!("{} · {} · 最近 {}", s(&t, "platform"), s(&t, "last_ip"), util::fmt_time(i(&t, "last_seen")))));
            r.add_prefix(&LIcon::new(util::os_icon(&s(&t, "platform")), 20));
            if !cur {
                let bt = gtk::Button::with_label("注销");
                bt.set_valign(gtk::Align::Center);
                bt.add_css_class("destructive-action");
                let (id, sp) = (s(&t, "id"), self.clone());
                bt.connect_clicked(move |_| {
                    let sp = sp.clone();
                    call("DELETE", format!("/api/me/tokens/{id}"), None, move |_| sp.reload());
                });
                r.add_suffix(&bt);
            }
            gd.add(&r);
        }
        page.add(&gd);

        // ---- MCP 插件 ----
        let all = mcps.as_array().cloned().unwrap_or_default();
        let gm = adw::PreferencesGroup::new();
        gm.set_title("MCP 插件 · 服务器提供");
        let globals: Vec<&Value> = all.iter().filter(|m| s(m, "scope") == "global").collect();
        if globals.is_empty() {
            let r = adw::ActionRow::new();
            r.set_title("管理员还没有配置");
            gm.add(&r);
        }
        for m in globals {
            gm.add(&mcp::row(m, None, None, None));
        }
        page.add(&gm);
        let gu = adw::PreferencesGroup::new();
        gu.set_title("MCP 插件 · 我的");
        let add = gtk::Button::new();
        add.set_child(Some(&icons::label_box("plus", "添加", 14)));
        add.add_css_class("flat");
        let hdr = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        hdr.append(&util::info_button("你自己添加的 MCP 服务器，只有你的会话能用。只支持 HTTP 方式，不能连内网地址。"));
        hdr.append(&add);
        gu.set_header_suffix(Some(&hdr));
        let sp = self.clone();
        add.connect_clicked(move |_| {
            let sp = sp.clone();
            mcp::edit_dialog(None, true, move |v| {
                let sp = sp.clone();
                call("POST", "/api/mcp", Some(v), move |_| sp.reload());
            });
        });
        let mine: Vec<&Value> = all.iter().filter(|m| s(m, "scope") == "user").collect();
        if mine.is_empty() {
            let r = adw::ActionRow::new();
            r.set_title("还没有");
            gu.add(&r);
        }
        for m in mine {
            let id = s(m, "id");
            let (sp1, m1, id1) = (self.clone(), m.clone(), id.clone());
            let toggle: Rc<dyn Fn(bool)> = Rc::new(move |on| {
                let sp = sp1.clone();
                call("PUT", format!("/api/mcp/{id1}"), Some(mcp::to_input(&m1, on)), move |_| sp.reload());
            });
            let (sp1, m1, id1) = (self.clone(), m.clone(), id.clone());
            let edit: Rc<dyn Fn()> = Rc::new(move || {
                let (sp, id) = (sp1.clone(), id1.clone());
                mcp::edit_dialog(Some(&m1), true, move |v| {
                    let sp = sp.clone();
                    call("PUT", format!("/api/mcp/{id}"), Some(v), move |_| sp.reload());
                });
            });
            let (sp1, id1, n1) = (self.clone(), id.clone(), s(m, "name"));
            let del: Rc<dyn Fn()> = Rc::new(move || {
                let (sp, id) = (sp1.clone(), id1.clone());
                mcp::confirm_delete(&n1, move || {
                    let sp = sp.clone();
                    call("DELETE", format!("/api/mcp/{id}"), None, move |_| sp.reload());
                });
            });
            gu.add(&mcp::row(m, Some(toggle), Some(edit), Some(del)));
        }
        page.add(&gu);

        // ---- 通知 ----
        let gn = adw::PreferencesGroup::new();
        gn.set_title("通知");
        let sys = adw::SwitchRow::new();
        sys.set_title("系统通知");
        sys.set_active(!app().cfg.borrow().notify_off);
        sys.connect_active_notify(|r| {
            app().cfg.borrow_mut().notify_off = !r.is_active();
            app().save_cfg();
        });
        gn.add(&sys);
        let has_email = !s(user, "email").is_empty();
        let email = &prefs["email"];
        for (k, t) in [("task_done", "邮件：任务完成"), ("task_failed", "邮件：任务失败"), ("confirm", "邮件：等待确认"), ("session_error", "邮件：会话出错")] {
            let r = adw::SwitchRow::new();
            r.set_title(t);
            r.set_active(b(email, k));
            r.set_sensitive(has_email);
            if !has_email {
                r.set_subtitle("没有邮箱，请先填写邮箱或联系管理员");
            }
            r.connect_active_notify(move |r| {
                // 先读一次当前值，只改这一项
                let on = r.is_active();
                app::spawn(async move {
                    let cur = app::req("GET", "/api/me/notify-prefs", None).await.unwrap_or(json!({"email": {}}));
                    let mut e = cur["email"].clone();
                    if !e.is_object() {
                        e = json!({});
                    }
                    e[k] = Value::Bool(on);
                    if let Err(err) = app::req("PUT", "/api/me/notify-prefs", Some(json!({"email": e}))).await {
                        err.show();
                    }
                });
            });
            gn.add(&r);
        }
        page.add(&gn);

        // ---- 内置浏览器（docs/browser.md 1）：开关存设备本地，改了报给服务器 ----
        let gw = adw::PreferencesGroup::new();
        gw.set_title("内置浏览器");
        let bsw = adw::SwitchRow::new();
        bsw.set_title("内置浏览器");
        bsw.set_active(!app().cfg.borrow().browser_off);
        bsw.connect_active_notify(|r| {
            let a = app();
            a.cfg.borrow_mut().browser_off = !r.is_active();
            a.save_cfg();
            crate::browser::report();
        });
        gw.add(&bsw);
        let clr = adw::ActionRow::new();
        clr.set_title("清除内置浏览器数据");
        clr.set_subtitle("Cookie、缓存与网站登录状态");
        let cb = gtk::Button::with_label("清除");
        cb.set_valign(gtk::Align::Center);
        cb.add_css_class("destructive-action");
        cb.connect_clicked(|_| {
            let d = adw::AlertDialog::new(Some("清除内置浏览器数据？"), Some("内置浏览器里登录过的网站都需要重新登录。"));
            d.add_responses(&[("cancel", "取消"), ("clear", "清除")]);
            d.set_response_appearance("clear", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            d.connect_response(None, |_, r| {
                if r == "clear" {
                    crate::browser::clear_data(|ok| toast(if ok { "已清除" } else { "清除失败" }));
                }
            });
            d.present(Some(&app().win));
        });
        clr.add_suffix(&cb);
        gw.add(&clr);
        let sites = adw::ExpanderRow::new();
        sites.set_title("已允许的网站");
        let list = app().cfg.borrow().browser_sites.clone();
        sites.set_subtitle(&if list.is_empty() { "没有".to_string() } else { format!("{} 个", list.len()) });
        sites.set_enable_expansion(!list.is_empty());
        for site in list {
            let r = adw::ActionRow::new();
            r.set_title(&mcp::glib_escape(&site));
            let del = icons::button("trash", "删除");
            let (rr, ex) = (r.clone(), sites.clone());
            del.connect_clicked(move |_| {
                let a = app();
                let left = {
                    let mut c = a.cfg.borrow_mut();
                    c.browser_sites.retain(|x| x != &site);
                    c.browser_sites.len()
                };
                a.save_cfg();
                ex.remove(&rr);
                ex.set_subtitle(&if left == 0 { "没有".to_string() } else { format!("{left} 个") });
                if left == 0 {
                    ex.set_enable_expansion(false);
                }
            });
            r.add_suffix(&del);
            sites.add_row(&r);
        }
        gw.add(&sites);
        page.add(&gw);

        // ---- 定位（docs/location.md 1）：开关存设备本地，改了报给服务器 ----
        let gl = adw::PreferencesGroup::new();
        gl.set_title("位置");
        let lsw = adw::SwitchRow::new();
        lsw.set_title("允许 AI 获取位置");
        lsw.set_active(!app().cfg.borrow().location_off);
        lsw.connect_active_notify(|r| {
            let a = app();
            a.cfg.borrow_mut().location_off = !r.is_active();
            a.save_cfg();
            crate::location::report();
        });
        gl.add(&lsw);
        page.add(&gl);

        // ---- 已保存的网站密码（docs/worker-browser.md 3.5）：worker 浏览器填登录信息时保存的账号 ----
        let gc = adw::PreferencesGroup::new();
        gc.set_title("已保存的网站密码");
        let list = creds.as_array().cloned().unwrap_or_default();
        if list.is_empty() {
            let r = adw::ActionRow::new();
            r.set_title("还没有");
            gc.add(&r);
        }
        for c in list {
            let r = adw::ActionRow::new();
            r.set_title(&mcp::glib_escape(&s(&c, "origin")));
            let used = util::fmt_time(i(&c, "last_used_at"));
            let sub = if used.is_empty() { s(&c, "username") } else { format!("{} · 上次使用 {used}", s(&c, "username")) };
            r.set_subtitle(&mcp::glib_escape(&sub));
            r.add_prefix(&LIcon::new("lock", 20));
            let del = icons::button("trash", "删除");
            let (id, what, sp) = (s(&c, "id"), format!("{} · {}", s(&c, "origin"), s(&c, "username")), self.clone());
            del.connect_clicked(move |_| {
                let d = adw::AlertDialog::new(Some("删除这个密码？"), Some(what.as_str()));
                d.add_responses(&[("cancel", "取消"), ("del", "删除")]);
                d.set_response_appearance("del", adw::ResponseAppearance::Destructive);
                d.set_close_response("cancel");
                let (id, sp) = (id.clone(), sp.clone());
                d.connect_response(None, move |_, rsp| {
                    if rsp == "del" {
                        let sp = sp.clone();
                        call("DELETE", format!("/api/me/credentials/{}", crate::net::encode_query(&id)), None, move |_| sp.reload());
                    }
                });
                d.present(Some(&app().win));
            });
            r.add_suffix(&del);
            gc.add(&r);
        }
        page.add(&gc);

        // ---- 外观 ----
        let ga = adw::PreferencesGroup::new();
        ga.set_title("外观");
        let theme = adw::ComboRow::new();
        theme.set_title("主题");
        theme.set_model(Some(&gtk::StringList::new(&["跟随系统", "浅色", "深色"])));
        theme.set_selected(match app().cfg.borrow().theme.as_str() {
            "light" => 1,
            "dark" => 2,
            _ => 0,
        });
        theme.connect_selected_notify(|c| {
            let a = app();
            a.cfg.borrow_mut().theme = ["system", "light", "dark"][c.selected().min(2) as usize].into();
            a.save_cfg();
            a.apply_theme();
        });
        ga.add(&theme);
        let sk = adw::ComboRow::new();
        sk.set_title("发送快捷键");
        sk.set_model(Some(&gtk::StringList::new(&["Enter 发送，Shift+Enter 换行", "Ctrl+Enter 发送，Enter 换行"])));
        sk.set_selected(if app().cfg.borrow().send_key == "ctrl" { 1 } else { 0 });
        sk.connect_selected_notify(|c| {
            let a = app();
            a.cfg.borrow_mut().send_key = if c.selected() == 1 { "ctrl".into() } else { "enter".into() };
            a.save_cfg();
        });
        ga.add(&sk);
        page.add(&ga);

        // ---- 关于：柠檬宝宝 + 应用名与版本 ----
        let gh = adw::PreferencesGroup::new();
        let hero = gtk::Box::new(gtk::Orientation::Horizontal, 14);
        hero.add_css_class("about-hero");
        hero.append(&crate::mascot::image(56));
        let hv = gtk::Box::new(gtk::Orientation::Vertical, 2);
        hv.set_valign(gtk::Align::Center);
        hv.append(&util::label("Limon", &["title-3"]));
        let ver = util::label(&format!("版本 {}", limon_client::core_version()), &["dim-label"]);
        ver.set_selectable(true);
        ver.set_can_focus(false);
        hv.append(&ver);
        hero.append(&hv);
        gh.add(&hero);
        page.add(&gh);

        let gb = adw::PreferencesGroup::new();
        gb.set_title("关于");
        let addr = app::client().map(|c| c.server_address()).unwrap_or_default();
        let ar = prop_row("服务器地址", &addr);
        let cp = icons::button("copy", "复制");
        cp.connect_clicked(move |_| {
            util::copy_text(&addr);
            toast("已复制");
        });
        ar.add_suffix(&cp);
        gb.add(&ar);
        gb.add(&prop_row("服务器版本", &s(info, "version")));
        let up = adw::ActionRow::new();
        up.set_title("检查更新");
        up.set_activatable(true);
        up.add_suffix(&LIcon::new("refresh", 16));
        up.connect_activated(|_| crate::update::check(true));
        gb.add(&up);
        let lic = adw::ActionRow::new();
        lic.set_title("开源许可");
        lic.set_activatable(true);
        lic.add_suffix(&LIcon::new("chevronRight", 16));
        lic.connect_activated(|_| licenses());
        gb.add(&lic);
        page.add(&gb);

        let gl = adw::PreferencesGroup::new();
        let out = gtk::Button::new();
        out.set_child(Some(&icons::label_box("logOut", "退出登录", 16)));
        out.add_css_class("destructive-action");
        out.add_css_class("pill");
        out.set_halign(gtk::Align::Center);
        out.connect_clicked(|_| {
            let d = adw::AlertDialog::new(Some("退出登录？"), None);
            d.add_responses(&[("cancel", "取消"), ("out", "退出登录")]);
            d.set_response_appearance("out", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            d.connect_response(None, |_, r| {
                if r == "out" {
                    app().logout();
                }
            });
            d.present(Some(&app().win));
        });
        gl.add(&out);
        page.add(&gl);

        self.bin.set_child(Some(&page));
    }
}

fn change_password_dialog() {
    let d = adw::AlertDialog::new(Some("修改密码"), Some("修改后其他设备需要重新登录。"));
    let bx = gtk::Box::new(gtk::Orientation::Vertical, 8);
    let old = gtk::PasswordEntry::new();
    old.set_placeholder_text(Some("当前密码"));
    old.set_show_peek_icon(true);
    let n1 = gtk::PasswordEntry::new();
    n1.set_placeholder_text(Some("新密码（至少 10 位）"));
    n1.set_show_peek_icon(true);
    let n2 = gtk::PasswordEntry::new();
    n2.set_placeholder_text(Some("再输一次"));
    n2.set_show_peek_icon(true);
    bx.append(&old);
    bx.append(&n1);
    bx.append(&n2);
    d.set_extra_child(Some(&bx));
    d.add_responses(&[("cancel", "取消"), ("ok", "修改")]);
    d.set_response_appearance("ok", adw::ResponseAppearance::Suggested);
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r != "ok" {
            return;
        }
        let (o, a, b2) = (old.text().to_string(), n1.text().to_string(), n2.text().to_string());
        if a.chars().count() < 10 {
            toast("新密码至少 10 位");
            return;
        }
        if a != b2 {
            toast("两次输入的新密码不一致");
            return;
        }
        app::spawn(async move {
            match app::req("POST", "/api/me/password", Some(json!({"old_password": o, "new_password": a}))).await {
                Ok(_) => {
                    // 改密码会注销全部令牌：用新密码重新登录一次
                    toast("密码已修改，请重新登录");
                    app().signed_out(None);
                }
                Err(e) => e.show(),
            }
        });
    });
    d.present(Some(&app().win));
}

fn qr_texture(data: &str) -> Option<gtk::gdk::Texture> {
    let code = qrcode::QrCode::new(data.as_bytes()).ok()?;
    let w = code.width();
    let scale = 6usize;
    let border = 4usize;
    let size = (w + border * 2) * scale;
    let mut px = vec![255u8; size * size * 4];
    let colors = code.to_colors();
    for y in 0..w {
        for x in 0..w {
            if colors[y * w + x] == qrcode::Color::Dark {
                for dy in 0..scale {
                    for dx in 0..scale {
                        let i = (((y + border) * scale + dy) * size + (x + border) * scale + dx) * 4;
                        px[i] = 0;
                        px[i + 1] = 0;
                        px[i + 2] = 0;
                    }
                }
            }
        }
    }
    let bytes = gtk::glib::Bytes::from_owned(px);
    Some(gtk::gdk::MemoryTexture::new(size as i32, size as i32, gtk::gdk::MemoryFormat::R8g8b8a8, &bytes, size * 4).upcast())
}

/// 启用两步验证：二维码与密钥 → 输入验证码 → 恢复码（要求确认已保存）。
fn enable_totp(sp: Rc<SettingsPage>) {
    app::spawn(async move {
        let r = match app::req("POST", "/api/me/totp/setup", None).await {
            Ok(v) => v,
            Err(e) => {
                e.show();
                return;
            }
        };
        let d = adw::AlertDialog::new(Some("启用两步验证"), Some("用验证器 App 扫码（或手动输入密钥），再输入它显示的 6 位验证码。"));
        let bx = gtk::Box::new(gtk::Orientation::Vertical, 10);
        if let Some(t) = qr_texture(&s(&r, "otpauth_url")) {
            let pic = gtk::Picture::for_paintable(&t);
            pic.set_size_request(200, 200);
            pic.set_halign(gtk::Align::Center);
            pic.add_css_class("qr");
            bx.append(&pic);
        }
        let secret = s(&r, "secret");
        let sl = gtk::Label::new(Some(&secret));
        sl.set_selectable(true);
        sl.add_css_class("monospace");
        sl.set_wrap(true);
        bx.append(&sl);
        let code = gtk::Entry::new();
        code.set_placeholder_text(Some("6 位验证码"));
        code.set_max_length(6);
        code.set_input_purpose(gtk::InputPurpose::Digits);
        gtk::prelude::EditableExt::set_alignment(&code, 0.5);
        bx.append(&code);
        d.set_extra_child(Some(&bx));
        d.add_responses(&[("cancel", "取消"), ("ok", "启用")]);
        d.set_response_appearance("ok", adw::ResponseAppearance::Suggested);
        d.set_close_response("cancel");
        d.connect_response(None, move |_, rsp| {
            if rsp != "ok" {
                return;
            }
            let c = code.text().trim().to_string();
            let sp = sp.clone();
            app::spawn(async move {
                match app::req("POST", "/api/me/totp/enable", Some(json!({"code": c}))).await {
                    Ok(v) => {
                        show_recovery_codes(&util::strs(&v, "recovery_codes"));
                        sp.reload();
                    }
                    Err(e) => e.show(),
                }
            });
        });
        d.present(Some(&app().win));
    });
}

fn show_recovery_codes(codes: &[String]) {
    let d = adw::AlertDialog::new(Some("保存恢复码"), Some("手机丢了时用恢复码登录，每个只能用一次。请抄下或保存到安全的地方。"));
    let text = codes.join("\n");
    let l = gtk::Label::new(Some(&text));
    l.set_selectable(true);
    l.add_css_class("monospace");
    l.add_css_class("card");
    l.set_margin_top(6);
    let bx = gtk::Box::new(gtk::Orientation::Vertical, 8);
    bx.append(&l);
    let cp = gtk::Button::new();
    cp.set_child(Some(&icons::label_box("copy", "复制", 14)));
    cp.add_css_class("flat");
    cp.set_halign(gtk::Align::Center);
    let t2 = text.clone();
    cp.connect_clicked(move |_| {
        util::copy_text(&t2);
        toast("已复制");
    });
    bx.append(&cp);
    let ck = gtk::CheckButton::with_label("我已保存");
    bx.append(&ck);
    d.set_extra_child(Some(&bx));
    d.add_responses(&[("ok", "完成")]);
    d.set_response_enabled("ok", false);
    d.set_can_close(false);
    let dd = d.clone();
    ck.connect_toggled(move |c| {
        dd.set_response_enabled("ok", c.is_active());
        dd.set_can_close(c.is_active());
    });
    d.present(Some(&app().win));
}

fn disable_totp(sp: Rc<SettingsPage>) {
    let d = adw::AlertDialog::new(Some("停用两步验证？"), Some("需要输入密码和当前的验证码。"));
    let bx = gtk::Box::new(gtk::Orientation::Vertical, 8);
    let pw = gtk::PasswordEntry::new();
    pw.set_placeholder_text(Some("密码"));
    pw.set_show_peek_icon(true);
    let code = gtk::Entry::new();
    code.set_placeholder_text(Some("6 位验证码"));
    code.set_max_length(6);
    bx.append(&pw);
    bx.append(&code);
    d.set_extra_child(Some(&bx));
    d.add_responses(&[("cancel", "取消"), ("ok", "停用")]);
    d.set_response_appearance("ok", adw::ResponseAppearance::Destructive);
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r != "ok" {
            return;
        }
        let sp = sp.clone();
        call("POST", "/api/me/totp/disable", Some(json!({"password": pw.text().to_string(), "code": code.text().trim()})), move |_| {
            toast("已停用两步验证");
            sp.reload();
        });
    });
    d.present(Some(&app().win));
}

fn licenses() {
    let d = adw::AlertDialog::new(Some("开源许可"), None);
    let text = "Limon 以 MIT 许可发布。\n\n使用的开源组件：GTK 4、libadwaita、WebKitGTK（LGPL）；gtk-rs、tokio、rustls、reqwest、serde、oo7、croner、qrcode（MIT / Apache-2.0）；对话渲染器使用 markdown-it、DOMPurify、highlight.js、KaTeX、Mermaid（MIT / Apache-2.0 / BSD）；图标形状来自 Lucide（ISC）。";
    let l = gtk::Label::new(Some(text));
    l.set_wrap(true);
    l.set_xalign(0.0);
    l.set_max_width_chars(48);
    d.set_extra_child(Some(&l));
    d.add_responses(&[("ok", "好")]);
    d.present(Some(&app().win));
}
