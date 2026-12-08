//! 应用状态、接口调用、事件流分发、启动流程（登录 → 解锁 → 主界面）。

use crate::util::{self, b, s, Config};
use adw::prelude::*;
use gtk::{gio, glib};
use limon_client::{EventListener, LimonClient, LimonError};
use serde_json::{json, Value};
use std::cell::{Cell, OnceCell, RefCell};
use std::rc::Rc;
use std::sync::Arc;

pub const APP_ID: &str = "cn.lemonit.Limon";

pub struct App {
    pub app: adw::Application,
    pub win: adw::ApplicationWindow,
    pub toasts: adw::ToastOverlay,
    pub root: gtk::Stack,
    pub cfg: RefCell<Config>,
    pub client: RefCell<Option<Arc<LimonClient>>>,
    pub me: RefCell<Value>,
    pub models: RefCell<Vec<Value>>,
    pub workers: RefCell<Vec<Value>>,
    /// 我能用的智能体（GET /api/agents）
    pub agents: RefCell<Vec<Value>>,
    pub unread: Cell<i64>,
    /// 钥匙串不可用时令牌只留在内存
    pub token_volatile: Cell<bool>,
    pub main: OnceCell<Rc<crate::shell::Shell>>,
    pub login: OnceCell<Rc<crate::login::Login>>,
    pub unlock: OnceCell<Rc<crate::login::Unlock>>,
    /// 事件流连接状态
    pub conn_state: RefCell<String>,
    showing_unlock: Cell<bool>,
    update_checked: Cell<bool>,
}

thread_local! {
    static APP: OnceCell<Rc<App>> = const { OnceCell::new() };
}

pub fn app() -> Rc<App> {
    APP.with(|a| a.get().cloned().expect("应用还没初始化"))
}

pub fn try_window() -> Option<gtk::Window> {
    APP.with(|a| a.get().map(|a| a.win.clone().upcast()))
}

pub fn toast(msg: &str) {
    if let Some(a) = APP.with(|a| a.get().cloned()) {
        let t = adw::Toast::new(msg);
        t.set_timeout(3);
        a.toasts.add_toast(t);
    }
}

pub fn spawn<F: std::future::Future<Output = ()> + 'static>(f: F) {
    glib::spawn_future_local(f);
}

// ---------------- 接口 ----------------

#[derive(Debug, Clone)]
pub struct ApiError {
    #[allow(dead_code)]
    pub status: u16,
    pub code: String,
    pub message: String,
}

impl ApiError {
    /// 显示给用户（登录失效、锁定已由全局处理，不再弹提示）。
    pub fn show(&self) {
        if self.code != "unauthorized" && self.code != "locked" {
            toast(&self.message);
        }
    }
}

impl From<LimonError> for ApiError {
    fn from(e: LimonError) -> Self {
        match e {
            LimonError::Api { status, code, reason } => ApiError { status, code, message: reason },
            LimonError::Network { reason } => ApiError { status: 0, code: "network".into(), message: reason },
            LimonError::Invalid { reason } => ApiError { status: 0, code: "invalid".into(), message: reason },
        }
    }
}

pub fn client() -> Option<Arc<LimonClient>> {
    app().client.borrow().clone()
}

/// 通用 JSON 请求。401 回登录页、423 显示解锁页由这里统一处理。
pub async fn req(method: &str, path: &str, body: Option<Value>) -> Result<Value, ApiError> {
    let Some(c) = client() else { return Err(ApiError { status: 0, code: "unauthorized".into(), message: "还没有登录".into() }) };
    let r = c.request(method.to_string(), path.to_string(), body.map(|b| b.to_string())).await;
    match r {
        Ok(t) => Ok(if t.trim().is_empty() { Value::Null } else { serde_json::from_str(&t).unwrap_or(Value::Null) }),
        Err(e) => {
            let e: ApiError = e.into();
            handle_global(&e);
            Err(e)
        }
    }
}

/// 401 / 423 / 要改密码交给全局处理，原样返回错误。
pub fn global_error(e: ApiError) -> ApiError {
    handle_global(&e);
    e
}

fn handle_global(e: &ApiError) {
    match e.code.as_str() {
        "unauthorized" => app().signed_out(Some("登录已失效，请重新登录")),
        "locked" => app().show_unlock(),
        "password_change_required" => app().show_change_password(),
        _ => {}
    }
}

/// 调接口，成功时回调，失败弹提示。
pub fn call(method: &'static str, path: impl Into<String>, body: Option<Value>, f: impl FnOnce(Value) + 'static) {
    let path = path.into();
    spawn(async move {
        match req(method, &path, body).await {
            Ok(v) => f(v),
            Err(e) => e.show(),
        }
    });
}

pub async fn download(path: &str) -> Result<Vec<u8>, ApiError> {
    let Some(c) = client() else { return Err(ApiError { status: 0, code: "unauthorized".into(), message: "还没有登录".into() }) };
    c.download(path.to_string()).await.map_err(|e| {
        let e: ApiError = e.into();
        handle_global(&e);
        e
    })
}

// ---------------- 事件流 ----------------

enum Ev {
    Event(String),
    State(String),
}

struct Listener(async_channel::Sender<Ev>);

impl EventListener for Listener {
    fn on_event(&self, json: String) {
        let _ = self.0.send_blocking(Ev::Event(json));
    }
    fn on_state(&self, state: String) {
        let _ = self.0.send_blocking(Ev::State(state));
    }
}

impl App {
    pub fn new(gapp: &adw::Application) -> Rc<App> {
        let win = adw::ApplicationWindow::builder().application(gapp).title("Limon").default_width(1200).default_height(800).width_request(360).height_request(480).build();
        win.set_icon_name(Some(APP_ID));
        let toasts = adw::ToastOverlay::new();
        let root = gtk::Stack::new();
        root.set_transition_type(gtk::StackTransitionType::Crossfade);
        toasts.set_child(Some(&root));
        win.set_content(Some(&toasts));
        let loading = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let sp = util::spinner();
        sp.set_vexpand(true);
        sp.set_valign(gtk::Align::Center);
        sp.set_size_request(32, 32);
        loading.append(&sp);
        root.add_named(&loading, Some("loading"));
        let a = Rc::new(App {
            app: gapp.clone(),
            win,
            toasts,
            root,
            cfg: RefCell::new(Config::load()),
            client: RefCell::new(None),
            me: RefCell::new(Value::Null),
            models: RefCell::new(vec![]),
            workers: RefCell::new(vec![]),
            agents: RefCell::new(vec![]),
            unread: Cell::new(0),
            token_volatile: Cell::new(false),
            main: OnceCell::new(),
            login: OnceCell::new(),
            unlock: OnceCell::new(),
            conn_state: RefCell::new(String::new()),
            showing_unlock: Cell::new(false),
            update_checked: Cell::new(false),
        });
        APP.with(|x| {
            let _ = x.set(a.clone());
        });
        a.apply_theme();
        a
    }

    pub fn apply_theme(&self) {
        let sm = adw::StyleManager::default();
        sm.set_color_scheme(match self.cfg.borrow().theme.as_str() {
            "light" => adw::ColorScheme::ForceLight,
            "dark" => adw::ColorScheme::ForceDark,
            _ => adw::ColorScheme::Default,
        });
    }

    pub fn save_cfg(&self) {
        self.cfg.borrow().save();
    }

    pub fn main(&self) -> Rc<crate::shell::Shell> {
        self.main.get_or_init(|| {
            let m = crate::shell::Shell::new();
            self.root.add_named(&m.root, Some("main"));
            m
        });
        self.main.get().unwrap().clone()
    }

    fn login_ui(&self) -> Rc<crate::login::Login> {
        self.login.get_or_init(|| {
            let l = crate::login::Login::new();
            self.root.add_named(&l.root, Some("login"));
            l
        });
        self.login.get().unwrap().clone()
    }

    fn unlock_ui(&self) -> Rc<crate::login::Unlock> {
        self.unlock.get_or_init(|| {
            let l = crate::login::Unlock::new();
            self.root.add_named(&l.root, Some("unlock"));
            l
        });
        self.unlock.get().unwrap().clone()
    }

    /// 冷启动：有保存的令牌就直接进，否则登录页。
    pub fn start(self: &Rc<Self>) {
        self.root.set_visible_child_name("loading");
        let server = self.cfg.borrow().server.clone();
        if server.is_empty() {
            self.show_login();
            return;
        }
        let me = self.clone();
        spawn(async move {
            let tok = util::token_load(&server).await;
            let Some(tok) = tok else {
                me.show_login();
                return;
            };
            match LimonClient::new(server.clone(), client_name()) {
                Ok(c) => {
                    c.set_token(Some(tok));
                    me.client.replace(Some(c));
                }
                Err(_) => {
                    me.show_login();
                    return;
                }
            }
            match req("GET", "/api/me", None).await {
                Ok(m) => {
                    // 「每次进入 App」：冷启动先锁上，再要求解锁（docs/security.md 2.3）
                    if s(&m["security"], "twofa_mode") == "launch" {
                        let _ = req("POST", "/api/auth/lock", None).await;
                        me.me.replace(m);
                        me.show_unlock();
                        return;
                    }
                    me.after_auth(m);
                }
                Err(e) if e.code == "unauthorized" || e.code == "locked" || e.code == "password_change_required" => {}
                Err(e) => {
                    // 连不上服务器：仍然进主界面，事件流会自动重连
                    toast(&e.message);
                    me.enter_main();
                }
            }
        });
    }

    pub fn show_login(&self) {
        let l = self.login_ui();
        l.reset();
        self.root.set_visible_child_name("login");
        l.focus();
    }

    pub fn show_change_password(&self) {
        let l = self.login_ui();
        l.show_change_password();
        self.root.set_visible_child_name("login");
    }

    pub fn show_unlock(&self) {
        if self.showing_unlock.replace(true) {
            return;
        }
        if let Some(c) = client() {
            c.disconnect_events();
        }
        let u = self.unlock_ui();
        u.reset(&self.me.borrow());
        self.root.set_visible_child_name("unlock");
        u.focus();
    }

    /// 登录 / 解锁完成，拿到了 Me。
    pub fn after_auth(self: &Rc<Self>, me: Value) {
        self.showing_unlock.set(false);
        let must = b(&me, "must_change_password");
        self.me.replace(me);
        if must {
            self.show_change_password();
            return;
        }
        self.enter_main();
    }

    pub fn enter_main(self: &Rc<Self>) {
        self.showing_unlock.set(false);
        let m = self.main();
        self.root.set_visible_child_name("main");
        self.connect_events();
        m.reload_all();
        // 每次启动后自动检查一次更新（只在有新版本时打扰）
        if !self.update_checked.replace(true) {
            glib::timeout_add_seconds_local_once(5, || crate::update::check(false));
        }
    }

    pub fn connect_events(self: &Rc<Self>) {
        let Some(c) = client() else { return };
        let (tx, rx) = async_channel::unbounded::<Ev>();
        c.connect_events(Arc::new(Listener(tx)));
        let me = self.clone();
        spawn(async move {
            while let Ok(ev) = rx.recv().await {
                match ev {
                    Ev::Event(j) => {
                        if let Ok(v) = serde_json::from_str::<Value>(&j) {
                            me.on_ws(v);
                        }
                    }
                    Ev::State(st) => me.on_state(&st),
                }
            }
        });
    }

    fn on_state(self: &Rc<Self>, st: &str) {
        let prev = self.conn_state.replace(st.to_string());
        match st {
            "locked" => self.show_unlock(),
            "unauthorized" => self.signed_out(Some("登录已失效，请重新登录")),
            "connected" => {
                // 每次连上事件流都把本机内置浏览器开关报给服务器（docs/browser.md 3.1）
                crate::browser::report();
                crate::location::report();
                if let Some(m) = self.main.get() {
                    m.set_conn(true);
                    // 重连后补齐断线期间的变化
                    if prev == "disconnected" {
                        m.reload_all();
                    }
                }
            }
            "disconnected" => {
                if let Some(m) = self.main.get() {
                    m.set_conn(false);
                }
            }
            _ => {}
        }
    }

    fn on_ws(self: &Rc<Self>, v: Value) {
        let Some(m) = self.main.get().cloned() else { return };
        match s(&v, "type").as_str() {
            "hello" => {
                self.unread.set(util::i(&v, "unread"));
                m.update_badge();
            }
            "event" => m.chat.on_event(&s(&v, "session_id"), &v["event"]),
            "session" => {
                m.sidebar.upsert(&v["session"]);
                m.chat.on_session(&v["session"]);
            }
            "session_deleted" => {
                let sid = s(&v, "session_id");
                m.sidebar.remove(&sid);
                if m.chat.current_sid().as_deref() == Some(sid.as_str()) {
                    m.chat.new_session();
                }
            }
            "worker" => {
                let w = v["worker"].clone();
                let id = s(&w, "id");
                {
                    let mut ws = self.workers.borrow_mut();
                    match ws.iter_mut().find(|x| s(x, "id") == id) {
                        Some(x) => *x = w.clone(),
                        None => ws.push(w.clone()),
                    }
                }
                m.workers_changed();
            }
            "browser_call" => crate::browser::on_call(&v),
            "browser_cancel" => crate::browser::on_cancel(&s(&v, "call_id")),
            "location_call" => crate::location::on_call(&v),
            "location_cancel" => crate::location::on_cancel(&s(&v, "call_id")),
            "notification" => {
                let n = v["notification"].clone();
                self.unread.set(self.unread.get() + 1);
                m.update_badge();
                m.notifs.prepend(&n);
                self.system_notify(&n);
            }
            _ => {}
        }
    }

    /// 收到通知且（窗口不在前台，或不在对应会话页）时弹系统通知（docs/ui.md 4）。
    fn system_notify(&self, n: &Value) {
        if self.cfg.borrow().notify_off {
            return;
        }
        let sid = s(n, "session_id");
        let viewing = self.win.is_active() && self.main.get().map(|m| m.viewing_session(&sid)).unwrap_or(false);
        if viewing {
            return;
        }
        let gn = gio::Notification::new(&s(n, "title"));
        gn.set_body(Some(&s(n, "body")));
        if !sid.is_empty() {
            gn.set_default_action_and_target_value("app.open-session", Some(&sid.to_variant()));
        }
        self.app.send_notification(Some(&s(n, "id")), &gn);
    }

    /// 注销 / 令牌失效：清令牌，回登录页。
    pub fn signed_out(self: &Rc<Self>, msg: Option<&str>) {
        if let Some(c) = self.client.borrow_mut().take() {
            c.disconnect_events();
        }
        self.showing_unlock.set(false);
        let server = self.cfg.borrow().server.clone();
        if !server.is_empty() {
            spawn(async move { util::token_delete(&server).await });
        }
        if let Some(m) = self.main.get() {
            m.reset();
        }
        self.me.replace(Value::Null);
        self.show_login();
        if let Some(m) = msg {
            toast(m);
        }
    }

    pub fn logout(self: &Rc<Self>) {
        let me = self.clone();
        spawn(async move {
            let _ = req("POST", "/api/auth/logout", None).await;
            me.signed_out(None);
        });
    }

    /// 登录成功：保存令牌与地址。
    pub async fn save_login(&self, client: Arc<LimonClient>, token: &str, username: &str) {
        let server = client.server_address();
        client.set_token(Some(token.to_string()));
        self.client.replace(Some(client));
        {
            let mut c = self.cfg.borrow_mut();
            c.server = server.clone();
            c.username = username.to_string();
            c.remember_server(&server);
        }
        self.save_cfg();
        let ok = util::token_save(&server, token).await;
        self.token_volatile.set(!ok);
        if !ok {
            toast("系统钥匙串不可用，退出后需要重新登录");
        }
    }
}

pub fn client_name() -> String {
    format!("linux/{}", limon_client::core_version())
}

pub fn device_name() -> String {
    glib::host_name().to_string()
}

pub fn platform_body(username: &str, password: &str) -> Value {
    json!({"username": username, "password": password, "device_name": device_name(), "platform": "linux"})
}
