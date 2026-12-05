//! 设置里的「智能体」「Skills」「记忆」「指令」（docs/ui.md 6.3，接口见 docs/api.md 11）。

use crate::app::{self, app, call, spawn, toast};
use crate::icons::{self, agent_icons::{AGENT_COLORS, AGENT_ICONS}, LIcon};
use crate::mcp::glib_escape as esc;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use gtk::{gio, glib};
use serde_json::{json, Value};
use std::cell::RefCell;
use std::rc::Rc;

const MEM_TYPES: [(&str, &str); 4] = [("user", "关于我"), ("feedback", "做法与纠正"), ("project", "进行中的事"), ("reference", "资料位置")];

pub fn open(nav: &adw::NavigationView, key: &str) {
    match key {
        "agents" => AgentsPage::open(nav),
        "skills" => SkillsPage::open(nav),
        "memory" => MemoryPage::open(nav),
        _ => instructions(nav),
    }
}

/// 一个带顶栏的导航页；`end` 放在顶栏右侧。
fn push(nav: &adw::NavigationView, title: &str, content: &impl IsA<gtk::Widget>, end: &[gtk::Widget]) -> adw::NavigationPage {
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    hb.set_title_widget(Some(&adw::WindowTitle::new(title, "")));
    for w in end.iter().rev() {
        hb.pack_end(w);
    }
    tv.add_top_bar(&hb);
    tv.set_content(Some(content));
    let p = adw::NavigationPage::new(&tv, title);
    nav.push(&p);
    p
}

fn boxed_list() -> gtk::ListBox {
    let l = gtk::ListBox::new();
    l.add_css_class("boxed-list");
    l.set_selection_mode(gtk::SelectionMode::None);
    l
}

fn text_area(text: &str, height: i32, mono: bool) -> gtk::TextView {
    let t = gtk::TextView::new();
    t.set_wrap_mode(gtk::WrapMode::WordChar);
    t.add_css_class("card");
    t.set_monospace(mono);
    t.set_top_margin(10);
    t.set_bottom_margin(10);
    t.set_left_margin(10);
    t.set_right_margin(10);
    t.set_size_request(-1, height);
    t.buffer().set_text(text);
    t
}

fn tv_text(t: &gtk::TextView) -> String {
    let b = t.buffer();
    b.text(&b.start_iter(), &b.end_iter(), false).to_string()
}

fn header_button(icon: &str, label: &str) -> gtk::Button {
    let bt = gtk::Button::new();
    bt.set_child(Some(&icons::label_box(icon, label, 16)));
    bt.add_css_class("flat");
    bt
}

fn confirm(title: &str, body: &str, action: &str, f: impl Fn() + 'static) {
    let d = adw::AlertDialog::new(Some(title), Some(body));
    d.add_responses(&[("cancel", "取消"), ("ok", action)]);
    d.set_response_appearance("ok", adw::ResponseAppearance::Destructive);
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r == "ok" {
            f();
        }
    });
    d.present(Some(&app().win));
}

async fn reload_agents() {
    if let Some(m) = app().main.get().cloned() {
        m.reload_agents().await;
    }
}

/// 把选择框（多选列表）放进组里：返回 (容器, 已选 ID)。
fn check_list(items: &[(String, String, String)], selected: &[String]) -> (gtk::ListBox, Rc<RefCell<Vec<String>>>) {
    let list = boxed_list();
    let sel = Rc::new(RefCell::new(selected.to_vec()));
    if items.is_empty() {
        let r = adw::ActionRow::new();
        r.set_title("没有可选的");
        list.append(&r);
    }
    for (id, title, sub) in items {
        let r = adw::ActionRow::new();
        r.set_title(&esc(title));
        if !sub.is_empty() {
            r.set_subtitle(&esc(sub));
        }
        let cb = gtk::CheckButton::new();
        cb.set_active(selected.contains(id));
        r.add_prefix(&cb);
        r.set_activatable_widget(Some(&cb));
        let (sel2, id2) = (sel.clone(), id.clone());
        cb.connect_toggled(move |c| {
            let mut v = sel2.borrow_mut();
            v.retain(|x| *x != id2);
            if c.is_active() {
                v.push(id2.clone());
            }
        });
        list.append(&r);
    }
    (list, sel)
}

// ======================= 智能体 =======================

struct AgentsPage {
    nav: adw::NavigationView,
    page: adw::PreferencesPage,
    groups: RefCell<Vec<adw::PreferencesGroup>>,
}

impl AgentsPage {
    fn open(nav: &adw::NavigationView) {
        let page = adw::PreferencesPage::new();
        let add = header_button("plus", "新建");
        push(nav, "智能体", &page, &[add.clone().upcast()]);
        let p = Rc::new(AgentsPage { nav: nav.clone(), page, groups: RefCell::new(vec![]) });
        let p2 = p.clone();
        add.connect_clicked(move |_| p2.edit(None));
        p.reload();
    }

    fn reload(self: &Rc<Self>) {
        let me = self.clone();
        spawn(async move {
            reload_agents().await;
            me.render();
        });
    }

    fn render(self: &Rc<Self>) {
        for g in self.groups.borrow_mut().drain(..) {
            self.page.remove(&g);
        }
        let agents = app().agents.borrow().clone();
        for (scope, title) in [("global", "系统"), ("user", "我的")] {
            let g = adw::PreferencesGroup::new();
            g.set_title(title);
            let list: Vec<&Value> = agents.iter().filter(|a| s(a, "scope") == scope).collect();
            if list.is_empty() {
                let r = adw::ActionRow::new();
                r.set_title(if scope == "user" { "还没有，点右上「新建」" } else { "没有" });
                g.add(&r);
            }
            for a in list {
                let r = adw::ActionRow::new();
                r.set_title(&esc(&s(a, "name")));
                r.set_subtitle(&esc(&s(a, "description")));
                r.add_prefix(&LIcon::badge(&s(a, "icon"), &s(a, "color"), 32));
                if scope == "global" {
                    let tag = util::label("系统", &["tag"]);
                    tag.set_valign(gtk::Align::Center);
                    r.add_suffix(&tag);
                }
                let start = gtk::Button::with_label("开新会话");
                start.set_valign(gtk::Align::Center);
                let aa = a.clone();
                start.connect_clicked(move |_| {
                    if let Some(m) = app().main.get() {
                        m.new_session_with_agent(&aa);
                    }
                });
                r.add_suffix(&start);
                if b(a, "editable") {
                    r.add_suffix(&LIcon::new("chevronRight", 16));
                    r.set_activatable(true);
                    let (me, aa) = (self.clone(), a.clone());
                    r.connect_activated(move |_| me.edit(Some(aa.clone())));
                }
                g.add(&r);
            }
            self.page.add(&g);
            self.groups.borrow_mut().push(g);
        }
    }

    fn edit(self: &Rc<Self>, a: Option<Value>) {
        let me = self.clone();
        spawn(async move {
            let mcps = app::req("GET", "/api/mcp", None).await.ok().and_then(|v| v.as_array().cloned()).unwrap_or_default();
            let skills = app::req("GET", "/api/skills", None).await.ok().and_then(|v| v.as_array().cloned()).unwrap_or_default();
            me.edit_form(a, mcps, skills);
        });
    }

    fn edit_form(self: &Rc<Self>, a: Option<Value>, mcps: Vec<Value>, skills: Vec<Value>) {
        let v = a.clone().unwrap_or(json!({"icon": "bot", "color": "lemon", "capabilities": {"computer": true, "web": true, "draw": true, "memory": true}}));
        let page = adw::PreferencesPage::new();

        let g = adw::PreferencesGroup::new();
        let name = adw::EntryRow::new();
        name.set_title("名字");
        name.set_text(&s(&v, "name"));
        g.add(&name);
        let desc = adw::EntryRow::new();
        desc.set_title("简介（一行）");
        desc.set_text(&s(&v, "description"));
        g.add(&desc);
        page.add(&g);

        // 图标与颜色
        let gi = adw::PreferencesGroup::new();
        gi.set_title("图标与颜色");
        let icon = Rc::new(RefCell::new(if s(&v, "icon").is_empty() { "bot".to_string() } else { s(&v, "icon") }));
        let color = Rc::new(RefCell::new(if s(&v, "color").is_empty() { "lemon".to_string() } else { s(&v, "color") }));
        let preview = LIcon::badge(&icon.borrow(), &color.borrow(), 44);
        preview.set_halign(gtk::Align::Start);
        preview.set_margin_bottom(8);
        gi.add(&preview);
        let flow = gtk::FlowBox::new();
        flow.set_selection_mode(gtk::SelectionMode::Single);
        flow.set_max_children_per_line(12);
        flow.set_min_children_per_line(6);
        flow.set_homogeneous(true);
        for n in AGENT_ICONS {
            let ic = LIcon::new(n, 20);
            ic.set_tooltip_text(Some(n));
            ic.set_size_request(36, 36);
            let fc = gtk::FlowBoxChild::new();
            fc.set_child(Some(&ic));
            fc.set_widget_name(n);
            flow.append(&fc);
            if *n == icon.borrow().as_str() {
                flow.select_child(&fc);
            }
        }
        let (ic2, co2, pv2) = (icon.clone(), color.clone(), preview.clone());
        flow.connect_child_activated(move |_, c| {
            ic2.replace(c.widget_name().to_string());
            pv2.set_badge(&ic2.borrow(), &co2.borrow());
        });
        gi.add(&flow);
        let cbx = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        cbx.set_margin_top(8);
        let mut first: Option<gtk::ToggleButton> = None;
        cbx.set_halign(gtk::Align::Start);
        for &(c, label, _) in AGENT_COLORS {
            let bt = gtk::ToggleButton::new();
            let sw = LIcon::badge("blank", c, 22);
            bt.set_child(Some(&sw));
            bt.set_tooltip_text(Some(label));
            bt.add_css_class("flat");
            bt.add_css_class("circular");
            if let Some(f) = &first {
                bt.set_group(Some(f));
            } else {
                first = Some(bt.clone());
            }
            bt.set_active(*color.borrow() == c);
            let (ic2, co2, pv2) = (icon.clone(), color.clone(), preview.clone());
            bt.connect_toggled(move |b| {
                if b.is_active() {
                    co2.replace(c.to_string());
                    pv2.set_badge(&ic2.borrow(), &co2.borrow());
                }
            });
            cbx.append(&bt);
        }
        gi.add(&cbx);
        page.add(&gi);

        // 提示词
        let gp = adw::PreferencesGroup::new();
        gp.set_title("提示词");
        let prompt = text_area(&s(&v, "prompt"), 180, false);
        let mono = gtk::CheckButton::with_label("等宽");
        let pr2 = prompt.clone();
        mono.connect_toggled(move |c| pr2.set_monospace(c.is_active()));
        gp.set_header_suffix(Some(&mono));
        gp.add(&prompt);
        page.add(&gp);

        // 默认值
        let gd = adw::PreferencesGroup::new();
        gd.set_title("默认设置");
        let models = app().models.borrow().clone();
        let model = adw::ComboRow::new();
        model.set_title("默认模型");
        let mut names = vec!["沿用上次".to_string()];
        names.extend(models.iter().map(|m| format!("{} · {}", s(m, "provider_name"), if s(m, "name").is_empty() { s(m, "model_id") } else { s(m, "name") })));
        let nrefs: Vec<&str> = names.iter().map(|x| x.as_str()).collect();
        model.set_model(Some(&gtk::StringList::new(&nrefs)));
        let cm = &v["model"];
        if let Some(pos) = models.iter().position(|m| s(m, "provider_id") == s(cm, "provider_id") && s(m, "model_id") == s(cm, "model_id")) {
            model.set_selected(pos as u32 + 1);
        }
        gd.add(&model);
        let perm = adw::ComboRow::new();
        perm.set_title("默认档位");
        perm.set_model(Some(&gtk::StringList::new(&["沿用上次", "完全信任", "危险操作需确认", "只读"])));
        perm.set_selected(match s(&v, "permission").as_str() {
            "full" => 1,
            "confirm" => 2,
            "readonly" => 3,
            _ => 0,
        });
        gd.add(&perm);
        page.add(&gd);

        // 能力
        let gc = adw::PreferencesGroup::new();
        gc.set_title("能力");
        let caps = &v["capabilities"];
        let mut cap_rows = vec![];
        for (k, t) in [("computer", "操作电脑"), ("web", "联网"), ("draw", "画图"), ("memory", "记忆")] {
            let r = adw::SwitchRow::new();
            r.set_title(t);
            r.set_active(caps[k].as_bool().unwrap_or(true));
            gc.add(&r);
            cap_rows.push((k, r));
        }
        page.add(&gc);

        // MCP 与 Skills：「全部」或指定
        let pick_group = |title: &str, all_label: &str, items: Vec<(String, String, String)>, cur: &Value| {
            let g = adw::PreferencesGroup::new();
            g.set_title(title);
            let mode = adw::ComboRow::new();
            mode.set_title("范围");
            mode.set_model(Some(&gtk::StringList::new(&[all_label, "指定"])));
            let chosen: Vec<String> = cur.as_array().map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default();
            mode.set_selected(if cur.is_array() { 1 } else { 0 });
            g.add(&mode);
            let (list, sel) = check_list(&items, &chosen);
            list.set_margin_top(8);
            list.set_visible(cur.is_array());
            let l2 = list.clone();
            mode.connect_selected_notify(move |m| l2.set_visible(m.selected() == 1));
            g.add(&list);
            (g, mode, sel)
        };
        let mcp_items: Vec<(String, String, String)> = mcps.iter().map(|m| (s(m, "id"), s(m, "name"), if s(m, "scope") == "global" { "服务器提供".into() } else { "我的".into() })).collect();
        let (gm, mcp_mode, mcp_sel) = pick_group("MCP", "我能用的全部", mcp_items, &v["mcp"]);
        page.add(&gm);
        let skill_items: Vec<(String, String, String)> = skills.iter().filter(|k| b(k, "enabled")).map(|k| (s(k, "id"), if s(k, "title").is_empty() { s(k, "name") } else { s(k, "title") }, s(k, "description"))).collect();
        let (gs, skill_mode, skill_sel) = pick_group("Skills", "我启用的全部", skill_items, &v["skills"]);
        page.add(&gs);

        // 默认引用的 worker
        let gw = adw::PreferencesGroup::new();
        gw.set_title("默认引用的电脑");
        let witems: Vec<(String, String, String)> = app().workers.borrow().iter().map(|w| (s(w, "id"), s(w, "name"), s(w, "hostname"))).collect();
        let (wl, wsel) = check_list(&witems, &util::strs(&v, "workers"));
        gw.add(&wl);
        page.add(&gw);

        // 开场白与示例
        let ge = adw::PreferencesGroup::new();
        ge.set_title("开场白与示例问题");
        let greeting = text_area(&s(&v, "greeting"), 60, false);
        ge.add(&greeting);
        let ex = util::strs(&v, "examples");
        let ex_list = boxed_list();
        ex_list.set_margin_top(8);
        let mut ex_rows = vec![];
        for k in 0..6 {
            let r = adw::EntryRow::new();
            r.set_title(&format!("示例问题 {}", k + 1));
            r.set_text(ex.get(k).map(|x| x.as_str()).unwrap_or(""));
            ex_list.append(&r);
            ex_rows.push(r);
        }
        ge.add(&ex_list);
        page.add(&ge);

        let id = a.as_ref().map(|x| s(x, "id"));
        if let Some(id) = id.clone() {
            let gx = adw::PreferencesGroup::new();
            let del = gtk::Button::new();
            del.set_child(Some(&icons::label_box("trash", "删除智能体", 16)));
            del.add_css_class("destructive-action");
            del.add_css_class("pill");
            del.set_halign(gtk::Align::Center);
            let me = self.clone();
            del.connect_clicked(move |_| {
                let (me, id) = (me.clone(), id.clone());
                confirm("删除智能体？", "已有的会话保留，但不能再用它开新会话。", "删除", move || {
                    let me = me.clone();
                    call("DELETE", format!("/api/agents/{id}"), None, move |_| {
                        me.nav.pop();
                        me.reload();
                    });
                });
            });
            gx.add(&del);
            page.add(&gx);
        }

        let save = gtk::Button::with_label("保存");
        save.add_css_class("suggested-action");
        push(&self.nav, if a.is_some() { "编辑智能体" } else { "新建智能体" }, &page, &[save.clone().upcast()]);
        let me = self.clone();
        save.connect_clicked(move |_| {
            let n = name.text().trim().to_string();
            if n.is_empty() {
                toast("请填写名字");
                return;
            }
            let model_v = match model.selected() {
                0 => Value::Null,
                k => models.get(k as usize - 1).map(|m| json!({"provider_id": s(m, "provider_id"), "model_id": s(m, "model_id")})).unwrap_or(Value::Null),
            };
            let perm_v = match perm.selected() {
                1 => json!("full"),
                2 => json!("confirm"),
                3 => json!("readonly"),
                _ => Value::Null,
            };
            let mut caps = json!({});
            for (k, r) in cap_rows.iter() {
                caps[*k] = Value::Bool(r.is_active());
            }
            let examples: Vec<String> = ex_rows.iter().map(|r| r.text().trim().to_string()).filter(|x| !x.is_empty()).collect();
            let body = json!({
                "name": n, "icon": icon.borrow().clone(), "color": color.borrow().clone(), "description": desc.text().trim(),
                "prompt": tv_text(&prompt), "model": model_v, "permission": perm_v, "capabilities": caps,
                "mcp": if mcp_mode.selected() == 1 { json!(mcp_sel.borrow().clone()) } else { Value::Null },
                "skills": if skill_mode.selected() == 1 { json!(skill_sel.borrow().clone()) } else { Value::Null },
                "workers": wsel.borrow().clone(), "greeting": tv_text(&greeting).trim(), "examples": examples,
                "all_users": false, "users": [],
            });
            let (method, path) = match &id {
                Some(id) => ("PUT", format!("/api/agents/{id}")),
                None => ("POST", "/api/agents".to_string()),
            };
            let me = me.clone();
            call(method, path, Some(body), move |_| {
                toast("已保存");
                me.nav.pop();
                me.reload();
            });
        });
    }
}

// ======================= Skills =======================

struct SkillsPage {
    nav: adw::NavigationView,
    page: adw::PreferencesPage,
    groups: RefCell<Vec<adw::PreferencesGroup>>,
}

impl SkillsPage {
    fn open(nav: &adw::NavigationView) {
        let page = adw::PreferencesPage::new();
        let imp = header_button("upload", "导入");
        imp.set_tooltip_text(Some("导入 zip（Claude Code 格式，含 SKILL.md）"));
        let add = header_button("plus", "新建");
        push(nav, "Skills", &page, &[imp.clone().upcast(), add.clone().upcast()]);
        let p = Rc::new(SkillsPage { nav: nav.clone(), page, groups: RefCell::new(vec![]) });
        let p2 = p.clone();
        add.connect_clicked(move |_| p2.edit(None));
        let p3 = p.clone();
        imp.connect_clicked(move |_| p3.import());
        p.reload();
    }

    fn reload(self: &Rc<Self>) {
        let me = self.clone();
        call("GET", "/api/skills", None, move |v| me.render(v.as_array().cloned().unwrap_or_default()));
    }

    fn render(self: &Rc<Self>, list: Vec<Value>) {
        for g in self.groups.borrow_mut().drain(..) {
            self.page.remove(&g);
        }
        for (scope, title) in [("global", "系统"), ("user", "我的")] {
            let g = adw::PreferencesGroup::new();
            g.set_title(title);
            let items: Vec<&Value> = list.iter().filter(|k| if scope == "global" { s(k, "scope") == "global" } else { s(k, "scope") != "global" }).collect();
            if items.is_empty() {
                let r = adw::ActionRow::new();
                r.set_title(if scope == "user" { "还没有，可以新建或导入 zip" } else { "没有" });
                g.add(&r);
            }
            for k in items {
                let r = adw::ActionRow::new();
                let t = s(k, "title");
                r.set_title(&esc(&if t.is_empty() { s(k, "name") } else { t.clone() }));
                r.set_subtitle(&esc(&s(k, "description")));
                r.set_subtitle_lines(2);
                r.add_prefix(&LIcon::new("book-open", 20));
                let nf = util::arr(k, "files").len();
                if nf > 0 {
                    r.add_suffix(&util::label(&format!("{nf} 个附件"), &["caption", "dim-label"]));
                }
                let sw = gtk::Switch::new();
                sw.set_valign(gtk::Align::Center);
                sw.set_active(b(k, "enabled"));
                sw.set_tooltip_text(Some("启用"));
                let id = s(k, "id");
                sw.connect_state_set(move |_, on| {
                    call("PUT", format!("/api/skills/{id}/enabled"), Some(json!({"enabled": on})), |_| {});
                    glib::Propagation::Proceed
                });
                r.add_suffix(&sw);
                r.add_suffix(&LIcon::new("chevronRight", 16));
                r.set_activatable(true);
                let (me, kk) = (self.clone(), k.clone());
                r.connect_activated(move |_| me.edit(Some(kk.clone())));
                g.add(&r);
            }
            self.page.add(&g);
            self.groups.borrow_mut().push(g);
        }
    }

    fn import(self: &Rc<Self>) {
        let fd = gtk::FileDialog::new();
        fd.set_title("导入 Skill（zip）");
        let f = gtk::FileFilter::new();
        f.set_name(Some("zip"));
        f.add_suffix("zip");
        let fs = gio::ListStore::new::<gtk::FileFilter>();
        fs.append(&f);
        fd.set_filters(Some(&fs));
        let me = self.clone();
        fd.open(Some(&app().win), gio::Cancellable::NONE, move |r| {
            let Ok(file) = r else { return };
            let me = me.clone();
            spawn(async move {
                match file.load_contents_future().await {
                    Ok((bytes, _)) => match crate::net::send_bytes("POST", "/api/skills/import".into(), bytes.to_vec(), "application/zip").await {
                        Ok(_) => {
                            toast("已导入");
                            me.reload();
                        }
                        Err(e) => e.show(),
                    },
                    Err(e) => toast(&format!("读取文件失败：{e}")),
                }
            });
        });
    }

    fn edit(self: &Rc<Self>, k: Option<Value>) {
        let v = k.clone().unwrap_or(json!({}));
        let editable = k.is_none() || b(&v, "editable");
        let id = k.as_ref().map(|x| s(x, "id"));
        let page = adw::PreferencesPage::new();
        let g = adw::PreferencesGroup::new();
        let name = adw::EntryRow::new();
        name.set_title("名字（小写字母、数字、-）");
        name.set_text(&s(&v, "name"));
        g.add(&name);
        let title = adw::EntryRow::new();
        title.set_title("显示名");
        title.set_text(&s(&v, "title"));
        g.add(&title);
        page.add(&g);
        let gd = adw::PreferencesGroup::new();
        gd.set_title("描述");
        gd.set_header_suffix(Some(&util::info_button("写清楚它做什么、什么时候用。模型按描述决定要不要加载这个 Skill。")));
        let desc = text_area(&s(&v, "description"), 70, false);
        gd.add(&desc);
        page.add(&gd);
        let gb = adw::PreferencesGroup::new();
        gb.set_title("正文（Markdown）");
        let pv = header_button("eye", "预览");
        gb.set_header_suffix(Some(&pv));
        let body = text_area(&s(&v, "body"), 260, true);
        gb.add(&body);
        page.add(&gb);
        let b2 = body.clone();
        pv.connect_clicked(move |_| markdown_preview(&tv_text(&b2)));
        for w in [name.upcast_ref::<gtk::Widget>(), title.upcast_ref(), desc.upcast_ref(), body.upcast_ref()] {
            w.set_sensitive(editable);
        }

        // 附件、导出、删除（已有的）
        if let Some(id) = id.clone() {
            let ga = adw::PreferencesGroup::new();
            ga.set_title("附件");
            let files_list = boxed_list();
            ga.add(&files_list);
            if editable {
                let up = header_button("upload", "上传");
                ga.set_header_suffix(Some(&up));
                let (id2, fl) = (id.clone(), files_list.clone());
                up.connect_clicked(move |_| upload_skill_file(&id2, &fl));
            }
            render_skill_files(&id, &files_list, &util::arr(&v, "files"), editable);
            page.add(&ga);

            let gx = adw::PreferencesGroup::new();
            let bx = gtk::Box::new(gtk::Orientation::Horizontal, 12);
            bx.set_halign(gtk::Align::Center);
            let ex = gtk::Button::new();
            ex.set_child(Some(&icons::label_box("download", "导出 zip", 16)));
            ex.add_css_class("pill");
            let (id2, nm) = (id.clone(), s(&v, "name"));
            ex.connect_clicked(move |_| {
                let (id3, nm) = (id2.clone(), nm.clone());
                spawn(async move {
                    match app::download(&format!("/api/skills/{id3}/export")).await {
                        Ok(bytes) => save_bytes(&format!("{nm}.zip"), bytes),
                        Err(e) => e.show(),
                    }
                });
            });
            bx.append(&ex);
            if editable {
                let del = gtk::Button::new();
                del.set_child(Some(&icons::label_box("trash", "删除", 16)));
                del.add_css_class("pill");
                del.add_css_class("destructive-action");
                let (me, id2) = (self.clone(), id.clone());
                del.connect_clicked(move |_| {
                    let (me, id) = (me.clone(), id2.clone());
                    confirm("删除这个 Skill？", "附件会一起删除。", "删除", move || {
                        let me = me.clone();
                        call("DELETE", format!("/api/skills/{id}"), None, move |_| {
                            me.nav.pop();
                            me.reload();
                        });
                    });
                });
                bx.append(&del);
            }
            gx.add(&bx);
            page.add(&gx);
        }

        let mut end: Vec<gtk::Widget> = vec![];
        let save = gtk::Button::with_label("保存");
        save.add_css_class("suggested-action");
        if editable {
            end.push(save.clone().upcast());
        }
        let ttl = if k.is_none() { "新建 Skill" } else if editable { "编辑 Skill" } else { "系统 Skill" };
        push(&self.nav, ttl, &page, &end);
        let me = self.clone();
        save.connect_clicked(move |_| {
            let n = name.text().trim().to_string();
            if n.is_empty() || !n.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-') {
                toast("名字只能用小写字母、数字和 -");
                return;
            }
            let body_v = json!({"name": n, "title": title.text().trim(), "description": tv_text(&desc).trim(), "body": tv_text(&body), "all_users": false, "users": []});
            let me = me.clone();
            match &id {
                Some(id) => call("PUT", format!("/api/skills/{id}"), Some(body_v), move |_| {
                    toast("已保存");
                    me.nav.pop();
                    me.reload();
                }),
                None => call("POST", "/api/skills", Some(body_v), move |v| {
                    toast("已保存，可以上传附件了");
                    me.nav.pop();
                    me.reload();
                    if v.is_object() {
                        me.edit(Some(v));
                    }
                }),
            }
        });
    }
}

fn render_skill_files(id: &str, list: &gtk::ListBox, files: &[Value], editable: bool) {
    list.remove_all();
    if files.is_empty() {
        let r = adw::ActionRow::new();
        r.set_title("没有附件");
        list.append(&r);
    }
    for f in files {
        let r = adw::ActionRow::new();
        let path = s(f, "path");
        r.set_title(&esc(&path));
        r.set_subtitle(&util::fmt_size(i(f, "size")));
        r.add_prefix(&LIcon::new("file", 18));
        let dl = icons::button("download", "下载");
        let (id2, p2) = (id.to_string(), path.clone());
        dl.connect_clicked(move |_| {
            let (id3, p3) = (id2.clone(), p2.clone());
            spawn(async move {
                match app::download(&format!("/api/skills/{id3}/files/{}", crate::net::encode_path(&p3))).await {
                    Ok(bytes) => save_bytes(p3.rsplit('/').next().unwrap_or(&p3), bytes),
                    Err(e) => e.show(),
                }
            });
        });
        r.add_suffix(&dl);
        if editable {
            let del = icons::button("trash", "删除");
            let (id2, p2, l2) = (id.to_string(), path.clone(), list.clone());
            del.connect_clicked(move |_| {
                let (id3, p3, l3) = (id2.clone(), p2.clone(), l2.clone());
                confirm("删除附件？", &p2, "删除", move || {
                    let (id4, l4) = (id3.clone(), l3.clone());
                    call("DELETE", format!("/api/skills/{id3}/files/{}", crate::net::encode_path(&p3)), None, move |_| refresh_skill_files(&id4, &l4));
                });
            });
            r.add_suffix(&del);
        }
        list.append(&r);
    }
}

fn refresh_skill_files(id: &str, list: &gtk::ListBox) {
    let (id2, l2) = (id.to_string(), list.clone());
    call("GET", format!("/api/skills/{id}"), None, move |v| render_skill_files(&id2, &l2, &util::arr(&v, "files"), b(&v, "editable")));
}

fn upload_skill_file(id: &str, list: &gtk::ListBox) {
    let fd = gtk::FileDialog::new();
    fd.set_title("上传附件");
    let (id, list) = (id.to_string(), list.clone());
    fd.open_multiple(Some(&app().win), gio::Cancellable::NONE, move |r| {
        let Ok(files) = r else { return };
        let files: Vec<gio::File> = (0..files.n_items()).filter_map(|k| files.item(k).and_downcast::<gio::File>()).collect();
        let (id, list) = (id.clone(), list.clone());
        spawn(async move {
            for f in files {
                let name = f.basename().map(|p| p.to_string_lossy().to_string()).unwrap_or_default();
                match f.load_contents_future().await {
                    Ok((bytes, _)) => {
                        if bytes.len() > 5 << 20 {
                            toast(&format!("{name} 超过 5 MB"));
                            continue;
                        }
                        if let Err(e) = crate::net::send_bytes("PUT", format!("/api/skills/{id}/files/{}", crate::net::encode_path(&name)), bytes.to_vec(), "application/octet-stream").await {
                            e.show();
                        }
                    }
                    Err(e) => toast(&format!("读取文件失败：{e}")),
                }
            }
            refresh_skill_files(&id, &list);
        });
    });
}

fn save_bytes(name: &str, data: Vec<u8>) {
    let fd = gtk::FileDialog::new();
    fd.set_initial_name(Some(name));
    fd.save(Some(&app().win), gio::Cancellable::NONE, move |r| {
        if let Ok(f) = r {
            match f.replace_contents(&data, None, false, gio::FileCreateFlags::REPLACE_DESTINATION, gio::Cancellable::NONE) {
                Ok(_) => toast("已保存"),
                Err(e) => toast(&format!("保存失败：{e}")),
            }
        }
    });
}

/// Markdown 预览：用对话渲染器显示成一条助手消息。
fn markdown_preview(text: &str) {
    let d = adw::Dialog::new();
    d.set_title("预览");
    d.set_content_width(720);
    d.set_content_height(640);
    let r = crate::web::Renderer::new();
    let tv = adw::ToolbarView::new();
    tv.add_top_bar(&adw::HeaderBar::new());
    tv.set_content(Some(&r.view));
    d.set_child(Some(&tv));
    let msg = json!({"id": "preview", "session_id": "", "seq": 1, "role": "assistant", "text": text, "reasoning": "", "tool_calls": [], "attachments": [], "created_at": util::now_ms()});
    let r2 = Rc::downgrade(&r);
    r.on_message(move |m| {
        if s(&m, "type") == "ready" {
            if let Some(r) = r2.upgrade() {
                let dark = adw::StyleManager::default().is_dark();
                r.call("setTheme", &[json!({"dark": dark, "platform": "linux", "fontSize": 14, "compact": false})]);
                r.call("setMessages", &[json!([msg.clone()]), Value::Bool(false)]);
            }
        } else if s(&m, "type") == "openLink" {
            util::open_uri(&s(&m, "url"));
        }
    });
    // 对话框关闭前一直持有渲染器
    let keep = RefCell::new(Some(r));
    d.connect_closed(move |_| {
        keep.borrow_mut().take();
    });
    d.present(Some(&app().win));
}

// ======================= 记忆 =======================

struct MemoryPage {
    list: gtk::ListBox,
    kind: gtk::DropDown,
    scope: gtk::DropDown,
    scope_ids: Vec<String>,
    search: gtk::SearchEntry,
}

fn type_label(t: &str) -> &'static str {
    MEM_TYPES.iter().find(|(k, _)| *k == t).map(|(_, l)| *l).unwrap_or("其他")
}

fn source_label(t: &str) -> &'static str {
    match t {
        "user" => "你让它记的",
        "model" => "模型记的",
        "background" => "后台整理",
        _ => "手动添加",
    }
}

impl MemoryPage {
    fn open(nav: &adw::NavigationView) {
        let page = adw::PreferencesPage::new();
        // 开关
        let gs = adw::PreferencesGroup::new();
        let auto = adw::SwitchRow::new();
        auto.set_title("对话中自动记忆");
        let bg = adw::SwitchRow::new();
        bg.set_title("后台整理");
        gs.add(&auto);
        gs.add(&bg);
        page.add(&gs);
        let (a2, b2) = (auto.clone(), bg.clone());
        call("GET", "/api/me/memory-settings", None, move |v| {
            a2.set_active(b(&v, "auto"));
            b2.set_active(b(&v, "background"));
            let server_on = v.get("server_enabled").and_then(|x| x.as_bool()).unwrap_or(true);
            let server_bg = v.get("server_background").and_then(|x| x.as_bool()).unwrap_or(true);
            if !server_on {
                a2.set_sensitive(false);
                a2.set_subtitle("服务器已关闭记忆功能");
            }
            if !server_on || !server_bg {
                b2.set_sensitive(false);
                b2.set_subtitle("服务器已关闭后台整理");
            }
            let save = {
                let (a3, b3) = (a2.clone(), b2.clone());
                move || call("PUT", "/api/me/memory-settings", Some(json!({"auto": a3.is_active(), "background": b3.is_active()})), |_| {})
            };
            let s1 = save.clone();
            a2.connect_active_notify(move |_| s1());
            b2.connect_active_notify(move |_| save());
        });

        // 筛选
        let gf = adw::PreferencesGroup::new();
        let fb = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        let mut tnames = vec!["全部类型"];
        tnames.extend(MEM_TYPES.iter().map(|(_, l)| *l));
        let kind = gtk::DropDown::from_strings(&tnames);
        let agents = app().agents.borrow().clone();
        let mut snames = vec!["全部归属".to_string(), "共享".to_string()];
        let mut scope_ids = vec![String::new(), "shared".to_string()];
        for a in agents.iter() {
            snames.push(s(a, "name"));
            scope_ids.push(s(a, "id"));
        }
        let srefs: Vec<&str> = snames.iter().map(|x| x.as_str()).collect();
        let scope = gtk::DropDown::from_strings(&srefs);
        let search = gtk::SearchEntry::new();
        search.set_placeholder_text(Some("搜索记忆"));
        search.set_hexpand(true);
        fb.append(&search);
        fb.append(&kind);
        fb.append(&scope);
        gf.add(&fb);
        page.add(&gf);

        let gl = adw::PreferencesGroup::new();
        let list = boxed_list();
        gl.add(&list);
        page.add(&gl);

        let gc = adw::PreferencesGroup::new();
        let clear = gtk::Button::new();
        clear.set_child(Some(&icons::label_box("trash", "清空全部记忆", 16)));
        clear.add_css_class("destructive-action");
        clear.add_css_class("pill");
        clear.set_halign(gtk::Align::Center);
        gc.add(&clear);
        page.add(&gc);

        let add = header_button("plus", "新增");
        push(nav, "记忆", &page, &[add.clone().upcast()]);
        let p = Rc::new(MemoryPage { list, kind, scope, scope_ids, search });
        let p2 = p.clone();
        add.connect_clicked(move |_| p2.edit(None));
        let p2 = p.clone();
        clear.connect_clicked(move |_| {
            let p3 = p2.clone();
            confirm("清空全部记忆？", "所有记忆都会删除，不能恢复。", "清空", move || {
                let p4 = p3.clone();
                call("POST", "/api/memories/clear", None, move |_| {
                    toast("已清空");
                    p4.reload();
                });
            });
        });
        let p2 = p.clone();
        p.kind.connect_selected_notify(move |_| p2.reload());
        let p2 = p.clone();
        p.scope.connect_selected_notify(move |_| p2.reload());
        let p2 = p.clone();
        p.search.connect_search_changed(move |_| p2.reload());
        p.reload();
    }

    fn reload(self: &Rc<Self>) {
        let mut q = vec![];
        let t = self.search.text().trim().to_string();
        if !t.is_empty() {
            q.push(format!("q={}", crate::net::encode_query(&t)));
        }
        let k = self.kind.selected() as usize;
        if k > 0 {
            q.push(format!("type={}", MEM_TYPES[k - 1].0));
        }
        if let Some(sc) = self.scope_ids.get(self.scope.selected() as usize).filter(|x| !x.is_empty()) {
            q.push(format!("agent_id={}", crate::net::encode_query(sc)));
        }
        let me = self.clone();
        call("GET", format!("/api/memories{}{}", if q.is_empty() { "" } else { "?" }, q.join("&")), None, move |v| me.render(v.as_array().cloned().unwrap_or_default()));
    }

    fn render(self: &Rc<Self>, items: Vec<Value>) {
        self.list.remove_all();
        if items.is_empty() {
            let r = adw::ActionRow::new();
            r.set_title("没有记忆");
            self.list.append(&r);
        }
        let agents = app().agents.borrow().clone();
        for m in items {
            let r = adw::ActionRow::new();
            r.set_title(&esc(&s(&m, "title")));
            let c = s(&m, "content");
            let preview: String = c.lines().filter(|l| !l.trim().is_empty()).take(2).collect::<Vec<_>>().join("\n");
            let owner = match m.get("agent_id").and_then(|x| x.as_str()).filter(|x| !x.is_empty()) {
                Some(aid) => agents.iter().find(|a| s(a, "id") == aid).map(|a| s(a, "name")).unwrap_or_else(|| "某智能体".into()),
                None => "共享".into(),
            };
            r.set_subtitle(&esc(&format!("{preview}\n{} · {} · {}", owner, source_label(&s(&m, "source")), util::fmt_time(i(&m, "updated_at")))));
            r.set_subtitle_lines(3);
            // 类型标签放进定宽的格子，标题列对齐
            let tag = util::label(type_label(&s(&m, "type")), &["tag"]);
            tag.set_valign(gtk::Align::Center);
            tag.set_halign(gtk::Align::Start);
            let cell = gtk::Box::new(gtk::Orientation::Horizontal, 0);
            cell.set_size_request(72, -1);
            cell.append(&tag);
            r.add_prefix(&cell);
            if b(&m, "pinned") {
                let pin = LIcon::new("pin", 16);
                pin.set_tooltip_text(Some("已置顶"));
                r.add_suffix(&pin);
            }
            r.set_activatable(true);
            let (me, mm) = (self.clone(), m.clone());
            r.connect_activated(move |_| me.edit(Some(mm.clone())));
            self.list.append(&r);
        }
    }

    fn edit(self: &Rc<Self>, m: Option<Value>) {
        let v = m.clone().unwrap_or(json!({"type": "user"}));
        let d = adw::Dialog::new();
        d.set_title(if m.is_some() { "编辑记忆" } else { "新增记忆" });
        d.set_content_width(520);
        d.set_content_height(560);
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
        let kind = adw::ComboRow::new();
        kind.set_title("类型");
        let tn: Vec<&str> = MEM_TYPES.iter().map(|(_, l)| *l).collect();
        kind.set_model(Some(&gtk::StringList::new(&tn)));
        kind.set_selected(MEM_TYPES.iter().position(|(k, _)| *k == s(&v, "type")).unwrap_or(0) as u32);
        g.add(&kind);
        let title = adw::EntryRow::new();
        title.set_title("标题");
        title.set_text(&s(&v, "title"));
        g.add(&title);
        let owner = adw::ComboRow::new();
        owner.set_title("归属");
        let agents = app().agents.borrow().clone();
        let mut on = vec!["共享".to_string()];
        on.extend(agents.iter().map(|a| s(a, "name")));
        let orefs: Vec<&str> = on.iter().map(|x| x.as_str()).collect();
        owner.set_model(Some(&gtk::StringList::new(&orefs)));
        let cur = s(&v, "agent_id");
        owner.set_selected(agents.iter().position(|a| s(a, "id") == cur).map(|p| p as u32 + 1).unwrap_or(0));
        g.add(&owner);
        let pinned = adw::SwitchRow::new();
        pinned.set_title("置顶");
        pinned.set_active(b(&v, "pinned"));
        g.add(&pinned);
        page.add(&g);
        let gc = adw::PreferencesGroup::new();
        gc.set_title("内容");
        let content = text_area(&s(&v, "content"), 160, false);
        gc.add(&content);
        page.add(&gc);
        let id = m.as_ref().map(|x| s(x, "id"));
        if let Some(id) = id.clone() {
            let gx = adw::PreferencesGroup::new();
            let del = gtk::Button::new();
            del.set_child(Some(&icons::label_box("trash", "删除", 16)));
            del.add_css_class("destructive-action");
            del.add_css_class("pill");
            del.set_halign(gtk::Align::Center);
            let (me, dd) = (self.clone(), d.clone());
            del.connect_clicked(move |_| {
                let (me, dd) = (me.clone(), dd.clone());
                call("DELETE", format!("/api/memories/{id}"), None, move |_| {
                    dd.close();
                    me.reload();
                });
            });
            gx.add(&del);
            page.add(&gx);
        }
        tv.set_content(Some(&page));
        d.set_child(Some(&tv));
        let dd = d.clone();
        cancel.connect_clicked(move |_| {
            dd.close();
        });
        let (me, dd) = (self.clone(), d.clone());
        save.connect_clicked(move |_| {
            let t = title.text().trim().to_string();
            if t.is_empty() {
                toast("请填写标题");
                return;
            }
            let aid = match owner.selected() {
                0 => String::new(),
                k => agents.get(k as usize - 1).map(|a| s(a, "id")).unwrap_or_default(),
            };
            let kind_v = MEM_TYPES[kind.selected().min(3) as usize].0;
            let (me, dd) = (me.clone(), dd.clone());
            let done = move |_: Value| {
                dd.close();
                me.reload();
            };
            match &id {
                Some(id) => call("PUT", format!("/api/memories/{id}"), Some(json!({"type": kind_v, "title": t, "content": tv_text(&content), "pinned": pinned.is_active(), "agent_id": aid})), done),
                None => {
                    let mut body = json!({"type": kind_v, "title": t, "content": tv_text(&content), "pinned": pinned.is_active()});
                    if !aid.is_empty() {
                        body["agent_id"] = Value::String(aid);
                    }
                    call("POST", "/api/memories", Some(body), done)
                }
            }
        });
        d.present(Some(&app().win));
    }
}

// ======================= 指令 =======================

const MAX_INSTR: usize = 20 * 1024;

fn instructions(nav: &adw::NavigationView) {
    let page = adw::PreferencesPage::new();
    let g = adw::PreferencesGroup::new();
    g.set_title("个人指令");
    g.set_description(Some("每次对话都会带上，模型不会改它。"));
    let text = text_area("", 320, false);
    g.add(&text);
    let count = util::label("", &["caption", "dim-label"]);
    count.set_xalign(1.0);
    count.set_margin_top(6);
    g.add(&count);
    page.add(&g);
    let save = gtk::Button::with_label("保存");
    save.add_css_class("suggested-action");
    push(nav, "指令", &page, &[save.clone().upcast()]);
    let upd = {
        let (t, c, sv) = (text.clone(), count.clone(), save.clone());
        move || {
            let n = tv_text(&t).len();
            c.set_text(&format!("{:.1} / 20 KB", n as f64 / 1024.0));
            if n > MAX_INSTR {
                c.add_css_class("error");
            } else {
                c.remove_css_class("error");
            }
            sv.set_sensitive(n <= MAX_INSTR);
        }
    };
    let u2 = upd.clone();
    text.buffer().connect_changed(move |_| u2());
    let t2 = text.clone();
    call("GET", "/api/me/instructions", None, move |v| {
        t2.buffer().set_text(&s(&v, "instructions"));
        upd();
    });
    save.connect_clicked(move |_| {
        call("PUT", "/api/me/instructions", Some(json!({"instructions": tv_text(&text)})), |_| toast("已保存"));
    });
}
