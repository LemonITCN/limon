//! Limon Server 有头版（Linux）：托盘 + 小窗口（docs/client-dev.md）。
//! 前台运行：界面启动子进程 `limon-server --data-dir <用户目录> --port <端口> [--public-host <地址>] run` 并显示它的输出，
//! 关窗口时留在托盘后台运行；读数据目录里的 run-info.json 显示客户端地址与初始化网址。
//! 系统服务：`pkexec limon-server install-service / uninstall-service / start-service / stop-service / status`。

#[path = "../../../control/linux/src/icons.rs"]
#[allow(dead_code)]
mod icons;
mod tray;

use adw::prelude::*;
use gtk::{gio, glib};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::io::{BufRead, BufReader};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::rc::Rc;
use tray::{Item, Tray, TrayMsg, TrayState};

const APP_ID: &str = "cn.lemonit.LimonServer";
const UNIT: &str = "/etc/systemd/system/limon-server.service";
const MAX_LOG_LINES: i32 = 2000;

fn s(v: &Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string()
}

fn esc(t: &str) -> String {
    glib::markup_escape_text(t).to_string()
}

fn cli_path() -> PathBuf {
    if let Some(p) = std::env::var_os("LIMON_SERVER_BIN") {
        return PathBuf::from(p);
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            for c in [d.join("limon-server"), d.join("../lib/limon-server/limon-server")] {
                if c.exists() {
                    return c.canonicalize().unwrap_or(c);
                }
            }
        }
    }
    // pkexec 要绝对路径
    for d in std::env::var("PATH").unwrap_or_default().split(':') {
        let p = PathBuf::from(d).join("limon-server");
        if p.exists() {
            return p;
        }
    }
    PathBuf::from("/usr/bin/limon-server")
}

fn config_path() -> PathBuf {
    glib::user_config_dir().join("limon-server-gui").join("settings.json")
}

fn default_data_dir() -> PathBuf {
    glib::user_data_dir().join("limon-server")
}

fn load_settings() -> Value {
    std::fs::read(config_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or(json!({}))
}

fn save_settings(v: &Value) {
    let p = config_path();
    let _ = std::fs::create_dir_all(p.parent().unwrap());
    let _ = std::fs::write(p, serde_json::to_vec_pretty(v).unwrap_or_default());
}

struct Out {
    ok: bool,
    text: String,
}

async fn run(prog: PathBuf, args: Vec<String>, pkexec: bool) -> Out {
    gio::spawn_blocking(move || {
        let mut c = if pkexec {
            let mut c = Command::new("pkexec");
            c.arg(&prog);
            c
        } else {
            Command::new(&prog)
        };
        match c.args(&args).stdin(Stdio::null()).output() {
            Ok(o) => {
                let mut t = String::from_utf8_lossy(&o.stdout).to_string();
                let e = String::from_utf8_lossy(&o.stderr).to_string();
                if !e.trim().is_empty() {
                    if !t.is_empty() {
                        t.push('\n');
                    }
                    t.push_str(e.trim());
                }
                // pkexec：126 = 取消授权，127 = 没通过认证
                let code = o.status.code().unwrap_or(1);
                if pkexec && (code == 126 || code == 127) && t.trim().is_empty() {
                    t = "已取消授权".into();
                }
                Out { ok: o.status.success(), text: t.trim().trim_start_matches("错误：").to_string() }
            }
            Err(e) => Out { ok: false, text: format!("无法运行 {}：{e}", if pkexec { "pkexec".to_string() } else { prog.display().to_string() }) },
        }
    })
    .await
    .unwrap_or(Out { ok: false, text: "执行失败".into() })
}

fn systemctl(args: &[&str]) -> String {
    Command::new("systemctl").args(args).output().map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).unwrap_or_default()
}

enum ChildMsg {
    Line(String),
}

struct Ui {
    app: adw::Application,
    win: adw::ApplicationWindow,
    toasts: adw::ToastOverlay,
    state: adw::ActionRow,
    state_dot: gtk::Box,
    start_btn: gtk::Button,
    addr: adw::ActionRow,
    setup: adw::ActionRow,
    admin_btn: gtk::Button,
    port: adw::SpinRow,
    host: adw::EntryRow,
    svc: adw::ActionRow,
    svc_install: gtk::Button,
    svc_uninstall: gtk::Button,
    svc_start: gtk::Button,
    svc_stop: gtk::Button,
    svc_info: gtk::Button,
    log: gtk::TextView,
    log_sc: gtk::ScrolledWindow,
    child: RefCell<Option<Child>>,
    started_at: Cell<i64>,
    info: RefCell<Value>,
    svc_addr: RefCell<String>,
    tray: RefCell<Option<Tray>>,
    tray_host: Cell<bool>,
    notified_bg: Cell<bool>,
    quitting: Cell<bool>,
}

fn dot(c: &str) -> gtk::Box {
    let d = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    d.add_css_class("dot");
    d.add_css_class(c);
    d.set_valign(gtk::Align::Center);
    d
}

const CSS: &str = "
@define-color accent_bg_color #FFE73C; @define-color accent_fg_color #1F2328; @define-color accent_color #C9A800; @define-color destructive_bg_color #E5484D;
.dot { min-width: 9px; min-height: 9px; border-radius: 999px; }
.dot.ok { background: #5AD94C; } .dot.err { background: #E5484D; } .dot.warn { background: #F5A524; } .dot.off { background: alpha(currentColor, 0.3); }
.log { font-family: monospace; font-size: 12px; }
";

fn main() -> glib::ExitCode {
    let background = std::env::args().any(|a| a == "--background");
    let gapp = adw::Application::builder().application_id(APP_ID).build();
    gapp.connect_startup(|_| {
        let p = gtk::CssProvider::new();
        p.load_from_string(CSS);
        if let Some(d) = gtk::gdk::Display::default() {
            gtk::style_context_add_provider_for_display(&d, &p, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
        }
        gtk::Window::set_default_icon_name(APP_ID);
    });
    let ui_cell: Rc<RefCell<Option<Rc<Ui>>>> = Rc::default();
    gapp.connect_activate(move |g| {
        if let Some(ui) = ui_cell.borrow().clone() {
            ui.win.present();
            return;
        }
        let ui = Ui::new(g);
        ui_cell.replace(Some(ui.clone()));
        if background {
            // 登录时自启：直接在后台把服务器跑起来
            ui.start();
        } else {
            ui.win.present();
        }
    });
    gapp.run_with_args(&std::env::args().take(1).collect::<Vec<_>>())
}

fn button(label: &str) -> gtk::Button {
    let b = gtk::Button::with_label(label);
    b.set_valign(gtk::Align::Center);
    b
}

impl Ui {
    fn new(g: &adw::Application) -> Rc<Ui> {
        std::mem::forget(g.hold());
        let win = adw::ApplicationWindow::builder().application(g).title("Limon Server").default_width(560).default_height(760).build();
        let toasts = adw::ToastOverlay::new();
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        tv.add_top_bar(&hb);
        let page = adw::PreferencesPage::new();
        let st = load_settings();

        let g1 = adw::PreferencesGroup::new();
        g1.set_title("在这台电脑上运行");
        let state = adw::ActionRow::new();
        state.set_title("状态");
        let state_dot = dot("off");
        state.add_prefix(&state_dot);
        let start_btn = button("启动");
        start_btn.add_css_class("suggested-action");
        state.add_suffix(&start_btn);
        g1.add(&state);
        let addr = adw::ActionRow::new();
        addr.set_title("客户端填写的服务器地址");
        addr.set_subtitle_selectable(true);
        let copy = icons::button("copy", "复制");
        addr.add_suffix(&copy);
        g1.add(&addr);
        let setup = adw::ActionRow::new();
        setup.set_title("还没有管理员：打开初始化网址完成设置");
        setup.set_subtitle_selectable(true);
        let copy2 = icons::button("copy", "复制");
        let open2 = icons::button("external", "打开");
        setup.add_suffix(&copy2);
        setup.add_suffix(&open2);
        setup.set_visible(false);
        g1.add(&setup);
        let admin_btn = gtk::Button::new();
        admin_btn.set_child(Some(&icons::label_box("globe", "打开管理网页", 16)));
        admin_btn.add_css_class("pill");
        admin_btn.set_halign(gtk::Align::Start);
        admin_btn.set_margin_top(10);
        g1.add(&admin_btn);
        page.add(&g1);

        let g2 = adw::PreferencesGroup::new();
        g2.set_title("设置");
        g2.set_description(Some("修改后重新启动生效"));
        let port = adw::SpinRow::with_range(1.0, 65535.0, 1.0);
        port.set_title("端口");
        port.set_value(st["port"].as_f64().unwrap_or(8443.0));
        g2.add(&port);
        let host = adw::EntryRow::new();
        host.set_title("对外地址（域名或 IP，写进客户端地址与证书）");
        host.set_text(&s(&st, "public_host"));
        g2.add(&host);
        let data = adw::ActionRow::new();
        data.set_title("数据目录");
        let dd = st["data_dir"].as_str().map(PathBuf::from).unwrap_or_else(default_data_dir);
        data.set_subtitle(&esc(&dd.display().to_string()));
        let open_dir = icons::button("folder", "打开");
        data.add_suffix(&open_dir);
        g2.add(&data);
        let auto = adw::SwitchRow::new();
        auto.set_title("登录后在后台启动");
        auto.set_active(autostart_file().exists());
        g2.add(&auto);
        page.add(&g2);

        let g3 = adw::PreferencesGroup::new();
        g3.set_title("系统服务");
        g3.set_description(Some("开机自启、出错自动重启，以 root 运行，数据在 /var/lib/limon-server。需要管理员授权。"));
        let svc = adw::ActionRow::new();
        svc.set_title("limon-server.service");
        g3.add(&svc);
        let bx = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        bx.set_margin_top(10);
        let svc_install = button("装成系统服务");
        svc_install.add_css_class("suggested-action");
        let svc_start = button("启动");
        let svc_stop = button("停止");
        let svc_info = button("显示地址");
        let svc_uninstall = button("卸载");
        svc_uninstall.add_css_class("destructive-action");
        for b in [&svc_install, &svc_start, &svc_stop, &svc_info, &svc_uninstall] {
            bx.append(b);
        }
        g3.add(&bx);
        page.add(&g3);

        let g4 = adw::PreferencesGroup::new();
        g4.set_title("输出");
        let log = gtk::TextView::new();
        log.set_editable(false);
        log.set_monospace(true);
        log.add_css_class("log");
        log.set_wrap_mode(gtk::WrapMode::WordChar);
        log.set_left_margin(8);
        log.set_top_margin(8);
        let log_sc = gtk::ScrolledWindow::new();
        log_sc.set_child(Some(&log));
        log_sc.set_min_content_height(200);
        log_sc.add_css_class("card");
        g4.add(&log_sc);
        page.add(&g4);

        tv.set_content(Some(&page));
        toasts.set_child(Some(&tv));
        win.set_content(Some(&toasts));

        let ui = Rc::new(Ui {
            app: g.clone(),
            win,
            toasts,
            state,
            state_dot,
            start_btn,
            addr,
            setup,
            admin_btn,
            port,
            host,
            svc,
            svc_install,
            svc_uninstall,
            svc_start,
            svc_stop,
            svc_info,
            log,
            log_sc,
            child: RefCell::new(None),
            started_at: Cell::new(0),
            info: RefCell::new(Value::Null),
            svc_addr: RefCell::new(String::new()),
            tray: RefCell::new(None),
            tray_host: Cell::new(false),
            notified_bg: Cell::new(false),
            quitting: Cell::new(false),
        });

        let (tx, rx) = async_channel::unbounded::<TrayMsg>();
        let icons_px = tray::png_icons(&[include_bytes!("../../../assets/brand/limon-server-32.png"), include_bytes!("../../../assets/brand/limon-server-64.png")]);
        ui.tray.replace(Tray::start("limon-server", "Limon Server", APP_ID, icons_px, tx));
        let u = ui.clone();
        glib::spawn_future_local(async move {
            while let Ok(m) = rx.recv().await {
                match m {
                    TrayMsg::Host(h) => u.tray_host.set(h),
                    TrayMsg::Cmd(c) => match c.as_str() {
                        "open" => u.win.present(),
                        "start" => u.start(),
                        "stop" => u.stop(),
                        "copy" => u.copy_addr(),
                        "admin" => u.open_admin(),
                        "quit" => u.quit(),
                        _ => {}
                    },
                }
            }
        });

        let u = ui.clone();
        ui.win.connect_close_request(move |w| {
            if u.quitting.get() {
                return glib::Propagation::Proceed;
            }
            // 服务器在跑：关窗口留在后台（托盘里能找回；没有托盘时再次打开应用即可）
            if u.running() {
                w.set_visible(false);
                if !u.notified_bg.replace(true) {
                    let n = gio::Notification::new("Limon Server 仍在后台运行");
                    n.set_body(Some(if u.tray_host.get() { "从托盘图标打开窗口或停止服务器。" } else { "再次打开 Limon Server 可以回到这个窗口。" }));
                    u.app.send_notification(Some("background"), &n);
                }
                return glib::Propagation::Stop;
            }
            u.quit();
            glib::Propagation::Proceed
        });
        let u = ui.clone();
        ui.start_btn.connect_clicked(move |_| if u.running() { u.stop() } else { u.start() });
        let u = ui.clone();
        copy.connect_clicked(move |_| u.copy_addr());
        let u = ui.clone();
        copy2.connect_clicked(move |_| {
            let url = s(&u.info.borrow(), "setup_url");
            copy_text(&url);
            u.toast("已复制");
        });
        let u = ui.clone();
        open2.connect_clicked(move |_| open_uri(&s(&u.info.borrow(), "setup_url")));
        let u = ui.clone();
        ui.admin_btn.connect_clicked(move |_| u.open_admin());
        let u = ui.clone();
        open_dir.connect_clicked(move |_| {
            let d = u.data_dir();
            let _ = std::fs::create_dir_all(&d);
            open_uri(&gio::File::for_path(&d).uri());
        });
        let u = ui.clone();
        ui.port.connect_value_notify(move |_| u.save());
        let u = ui.clone();
        ui.host.connect_changed(move |_| u.save());
        auto.connect_active_notify(|r| set_autostart(r.is_active()));
        let u = ui.clone();
        ui.svc_install.connect_clicked(move |_| {
            let mut a = vec!["install-service".to_string(), "--port".into(), (u.port.value() as u16).to_string()];
            let h = u.host.text().trim().to_string();
            if !h.is_empty() {
                a.push("--public-host".into());
                a.push(h);
            }
            u.pk(a, true);
        });
        let u = ui.clone();
        ui.svc_uninstall.connect_clicked(move |_| {
            let d = adw::AlertDialog::new(Some("卸载系统服务？"), Some("服务会停止并不再开机自启。数据目录 /var/lib/limon-server 保留。"));
            d.add_responses(&[("cancel", "取消"), ("ok", "卸载")]);
            d.set_response_appearance("ok", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            let u2 = u.clone();
            d.connect_response(None, move |_, r| {
                if r == "ok" {
                    u2.pk(vec!["uninstall-service".into()], true);
                }
            });
            d.present(Some(&u.win));
        });
        let u = ui.clone();
        ui.svc_start.connect_clicked(move |_| u.pk(vec!["start-service".into()], true));
        let u = ui.clone();
        ui.svc_stop.connect_clicked(move |_| u.pk(vec!["stop-service".into()], true));
        let u = ui.clone();
        ui.svc_info.connect_clicked(move |_| u.pk(vec!["status".into()], true));

        ui.refresh();
        let w = Rc::downgrade(&ui);
        glib::timeout_add_seconds_local(2, move || {
            let Some(u) = w.upgrade() else { return glib::ControlFlow::Break };
            u.refresh();
            glib::ControlFlow::Continue
        });
        // 版本
        let u = ui.clone();
        glib::spawn_future_local(async move {
            let o = run(cli_path(), vec!["version".into()], false).await;
            if o.ok {
                u.win.set_title(Some(&format!("Limon Server {}", o.text.trim_start_matches("limon-server").trim())));
            }
        });
        ui
    }

    fn toast(&self, m: &str) {
        let t = adw::Toast::new(m);
        t.set_timeout(4);
        self.toasts.add_toast(t);
    }

    fn data_dir(&self) -> PathBuf {
        load_settings()["data_dir"].as_str().map(PathBuf::from).unwrap_or_else(default_data_dir)
    }

    fn save(&self) {
        let mut v = load_settings();
        v["port"] = json!(self.port.value() as u16);
        v["public_host"] = json!(self.host.text().trim());
        save_settings(&v);
    }

    fn running(&self) -> bool {
        self.child.borrow().is_some()
    }

    fn append_log(&self, line: &str) {
        let b = self.log.buffer();
        let mut end = b.end_iter();
        b.insert(&mut end, line);
        b.insert(&mut end, "\n");
        if b.line_count() > MAX_LOG_LINES {
            let mut s0 = b.start_iter();
            let mut e0 = b.iter_at_line(b.line_count() - MAX_LOG_LINES).unwrap_or(b.start_iter());
            b.delete(&mut s0, &mut e0);
        }
        let a = self.log_sc.vadjustment();
        if a.value() + a.page_size() >= a.upper() - 40.0 {
            let sc = self.log_sc.clone();
            glib::idle_add_local_once(move || {
                let a = sc.vadjustment();
                a.set_value(a.upper());
            });
        }
    }

    fn start(self: &Rc<Self>) {
        if self.running() {
            return;
        }
        let dir = self.data_dir();
        let _ = std::fs::create_dir_all(&dir);
        let mut a = vec!["--data-dir".to_string(), dir.display().to_string(), "--port".into(), (self.port.value() as u16).to_string()];
        let h = self.host.text().trim().to_string();
        if !h.is_empty() {
            a.push("--public-host".into());
            a.push(h);
        }
        a.push("run".into());
        let mut cmd = Command::new(cli_path());
        cmd.args(&a).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).env("NO_COLOR", "1");
        // 界面进程没了（崩溃、被杀）服务器也跟着停
        unsafe {
            cmd.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                self.append_log(&format!("无法启动 {}：{e}", cli_path().display()));
                self.toast("无法启动服务器");
                return;
            }
        };
        self.started_at.set(glib::real_time() / 1000 - 2000);
        self.info.replace(Value::Null);
        self.append_log(&format!("— 启动：limon-server {}", a.join(" ")));
        let (tx, rx) = async_channel::unbounded::<ChildMsg>();
        for r in [child.stdout.take().map(|o| Box::new(o) as Box<dyn std::io::Read + Send>), child.stderr.take().map(|o| Box::new(o) as Box<dyn std::io::Read + Send>)].into_iter().flatten() {
            let tx = tx.clone();
            std::thread::spawn(move || {
                for l in BufReader::new(r).lines().map_while(Result::ok) {
                    let _ = tx.send_blocking(ChildMsg::Line(l));
                }
            });
        }
        let pid = child.id();
        self.child.replace(Some(child));
        let u = self.clone();
        glib::spawn_future_local(async move {
            while let Ok(m) = rx.recv().await {
                match m {
                    ChildMsg::Line(l) => u.append_log(&l),
                }
            }
            // 输出都读完了 = 进程结束
            let code = u.child.borrow_mut().take().and_then(|mut c| c.wait().ok()).and_then(|s| s.code());
            if u.child.borrow().is_none() {
                u.append_log(&format!("— 服务器已停止{}", code.map(|c| format!("（退出码 {c}）")).unwrap_or_default()));
            }
            u.refresh();
            if u.quitting.get() {
                u.app.quit();
            }
        });
        let _ = pid;
        self.refresh();
    }

    fn stop(&self) {
        if let Some(c) = self.child.borrow().as_ref() {
            let pid = c.id() as i32;
            unsafe {
                libc::kill(pid, libc::SIGTERM);
            }
            // 20 秒还没退就强制结束
            glib::timeout_add_seconds_local_once(20, move || unsafe {
                if libc::kill(pid, 0) == 0 {
                    libc::kill(pid, libc::SIGKILL);
                }
            });
        }
    }

    fn quit(&self) {
        self.quitting.set(true);
        if let Some(t) = self.tray.borrow_mut().take() {
            t.shutdown();
        }
        if self.running() {
            self.stop();
            self.win.set_visible(false);
            // 等子进程退出后在读输出的循环里 quit
            let app = self.app.clone();
            glib::timeout_add_seconds_local_once(25, move || app.quit());
        } else {
            self.app.quit();
        }
    }

    fn client_address(&self) -> String {
        if self.running() {
            s(&self.info.borrow(), "address")
        } else {
            self.svc_addr.borrow().clone()
        }
    }

    fn copy_addr(&self) {
        let a = self.client_address();
        if a.is_empty() {
            return;
        }
        copy_text(&a);
        self.toast("已复制客户端地址");
    }

    /// 管理网页：本机用 127.0.0.1，端口取地址里的。
    fn open_admin(&self) {
        let a = self.client_address();
        let port = a.split('#').next().and_then(|h| h.rsplit(':').next()).and_then(|p| p.parse::<u16>().ok()).unwrap_or(self.port.value() as u16);
        open_uri(&format!("https://127.0.0.1:{port}/"));
    }

    fn pk(self: &Rc<Self>, a: Vec<String>, show: bool) {
        let u = self.clone();
        let busy = [&self.svc_install, &self.svc_uninstall, &self.svc_start, &self.svc_stop, &self.svc_info];
        for b in busy {
            b.set_sensitive(false);
        }
        glib::spawn_future_local(async move {
            let o = run(cli_path(), a, true).await;
            for b in [&u.svc_install, &u.svc_uninstall, &u.svc_start, &u.svc_stop, &u.svc_info] {
                b.set_sensitive(true);
            }
            // 从输出里取客户端地址（服务的数据目录只有 root 能读）
            for l in o.text.lines() {
                if let Some(x) = l.split_once("客户端填写的服务器地址：") {
                    u.svc_addr.replace(x.1.trim().to_string());
                }
            }
            if show && !(o.text == "已取消授权") {
                let d = adw::AlertDialog::new(Some(if o.ok { "完成" } else { "没有成功" }), None);
                let l = gtk::Label::new(Some(&o.text));
                l.set_wrap(true);
                l.set_selectable(true);
                l.set_xalign(0.0);
                l.add_css_class("log");
                l.set_max_width_chars(60);
                d.set_extra_child(Some(&l));
                d.add_responses(&[("ok", "好")]);
                d.present(Some(&u.win));
            }
            u.refresh();
        });
    }

    fn refresh(self: &Rc<Self>) {
        let running = self.running();
        // 运行信息
        if running && self.info.borrow().is_null() {
            let p = self.data_dir().join("run-info.json");
            if let Some(v) = std::fs::read(&p).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()) {
                if v["started_at"].as_i64().unwrap_or(0) >= self.started_at.get() {
                    self.info.replace(v);
                }
            }
        }
        let info = self.info.borrow().clone();
        let ready = running && !info.is_null();
        let (text, cls) = if ready {
            ("运行中".to_string(), "ok")
        } else if running {
            ("正在启动…".to_string(), "warn")
        } else {
            ("已停止".to_string(), "off")
        };
        self.state.set_subtitle(&text);
        self.state_dot.set_css_classes(&["dot", cls]);
        self.start_btn.set_label(if running { "停止" } else { "启动" });
        if running {
            self.start_btn.remove_css_class("suggested-action");
        } else {
            self.start_btn.add_css_class("suggested-action");
        }
        self.port.set_sensitive(!running);
        self.host.set_sensitive(!running);
        let addr = self.client_address();
        self.addr.set_subtitle(&esc(if addr.is_empty() { "（启动后显示）" } else { &addr }));
        // 初始化令牌用完即删：文件还在才显示初始化网址
        let need_setup = ready && !s(&info, "setup_url").is_empty() && self.data_dir().join("keys/setup.token").exists();
        self.setup.set_visible(need_setup);
        if need_setup {
            self.setup.set_subtitle(&esc(&s(&info, "setup_url")));
        }
        self.admin_btn.set_sensitive(!addr.is_empty());

        // 系统服务
        let installed = std::path::Path::new(UNIT).exists();
        let active = if installed { systemctl(&["is-active", "limon-server"]) } else { String::new() };
        self.svc.set_subtitle(match (installed, active.as_str()) {
            (false, _) => "未安装",
            (true, "active") => "已安装，运行中",
            (true, "activating") => "已安装，正在启动",
            (true, "failed") => "已安装，启动失败（journalctl -u limon-server 查看原因）",
            _ => "已安装，已停止",
        });
        self.svc_install.set_label(if installed { "修改端口与地址" } else { "装成系统服务" });
        self.svc_uninstall.set_visible(installed);
        self.svc_start.set_visible(installed && active != "active");
        self.svc_stop.set_visible(installed && active == "active");
        self.svc_info.set_visible(installed);

        if let Some(t) = self.tray.borrow().as_ref() {
            let tip = if running { format!("服务器{text}") } else if installed && active == "active" { "系统服务运行中".into() } else { "服务器已停止".into() };
            t.update(TrayState {
                tooltip: tip,
                items: vec![
                    Item::new("打开 Limon Server", "open", true),
                    Item::new(if running { "停止服务器" } else { "启动服务器" }, if running { "stop" } else { "start" }, true),
                    Item::new("复制客户端地址", "copy", !addr.is_empty()),
                    Item::new("打开管理网页", "admin", !addr.is_empty()),
                    Item::sep(),
                    Item::new("退出", "quit", true),
                ],
            });
        }
    }
}

fn copy_text(t: &str) {
    if let Some(d) = gtk::gdk::Display::default() {
        d.clipboard().set_text(t);
    }
}

fn open_uri(u: &str) {
    if u.is_empty() {
        return;
    }
    gtk::UriLauncher::new(u).launch(None::<&gtk::Window>, gio::Cancellable::NONE, |_| {});
}

fn autostart_file() -> PathBuf {
    glib::user_config_dir().join("autostart").join(format!("{APP_ID}.desktop"))
}

fn set_autostart(on: bool) {
    let p = autostart_file();
    if on {
        let exe = std::env::current_exe().map(|e| e.display().to_string()).unwrap_or_else(|_| "limon-server-gui".into());
        let _ = std::fs::create_dir_all(p.parent().unwrap());
        let _ = std::fs::write(&p, format!("[Desktop Entry]\nType=Application\nName=Limon Server\nExec={exe} --background\nIcon={APP_ID}\nX-GNOME-Autostart-enabled=true\nNoDisplay=true\n"));
    } else {
        let _ = std::fs::remove_file(&p);
    }
}
