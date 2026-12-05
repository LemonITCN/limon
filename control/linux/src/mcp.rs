//! MCP 服务器列表行与编辑表单（docs/ui.md 3.4）：worker 的 MCP（stdio / HTTP）与「我的」私有 MCP（只能 HTTP）共用。

use crate::app::app;
use crate::icons;
use crate::util::{self, b, s};
use adw::prelude::*;
use serde_json::{json, Value};
use std::rc::Rc;

pub fn state_dot(m: &Value) -> gtk::Box {
    let st = s(&m["status"], "state");
    let d = icons::dot(match st.as_str() {
        "connected" => "ok",
        "error" => "err",
        "connecting" => "warn",
        _ => "off",
    });
    d.set_tooltip_text(Some(match st.as_str() {
        "connected" => "已连接",
        "error" => "出错",
        "connecting" => "正在连接",
        "disabled" => "已停用",
        "offline" => "Worker 离线",
        _ => "",
    }));
    d
}

/// 一行 MCP。`on_toggle`、`on_edit`、`on_delete` 为 None 时只读。
pub fn row(m: &Value, on_toggle: Option<Rc<dyn Fn(bool)>>, on_edit: Option<Rc<dyn Fn()>>, on_delete: Option<Rc<dyn Fn()>>) -> adw::ActionRow {
    let r = adw::ActionRow::new();
    r.set_title(&glib_escape(&s(m, "name")));
    let st = s(&m["status"], "state");
    let tools = util::arr(&m["status"], "tools").len();
    let target = if s(m, "transport") == "http" { s(m, "url") } else { format!("{} {}", s(m, "command"), util::strs(m, "args").join(" ")) };
    let sub = if st == "error" { format!("错误：{}", s(&m["status"], "error")) } else { format!("{} · {} 个工具 · {}", if s(m, "transport") == "http" { "HTTP" } else { "stdio" }, tools, target.trim()) };
    r.set_subtitle(&glib_escape(&sub));
    r.set_subtitle_lines(2);
    r.add_prefix(&state_dot(m));
    if let Some(f) = on_edit {
        let e = icons::button("pencil", "编辑");
        e.connect_clicked(move |_| f());
        r.add_suffix(&e);
    }
    if let Some(f) = on_delete {
        let d = icons::button("trash", "删除");
        d.connect_clicked(move |_| f());
        r.add_suffix(&d);
    }
    if let Some(f) = on_toggle {
        let sw = gtk::Switch::new();
        sw.set_valign(gtk::Align::Center);
        sw.set_active(b(m, "enabled"));
        sw.set_tooltip_text(Some("启用"));
        sw.connect_state_set(move |_, on| {
            f(on);
            gtk::glib::Propagation::Proceed
        });
        r.add_suffix(&sw);
    }
    r
}

pub fn glib_escape(t: &str) -> String {
    gtk::glib::markup_escape_text(t).to_string()
}

/// 键值对列表（环境变量、请求头）。
struct KvList {
    root: gtk::Box,
    rows: gtk::Box,
}

impl KvList {
    fn new(items: &[Value], kp: &str, vp: &str) -> Rc<KvList> {
        let root = gtk::Box::new(gtk::Orientation::Vertical, 6);
        let rows = gtk::Box::new(gtk::Orientation::Vertical, 6);
        root.append(&rows);
        let add = gtk::Button::new();
        add.set_child(Some(&icons::label_box("plus", "添加", 14)));
        add.add_css_class("flat");
        add.set_halign(gtk::Align::Start);
        root.append(&add);
        let k = Rc::new(KvList { root, rows });
        for it in items {
            k.add(&s(it, "key"), &s(it, "value"), kp, vp);
        }
        let (w, kp, vp) = (Rc::downgrade(&k), kp.to_string(), vp.to_string());
        add.connect_clicked(move |_| {
            if let Some(k) = w.upgrade() {
                k.add("", "", &kp, &vp);
            }
        });
        k
    }

    fn add(&self, key: &str, val: &str, kp: &str, vp: &str) {
        let r = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        let ke = gtk::Entry::new();
        ke.set_text(key);
        ke.set_placeholder_text(Some(kp));
        ke.set_hexpand(true);
        let ve = gtk::Entry::new();
        ve.set_text(val);
        ve.set_placeholder_text(Some(vp));
        ve.set_hexpand(true);
        let x = icons::button("x", "删除");
        r.append(&ke);
        r.append(&ve);
        r.append(&x);
        let (rows, rr) = (self.rows.clone(), r.clone());
        x.connect_clicked(move |_| rows.remove(&rr));
        self.rows.append(&r);
    }

    fn value(&self) -> Vec<Value> {
        let mut v = vec![];
        let mut c = self.rows.first_child();
        while let Some(r) = c {
            let ke = r.first_child().and_downcast::<gtk::Entry>();
            let ve = ke.as_ref().and_then(|k| k.next_sibling()).and_downcast::<gtk::Entry>();
            if let (Some(k), Some(val)) = (ke, ve) {
                let key = k.text().trim().to_string();
                if !key.is_empty() {
                    v.push(json!({"key": key, "value": val.text().to_string()}));
                }
            }
            c = r.next_sibling();
        }
        v
    }
}

/// 新增 / 编辑 MCP 的表单。保存时回调 `McpServerInput` JSON。
pub fn edit_dialog(existing: Option<&Value>, http_only: bool, on_save: impl Fn(Value) + 'static) {
    let e = existing.cloned().unwrap_or(json!({"enabled": true, "transport": if http_only { "http" } else { "stdio" }}));
    let d = adw::Dialog::new();
    d.set_title(if existing.is_some() { "编辑 MCP 服务器" } else { "添加 MCP 服务器" });
    d.set_content_width(520);
    d.set_content_height(640);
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

    let g1 = adw::PreferencesGroup::new();
    let name = adw::EntryRow::new();
    name.set_title("名字");
    name.set_text(&s(&e, "name"));
    g1.add(&name);
    let transport = adw::ComboRow::new();
    transport.set_title("传输方式");
    transport.set_model(Some(&gtk::StringList::new(&["stdio（本机命令）", "HTTP"])));
    transport.set_selected(if s(&e, "transport") == "http" { 1 } else { 0 });
    transport.set_visible(!http_only);
    g1.add(&transport);
    let trusted = adw::SwitchRow::new();
    trusted.set_title("信任，不用确认");
    trusted.set_subtitle("危险操作需确认的档位下调用它也不弹确认");
    trusted.set_active(b(&e, "trusted"));
    g1.add(&trusted);
    page.add(&g1);

    let gs = adw::PreferencesGroup::new();
    gs.set_title("命令");
    let command = adw::EntryRow::new();
    command.set_title("命令");
    command.set_text(&s(&e, "command"));
    gs.add(&command);
    let cwd = adw::EntryRow::new();
    cwd.set_title("工作目录");
    cwd.set_text(&s(&e, "cwd"));
    gs.add(&cwd);
    page.add(&gs);
    let ga = adw::PreferencesGroup::new();
    ga.set_title("参数");
    ga.set_description(Some("每行一个"));
    let args = gtk::TextView::new();
    args.add_css_class("card");
    args.add_css_class("mono-input");
    args.set_monospace(true);
    args.set_top_margin(8);
    args.set_bottom_margin(8);
    args.set_left_margin(8);
    args.set_right_margin(8);
    args.set_size_request(-1, 90);
    args.buffer().set_text(&util::strs(&e, "args").join("\n"));
    ga.add(&args);
    page.add(&ga);
    let ge = adw::PreferencesGroup::new();
    ge.set_title("环境变量");
    let env = KvList::new(&util::arr(&e, "env"), "名称", "值");
    ge.add(&env.root);
    page.add(&ge);

    let gh = adw::PreferencesGroup::new();
    gh.set_title("HTTP");
    let url = adw::EntryRow::new();
    url.set_title("URL");
    url.set_text(&s(&e, "url"));
    gh.add(&url);
    page.add(&gh);
    let ghd = adw::PreferencesGroup::new();
    ghd.set_title("请求头");
    let headers = KvList::new(&util::arr(&e, "headers"), "名称", "值");
    ghd.add(&headers.root);
    page.add(&ghd);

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
    sync(http_only || s(&e, "transport") == "http");
    let s2 = sync.clone();
    transport.connect_selected_notify(move |c| s2(c.selected() == 1));

    tv.set_content(Some(&page));
    d.set_child(Some(&tv));
    let dd = d.clone();
    cancel.connect_clicked(move |_| {
        dd.close();
    });
    let dd = d.clone();
    let enabled = e.get("enabled").and_then(|x| x.as_bool()).unwrap_or(true);
    save.connect_clicked(move |_| {
        let n = name.text().trim().to_string();
        if n.is_empty() {
            crate::app::toast("请填写名字");
            return;
        }
        let http = http_only || transport.selected() == 1;
        let buf = args.buffer();
        let a: Vec<String> = buf.text(&buf.start_iter(), &buf.end_iter(), false).lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect();
        let v = if http {
            if url.text().trim().is_empty() {
                crate::app::toast("请填写 URL");
                return;
            }
            json!({"name": n, "enabled": enabled, "trusted": trusted.is_active(), "transport": "http", "url": url.text().trim(), "headers": headers.value()})
        } else {
            if command.text().trim().is_empty() {
                crate::app::toast("请填写命令");
                return;
            }
            json!({"name": n, "enabled": enabled, "trusted": trusted.is_active(), "transport": "stdio", "command": command.text().trim(), "args": a, "env": env.value(), "cwd": cwd.text().trim()})
        };
        on_save(v);
        dd.close();
    });
    d.present(Some(&app().win));
}

/// 把已有的 MCP 转成 `McpServerInput`（改启用开关时用）。
pub fn to_input(m: &Value, enabled: bool) -> Value {
    json!({
        "name": s(m, "name"), "enabled": enabled, "trusted": b(m, "trusted"), "transport": s(m, "transport"),
        "command": s(m, "command"), "args": m.get("args").cloned().unwrap_or(json!([])), "env": m.get("env").cloned().unwrap_or(json!([])),
        "cwd": s(m, "cwd"), "url": s(m, "url"), "headers": m.get("headers").cloned().unwrap_or(json!([]))
    })
}

pub fn confirm_delete(name: &str, on_yes: impl Fn() + 'static) {
    let d = adw::AlertDialog::new(Some("删除 MCP 服务器？"), Some(&format!("删除「{name}」后，用到它的会话将不能再调用它的工具。")));
    d.add_responses(&[("cancel", "取消"), ("delete", "删除")]);
    d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r == "delete" {
            on_yes();
        }
    });
    d.present(Some(&app().win));
}

