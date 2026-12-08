//! Limon Worker 有头版（Linux）：托盘 + 小窗口。界面只调用 limon-worker 命令行（docs/client-dev.md）：
//! `status --json`、`join`、`leave`、`install-service`、`uninstall-service`、`restart-service`、
//! `mcp list --json`、`mcp add / rm / enable / disable`、`permission`、`logs`、
//! `browser status / enable / disable / show-window / remove-site / clear-data`。
//! 服务运行时这些命令经本机控制接口生效；服务没运行时命令行直接改本地配置。

/// 线条图标（与 control 共用同一份实现）
#[path = "../../../control/linux/src/icons.rs"]
#[allow(dead_code)]
mod icons;
mod tray;

use adw::prelude::*;
use gtk::{gio, glib};
use serde_json::Value;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use tray::{Item, Tray, TrayMsg, TrayState};

const APP_ID: &str = "cn.lemonit.LimonWorker";

fn s(v: &Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string()
}

fn esc(t: &str) -> String {
    glib::markup_escape_text(t).to_string()
}

/// limon-worker 在哪：同目录优先，其次 PATH。
fn cli_path() -> PathBuf {
    if let Some(p) = std::env::var_os("LIMON_WORKER_BIN") {
        return PathBuf::from(p);
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            for c in [d.join("limon-worker"), d.join("../lib/limon-worker/limon-worker")] {
                if c.exists() {
                    return c;
                }
            }
        }
    }
    PathBuf::from("limon-worker")
}

struct Out {
    ok: bool,
    stdout: String,
    stderr: String,
}

impl Out {
    /// 给人看的结果：成功取标准输出，失败取错误输出（去掉「错误：」前缀）。
    fn message(&self) -> String {
        let t = if self.ok || self.stderr.trim().is_empty() { self.stdout.trim() } else { self.stderr.trim() };
        t.trim_start_matches("错误：").to_string()
    }
}

async fn run(args: Vec<String>) -> Out {
    let cli = cli_path();
    gio::spawn_blocking(move || match std::process::Command::new(&cli).args(&args).stdin(std::process::Stdio::null()).output() {
        Ok(o) => Out { ok: o.status.success(), stdout: String::from_utf8_lossy(&o.stdout).into(), stderr: String::from_utf8_lossy(&o.stderr).into() },
        Err(e) => Out { ok: false, stdout: String::new(), stderr: format!("找不到 limon-worker（{}）：{e}", cli.display()) },
    })
    .await
    .unwrap_or(Out { ok: false, stdout: String::new(), stderr: "执行失败".into() })
}

fn args(a: &[&str]) -> Vec<String> {
    a.iter().map(|x| x.to_string()).collect()
}

struct Ui {
    app: adw::Application,
    win: adw::ApplicationWindow,
    toasts: adw::ToastOverlay,
    conn: adw::ActionRow,
    conn_dot: gtk::Box,
    name: adw::ActionRow,
    server: adw::ActionRow,
    version: adw::ActionRow,
    gui: adw::ActionRow,
    join_group: adw::PreferencesGroup,
    join_code: adw::EntryRow,
    join_name: adw::EntryRow,
    join_btn: gtk::Button,
    svc: adw::ActionRow,
    svc_install: gtk::Button,
    svc_restart: gtk::Button,
    svc_uninstall: gtk::Button,
    perm: adw::ComboRow,
    mcp_group: adw::PreferencesGroup,
    mcp_list: gtk::ListBox,
    br_group: adw::PreferencesGroup,
    br_enabled: adw::SwitchRow,
    br_headed: adw::SwitchRow,
    br_engine: adw::ActionRow,
    br_sites: adw::ExpanderRow,
    br_site_rows: RefCell<Vec<adw::ActionRow>>,
    /// 当前画出的「一直允许的网站」；None 表示还没画过
    br_sites_cur: RefCell<Option<Vec<String>>>,
    leave: adw::ActionRow,
    tray: RefCell<Option<Tray>>,
    tray_host: Cell<bool>,
    status: RefCell<Value>,
    mcp: RefCell<Vec<Value>>,
    syncing: Cell<bool>,
    busy: Cell<bool>,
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
    let first = Rc::new(Cell::new(true));
    let ui_cell: Rc<RefCell<Option<Rc<Ui>>>> = Rc::default();
    gapp.connect_activate(move |g| {
        if let Some(ui) = ui_cell.borrow().clone() {
            ui.win.present();
            return;
        }
        let ui = Ui::new(g);
        ui_cell.replace(Some(ui.clone()));
        if !(first.replace(false) && background) {
            ui.win.present();
        }
    });
    // 只把程序名交给 GApplication（--background 自己处理）
    gapp.run_with_args(&std::env::args().take(1).collect::<Vec<_>>())
}

impl Ui {
    fn new(g: &adw::Application) -> Rc<Ui> {
        let _hold = g.hold();
        std::mem::forget(_hold);
        let win = adw::ApplicationWindow::builder().application(g).title("Limon Worker").default_width(520).default_height(720).build();
        let toasts = adw::ToastOverlay::new();
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        let refresh = icons::button("refresh", "刷新");
        hb.pack_end(&refresh);
        tv.add_top_bar(&hb);
        let page = adw::PreferencesPage::new();

        let g1 = adw::PreferencesGroup::new();
        g1.set_title("状态");
        let conn = adw::ActionRow::new();
        conn.set_title("连接");
        let conn_dot = dot("off");
        conn.add_prefix(&conn_dot);
        g1.add(&conn);
        let name = prop("名字");
        let server = prop("服务器");
        let version = prop("版本");
        let gui = prop("图形会话");
        g1.add(&name);
        g1.add(&server);
        g1.add(&version);
        g1.add(&gui);
        page.add(&g1);

        let join_group = adw::PreferencesGroup::new();
        join_group.set_title("加入服务器");
        join_group.set_description(Some("在 Limon 管理后台「Worker → 添加」生成注册码，粘贴到这里。"));
        let join_code = adw::EntryRow::new();
        join_code.set_title("注册码（limon-join:…）");
        let join_name = adw::EntryRow::new();
        join_name.set_title("这台电脑的名字（可不填，默认主机名）");
        join_group.add(&join_code);
        join_group.add(&join_name);
        let join_btn = gtk::Button::with_label("加入");
        join_btn.add_css_class("suggested-action");
        join_btn.add_css_class("pill");
        join_btn.set_halign(gtk::Align::Start);
        join_btn.set_margin_top(10);
        join_group.add(&join_btn);
        page.add(&join_group);

        let gs = adw::PreferencesGroup::new();
        gs.set_title("后台服务");
        let svc = adw::ActionRow::new();
        svc.set_title("登录后自动运行");
        let bx = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        let svc_install = gtk::Button::with_label("安装");
        svc_install.add_css_class("suggested-action");
        let svc_restart = gtk::Button::with_label("重启");
        let svc_uninstall = gtk::Button::with_label("卸载");
        for b in [&svc_install, &svc_restart, &svc_uninstall] {
            b.set_valign(gtk::Align::Center);
            bx.append(b);
        }
        svc.add_suffix(&bx);
        gs.add(&svc);
        let perm = adw::ComboRow::new();
        perm.set_title("本机允许的最高权限");
        perm.set_subtitle("服务器怎么要求都不会超过这里");
        perm.set_model(Some(&gtk::StringList::new(&["完全信任", "危险操作需确认", "只读"])));
        gs.add(&perm);
        page.add(&gs);

        // 内置浏览器（docs/worker-browser.md）：经 limon-worker browser 子命令读写
        let br_group = adw::PreferencesGroup::new();
        br_group.set_title("浏览器");
        let br_enabled = adw::SwitchRow::new();
        br_enabled.set_title("允许 AI 使用浏览器");
        br_group.add(&br_enabled);
        let br_headed = adw::SwitchRow::new();
        br_headed.set_title("显示浏览器窗口");
        br_group.add(&br_headed);
        let br_engine = prop("内核");
        br_group.add(&br_engine);
        let br_sites = adw::ExpanderRow::new();
        br_sites.set_title("一直允许的网站");
        br_group.add(&br_sites);
        let br_clear = adw::ActionRow::new();
        br_clear.set_title("清除浏览器数据");
        let br_clear_btn = gtk::Button::with_label("清除");
        br_clear_btn.set_valign(gtk::Align::Center);
        br_clear_btn.add_css_class("destructive-action");
        br_clear.add_suffix(&br_clear_btn);
        br_group.add(&br_clear);
        page.add(&br_group);

        let mcp_group = adw::PreferencesGroup::new();
        mcp_group.set_title("本机 MCP 服务器");
        let add = gtk::Button::with_label("添加");
        add.add_css_class("flat");
        mcp_group.set_header_suffix(Some(&add));
        let mcp_list = gtk::ListBox::new();
        mcp_list.add_css_class("boxed-list");
        mcp_list.set_selection_mode(gtk::SelectionMode::None);
        mcp_group.add(&mcp_list);
        page.add(&mcp_group);

        let go = adw::PreferencesGroup::new();
        go.set_title("其他");
        let logs = adw::ActionRow::new();
        logs.set_title("查看日志");
        logs.set_activatable(true);
        go.add(&logs);
        let auto = adw::SwitchRow::new();
        auto.set_title("登录时在托盘显示");
        auto.set_active(autostart_file().exists());
        go.add(&auto);
        let leave = adw::ActionRow::new();
        leave.set_title("退出服务器");
        leave.set_subtitle("清除这台电脑的凭据，服务器上不再能用它");
        leave.add_css_class("error");
        leave.set_activatable(true);
        go.add(&leave);
        page.add(&go);

        tv.set_content(Some(&page));
        toasts.set_child(Some(&tv));
        win.set_content(Some(&toasts));

        let ui = Rc::new(Ui {
            app: g.clone(),
            win,
            toasts,
            conn,
            conn_dot,
            name,
            server,
            version,
            gui,
            join_group,
            join_code,
            join_name,
            join_btn,
            svc,
            svc_install,
            svc_restart,
            svc_uninstall,
            perm,
            mcp_group,
            mcp_list,
            br_group,
            br_enabled,
            br_headed,
            br_engine,
            br_sites,
            br_site_rows: RefCell::new(vec![]),
            br_sites_cur: RefCell::new(None),
            leave,
            tray: RefCell::new(None),
            tray_host: Cell::new(false),
            status: RefCell::new(Value::Null),
            // 占位：保证第一次刷新时画出列表（含「还没有」）
            mcp: RefCell::new(vec![Value::Null]),
            syncing: Cell::new(false),
            busy: Cell::new(false),
        });

        // 托盘
        let (tx, rx) = async_channel::unbounded::<TrayMsg>();
        let icons = tray::png_icons(&[include_bytes!("../../../assets/brand/limon-worker-32.png"), include_bytes!("../../../assets/brand/limon-worker-64.png")]);
        ui.tray.replace(Tray::start("limon-worker", "Limon Worker", APP_ID, icons, tx));
        let u = ui.clone();
        glib::spawn_future_local(async move {
            while let Ok(m) = rx.recv().await {
                match m {
                    TrayMsg::Host(h) => u.tray_host.set(h),
                    TrayMsg::Cmd(c) => match c.as_str() {
                        "open" => u.win.present(),
                        "restart" => u.cli(args(&["restart-service"]), "已重启服务"),
                        "quit" => u.quit(),
                        _ => {}
                    },
                }
            }
        });

        // 关窗口：有托盘就留在托盘
        let u = ui.clone();
        ui.win.connect_close_request(move |w| {
            if u.tray.borrow().is_some() && u.tray_host.get() {
                w.set_visible(false);
                glib::Propagation::Stop
            } else {
                u.quit();
                glib::Propagation::Proceed
            }
        });

        let u = ui.clone();
        refresh.connect_clicked(move |_| u.refresh());
        let u = ui.clone();
        ui.join_btn.connect_clicked(move |_| u.join());
        let u = ui.clone();
        ui.svc_install.connect_clicked(move |_| u.cli(args(&["install-service"]), "已装成登录后自动运行"));
        let u = ui.clone();
        ui.svc_restart.connect_clicked(move |_| u.cli(args(&["restart-service"]), "已重启服务"));
        let u = ui.clone();
        ui.svc_uninstall.connect_clicked(move |_| u.cli(args(&["uninstall-service"]), "已卸载服务"));
        let u = ui.clone();
        ui.perm.connect_selected_notify(move |c| {
            if u.syncing.get() {
                return;
            }
            let p = ["full", "confirm", "readonly"][c.selected().min(2) as usize];
            u.cli(args(&["permission", p]), "");
        });
        let u = ui.clone();
        ui.br_enabled.connect_active_notify(move |r| {
            if u.syncing.get() {
                return;
            }
            u.cli(args(&["browser", if r.is_active() { "enable" } else { "disable" }]), "");
        });
        let u = ui.clone();
        ui.br_headed.connect_active_notify(move |r| {
            if u.syncing.get() {
                return;
            }
            u.cli(args(&["browser", "show-window", if r.is_active() { "on" } else { "off" }]), "");
        });
        let u = ui.clone();
        br_clear_btn.connect_clicked(move |_| {
            let d = adw::AlertDialog::new(Some("清除浏览器数据？"), Some("会清掉浏览器里的登录状态。"));
            d.add_responses(&[("cancel", "取消"), ("clear", "清除")]);
            d.set_response_appearance("clear", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            let u2 = u.clone();
            d.connect_response(None, move |_, r| {
                if r == "clear" {
                    u2.cli(args(&["browser", "clear-data"]), "已清除浏览器数据");
                }
            });
            d.present(Some(&u.win));
        });
        let u = ui.clone();
        add.connect_clicked(move |_| u.edit_mcp(None));
        let u = ui.clone();
        logs.connect_activated(move |_| u.show_logs());
        auto.connect_active_notify(|r| set_autostart(r.is_active()));
        let u = ui.clone();
        ui.leave.connect_activated(move |_| {
            let d = adw::AlertDialog::new(Some("退出服务器？"), Some("这台电脑的凭据会被清除，要再用需要新的注册码。"));
            d.add_responses(&[("cancel", "取消"), ("leave", "退出")]);
            d.set_response_appearance("leave", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            let u2 = u.clone();
            d.connect_response(None, move |_, r| {
                if r == "leave" {
                    u2.cli(args(&["leave"]), "已退出服务器");
                }
            });
            d.present(Some(&u.win));
        });

        ui.refresh();
        // 窗口开着时 3 秒刷新一次，否则 15 秒（更新托盘）
        let w = Rc::downgrade(&ui);
        let tick = Rc::new(Cell::new(0u32));
        glib::timeout_add_seconds_local(3, move || {
            let Some(u) = w.upgrade() else { return glib::ControlFlow::Break };
            let n = tick.get() + 1;
            tick.set(n);
            if u.win.is_visible() || n.is_multiple_of(5) {
                u.refresh();
            }
            glib::ControlFlow::Continue
        });
        ui
    }

    fn toast(&self, m: &str) {
        if m.is_empty() {
            return;
        }
        let t = adw::Toast::new(m);
        t.set_timeout(4);
        self.toasts.add_toast(t);
    }

    fn quit(&self) {
        if let Some(t) = self.tray.borrow_mut().take() {
            t.shutdown();
        }
        self.app.quit();
    }

    /// 跑一条命令，完成后提示并刷新。
    fn cli(self: &Rc<Self>, a: Vec<String>, ok_msg: &'static str) {
        let u = self.clone();
        glib::spawn_future_local(async move {
            let o = run(a).await;
            if o.ok {
                u.toast(if ok_msg.is_empty() { o.message() } else { ok_msg.to_string() }.lines().next().unwrap_or(""));
            } else {
                u.error(&o.message());
            }
            u.refresh();
        });
    }

    fn error(&self, m: &str) {
        let d = adw::AlertDialog::new(Some("没有成功"), Some(m));
        d.add_responses(&[("ok", "好")]);
        d.present(Some(&self.win));
    }

    fn refresh(self: &Rc<Self>) {
        if self.busy.replace(true) {
            return;
        }
        let u = self.clone();
        glib::spawn_future_local(async move {
            let o = run(args(&["status", "--json"])).await;
            let v: Value = serde_json::from_str(&o.stdout).unwrap_or(Value::Null);
            let running = v["running"].as_bool().unwrap_or(false);
            let mcp = if running {
                v["live"]["mcp"].as_array().cloned().unwrap_or_default()
            } else {
                let m = run(args(&["mcp", "list", "--json"])).await;
                serde_json::from_str::<Value>(&m.stdout).ok().and_then(|x| x.as_array().cloned()).unwrap_or_default()
            };
            // 浏览器设置只在窗口开着时读（托盘刷新用不到）
            let br = if v["joined"].as_bool().unwrap_or(false) && u.win.is_visible() {
                let b = run(args(&["browser", "status"])).await;
                if b.ok { parse_browser_status(&b.stdout) } else { None }
            } else {
                None
            };
            u.busy.set(false);
            if !o.ok && v.is_null() {
                u.conn.set_subtitle(&esc(&o.message()));
                u.conn_dot.set_css_classes(&["dot", "err"]);
                return;
            }
            u.render(v, mcp, br);
        });
    }

    fn render(self: &Rc<Self>, v: Value, mcp: Vec<Value>, br: Option<BrowserInfo>) {
        let joined = v["joined"].as_bool().unwrap_or(false);
        let running = v["running"].as_bool().unwrap_or(false);
        let live = &v["live"]["status"];
        let connected = live["connected"].as_bool().unwrap_or(false);
        let (text, cls) = if !joined {
            ("还没有加入服务器".to_string(), "off")
        } else if !running {
            ("后台服务没有运行".to_string(), "warn")
        } else if connected {
            ("已连接服务器".to_string(), "ok")
        } else {
            let e = s(live, "last_error");
            (if e.is_empty() { "正在连接服务器…".to_string() } else { format!("未连接：{e}") }, "err")
        };
        self.conn.set_subtitle(&esc(&text));
        self.conn_dot.set_css_classes(&["dot", cls]);
        self.name.set_subtitle(&esc(&s(&v, "name")));
        self.server.set_subtitle(&esc(&s(&v, "server")));
        self.name.set_visible(joined);
        self.server.set_visible(joined);
        self.version.set_subtitle(&esc(&s(&v, "version")));
        self.gui.set_subtitle(if v["has_gui"].as_bool().unwrap_or(false) { "有（能截屏和操作鼠标键盘）" } else { "没有（不能截屏和操作鼠标键盘）" });
        self.join_group.set_visible(!joined);
        self.leave.set_visible(joined);
        let svc = v["service"].as_str();
        self.svc.set_subtitle(match svc {
            Some("system") => "已安装（开机自启，无头）",
            Some(_) => if running { "已安装，运行中" } else { "已安装，未运行" },
            None => "未安装",
        });
        self.svc_install.set_visible(svc.is_none());
        self.svc_install.set_sensitive(joined);
        self.svc_restart.set_visible(svc.is_some());
        self.svc_uninstall.set_visible(svc.is_some());
        self.syncing.set(true);
        self.perm.set_selected(match s(&v, "local_max_permission").as_str() {
            "confirm" => 1,
            "readonly" => 2,
            _ => 0,
        });
        self.perm.set_sensitive(joined);
        self.br_group.set_visible(joined);
        if let Some(b) = &br {
            self.br_enabled.set_active(b.enabled);
            self.br_headed.set_active(b.headed);
            self.br_engine.set_subtitle(&esc(&b.engine));
        }
        // 没有图形会话时不能显示窗口
        self.br_headed.set_sensitive(v["has_gui"].as_bool().unwrap_or(false));
        self.syncing.set(false);
        if let Some(b) = br {
            self.render_sites(b.sites);
        }
        self.mcp_group.set_visible(joined);

        if *self.mcp.borrow() != mcp {
            self.mcp.replace(mcp.clone());
            self.mcp_list.remove_all();
            if mcp.is_empty() {
                let r = adw::ActionRow::new();
                r.set_title("还没有 MCP 服务器");
                self.mcp_list.append(&r);
            }
            for m in mcp {
                self.mcp_list.append(&self.mcp_row(&m, running));
            }
        }
        if let Some(t) = self.tray.borrow().as_ref() {
            t.update(TrayState {
                tooltip: text,
                items: vec![Item::new("打开 Limon Worker", "open", true), Item::new("重启后台服务", "restart", svc.is_some()), Item::sep(), Item::new("退出托盘", "quit", true)],
            });
        }
        self.status.replace(v);
    }

    fn render_sites(self: &Rc<Self>, sites: Vec<String>) {
        if self.br_sites_cur.borrow().as_ref() == Some(&sites) {
            return;
        }
        for r in self.br_site_rows.borrow_mut().drain(..) {
            self.br_sites.remove(&r);
        }
        self.br_sites.set_subtitle(&if sites.is_empty() { "没有".to_string() } else { format!("{} 个", sites.len()) });
        self.br_sites.set_enable_expansion(!sites.is_empty());
        for site in &sites {
            let r = adw::ActionRow::new();
            r.set_title(&esc(site));
            let del = icons::button("trash", "删除");
            let (u, site) = (self.clone(), site.clone());
            del.connect_clicked(move |_| u.cli(args(&["browser", "remove-site", &site]), "已删除"));
            r.add_suffix(&del);
            self.br_sites.add_row(&r);
            self.br_site_rows.borrow_mut().push(r);
        }
        self.br_sites_cur.replace(Some(sites));
    }

    fn mcp_row(self: &Rc<Self>, m: &Value, running: bool) -> adw::ActionRow {
        let r = adw::ActionRow::new();
        let name = s(m, "name");
        r.set_title(&esc(&name));
        let http = s(m, "transport") == "http";
        let target = if http { s(m, "url") } else { format!("{} {}", s(m, "command"), m["args"].as_array().map(|a| a.iter().filter_map(|x| x.as_str()).collect::<Vec<_>>().join(" ")).unwrap_or_default()) };
        let state = s(m, "state");
        let sub = if !s(m, "error").is_empty() {
            format!("错误：{}", s(m, "error"))
        } else if running {
            let label = match state.as_str() {
                "connected" => "已连接",
                "connecting" => "正在连接",
                "disabled" => "已停用",
                "error" => "出错",
                _ => "未运行",
            };
            format!("{label} · {} 个工具 · {}", m["tools"].as_i64().unwrap_or(0), target.trim())
        } else {
            target.trim().to_string()
        };
        r.set_subtitle(&esc(&sub));
        r.set_subtitle_lines(2);
        r.add_prefix(&dot(match state.as_str() {
            "connected" => "ok",
            "error" => "err",
            "connecting" => "warn",
            _ => "off",
        }));
        let edit = icons::button("pencil", "编辑");
        let del = icons::button("trash", "删除");
        let sw = gtk::Switch::new();
        sw.set_valign(gtk::Align::Center);
        sw.set_active(m["enabled"].as_bool().unwrap_or(true));
        r.add_suffix(&edit);
        r.add_suffix(&del);
        r.add_suffix(&sw);
        let id = s(m, "id");
        let (u, id1) = (self.clone(), id.clone());
        sw.connect_state_set(move |_, on| {
            u.cli(args(&["mcp", if on { "enable" } else { "disable" }, &id1]), if on { "已启用" } else { "已停用" });
            glib::Propagation::Proceed
        });
        let (u, mm) = (self.clone(), m.clone());
        edit.connect_clicked(move |_| u.edit_mcp(Some(mm.clone())));
        let (u, id1, n1) = (self.clone(), id, name);
        del.connect_clicked(move |_| {
            let d = adw::AlertDialog::new(Some("删除 MCP 服务器？"), Some(&format!("删除「{n1}」。")));
            d.add_responses(&[("cancel", "取消"), ("delete", "删除")]);
            d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
            d.set_close_response("cancel");
            let (u2, id2) = (u.clone(), id1.clone());
            d.connect_response(None, move |_, r| {
                if r == "delete" {
                    u2.cli(args(&["mcp", "rm", &id2]), "已删除");
                }
            });
            d.present(Some(&u.win));
        });
        r
    }

    /// 新增 / 编辑本机 MCP（mcp add / mcp edit）。
    fn edit_mcp(self: &Rc<Self>, existing: Option<Value>) {
        let e = existing.clone().unwrap_or(Value::Null);
        let d = adw::Dialog::new();
        d.set_title(if existing.is_some() { "编辑 MCP 服务器" } else { "添加 MCP 服务器" });
        d.set_content_width(480);
        d.set_content_height(600);
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        hb.set_show_end_title_buttons(false);
        hb.set_show_start_title_buttons(false);
        let cancel = gtk::Button::with_label("取消");
        let save = gtk::Button::with_label("保存");
        save.add_css_class("suggested-action");
        hb.pack_start(&cancel);
        hb.pack_end(&save);
        tv.add_top_bar(&hb);
        let page = adw::PreferencesPage::new();
        let g = adw::PreferencesGroup::new();
        let name = adw::EntryRow::new();
        name.set_title("名字");
        name.set_text(&s(&e, "name"));
        g.add(&name);
        let transport = adw::ComboRow::new();
        transport.set_title("传输方式");
        transport.set_model(Some(&gtk::StringList::new(&["stdio（本机命令）", "HTTP"])));
        transport.set_selected(if s(&e, "transport") == "http" { 1 } else { 0 });
        g.add(&transport);
        let trusted = adw::SwitchRow::new();
        trusted.set_title("信任，不用确认");
        trusted.set_active(e["trusted"].as_bool().unwrap_or(false));
        g.add(&trusted);
        page.add(&g);
        let gs = adw::PreferencesGroup::new();
        let command = adw::EntryRow::new();
        command.set_title("命令");
        command.set_text(&s(&e, "command"));
        gs.add(&command);
        let cwd = adw::EntryRow::new();
        cwd.set_title("工作目录");
        cwd.set_text(&s(&e, "cwd"));
        gs.add(&cwd);
        page.add(&gs);
        let text_group = |title: &str, init: String| {
            let gg = adw::PreferencesGroup::new();
            gg.set_title(title);
            let t = gtk::TextView::new();
            t.add_css_class("card");
            t.add_css_class("log");
            t.set_top_margin(8);
            t.set_bottom_margin(8);
            t.set_left_margin(8);
            t.set_right_margin(8);
            t.set_size_request(-1, 80);
            t.buffer().set_text(&init);
            gg.add(&t);
            page.add(&gg);
            (gg, t)
        };
        let list = |k: &str, a: &str, b: &str| -> String { e[k].as_array().map(|x| x.iter().map(|it| if it.is_string() { it.as_str().unwrap_or("").to_string() } else { format!("{}{}{}", s(it, a), if b.is_empty() { "" } else { "=" }, s(it, b)) }).collect::<Vec<_>>().join("\n")).unwrap_or_default() };
        let (ga, args_tv) = text_group("参数（每行一个）", list("args", "", ""));
        let (ge, env_tv) = text_group("环境变量（每行 名称=值）", list("env", "key", "value"));
        let gh = adw::PreferencesGroup::new();
        let url = adw::EntryRow::new();
        url.set_title("URL");
        url.set_text(&s(&e, "url"));
        gh.add(&url);
        page.add(&gh);
        let (ghd, hdr_tv) = text_group("请求头（每行 名称=值）", list("headers", "key", "value"));
        let sync = {
            let (gs, ga, ge, gh, ghd) = (gs.clone(), ga.clone(), ge.clone(), gh.clone(), ghd.clone());
            move |http: bool| {
                gs.set_visible(!http);
                ga.set_visible(!http);
                ge.set_visible(!http);
                gh.set_visible(http);
                ghd.set_visible(http);
            }
        };
        sync(transport.selected() == 1);
        transport.connect_selected_notify(move |c| sync(c.selected() == 1));
        tv.set_content(Some(&page));
        d.set_child(Some(&tv));
        let dd = d.clone();
        cancel.connect_clicked(move |_| {
            dd.close();
        });
        let (dd, u) = (d.clone(), self.clone());
        let old_id = existing.as_ref().map(|m| s(m, "id"));
        save.connect_clicked(move |_| {
            let n = name.text().trim().to_string();
            if n.is_empty() {
                u.toast("请填写名字");
                return;
            }
            let lines = |t: &gtk::TextView| -> Vec<String> {
                let b = t.buffer();
                b.text(&b.start_iter(), &b.end_iter(), false).lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect()
            };
            // 新增：mcp add <名字> …；编辑：mcp edit <ID> --rename <名字> …（没写的环境变量 / 请求头保持原样）
            let mut a: Vec<String> = match &old_id {
                Some(id) => vec!["mcp".into(), "edit".into(), id.clone(), "--rename".into(), n.clone()],
                None => vec!["mcp".into(), "add".into(), n.clone()],
            };
            if transport.selected() == 1 {
                if url.text().trim().is_empty() {
                    u.toast("请填写 URL");
                    return;
                }
                a.push("--url".into());
                a.push(url.text().trim().to_string());
                for h in lines(&hdr_tv) {
                    a.push("--header".into());
                    a.push(h);
                }
            } else {
                if command.text().trim().is_empty() {
                    u.toast("请填写命令");
                    return;
                }
                for kv in lines(&env_tv) {
                    a.push("--env".into());
                    a.push(kv);
                }
                if !cwd.text().trim().is_empty() || old_id.is_some() {
                    a.push("--cwd".into());
                    a.push(cwd.text().trim().to_string());
                }
            }
            if old_id.is_some() {
                a.push("--trusted".into());
                a.push(trusted.is_active().to_string());
            } else if trusted.is_active() {
                a.push("--trusted".into());
            }
            if transport.selected() == 0 {
                a.push("--".into());
                a.push(command.text().trim().to_string());
                a.extend(lines(&args_tv));
            }
            let u2 = u.clone();
            glib::spawn_future_local(async move {
                let o = run(a).await;
                if o.ok {
                    u2.toast("已保存");
                } else {
                    u2.error(&o.message());
                }
                u2.mcp.borrow_mut().clear();
                u2.refresh();
            });
            dd.close();
        });
        d.present(Some(&self.win));
    }

    fn show_logs(self: &Rc<Self>) {
        let w = adw::Window::builder().transient_for(&self.win).title("Limon Worker 日志").default_width(820).default_height(560).build();
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        let re = icons::button("refresh", "刷新");
        hb.pack_end(&re);
        tv.add_top_bar(&hb);
        let text = gtk::TextView::new();
        text.set_editable(false);
        text.set_monospace(true);
        text.add_css_class("log");
        text.set_left_margin(10);
        text.set_top_margin(10);
        let sc = gtk::ScrolledWindow::new();
        sc.set_child(Some(&text));
        tv.set_content(Some(&sc));
        w.set_content(Some(&tv));
        let load = {
            let (text, sc) = (text.clone(), sc.clone());
            move || {
                let (text, sc) = (text.clone(), sc.clone());
                glib::spawn_future_local(async move {
                    let o = run(args(&["logs"])).await;
                    let t = if o.stdout.trim().is_empty() { "（还没有日志）".to_string() } else { o.stdout };
                    text.buffer().set_text(&t);
                    glib::idle_add_local_once(move || {
                        let a = sc.vadjustment();
                        a.set_value(a.upper());
                    });
                });
            }
        };
        load();
        re.connect_clicked(move |_| load());
        w.present();
    }

    fn join(self: &Rc<Self>) {
        let code = self.join_code.text().trim().to_string();
        if code.is_empty() {
            self.toast("请粘贴注册码");
            return;
        }
        let mut a = vec!["join".to_string(), code];
        let n = self.join_name.text().trim().to_string();
        if !n.is_empty() {
            a.push("--name".into());
            a.push(n);
        }
        self.join_btn.set_sensitive(false);
        let u = self.clone();
        glib::spawn_future_local(async move {
            let o = run(a).await;
            u.join_btn.set_sensitive(true);
            if !o.ok {
                u.error(&o.message());
                return;
            }
            u.join_code.set_text("");
            u.join_name.set_text("");
            // 加入后装成登录自启（已装的话 join 自己会重启服务）
            let st = run(args(&["status", "--json"])).await;
            let v: Value = serde_json::from_str(&st.stdout).unwrap_or(Value::Null);
            if v["service"].is_null() {
                let i = run(args(&["install-service"])).await;
                if !i.ok {
                    u.error(&i.message());
                }
            }
            u.toast(o.message().lines().next().unwrap_or("已加入服务器"));
            u.refresh();
        });
    }
}

struct BrowserInfo {
    enabled: bool,
    headed: bool,
    engine: String,
    sites: Vec<String>,
}

/// 解析 `limon-worker browser status` 的输出（每行「名称：值」）。
fn parse_browser_status(t: &str) -> Option<BrowserInfo> {
    let mut b = BrowserInfo { enabled: false, headed: false, engine: String::new(), sites: vec![] };
    let mut seen = false;
    for line in t.lines() {
        let Some((k, val)) = line.trim().split_once('：') else { continue };
        let val = val.trim();
        match k.trim() {
            "允许 AI 使用" => {
                b.enabled = val == "是";
                seen = true;
            }
            "显示窗口" => b.headed = val == "是",
            "内核" => b.engine = val.to_string(),
            "一直允许的网站" => b.sites = if val == "无" { vec![] } else { val.split('、').map(|x| x.trim().to_string()).filter(|x| !x.is_empty()).collect() },
            _ => {}
        }
    }
    seen.then_some(b)
}

fn prop(title: &str) -> adw::ActionRow {
    let r = adw::ActionRow::new();
    r.set_title(title);
    r.add_css_class("property");
    r
}

fn autostart_file() -> PathBuf {
    glib::user_config_dir().join("autostart").join(format!("{APP_ID}.desktop"))
}

fn set_autostart(on: bool) {
    let p = autostart_file();
    if on {
        let exe = std::env::current_exe().map(|e| e.display().to_string()).unwrap_or_else(|_| "limon-worker-gui".into());
        let _ = std::fs::create_dir_all(p.parent().unwrap());
        let _ = std::fs::write(&p, format!("[Desktop Entry]\nType=Application\nName=Limon Worker\nExec={exe} --background\nIcon={APP_ID}\nX-GNOME-Autostart-enabled=true\nNoDisplay=true\n"));
    } else {
        let _ = std::fs::remove_file(&p);
    }
}

#[cfg(test)]
mod tests {
    use super::parse_browser_status;

    #[test]
    fn browser_status() {
        let t = "内置浏览器\n  允许 AI 使用：是\n  显示窗口：否（后台运行）\n  内核：Chromium 131（已下载）\n  正在运行：否\n  一直允许的网站：example.com、a.b.cn\n  配置目录：/x/browser/profile\n";
        let b = parse_browser_status(t).unwrap();
        assert!(b.enabled);
        assert!(!b.headed);
        assert_eq!(b.engine, "Chromium 131（已下载）");
        assert_eq!(b.sites, vec!["example.com", "a.b.cn"]);
        let b = parse_browser_status("  允许 AI 使用：否\n  显示窗口：是\n  一直允许的网站：无\n").unwrap();
        assert!(!b.enabled && b.headed && b.sites.is_empty());
        assert!(parse_browser_status("错误：还没有加入服务器").is_none());
    }
}
