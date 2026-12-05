//! 对话区：WebKitGTK 6.0 加载共用渲染器 renderer.html（docs/renderer.md）。
//! 网页 → 宿主走 window.webkit.messageHandlers.limon；宿主 → 网页用 evaluate_javascript 调 window.limon.*。
//! 只允许加载渲染器自己，其他导航一律拦下，http / https 链接交给系统浏览器。

use gtk::{gdk, gio, prelude::*};
use serde_json::Value;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use webkit::prelude::*;

pub fn renderer_path() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("LIMON_RENDERER").map(PathBuf::from).filter(|p| p.exists()) {
        return Some(p);
    }
    let mut cands = vec![];
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            cands.push(d.join("renderer.html"));
            cands.push(d.join("../share/limon/renderer.html"));
        }
    }
    cands.push(PathBuf::from("/usr/share/limon/renderer.html"));
    cands.push(PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../shared/renderer/dist/renderer.html")));
    cands.into_iter().find(|p| p.exists()).map(|p| p.canonicalize().unwrap_or(p))
}

type MsgHandler = Rc<dyn Fn(Value)>;

pub struct Renderer {
    pub view: webkit::WebView,
    ready: Cell<bool>,
    uri: String,
    on_msg: RefCell<Option<MsgHandler>>,
}

impl Renderer {
    pub fn new() -> Rc<Renderer> {
        let ucm = webkit::UserContentManager::new();
        ucm.register_script_message_handler("limon", None);
        let settings = webkit::Settings::new();
        settings.set_enable_developer_extras(std::env::var_os("LIMON_DEVTOOLS").is_some());
        settings.set_allow_file_access_from_file_urls(false);
        settings.set_allow_universal_access_from_file_urls(false);
        settings.set_javascript_can_access_clipboard(false);
        settings.set_javascript_can_open_windows_automatically(false);
        settings.set_enable_back_forward_navigation_gestures(false);
        settings.set_media_playback_requires_user_gesture(true);
        let view = webkit::WebView::builder().user_content_manager(&ucm).settings(&settings).build();
        view.set_vexpand(true);
        view.set_hexpand(true);
        view.set_background_color(&gdk::RGBA::new(0.0, 0.0, 0.0, 0.0));

        let path = renderer_path();
        let uri = path.as_ref().map(|p| gio::File::for_path(p).uri().to_string()).unwrap_or_default();
        let r = Rc::new(Renderer { view: view.clone(), ready: Cell::new(false), uri: uri.clone(), on_msg: RefCell::new(None) });

        let w = Rc::downgrade(&r);
        ucm.connect_script_message_received(Some("limon"), move |_, v| {
            let Some(r) = w.upgrade() else { return };
            let text = v.to_str().to_string();
            let msg: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
            if msg.get("type").and_then(|t| t.as_str()) == Some("ready") {
                r.ready.set(true);
            }
            let cb = r.on_msg.borrow().clone();
            if let Some(cb) = cb {
                cb(msg);
            }
        });

        // 导航拦截
        let base = uri.clone();
        view.connect_decide_policy(move |_, decision, kind| {
            if !matches!(kind, webkit::PolicyDecisionType::NavigationAction | webkit::PolicyDecisionType::NewWindowAction) {
                return false;
            }
            let Some(nav) = decision.downcast_ref::<webkit::NavigationPolicyDecision>() else { return false };
            let Some(action) = nav.navigation_action() else { return false };
            let target = action.request().and_then(|r| r.uri()).map(|u| u.to_string()).unwrap_or_default();
            let same = target == base || target.starts_with(&format!("{base}#"));
            // 代码预览的 sandbox iframe（srcdoc / blob）
            let frame_ok = kind == webkit::PolicyDecisionType::NavigationAction && (target.starts_with("about:") || target.starts_with("blob:"));
            if same || frame_ok {
                return false;
            }
            decision.ignore();
            if (target.starts_with("http://") || target.starts_with("https://")) && action.is_user_gesture() {
                crate::util::open_uri(&target);
            }
            true
        });
        // 只留复制类右键菜单
        view.connect_context_menu(|_, menu, _| {
            let keep = [webkit::ContextMenuAction::Copy, webkit::ContextMenuAction::CopyLinkToClipboard, webkit::ContextMenuAction::CopyImageToClipboard, webkit::ContextMenuAction::SelectAll];
            for it in menu.items() {
                if !keep.contains(&it.stock_action()) {
                    menu.remove(&it);
                }
            }
            menu.n_items() == 0
        });
        let w = Rc::downgrade(&r);
        view.connect_load_changed(move |_, ev| {
            if ev == webkit::LoadEvent::Started {
                if let Some(r) = w.upgrade() {
                    r.ready.set(false);
                }
            }
        });
        // 网页进程崩了就重新加载（重新收到 ready 后宿主会把状态全量推一遍）
        let w = Rc::downgrade(&r);
        view.connect_web_process_terminated(move |_, _| {
            if let Some(r) = w.upgrade() {
                r.ready.set(false);
                r.load();
            }
        });
        r.load();
        r
    }

    fn load(&self) {
        if self.uri.is_empty() {
            self.view.load_html("<html><body style=\"font-family:sans-serif;color:#888;padding:2em\">找不到对话渲染器 renderer.html</body></html>", None);
        } else {
            self.view.load_uri(&self.uri);
        }
    }

    pub fn on_message(&self, f: impl Fn(Value) + 'static) {
        self.on_msg.replace(Some(Rc::new(f)));
    }

    /// 调 `window.limon.<method>(args…)`；网页还没 ready 时丢弃（ready 时宿主会全量重推）。
    pub fn call(&self, method: &str, args: &[Value]) {
        if !self.ready.get() {
            return;
        }
        let a: Vec<String> = args.iter().map(|v| v.to_string()).collect();
        let js = format!("window.limon && window.limon.{method}({})", a.join(","));
        self.view.evaluate_javascript(&js, None, None, None::<&gio::Cancellable>, |_| {});
    }
}
