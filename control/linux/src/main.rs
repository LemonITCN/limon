//! Limon（control）Linux 客户端入口。

mod app;
mod browser;
mod chat;
mod fsbrowser;
mod icons;
mod location;
mod login;
mod mascot;
mod mcp;
mod net;
mod notifs;
mod personal;
mod settings;
mod shell;
mod tasks;
mod update;
mod util;
mod viewer;
mod web;
mod workers;

use adw::prelude::*;
use gtk::{gdk, gio, glib};

const CSS: &str = include_str!("style.css");

fn main() -> glib::ExitCode {
    // 容器 / 远程桌面等没有 GPU 的环境里 WebKit 的 DMA-BUF 渲染会白屏，这里留给环境变量控制
    let gapp = adw::Application::builder().application_id(app::APP_ID).flags(gio::ApplicationFlags::HANDLES_OPEN).build();
    gapp.connect_startup(|_| {
        let p = gtk::CssProvider::new();
        p.load_from_string(CSS);
        if let Some(d) = gdk::Display::default() {
            gtk::style_context_add_provider_for_display(&d, &p, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
            // 开发时（没装到系统）也能找到应用图标
            let theme = gtk::IconTheme::for_display(&d);
            if let Ok(exe) = std::env::current_exe() {
                if let Some(dir) = exe.parent() {
                    theme.add_search_path(dir.join("../share/icons"));
                }
            }
        }
        gtk::Window::set_default_icon_name(app::APP_ID);
    });
    gapp.connect_activate(|g| {
        if let Some(w) = g.active_window() {
            w.present();
            return;
        }
        let a = app::App::new(g);
        install_actions(g);
        a.win.present();
        a.start();
    });
    gapp.connect_open(|g, _, _| g.activate());
    gapp.run()
}

fn install_actions(g: &adw::Application) {
    let new = gio::SimpleAction::new("new-session", None);
    new.connect_activate(|_, _| {
        if let Some(m) = app::app().main.get() {
            if app::app().root.visible_child_name().as_deref() == Some("main") {
                m.new_session();
            }
        }
    });
    g.add_action(&new);
    g.set_accels_for_action("app.new-session", &["<Control>n"]);
    let set = gio::SimpleAction::new("settings", None);
    set.connect_activate(|_, _| {
        if let Some(m) = app::app().main.get() {
            if app::app().root.visible_child_name().as_deref() == Some("main") {
                m.show_page("settings");
            }
        }
    });
    g.add_action(&set);
    g.set_accels_for_action("app.settings", &["<Control>comma"]);
    // 点系统通知打开对应会话
    let open = gio::SimpleAction::new("open-session", Some(glib::VariantTy::STRING));
    open.connect_activate(|_, v| {
        let a = app::app();
        a.win.present();
        if let (Some(sid), Some(m)) = (v.and_then(|v| v.get::<String>()), a.main.get()) {
            if a.root.visible_child_name().as_deref() == Some("main") {
                m.open_session(&sid);
            }
        }
    });
    g.add_action(&open);
    let quit = gio::SimpleAction::new("quit", None);
    let gg = g.clone();
    quit.connect_activate(move |_, _| gg.quit());
    g.add_action(&quit);
    g.set_accels_for_action("app.quit", &["<Control>q"]);
}
