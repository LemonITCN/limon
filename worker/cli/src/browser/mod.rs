//! worker 内置浏览器（docs/worker-browser.md）：用 Chrome 调试协议控制一个独立配置的 Chrome，
//! 页面操作走与 control 端共用的注入脚本 control/shared/browser/agent.js。

pub mod cdp;
pub mod engine;

use crate::config::Config;
use cdp::{Cdp, Event};
use limon_proto::api::Permission;
use limon_proto::worker::{BrowserStatus, InlineFile, ToolResult};
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

const AGENT_JS: &str = include_str!("../../../../control/shared/browser/agent.js");
const MAX_TABS: usize = 8;
const SNAP_CHARS: i64 = 8000;
const IDLE: Duration = Duration::from_secs(600);
const DIALOG: &str = "\u{0}dialog";
/// 会改动页面的工具（只读档位不许用）
const WRITE_TOOLS: &[&str] = &["click", "type", "fill_form", "select", "press_key", "evaluate", "dialog", "fill_secret"];

/// 网站标识：主机名小写、去掉 www.，带非默认端口时带端口。
pub fn site_of(url: &str) -> String {
    let Ok(u) = reqwest::Url::parse(url) else { return String::new() };
    if u.scheme() != "http" && u.scheme() != "https" {
        return String::new();
    }
    let host = u.host_str().unwrap_or("").to_ascii_lowercase();
    let host = host.strip_prefix("www.").unwrap_or(&host).to_string();
    match u.port() {
        Some(p) => format!("{host}:{p}"),
        None => host,
    }
}

fn normalize(input: &str) -> Result<String, String> {
    let t = input.trim();
    if t.is_empty() {
        return Err("缺少网址".into());
    }
    if t == "about:blank" {
        return Ok(t.into());
    }
    let lower = t.to_ascii_lowercase();
    if lower.starts_with("http://") || lower.starts_with("https://") {
        return reqwest::Url::parse(t).map(|u| u.to_string()).map_err(|_| format!("网址不对：{t}"));
    }
    if t.contains("://") || lower.starts_with("javascript:") || lower.starts_with("data:") || lower.starts_with("file:") {
        return Err("只能打开 http:// 或 https:// 网址".into());
    }
    if t.chars().any(|c| c.is_whitespace()) {
        return Err(format!("网址不对：{t}"));
    }
    let u = format!("https://{t}");
    reqwest::Url::parse(&u).map(|u| u.to_string()).map_err(|_| format!("网址不对：{t}"))
}

fn clip(t: &str, n: usize) -> String {
    let t = t.trim();
    if t.chars().count() > n {
        format!("{}…", t.chars().take(n).collect::<String>())
    } else {
        t.to_string()
    }
}

fn s(v: &Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string()
}

#[derive(Clone)]
struct Dialog {
    kind: String,
    message: String,
}

struct Tab {
    target: String,
    session: String,
    dialog: Option<Dialog>,
    loading: bool,
    url: String,
    title: String,
}

#[derive(Default)]
struct PageSt {
    tabs: Vec<Tab>,
    cur: usize,
    /// 当前允许访问的网站
    allowed: HashSet<String>,
    /// 这一步里被拦下的跳转（网站, 网址）
    blocked: Option<(String, String)>,
    /// 这一步里浏览器发生的事
    notes: Vec<String>,
}

impl PageSt {
    fn note(&mut self, t: String) {
        if !self.notes.contains(&t) {
            self.notes.push(t);
        }
    }
    fn by_session(&mut self, s: &str) -> Option<&mut Tab> {
        self.tabs.iter_mut().find(|t| t.session == s)
    }
    fn remove_target(&mut self, target: &str) {
        if let Some(i) = self.tabs.iter().position(|t| t.target == target) {
            self.tabs.remove(i);
            if self.cur > i || self.cur >= self.tabs.len() {
                self.cur = self.cur.saturating_sub(1);
            }
        }
    }
}

/// 最近一张截图：图片像素 → 页面 CSS 像素
#[derive(Clone, Copy)]
struct Shot {
    ox: f64,
    oy: f64,
    ratio: f64,
    doc: bool,
}

struct Out {
    text: String,
    image: Option<Vec<u8>>,
}

impl Out {
    fn text(t: impl Into<String>) -> Out {
        Out { text: t.into(), image: None }
    }
}

type R = Result<Out, String>;

struct Running {
    cdp: Arc<Cdp>,
    child: Option<tokio::process::Child>,
    st: Arc<Mutex<PageSt>>,
    shot: Option<Shot>,
}

pub struct Browser {
    dir: PathBuf,
    run: tokio::sync::Mutex<Option<Running>>,
    last_used: Mutex<Instant>,
    running: AtomicBool,
    watching: AtomicBool,
    on_change: OnceLock<Box<dyn Fn(BrowserStatus) + Send + Sync>>,
}

impl Browser {
    pub fn new(dir: PathBuf) -> Arc<Browser> {
        Arc::new(Browser { dir, run: Default::default(), last_used: Mutex::new(Instant::now()), running: AtomicBool::new(false), watching: AtomicBool::new(false), on_change: OnceLock::new() })
    }

    /// 闲置 10 分钟关掉浏览器进程（第一次用时才开始看）。
    fn watch_idle(self: &Arc<Self>) {
        if self.watching.swap(true, Ordering::SeqCst) {
            return;
        }
        let w = Arc::downgrade(self);
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(30)).await;
                let Some(b) = w.upgrade() else { break };
                if b.running.load(Ordering::SeqCst) && b.last_used.lock().elapsed() > IDLE {
                    if let Ok(mut g) = b.run.try_lock() {
                        if let Some(r) = g.take() {
                            tracing::info!("浏览器闲置 10 分钟，先关掉");
                            close(r).await;
                        }
                        drop(g);
                        b.set_running(false);
                    }
                }
            }
        });
    }

    /// 状态变化时回调（连着服务器时上报）。
    pub fn set_on_change(&self, f: impl Fn(BrowserStatus) + Send + Sync + 'static) {
        let _ = self.on_change.set(Box::new(f));
    }

    fn changed(&self) {
        if let Some(f) = self.on_change.get() {
            f(self.status());
        }
    }

    fn set_running(&self, v: bool) {
        if self.running.swap(v, Ordering::SeqCst) != v {
            self.changed();
        }
    }

    pub fn profile_dir(&self) -> PathBuf {
        self.dir.join("browser").join("profile")
    }

    fn can_show() -> bool {
        limon_tools::has_gui()
    }

    pub fn status(&self) -> BrowserStatus {
        let c = Config::load(&self.dir).map(|c| c.browser).unwrap_or_default();
        BrowserStatus { enabled: c.enabled, engine: engine::describe(&self.dir), headed: c.headed, can_show: Self::can_show(), running: self.running.load(Ordering::SeqCst) }
    }

    /// 改了设置：关掉在跑的浏览器（窗口模式变了或关闭了），上报新状态。
    pub async fn settings_changed(&self, restart: bool) {
        if restart {
            self.shutdown().await;
        }
        self.changed();
    }

    pub async fn shutdown(&self) {
        let r = self.run.lock().await.take();
        if let Some(r) = r {
            close(r).await;
        }
        self.set_running(false);
    }

    /// 清除浏览器数据（登录状态、缓存）。
    pub async fn clear_data(&self) -> anyhow::Result<()> {
        self.shutdown().await;
        let p = self.profile_dir();
        if p.exists() {
            tokio::fs::remove_dir_all(&p).await?;
        }
        Ok(())
    }

    /// 服务器发来的一步（ToolCall tool=browser）。
    pub async fn call(self: &Arc<Self>, perm: Permission, a: &Value) -> ToolResult {
        self.watch_idle();
        let fail = |t: String| ToolResult { ok: false, text: t, meta: json!({}), ..Default::default() };
        let Some(mut cfg) = Config::load(&self.dir) else { return fail("还没有加入服务器".into()) };
        if !cfg.browser.enabled {
            return fail("这台电脑关闭了「允许 AI 使用浏览器」".into());
        }
        let tool = s(a, "tool");
        let args = a.get("args").cloned().unwrap_or(json!({}));
        if perm == Permission::Readonly && WRITE_TOOLS.contains(&tool.as_str()) {
            return fail("这台电脑设成了只读，浏览器只能打开、查看、截图、滚动".into());
        }
        let add = s(a, "add_always");
        if !add.is_empty() && !cfg.browser.always_sites.contains(&add) {
            cfg.browser.always_sites.push(add);
            let _ = cfg.save(&self.dir);
        }
        let mut allowed: HashSet<String> = cfg.browser.always_sites.iter().cloned().collect();
        for x in a.get("session_sites").and_then(|v| v.as_array()).into_iter().flatten() {
            if let Some(x) = x.as_str() {
                allowed.insert(x.to_string());
            }
        }
        *self.last_used.lock() = Instant::now();
        let mut g = self.run.lock().await;
        if g.as_ref().map(|r| r.cdp.is_closed()).unwrap_or(false) {
            if let Some(r) = g.take() {
                close(r).await;
            }
        }
        if g.is_none() {
            let headed = cfg.browser.headed && Self::can_show();
            match start(&self.dir, &self.profile_dir(), headed).await {
                Ok(r) => *g = Some(r),
                Err(e) => {
                    drop(g);
                    self.set_running(false);
                    return fail(format!("浏览器启动失败：{e:#}"));
                }
            }
            self.set_running(true);
        }
        let run = g.as_mut().expect("running");
        {
            let mut st = run.st.lock();
            st.allowed = allowed;
            st.blocked = None;
            st.notes.clear();
        }
        let secret = a.get("secret_fields").cloned();
        let r = run.exec(&tool, &args, secret).await;
        run.refresh().await;
        *self.last_used.lock() = Instant::now();
        run.result(&tool, r)
    }
}

async fn close(mut r: Running) {
    let _ = r.cdp.call_timeout(None, "Browser.close", json!({}), Duration::from_secs(3)).await;
    if let Some(c) = r.child.as_mut() {
        if tokio::time::timeout(Duration::from_secs(3), c.wait()).await.is_err() {
            let _ = c.kill().await;
        }
    }
}

async fn start(dir: &std::path::Path, profile: &std::path::Path, headed: bool) -> anyhow::Result<Running> {
    let exe = engine::ensure(dir).await?;
    let (child, url) = engine::launch(&exe, profile, headed).await?;
    let cdp = Cdp::connect(&url).await?;
    let st: Arc<Mutex<PageSt>> = Default::default();
    {
        let (cdp2, st2, rx) = (cdp.clone(), st.clone(), cdp.events.subscribe());
        tokio::spawn(events(cdp2, st2, rx));
    }
    let _ = cdp.call(None, "Browser.setDownloadBehavior", json!({"behavior": "deny"})).await;
    cdp.call(None, "Target.setDiscoverTargets", json!({"discover": true})).await?;
    cdp.call(None, "Target.setAutoAttach", json!({"autoAttach": true, "waitForDebuggerOnStart": true, "flatten": true})).await?;
    tokio::time::sleep(Duration::from_millis(300)).await;
    // 启动前就有的页面（接上了上次没关的浏览器）
    if let Ok(v) = cdp.call(None, "Target.getTargets", json!({})).await {
        for t in v["targetInfos"].as_array().into_iter().flatten() {
            if t["type"] == "page" && t["attached"] != true {
                let _ = cdp.call(None, "Target.attachToTarget", json!({"targetId": t["targetId"], "flatten": true})).await;
            }
        }
    }
    let mut r = Running { cdp, child, st, shot: None };
    r.ensure_tab().await.map_err(|e| anyhow::anyhow!(e))?;
    Ok(r)
}

/// 浏览器事件：标签页、弹窗、加载状态、主文档请求授权。
async fn events(cdp: Arc<Cdp>, st: Arc<Mutex<PageSt>>, mut rx: tokio::sync::broadcast::Receiver<Event>) {
    loop {
        let ev = match rx.recv().await {
            Ok(e) => e,
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(_) => break,
        };
        let p = &ev.params;
        let sess = ev.session.clone().unwrap_or_default();
        match ev.method.as_str() {
            "Target.attachedToTarget" => {
                let session = s(p, "sessionId");
                let info = &p["targetInfo"];
                let waiting = p["waitingForDebugger"] == true;
                if info["type"] != "page" {
                    if waiting {
                        cdp.fire(Some(&session), "Runtime.runIfWaitingForDebugger", json!({}));
                    }
                    continue;
                }
                let (cdp, st) = (cdp.clone(), st.clone());
                let (target, opener, url) = (s(info, "targetId"), s(info, "openerId"), s(info, "url"));
                tokio::spawn(async move { setup_tab(cdp, st, session, target, opener, url, waiting).await });
            }
            "Target.detachedFromTarget" => {
                let target = s(p, "targetId");
                let mut g = st.lock();
                let target = if target.is_empty() { g.tabs.iter().find(|t| t.session == s(p, "sessionId")).map(|t| t.target.clone()).unwrap_or_default() } else { target };
                g.remove_target(&target);
            }
            "Target.targetDestroyed" => st.lock().remove_target(&s(p, "targetId")),
            "Target.targetInfoChanged" => {
                let info = &p["targetInfo"];
                let id = s(info, "targetId");
                if let Some(t) = st.lock().tabs.iter_mut().find(|t| t.target == id) {
                    t.url = s(info, "url");
                    t.title = s(info, "title");
                }
            }
            "Inspector.targetCrashed" => st.lock().note("页面崩溃了，可以 reload 重新打开".into()),
            "Page.javascriptDialogOpening" => {
                if let Some(t) = st.lock().by_session(&sess) {
                    t.dialog = Some(Dialog { kind: s(p, "type"), message: s(p, "message") });
                }
            }
            "Page.javascriptDialogClosed" => {
                if let Some(t) = st.lock().by_session(&sess) {
                    t.dialog = None;
                }
            }
            "Page.frameStartedLoading" | "Page.frameStoppedLoading" => {
                let loading = ev.method == "Page.frameStartedLoading";
                let f = s(p, "frameId");
                if let Some(t) = st.lock().by_session(&sess) {
                    if t.target == f {
                        t.loading = loading;
                    }
                }
            }
            "Page.downloadWillBegin" => st.lock().note("页面想下载文件，已阻止（浏览器不下载文件）".into()),
            "Fetch.requestPaused" => {
                let id = s(p, "requestId");
                let url = s(&p["request"], "url");
                let frame = s(p, "frameId");
                let mut g = st.lock();
                let main = g.tabs.iter().any(|t| t.session == sess && t.target == frame);
                let site = site_of(&url);
                let ok = !main || site.is_empty() || g.allowed.contains(&site);
                if ok {
                    drop(g);
                    cdp.fire(Some(&sess), "Fetch.continueRequest", json!({"requestId": id}));
                } else {
                    g.note(format!("页面要跳转到 {site}，这个网站还没有授权，已拦下"));
                    g.blocked = Some((site, url));
                    drop(g);
                    cdp.fire(Some(&sess), "Fetch.failRequest", json!({"requestId": id, "errorReason": "Aborted"}));
                }
            }
            _ => {}
        }
    }
}

async fn setup_tab(cdp: Arc<Cdp>, st: Arc<Mutex<PageSt>>, session: String, target: String, opener: String, url: String, waiting: bool) {
    {
        let mut g = st.lock();
        if g.tabs.iter().any(|t| t.target == target) {
            return;
        }
        if g.tabs.len() >= MAX_TABS {
            g.note("已有 8 个标签页，页面要打开的新窗口没有打开，请先关闭不用的标签页".into());
            drop(g);
            cdp.fire(None, "Target.closeTarget", json!({"targetId": target}));
            return;
        }
        g.tabs.push(Tab { target: target.clone(), session: session.clone(), dialog: None, loading: false, url, title: String::new() });
        g.cur = g.tabs.len() - 1;
        if !opener.is_empty() {
            let n = g.tabs.len();
            g.note(format!("页面打开了新标签页 [{n}]，已切换过去"));
        }
    }
    // 新窗口等着调试器放行：这些命令按顺序一起发，放行后浏览器才会回应前面的命令
    let ss = Some(session.as_str());
    let (a, b, c, d) = futures::join!(
        cdp.call(ss, "Page.enable", json!({})),
        cdp.call(ss, "Page.addScriptToEvaluateOnNewDocument", json!({"source": AGENT_JS})),
        cdp.call(ss, "Fetch.enable", json!({"patterns": [{"urlPattern": "*", "resourceType": "Document", "requestStage": "Request"}]})),
        async {
            if waiting {
                cdp.call(ss, "Runtime.runIfWaitingForDebugger", json!({})).await.map(|_| json!({}))
            } else {
                Ok(json!({}))
            }
        }
    );
    for r in [a, b, c, d] {
        if let Err(e) = r {
            tracing::debug!("标签页初始化：{e:#}");
        }
    }
}

impl Running {
    fn cur(&self) -> Option<(String, String)> {
        let g = self.st.lock();
        g.tabs.get(g.cur).map(|t| (t.target.clone(), t.session.clone()))
    }

    fn dialog_of(&self, target: &str) -> Option<Dialog> {
        self.st.lock().tabs.iter().find(|t| t.target == target).and_then(|t| t.dialog.clone())
    }

    fn loading(&self, target: &str) -> bool {
        self.st.lock().tabs.iter().find(|t| t.target == target).map(|t| t.loading).unwrap_or(false)
    }

    fn blocked(&self) -> bool {
        self.st.lock().blocked.is_some()
    }

    /// 新建一个标签页并等它就绪。
    async fn new_tab(&mut self) -> Result<(String, String), String> {
        let v = self.cdp.call(None, "Target.createTarget", json!({"url": "about:blank"})).await.map_err(|e| format!("新建标签页失败：{e}"))?;
        let id = s(&v, "targetId");
        for _ in 0..50 {
            {
                let mut g = self.st.lock();
                if let Some(i) = g.tabs.iter().position(|t| t.target == id) {
                    g.cur = i;
                    return Ok((g.tabs[i].target.clone(), g.tabs[i].session.clone()));
                }
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        Err("新建标签页超时".into())
    }

    async fn ensure_tab(&mut self) -> Result<(String, String), String> {
        for _ in 0..20 {
            if let Some(c) = self.cur() {
                return Ok(c);
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        self.new_tab().await
    }

    /// 在页面里执行注入脚本命令。页面被 JS 弹窗挂住时返回 DIALOG。
    async fn js(&self, target: &str, session: &str, cmd: &str, args: Value, limit_ms: u64) -> Result<Value, String> {
        let j = serde_json::to_string(&json!({"cmd": cmd, "args": args}).to_string()).unwrap_or_default();
        let expr = format!("window.__limonAgent ? window.__limonAgent.exec({j}) : '__NOAGENT__'");
        for attempt in 0..2 {
            let fut = self.cdp.call_timeout(Some(session), "Runtime.evaluate", json!({"expression": expr, "awaitPromise": true, "returnByValue": true}), Duration::from_millis(limit_ms));
            tokio::pin!(fut);
            let r = loop {
                tokio::select! {
                    r = &mut fut => break r,
                    _ = tokio::time::sleep(Duration::from_millis(100)) => {
                        if self.dialog_of(target).is_some() {
                            return Err(DIALOG.into());
                        }
                    }
                }
            };
            let v = r.map_err(|e| {
                let e = e.to_string();
                if e.contains("context") || e.contains("Inspected target navigated") {
                    "页面正在跳转，请稍后再试".to_string()
                } else if e.contains("没有响应") {
                    "页面没有响应（超时）".to_string()
                } else {
                    format!("页面脚本出错：{e}")
                }
            })?;
            if let Some(ex) = v.get("exceptionDetails") {
                let msg = ex.pointer("/exception/description").and_then(|x| x.as_str()).or_else(|| ex.get("text").and_then(|x| x.as_str())).unwrap_or("未知错误");
                return Err(format!("页面脚本出错：{}", clip(msg, 300)));
            }
            let out = v.pointer("/result/value").and_then(|x| x.as_str()).unwrap_or("");
            if out == "__NOAGENT__" {
                if attempt == 0 {
                    // 浏览器接管前就打开的页面：补注入一次
                    let _ = self.cdp.call(Some(session), "Runtime.evaluate", json!({"expression": AGENT_JS})).await;
                    continue;
                }
                return Err("页面还没准备好，请稍后再试".into());
            }
            return serde_json::from_str::<Value>(out).map_err(|_| "页面返回的结果无法解析".to_string());
        }
        Err("页面还没准备好，请稍后再试".into())
    }

    /// 执行命令；结果 ok:false 时转成 Err(原因)。
    async fn agent(&self, target: &str, session: &str, cmd: &str, args: Value, limit_ms: u64) -> Result<Value, String> {
        let v = self.js(target, session, cmd, args, limit_ms).await?;
        if v.get("ok").and_then(|x| x.as_bool()) == Some(false) {
            let t = s(&v, "text");
            return Err(if t.is_empty() { "操作失败".into() } else { t });
        }
        Ok(v)
    }

    async fn read_cmd(&mut self, cmd: &str, args: Value) -> R {
        let (t, ss) = self.ensure_tab().await?;
        if self.dialog_of(&t).is_some() {
            return Err("页面有挂起的弹窗，页面脚本暂停了，请先用 browser_dialog 处理".into());
        }
        match self.agent(&t, &ss, cmd, args, 30_000).await {
            Ok(r) => Ok(Out::text(s(&r, "text"))),
            Err(e) if e == DIALOG => Err("执行中页面弹出了弹窗，请先用 browser_dialog 处理".into()),
            Err(e) => Err(e),
        }
    }

    async fn snapshot_text(&self, t: &str, ss: &str) -> String {
        match self.agent(t, ss, "snapshot", json!({"max_chars": SNAP_CHARS}), 20_000).await {
            Ok(r) => s(&r, "text"),
            Err(e) if e == DIALOG => String::new(),
            Err(e) => format!("（读取页面结构失败：{e}）"),
        }
    }

    /// 等加载完成，返回是否超时。
    async fn wait_load(&self, t: &str, limit_ms: u64) -> bool {
        let mut waited = 0;
        loop {
            if self.dialog_of(t).is_some() || self.blocked() || !self.loading(t) {
                return false;
            }
            waited += 100;
            if waited > limit_ms {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    fn url_of(&self, t: &str) -> String {
        self.st.lock().tabs.iter().find(|x| x.target == t).map(|x| x.url.clone()).unwrap_or_default()
    }

    /// 写操作之后：等加载、稳定，再取快照；地址变了在前面说明。
    async fn after_action(&self, t: &str, ss: &str, before: String, action: String) -> R {
        tokio::time::sleep(Duration::from_millis(150)).await;
        self.wait_load(t, 15_000).await;
        if self.dialog_of(t).is_some() || self.blocked() {
            return Ok(Out::text(action));
        }
        // 页面打开了新标签页：等它加载完，快照新标签页
        let (t, ss) = match self.cur() {
            Some((nt, nss)) if nt != t => {
                tokio::time::sleep(Duration::from_millis(300)).await;
                self.wait_load(&nt, 15_000).await;
                (nt, nss)
            }
            _ => (t.to_string(), ss.to_string()),
        };
        if self.dialog_of(&t).is_some() {
            return Ok(Out::text(action));
        }
        let _ = self.js(&t, &ss, "settle", json!({"max": 3000}), 8_000).await;
        let snap = self.snapshot_text(&t, &ss).await;
        let after = self.url_of(&t);
        let mut out = String::new();
        if after != before {
            out.push_str(&format!("页面已跳转到 {after}\n"));
        }
        out.push_str(&action);
        if !snap.is_empty() {
            out.push('\n');
            out.push_str(&snap);
        }
        Ok(Out::text(out))
    }

    async fn act(&mut self, cmd: &str, args: Value) -> R {
        let (t, ss) = self.ensure_tab().await?;
        if self.dialog_of(&t).is_some() {
            return Err("页面有挂起的弹窗，请先用 browser_dialog 处理".into());
        }
        let before = self.url_of(&t);
        let action = match self.agent(&t, &ss, cmd, args, 20_000).await {
            Ok(r) => s(&r, "text"),
            Err(e) if e == DIALOG => "已执行，页面弹出了一个弹窗".into(),
            Err(e) => return Err(e),
        };
        self.after_action(&t, &ss, before, action).await
    }

    async fn coord_args(&mut self, args: &Value) -> Value {
        let mut a = args.clone();
        if !s(args, "ref").is_empty() {
            return a;
        }
        if let (Some(x), Some(y), Some(m)) = (args["x"].as_f64(), args["y"].as_f64(), self.shot) {
            let (cx, mut cy) = (m.ox + x * m.ratio, m.oy + y * m.ratio);
            if m.doc {
                if let Some((t, ss)) = self.cur() {
                    if let Ok(st) = self.agent(&t, &ss, "state", json!({}), 5_000).await {
                        cy -= st["scroll_y"].as_f64().unwrap_or(0.0);
                    }
                }
            }
            a["x"] = json!(cx);
            a["y"] = json!(cy);
        }
        a
    }

    async fn exec(&mut self, tool: &str, args: &Value, secret: Option<Value>) -> R {
        match tool {
            "navigate" => self.navigate(args).await,
            "tabs" => self.tabs_tool(args).await,
            "state" => self.read_cmd("state", json!({})).await,
            "snapshot" => self.read_cmd("snapshot", args.clone()).await,
            "find" => self.read_cmd("find", args.clone()).await,
            "get_text" => self.read_cmd("text", args.clone()).await,
            "console" => self.read_cmd("console", args.clone()).await,
            "evaluate" => self.read_cmd("evaluate", args.clone()).await,
            "screenshot" => self.screenshot(args).await,
            "click" => {
                let a = self.coord_args(args).await;
                self.act("click", a).await
            }
            "hover" => {
                let a = self.coord_args(args).await;
                self.act("hover", a).await
            }
            "type" => self.act("type", args.clone()).await,
            "fill_form" => self.act("fill", args.clone()).await,
            "select" => self.act("select", args.clone()).await,
            "press_key" => self.act("press", args.clone()).await,
            "scroll" => self.act("scroll", args.clone()).await,
            "wait_for" => self.wait_for(args).await,
            "dialog" => self.dialog_tool(args).await,
            "fill_secret" => self.fill_secret(secret.unwrap_or(json!([]))).await,
            _ => Err(format!("这个版本的 Limon Worker 不支持 browser_{tool}")),
        }
    }

    async fn finish_load(&self, t: &str, ss: &str) -> R {
        tokio::time::sleep(Duration::from_millis(200)).await;
        let timed_out = self.wait_load(t, 30_000).await;
        if self.blocked() {
            return Err("这个网站还没有授权".into());
        }
        if self.dialog_of(t).is_some() {
            return Ok(Out::text("页面已打开"));
        }
        let _ = self.js(t, ss, "settle", json!({"max": 3000}), 8_000).await;
        let snap = self.snapshot_text(t, ss).await;
        let mut out = String::new();
        if timed_out {
            out.push_str("页面还没完全加载完（已等 30 秒），以下是当前内容\n");
        }
        out.push_str(&snap);
        Ok(Out::text(out))
    }

    async fn open_url(&self, t: &str, ss: &str, raw: &str) -> R {
        let u = normalize(raw)?;
        let site = site_of(&u);
        if !site.is_empty() && !self.st.lock().allowed.contains(&site) {
            self.st.lock().blocked = Some((site, u));
            return Err("这个网站还没有授权".into());
        }
        let v = self.cdp.call(Some(ss), "Page.navigate", json!({"url": u})).await.map_err(|e| format!("打开失败：{e}"))?;
        let err = s(&v, "errorText");
        if self.blocked() {
            return Err("这个网站还没有授权".into());
        }
        if !err.is_empty() && err != "net::ERR_ABORTED" {
            return Err(format!("打开失败：{err}"));
        }
        self.finish_load(t, ss).await
    }

    async fn dismiss_dialog(&self, t: &str, ss: &str) {
        if self.dialog_of(t).is_some() {
            let _ = self.cdp.call(Some(ss), "Page.handleJavaScriptDialog", json!({"accept": false})).await;
        }
    }

    async fn navigate(&mut self, args: &Value) -> R {
        if let Some(n) = args["tab"].as_u64() {
            let i = n.saturating_sub(1) as usize;
            if i >= self.st.lock().tabs.len() {
                return Err(format!("没有标签页 {n}"));
            }
            self.select(i).await;
        }
        if args["new_tab"].as_bool() == Some(true) {
            if self.st.lock().tabs.len() >= MAX_TABS {
                return Err("最多 8 个标签页，请先关闭不用的".into());
            }
            self.new_tab().await?;
        }
        let (t, ss) = self.ensure_tab().await?;
        self.dismiss_dialog(&t, &ss).await;
        let url = s(args, "url");
        let flag = |k: &str| args[k].as_bool() == Some(true) || url == k;
        if flag("back") || flag("forward") {
            let back = flag("back");
            let h = self.cdp.call(Some(&ss), "Page.getNavigationHistory", json!({})).await.map_err(|e| e.to_string())?;
            let idx = h["currentIndex"].as_i64().unwrap_or(0) + if back { -1 } else { 1 };
            let entries = h["entries"].as_array().cloned().unwrap_or_default();
            let Some(e) = (idx >= 0).then(|| entries.get(idx as usize)).flatten() else {
                return Err(if back { "没有可以后退的页面".into() } else { "没有可以前进的页面".into() });
            };
            self.cdp.call(Some(&ss), "Page.navigateToHistoryEntry", json!({"entryId": e["id"]})).await.map_err(|e| e.to_string())?;
            return self.finish_load(&t, &ss).await;
        }
        if flag("reload") {
            self.cdp.call(Some(&ss), "Page.reload", json!({})).await.map_err(|e| e.to_string())?;
            return self.finish_load(&t, &ss).await;
        }
        self.open_url(&t, &ss, &url).await
    }

    async fn select(&mut self, i: usize) {
        let target = {
            let mut g = self.st.lock();
            g.cur = i;
            g.tabs.get(i).map(|t| t.target.clone())
        };
        if let Some(target) = target {
            let _ = self.cdp.call(None, "Target.activateTarget", json!({"targetId": target})).await;
        }
    }

    /// 刷新各标签页的网址和标题（浏览器的标签页事件里标题常常还是网址）。
    async fn refresh(&self) {
        let Ok(v) = self.cdp.call_timeout(None, "Target.getTargets", json!({}), Duration::from_secs(3)).await else { return };
        let mut g = self.st.lock();
        for i in v["targetInfos"].as_array().into_iter().flatten() {
            let id = s(i, "targetId");
            if let Some(t) = g.tabs.iter_mut().find(|t| t.target == id) {
                t.url = s(i, "url");
                t.title = s(i, "title");
            }
        }
    }

    fn tab_list(&self) -> String {
        let g = self.st.lock();
        g.tabs
            .iter()
            .enumerate()
            .map(|(i, t)| {
                let title = if t.title.trim().is_empty() { "(无标题)".to_string() } else { clip(&t.title, 80) };
                let url = if t.url.is_empty() { "about:blank" } else { &t.url };
                format!("[{}] {} — {}{}", i + 1, title, url, if i == g.cur { "（当前）" } else { "" })
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    async fn tabs_tool(&mut self, args: &Value) -> R {
        let action = s(args, "action");
        let idx = |n: &Value| n.as_u64().map(|n| n.saturating_sub(1) as usize);
        let count = self.st.lock().tabs.len();
        match action.as_str() {
            "" | "list" => {
                self.refresh().await;
                Ok(Out::text(self.tab_list()))
            }
            "new" => {
                if count >= MAX_TABS {
                    return Err("最多 8 个标签页，请先关闭不用的".into());
                }
                let (t, ss) = self.new_tab().await?;
                let url = s(args, "url");
                if url.is_empty() {
                    return Ok(Out::text(self.tab_list()));
                }
                let r = self.open_url(&t, &ss, &url).await?;
                Ok(Out::text(format!("{}\n\n{}", self.tab_list(), r.text)))
            }
            "select" => {
                let Some(i) = idx(&args["tab"]).filter(|i| *i < count) else { return Err("没有这个标签页".into()) };
                self.select(i).await;
                let (t, ss) = self.ensure_tab().await?;
                let snap = if self.dialog_of(&t).is_some() { String::new() } else { self.snapshot_text(&t, &ss).await };
                Ok(Out::text(format!("{}\n\n{}", self.tab_list(), snap)))
            }
            "close" => {
                let i = idx(&args["tab"]).unwrap_or(self.st.lock().cur);
                let target = self.st.lock().tabs.get(i).map(|t| t.target.clone());
                let Some(target) = target else { return Err("没有这个标签页".into()) };
                let _ = self.cdp.call(None, "Target.closeTarget", json!({"targetId": target})).await;
                self.st.lock().remove_target(&target);
                if self.st.lock().tabs.is_empty() {
                    self.new_tab().await?;
                }
                Ok(Out::text(self.tab_list()))
            }
            _ => Err(format!("不支持的 action：{action}")),
        }
    }

    async fn screenshot(&mut self, args: &Value) -> R {
        let (t, ss) = self.ensure_tab().await?;
        if self.dialog_of(&t).is_some() {
            return Err("页面有挂起的弹窗，请先用 browser_dialog 处理".into());
        }
        let st = self.agent(&t, &ss, "state", json!({}), 10_000).await?;
        let css_w = st["viewport"]["width"].as_f64().unwrap_or(0.0);
        if css_w <= 0.0 {
            return Err("页面还没准备好，截不了图".into());
        }
        let full = args["full_page"].as_bool() == Some(true);
        let rf = s(args, "ref");
        let mut rect: Option<(f64, f64, f64, f64)> = None;
        if !rf.is_empty() && !full {
            let r = self.agent(&t, &ss, "rect", json!({"ref": rf}), 10_000).await.map_err(|e| if e == DIALOG { "页面弹出了弹窗，请先用 browser_dialog 处理".to_string() } else { e })?;
            let g = |k: &str| r["rect"][k].as_f64().unwrap_or(0.0);
            rect = Some((g("left"), g("top"), g("width"), g("height")));
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
        let _ = self.cdp.call(Some(&ss), "Page.bringToFront", json!({})).await;
        let mut p = json!({"format": "png"});
        if full {
            let h = st["height"].as_f64().unwrap_or(0.0).clamp(1.0, 12_000.0);
            p = json!({"format": "png", "captureBeyondViewport": true, "clip": {"x": 0, "y": 0, "width": css_w, "height": h, "scale": 1}});
        }
        let v = self.cdp.call_timeout(Some(&ss), "Page.captureScreenshot", p, Duration::from_secs(30)).await.map_err(|e| format!("截图失败：{e}"))?;
        let png = limon_crypto::unb64(&s(&v, "data")).map_err(|_| "截图失败：数据不对".to_string())?;
        let rf2 = rf.clone();
        let (jpeg, shot, nw, nh, desc) = tokio::task::spawn_blocking(move || -> Result<_, String> {
            let mut img = image::load_from_memory(&png).map_err(|e| format!("截图失败：{e}"))?;
            let k = (img.width() as f64 / css_w).max(0.1);
            let (mut ox, mut oy) = (0.0, 0.0);
            let mut desc = if full { "整页".to_string() } else { "可见区域".to_string() };
            if let Some((l, t, w, h)) = rect {
                let x0 = (l * k).floor().max(0.0) as u32;
                let y0 = (t * k).floor().max(0.0) as u32;
                let x1 = ((l + w) * k).ceil().min(img.width() as f64) as u32;
                let y1 = ((t + h) * k).ceil().min(img.height() as f64) as u32;
                if x1 < x0 + 2 || y1 < y0 + 2 {
                    return Err(format!("元素 {rf2} 不在可见区域内，截不到"));
                }
                img = img.crop_imm(x0, y0, x1 - x0, y1 - y0);
                ox = x0 as f64 / k;
                oy = y0 as f64 / k;
                desc = format!("元素 {rf2}");
            }
            let (w, h) = (img.width() as f64, img.height() as f64);
            let sc = (1280.0 / w.max(h)).min(1.0);
            let (nw, nh) = (((w * sc).round() as u32).max(1), ((h * sc).round() as u32).max(1));
            if sc < 1.0 {
                img = img.resize_exact(nw, nh, image::imageops::FilterType::Triangle);
            }
            let mut buf = std::io::Cursor::new(Vec::new());
            image::codecs::jpeg::JpegEncoder::new_with_quality(&mut buf, 80).encode_image(&img.to_rgb8()).map_err(|e| format!("截图编码失败：{e}"))?;
            Ok((buf.into_inner(), Shot { ox, oy, ratio: (w / k) / nw as f64, doc: full }, nw, nh, desc))
        })
        .await
        .map_err(|_| "截图失败".to_string())??;
        self.shot = Some(shot);
        Ok(Out { text: format!("截图（{desc}）尺寸 {nw}×{nh}。browser_click / browser_hover 的 x、y 坐标按这张图的像素。"), image: Some(jpeg) })
    }

    async fn wait_for(&mut self, args: &Value) -> R {
        let text = s(args, "text");
        let gone = s(args, "text_gone");
        let secs = args["seconds"].as_f64().unwrap_or(if text.is_empty() && gone.is_empty() { 1.0 } else { 30.0 }).clamp(0.0, 30.0);
        let limit = Duration::from_secs_f64(secs);
        let start = Instant::now();
        if text.is_empty() && gone.is_empty() {
            tokio::time::sleep(limit).await;
            return Ok(Out::text(format!("已等待 {secs} 秒")));
        }
        loop {
            let (t, ss) = self.ensure_tab().await?;
            if self.dialog_of(&t).is_some() {
                return Err("页面弹出了弹窗，请先用 browser_dialog 处理".into());
            }
            if let Ok(r) = self.agent(&t, &ss, "has_text", json!({"text": text, "text_gone": gone}), 5_000).await {
                let ok_text = text.is_empty() || r["found"].as_bool() == Some(true);
                let ok_gone = gone.is_empty() || r["gone"].as_bool() == Some(true);
                if ok_text && ok_gone {
                    let mut m = vec![];
                    if !text.is_empty() {
                        m.push(format!("页面已出现「{text}」"));
                    }
                    if !gone.is_empty() {
                        m.push(format!("「{gone}」已消失"));
                    }
                    return Ok(Out::text(m.join("，")));
                }
            }
            if start.elapsed() >= limit {
                let what = if !text.is_empty() { format!("页面上还没有出现「{text}」") } else { format!("「{gone}」还在页面上") };
                return Err(format!("等了 {secs} 秒，{what}"));
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
    }

    async fn dialog_tool(&mut self, args: &Value) -> R {
        let (t, ss) = self.ensure_tab().await?;
        let Some(d) = self.dialog_of(&t) else { return Err("现在没有挂起的弹窗".into()) };
        let accept = args["accept"].as_bool().unwrap_or(true);
        let mut p = json!({"accept": accept});
        if let Some(x) = args.get("prompt_text").and_then(|x| x.as_str()) {
            p["promptText"] = json!(x);
        }
        let before = self.url_of(&t);
        self.cdp.call(Some(&ss), "Page.handleJavaScriptDialog", p).await.map_err(|e| format!("处理弹窗失败：{e}"))?;
        if let Some(tab) = self.st.lock().tabs.iter_mut().find(|x| x.target == t) {
            tab.dialog = None;
        }
        let what = match d.kind.as_str() {
            "alert" => "已关闭提示框",
            _ if accept => "已确定弹窗",
            _ => "已取消弹窗",
        };
        self.after_action(&t, &ss, before, format!("{what}「{}」", clip(&d.message, 100))).await
    }

    /// 用户在填写卡片里提交的登录信息：直接填进输入框，不回显内容。
    async fn fill_secret(&mut self, fields: Value) -> R {
        let (t, ss) = self.ensure_tab().await?;
        if self.dialog_of(&t).is_some() {
            return Err("页面有挂起的弹窗，请先用 browser_dialog 处理".into());
        }
        let before = self.url_of(&t);
        let mut done = Vec::new();
        for f in fields.as_array().into_iter().flatten() {
            let r = self.agent(&t, &ss, "secret", json!({"ref": f["ref"], "value": f["value"]}), 20_000).await.map_err(|e| if e == DIALOG { "页面弹出了弹窗，请先用 browser_dialog 处理".to_string() } else { e })?;
            done.push(s(&r, "text").trim_start_matches("已填写 ").to_string());
        }
        if done.is_empty() {
            return Err("没有要填写的内容".into());
        }
        self.after_action(&t, &ss, before, format!("已填写：{}", done.join("、"))).await
    }

    fn dialog_hint(&self) -> Option<String> {
        let g = self.st.lock();
        g.tabs.get(g.cur).and_then(|t| t.dialog.as_ref()).map(|d| format!("页面有一个弹窗：{}「{}」，用 browser_dialog 处理", d.kind, clip(&d.message, 200)))
    }

    fn result(&self, tool: &str, r: R) -> ToolResult {
        let (notes, blocked, url, title) = {
            let g = self.st.lock();
            let t = g.tabs.get(g.cur);
            (g.notes.join("\n"), g.blocked.clone(), t.map(|t| t.url.clone()).unwrap_or_default(), t.map(|t| t.title.clone()).unwrap_or_default())
        };
        let mut meta = json!({"url": url, "title": title});
        if let Some((site, u)) = blocked {
            meta["need_site"] = json!(site);
            meta["url"] = json!(u);
            return ToolResult { ok: false, text: format!("要访问 {site}，需要用户授权"), meta, ..Default::default() };
        }
        let (ok, mut text, image) = match r {
            Ok(o) => (true, o.text, o.image),
            Err(e) => (false, e, None),
        };
        if !notes.is_empty() {
            text = format!("{notes}\n{text}");
        }
        if tool != "dialog" {
            if let Some(h) = self.dialog_hint() {
                text = format!("{}\n{h}", text.trim_end());
            }
        }
        ToolResult {
            ok,
            text: text.trim().to_string(),
            images: image.map(|d| vec![InlineFile { name: "browser.jpg".into(), mime: "image/jpeg".into(), data: limon_crypto::b64(&d) }]).unwrap_or_default(),
            meta,
            ..Default::default()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sites() {
        assert_eq!(site_of("https://www.Example.com/a?b"), "example.com");
        assert_eq!(site_of("http://192.168.1.1:8080/"), "192.168.1.1:8080");
        assert_eq!(site_of("http://192.168.1.1/"), "192.168.1.1");
        assert_eq!(site_of("https://nas.local:443/"), "nas.local");
        assert_eq!(site_of("about:blank"), "");
    }

    #[test]
    fn urls() {
        assert_eq!(normalize("example.com").unwrap(), "https://example.com/");
        assert_eq!(normalize("http://192.168.1.1").unwrap(), "http://192.168.1.1/");
        assert!(normalize("file:///etc/passwd").is_err());
        assert!(normalize("javascript:alert(1)").is_err());
        assert!(normalize("a b").is_err());
    }
}

/// 用本机 Chrome 实测：cargo test -p limon-worker live_chrome -- --ignored --nocapture
#[cfg(test)]
mod live {
    use super::*;

    const PAGE: &str = r#"<!doctype html><html><head><title>路由器登录</title></head><body>
<h1>管理页面</h1>
<form onsubmit="document.getElementById('out').textContent='已登录 '+document.getElementById('u').value+' '+document.getElementById('p').value.length;return false">
<label>用户名 <input id="u" name="u"></label>
<label>密码 <input id="p" type="password" name="p"></label>
<button type="submit">登录</button></form>
<div id="out"></div>
<button onclick="document.getElementById('out').textContent=confirm('确定重启吗')?'重启了':'没重启'">重启</button>
<a href="OTHER/">去另一个网站</a>
<a href="/two" target="_blank">新窗口</a>
</body></html>"#;

    async fn serve(other: String) -> u16 {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        let page = PAGE.replace("OTHER", &other);
        let app = axum::Router::new()
            .route("/", axum::routing::get(move || { let p = page.clone(); async move { axum::response::Html(p) } }))
            .route("/two", axum::routing::get(|| async { axum::response::Html("<title>第二页</title><p>第二页内容</p>") }));
        tokio::spawn(async move { axum::serve(l, app).await.unwrap() });
        port
    }

    #[tokio::test]
    #[ignore]
    async fn live_chrome() {
        let dir = std::env::temp_dir().join(format!("limon-browser-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let cfg = Config { worker_id: "w".into(), sign_key: "k".into(), ..Default::default() };
        cfg.save(&dir).unwrap();
        let other = serve(String::new()).await;
        let port = serve(format!("http://127.0.0.1:{other}")).await;
        let site = format!("127.0.0.1:{port}");
        let b = Browser::new(dir.clone());
        let call = |tool: &str, args: Value, sites: Vec<String>| {
            let b = b.clone();
            let a = json!({"tool": tool, "args": args, "session_sites": sites});
            async move {
                let r = b.call(Permission::Full, &a).await;
                println!("== {} ok={} meta={}\n{}\n", a["tool"], r.ok, r.meta, r.text);
                r
            }
        };
        let url = format!("http://{site}/");
        let r = call("navigate", json!({"url": url}), vec![]).await;
        assert_eq!(r.meta["need_site"], json!(site));
        let r = call("navigate", json!({"url": url}), vec![site.clone()]).await;
        assert!(r.ok && r.text.contains("登录"), "{}", r.text);
        let snap = r.text.clone();
        let refof = |name: &str| -> String {
            let line = snap.lines().find(|l| l.contains(name)).unwrap_or_else(|| panic!("找不到 {name}"));
            let i = line.find("[ref=").unwrap();
            line[i + 5..].split(']').next().unwrap().to_string()
        };
        let (u, p, login, reboot, link, popup) = (refof("用户名"), refof("密码"), refof("button \"登录\""), refof("重启"), refof("去另一个网站"), refof("新窗口"));
        let r = call("type", json!({"ref": p, "text": "x", "summary": "s"}), vec![site.clone()]).await;
        assert!(!r.ok, "密码框不许 AI 输入");
        let r = call("fill_secret", json!({"fields": [u, p]}), vec![site.clone()]).await;
        assert!(!r.ok || r.text.contains("没有要填写"));
        let mut a = json!({"tool": "fill_secret", "args": {}, "session_sites": [site], "secret_fields": [{"ref": u, "value": "admin"}, {"ref": p, "value": "s3cret!"}]});
        let r = b.call(Permission::Full, &a).await;
        println!("== fill_secret {}\n{}", r.ok, r.text);
        assert!(r.ok && !r.text.contains("s3cret"));
        let r = call("click", json!({"ref": login, "summary": "登录"}), vec![site.clone()]).await;
        assert!(r.ok, "{}", r.text);
        let r = call("get_text", json!({}), vec![site.clone()]).await;
        assert!(r.text.contains("已登录 admin 7"), "{}", r.text);
        let r = call("click", json!({"ref": reboot, "summary": "重启"}), vec![site.clone()]).await;
        assert!(r.text.contains("弹窗"), "{}", r.text);
        let r = call("dialog", json!({"accept": true}), vec![site.clone()]).await;
        assert!(r.ok, "{}", r.text);
        let r = call("get_text", json!({}), vec![site.clone()]).await;
        assert!(r.text.contains("重启了"), "{}", r.text);
        let r = call("screenshot", json!({}), vec![site.clone()]).await;
        assert!(r.ok && r.images.len() == 1);
        let r = call("click", json!({"x": 10, "y": 10, "summary": "点左上角"}), vec![site.clone()]).await;
        assert!(r.ok, "{}", r.text);
        let r = call("click", json!({"ref": popup, "summary": "新窗口"}), vec![site.clone()]).await;
        assert!(r.text.contains("新标签页") && r.text.contains("第二页"), "{}", r.text);
        let r = call("tabs", json!({"action": "list"}), vec![site.clone()]).await;
        assert!(r.text.contains("[2]"));
        let r = call("tabs", json!({"action": "close"}), vec![site.clone()]).await;
        assert!(r.ok);
        let r = call("click", json!({"ref": link, "summary": "跳到别的网站"}), vec![site.clone()]).await;
        assert_eq!(r.meta["need_site"], json!(format!("127.0.0.1:{other}")), "{}", r.text);
        a["tool"] = json!("state");
        let r = b.call(Permission::Full, &json!({"tool": "state", "args": {}, "session_sites": [site]})).await;
        assert!(r.meta["url"].as_str().unwrap().contains(&port.to_string()), "被拦下后应留在原页面");
        let r = b.call(Permission::Readonly, &json!({"tool": "click", "args": {"ref": login}, "session_sites": [site]})).await;
        assert!(!r.ok);
        let r = b.call(Permission::Full, &json!({"tool": "navigate", "args": {"url": format!("http://127.0.0.1:{other}/")}, "session_sites": [site], "add_always": format!("127.0.0.1:{other}")})).await;
        assert!(r.ok, "{}", r.text);
        assert!(Config::load(&dir).unwrap().browser.always_sites.contains(&format!("127.0.0.1:{other}")));
        b.shutdown().await;
        let _ = std::fs::remove_dir_all(&dir);
    }
}
