//! Limon Worker 有头版（Linux）：托盘 + 小窗口。界面只调用 limon-worker 命令行（docs/client-dev.md）：
//! `status --json`、`join`、`leave`、`install-service`、`uninstall-service`、`restart-service`、
//! `mcp list --json`、`mcp add / rm / enable / disable`、`permission`、`logs`、
//! `browser status / enable / disable / show-window / remove-site / clear-data`、
//! `self-update [--check]`、`auto-update on|off`（升级规则见 docs/worker-update.md）。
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
use std::path::{Path, PathBuf};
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
    check_btn: gtk::Button,
    upd_row: adw::ActionRow,
    upd_btn: gtk::Button,
    auto_upd: adw::SwitchRow,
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
    /// Linux 有头版：界面正在用 pkexec 装新版本（同一时间只跑一个）
    installing: Cell<bool>,
    /// 用户在密码框取消或安装失败的版本：不再自动装，直到用户点「立即升级」或有更新的版本
    skip_ver: RefCell<Option<String>>,
    /// 界面装新版本失败的原因（显示在升级行）
    install_err: RefCell<Option<String>>,
    /// 启动后是否已读过 update-done.json
    done_checked: Cell<bool>,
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
    // --hidden（升级后重开、登录自启）：只在托盘运行，不打开主窗口；--background 为旧写法
    let background = std::env::args().any(|a| a == "--hidden" || a == "--background");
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
    // 只把程序名交给 GApplication（--hidden 自己处理）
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
        let gui = prop("图形会话");
        g1.add(&name);
        g1.add(&server);
        g1.add(&gui);
        page.add(&g1);

        // 升级（docs/worker-update.md 第 4 节）
        let gu = adw::PreferencesGroup::new();
        gu.set_title("升级");
        let version = prop("版本");
        let check_btn = gtk::Button::with_label("检查更新");
        check_btn.set_valign(gtk::Align::Center);
        version.add_suffix(&check_btn);
        gu.add(&version);
        let upd_row = adw::ActionRow::new();
        let upd_btn = gtk::Button::with_label("立即升级");
        upd_btn.add_css_class("suggested-action");
        upd_btn.set_valign(gtk::Align::Center);
        upd_row.add_suffix(&upd_btn);
        upd_row.set_visible(false);
        gu.add(&upd_row);
        let auto_upd = adw::SwitchRow::new();
        auto_upd.set_title("自动升级");
        auto_upd.set_active(true);
        auto_upd.add_suffix(&info_button("空闲超过 1 分钟时自动换上新版本。"));
        gu.add(&auto_upd);
        page.add(&gu);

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
            check_btn,
            upd_row,
            upd_btn,
            auto_upd,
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
            installing: Cell::new(false),
            skip_ver: RefCell::new(None),
            install_err: RefCell::new(None),
            done_checked: Cell::new(false),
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
        ui.check_btn.connect_clicked(move |_| u.check_update());
        let u = ui.clone();
        ui.upd_btn.connect_clicked(move |_| u.update_now());
        let u = ui.clone();
        ui.auto_upd.connect_active_notify(move |r| {
            if u.syncing.get() {
                return;
            }
            u.cli(args(&["auto-update", if r.is_active() { "on" } else { "off" }]), "");
        });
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
        // 窗口开着或正在检查 / 下载 / 升级时 3 秒刷新一次，否则 15 秒（更新托盘、判断自动升级）
        let w = Rc::downgrade(&ui);
        let tick = Rc::new(Cell::new(0u32));
        glib::timeout_add_seconds_local(3, move || {
            let Some(u) = w.upgrade() else { return glib::ControlFlow::Break };
            let n = tick.get() + 1;
            tick.set(n);
            let upd_busy = matches!(u.status.borrow()["live"]["update"]["state"].as_str(), Some("checking" | "downloading" | "installing"));
            if u.win.is_visible() || upd_busy || n.is_multiple_of(5) {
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
        self.auto_upd.set_active(v["auto_update"].as_bool().unwrap_or(true));
        self.auto_upd.set_sensitive(joined);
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
        let uv = self.render_update(&v);
        if let Some(t) = self.tray.borrow().as_ref() {
            let tooltip = match &uv.latest {
                Some(l) => format!("{text} · 有新版本 {l}"),
                None => text,
            };
            t.update(TrayState {
                tooltip,
                items: vec![Item::new("打开 Limon Worker", "open", true), Item::new("重启后台服务", "restart", svc.is_some()), Item::sep(), Item::new("退出托盘", "quit", true)],
            });
        }
        self.status.replace(v);
        self.notify_upgraded();
        self.maybe_auto_install();
    }

    /// 画升级区域（版本行按钮、「有新版本」行）。
    fn render_update(&self, v: &Value) -> UpdView {
        let uv = update_view(v, self.installing.get(), self.install_err.borrow().as_deref());
        self.check_btn.set_label(if uv.checking { "正在检查…" } else { "检查更新" });
        self.check_btn.set_sensitive(!uv.checking && !self.installing.get() && v["joined"].as_bool().unwrap_or(false));
        self.upd_row.set_visible(uv.visible);
        self.upd_row.set_title(&esc(&uv.title));
        self.upd_row.set_subtitle(&esc(&uv.note));
        self.upd_btn.set_visible(uv.latest.is_some());
        self.upd_btn.set_sensitive(uv.can_install);
        uv
    }

    /// 「检查更新」：只检查下载，按自动规则换（self-update --check）。
    fn check_update(self: &Rc<Self>) {
        if !self.status.borrow()["running"].as_bool().unwrap_or(false) {
            self.error("worker 没有在运行");
            return;
        }
        self.install_err.replace(None);
        self.check_btn.set_label("正在检查…");
        self.check_btn.set_sensitive(false);
        self.cli(args(&["self-update", "--check"]), "已开始检查更新");
    }

    /// 「立即升级」：Linux 有头版由界面装下载好的 deb；其他安装形式交给后台服务（self-update）。
    fn update_now(self: &Rc<Self>) {
        let v = self.status.borrow().clone();
        let u = &v["live"]["update"];
        if s(&v, "install_kind") == "linux_deb" {
            let (pkg, latest) = (s(u, "package"), s(u, "latest"));
            if s(u, "state") == "ready" && !pkg.is_empty() && !latest.is_empty() {
                self.skip_ver.replace(None);
                self.install_deb(pkg, latest);
            }
            return;
        }
        self.cli(args(&["self-update"]), "已开始升级");
    }

    /// Linux 有头版：服务下载好新版本后按自动条件（或管理员要求立即升级）弹系统密码框安装。
    fn maybe_auto_install(self: &Rc<Self>) {
        let v = self.status.borrow().clone();
        if let Some((pkg, ver)) = auto_install_target(&v, self.skip_ver.borrow().as_deref()) {
            self.install_deb(pkg, ver);
        }
    }

    /// pkexec 装 deb → restart-service → 写 update-done.json → 重新启动界面自己（--hidden）。
    fn install_deb(self: &Rc<Self>, pkg: String, to: String) {
        if self.installing.replace(true) {
            return;
        }
        self.install_err.replace(None);
        let v = self.status.borrow().clone();
        self.render_update(&v);
        let (from, data_dir) = (s(&v, "version"), s(&v, "data_dir"));
        let u = self.clone();
        glib::spawn_future_local(async move {
            let r = gio::spawn_blocking(move || pkexec_install(&pkg)).await.unwrap_or_else(|_| Err(InstallErr::Failed("执行失败".into())));
            match r {
                Ok(()) => {
                    let o = run(args(&["restart-service"])).await;
                    if !o.ok {
                        eprintln!("重启后台服务失败：{}", o.message());
                    }
                    if !data_dir.is_empty() {
                        let done = serde_json::json!({"from": from, "to": to, "at": now_ms()});
                        let _ = std::fs::write(Path::new(&data_dir).join("update-done.json"), done.to_string());
                    }
                    let e = relaunch_hidden();
                    // 走到这里说明没能重新启动：新版本已装好，提示用户自己重开
                    u.installing.set(false);
                    u.skip_ver.replace(Some(to));
                    u.install_err.replace(Some(format!("已装好，但重新打开界面失败：{e}")));
                }
                Err(InstallErr::Canceled) => {
                    u.installing.set(false);
                    u.skip_ver.replace(Some(to));
                }
                Err(InstallErr::Failed(m)) => {
                    u.installing.set(false);
                    u.skip_ver.replace(Some(to));
                    u.install_err.replace(Some(m));
                }
            }
            let v = u.status.borrow().clone();
            u.render_update(&v);
            u.refresh();
        });
    }

    /// 启动后第一次拿到状态时：数据目录里有 update-done.json 就发系统通知，然后删掉。
    fn notify_upgraded(&self) {
        if self.done_checked.replace(true) {
            return;
        }
        let dir = s(&self.status.borrow(), "data_dir");
        if dir.is_empty() {
            return;
        }
        let p = Path::new(&dir).join("update-done.json");
        let Ok(t) = std::fs::read_to_string(&p) else { return };
        let _ = std::fs::remove_file(&p);
        let to = serde_json::from_str::<Value>(&t).map(|x| s(&x, "to")).unwrap_or_default();
        if to.is_empty() {
            return;
        }
        let n = gio::Notification::new(&format!("Limon Worker 已升级到 {to}"));
        self.app.send_notification(Some("update-done"), &n);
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

/// 升级区域要显示的内容（docs/worker-update.md 第 4 节）。
#[derive(Debug, Default, PartialEq)]
struct UpdView {
    /// 正在检查 / 下载：「检查更新」显示进行中、不能点
    checking: bool,
    /// 「有新版本」行要不要显示
    visible: bool,
    title: String,
    /// 状态说明：正在下载… / 空闲后自动升级 / 正在升级… / 失败原因
    note: String,
    /// 有新版本（显示「立即升级」）
    latest: Option<String>,
    /// 「立即升级」能不能点
    can_install: bool,
}

/// 由 `status --json` 算升级区域的显示；`installing` / `err` 是界面自己装 deb 的进度与失败原因。
fn update_view(v: &Value, installing: bool, err: Option<&str>) -> UpdView {
    let u = &v["live"]["update"];
    let state = s(u, "state");
    let latest = Some(s(u, "latest")).filter(|x| !x.is_empty());
    let auto = v["auto_update"].as_bool().unwrap_or(true);
    let waiting = v["live"]["idle_secs"].as_u64().is_none_or(|x| x < 60);
    let mut uv = UpdView { checking: matches!(state.as_str(), "checking" | "downloading"), ..Default::default() };
    let has_new = latest.is_some() && matches!(state.as_str(), "ready" | "downloading" | "installing" | "failed");
    if installing || state == "installing" {
        uv.note = "正在升级…".into();
    } else if let Some(e) = err {
        uv.note = format!("升级失败：{e}");
        uv.can_install = state == "ready";
    } else {
        match state.as_str() {
            "downloading" => uv.note = "正在下载…".into(),
            "ready" => {
                uv.can_install = true;
                if auto && waiting {
                    uv.note = "空闲后自动升级".into();
                }
            }
            "failed" => uv.note = format!("{}：{}", if has_new { "升级失败" } else { "检查更新失败" }, s(u, "error")),
            _ => {}
        }
    }
    if has_new || installing {
        uv.latest = latest.clone();
        uv.title = latest.map(|l| format!("有新版本 {l}")).unwrap_or_else(|| "正在升级".into());
        uv.visible = true;
    } else if state == "failed" {
        uv.title = "检查更新".into();
        uv.visible = true;
    }
    uv
}

/// Linux 有头版该不该现在自动装：返回 (deb 路径, 新版本)。
/// 条件：服务已下载好（ready），且（开关打开并空闲满 1 分钟，或有人要求立即升级），且这个版本没被用户取消过。
fn auto_install_target(v: &Value, skip: Option<&str>) -> Option<(String, String)> {
    if s(v, "install_kind") != "linux_deb" {
        return None;
    }
    let u = &v["live"]["update"];
    let (pkg, latest) = (s(u, "package"), s(u, "latest"));
    if s(u, "state") != "ready" || pkg.is_empty() || latest.is_empty() || skip == Some(latest.as_str()) {
        return None;
    }
    let idle = v["live"]["idle_secs"].as_u64().is_some_and(|x| x >= 60);
    let auto = v["auto_update"].as_bool().unwrap_or(true);
    (u["install_requested"].as_bool().unwrap_or(false) || (auto && idle)).then_some((pkg, latest))
}

enum InstallErr {
    /// pkexec 退出码 126 / 127：用户取消或没授权
    Canceled,
    Failed(String),
}

/// 用 pkexec 装 deb（弹系统密码框）：有 apt-get 用 `apt-get install -y`，否则 `dpkg -i`。在后台线程里跑。
fn pkexec_install(pkg: &str) -> Result<(), InstallErr> {
    let cmd: &[&str] = if Path::new("/usr/bin/apt-get").exists() { &["apt-get", "install", "-y"] } else { &["dpkg", "-i"] };
    let o = std::process::Command::new("pkexec").args(cmd).arg(pkg).stdin(std::process::Stdio::null()).output().map_err(|e| InstallErr::Failed(format!("找不到 pkexec：{e}")))?;
    match o.status.code() {
        Some(0) => Ok(()),
        Some(126 | 127) => Err(InstallErr::Canceled),
        c => {
            let err = String::from_utf8_lossy(&o.stderr);
            let last = err.lines().map(str::trim).filter(|l| !l.is_empty()).next_back().unwrap_or("").to_string();
            Err(InstallErr::Failed(if last.is_empty() { format!("安装程序退出码 {}", c.map(|c| c.to_string()).unwrap_or_else(|| "未知".into())) } else { last }))
        }
    }
}

/// 换成新装的界面（只在托盘运行）。成功不返回；返回值是失败原因。
/// 经 sh 等 1 秒再启动：让本进程的 D-Bus 连接先断开，新界面才能拿到同一个应用 ID。
fn relaunch_hidden() -> String {
    use std::os::unix::process::CommandExt;
    let exe = if Path::new("/usr/bin/limon-worker-gui").exists() { PathBuf::from("/usr/bin/limon-worker-gui") } else { std::env::current_exe().unwrap_or_else(|_| PathBuf::from("limon-worker-gui")) };
    std::process::Command::new("/bin/sh").args(["-c", "sleep 1; exec \"$0\" --hidden"]).arg(exe).exec().to_string()
}

fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// (i) 图标：点开弹出说明（与 control 的 util::info_button 一致，说明不堆在界面上）。
fn info_button(text: &str) -> gtk::MenuButton {
    let m = gtk::MenuButton::new();
    m.set_child(Some(&icons::LIcon::new("info", 16)));
    m.add_css_class("flat");
    m.add_css_class("circular");
    m.set_valign(gtk::Align::Center);
    let pop = gtk::Popover::new();
    let l = gtk::Label::new(Some(text));
    l.set_wrap(true);
    l.set_max_width_chars(36);
    l.set_margin_top(8);
    l.set_margin_bottom(8);
    l.set_margin_start(8);
    l.set_margin_end(8);
    l.set_xalign(0.0);
    pop.set_child(Some(&l));
    m.set_popover(Some(&pop));
    m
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
    use super::{auto_install_target, parse_browser_status, update_view};
    use serde_json::json;

    fn st(kind: &str, state: &str, latest: &str, auto: bool, idle: Option<u64>, requested: bool) -> serde_json::Value {
        json!({"version": "0.1.7", "auto_update": auto, "install_kind": kind, "running": true,
            "live": {"idle_secs": idle, "update": {"state": state, "latest": latest, "error": "网络不通", "package": "/tmp/w.deb", "install_requested": requested}}})
    }

    #[test]
    fn auto_install() {
        let t = |v| auto_install_target(&v, None).map(|x| x.1);
        assert_eq!(t(st("linux_deb", "ready", "0.1.8", true, Some(60), false)), Some("0.1.8".into()));
        assert_eq!(t(st("linux_deb", "ready", "0.1.8", true, Some(30), false)), None);
        assert_eq!(t(st("linux_deb", "ready", "0.1.8", true, None, false)), None);
        assert_eq!(t(st("linux_deb", "ready", "0.1.8", false, Some(600), false)), None);
        assert_eq!(t(st("linux_deb", "ready", "0.1.8", false, None, true)), Some("0.1.8".into()));
        assert_eq!(t(st("linux_deb", "downloading", "0.1.8", true, Some(600), true)), None);
        assert_eq!(t(st("cli", "ready", "0.1.8", true, Some(600), true)), None);
        // 取消过的版本不再自动弹，更新的版本照常
        assert!(auto_install_target(&st("linux_deb", "ready", "0.1.8", true, Some(600), true), Some("0.1.8")).is_none());
        assert!(auto_install_target(&st("linux_deb", "ready", "0.1.9", true, Some(600), false), Some("0.1.8")).is_some());
    }

    #[test]
    fn update_display() {
        let v = update_view(&st("linux_deb", "", "", true, Some(5), false), false, None);
        assert!(!v.visible && !v.checking);
        let v = update_view(&st("cli", "checking", "", true, Some(5), false), false, None);
        assert!(v.checking && !v.visible);
        let v = update_view(&st("cli", "downloading", "0.1.8", true, Some(5), false), false, None);
        assert_eq!((v.title.as_str(), v.note.as_str(), v.can_install), ("有新版本 0.1.8", "正在下载…", false));
        let v = update_view(&st("cli", "ready", "0.1.8", true, None, false), false, None);
        assert_eq!((v.note.as_str(), v.can_install), ("空闲后自动升级", true));
        let v = update_view(&st("cli", "ready", "0.1.8", false, None, false), false, None);
        assert_eq!(v.note, "");
        let v = update_view(&st("linux_deb", "ready", "0.1.8", true, Some(600), false), true, None);
        assert_eq!((v.note.as_str(), v.can_install), ("正在升级…", false));
        let v = update_view(&st("linux_deb", "ready", "0.1.8", true, Some(600), false), false, Some("依赖不满足"));
        assert_eq!((v.note.as_str(), v.can_install), ("升级失败：依赖不满足", true));
        let v = update_view(&st("cli", "failed", "", true, None, false), false, None);
        assert_eq!((v.visible, v.title.as_str(), v.note.as_str()), (true, "检查更新", "检查更新失败：网络不通"));
        let v = update_view(&st("cli", "failed", "0.1.8", true, None, false), false, None);
        assert_eq!(v.note, "升级失败：网络不通");
    }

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
