//! 定时任务：列表、编辑页、执行记录（docs/ui.md 3.7）。

use crate::app::{self, app, call, toast};
use crate::icons::{self, LIcon};
use crate::mcp;
use crate::util::{self, b, i, s};
use adw::prelude::*;
use chrono::{Local, TimeZone, Timelike};
use serde_json::{json, Value};
use std::cell::RefCell;
use std::rc::Rc;

const WEEK: [(&str, u32); 7] = [("一", 1), ("二", 2), ("三", 3), ("四", 4), ("五", 5), ("六", 6), ("日", 0)];

/// 计划的自然语言描述：「每天 09:00」「每 30 分钟」「12 月 6 日 08:00 一次」。
pub fn describe(sch: &Value) -> String {
    match s(sch, "kind").as_str() {
        "interval" => {
            let m = i(sch, "minutes");
            if m >= 60 && m % 60 == 0 {
                format!("每 {} 小时", m / 60)
            } else {
                format!("每 {m} 分钟")
            }
        }
        "once" => {
            let at = i(sch, "at");
            match Local.timestamp_millis_opt(at).single() {
                Some(t) => format!("{} 一次", t.format("%-m月%-d日 %H:%M")),
                None => "一次".into(),
            }
        }
        _ => {
            let expr = s(sch, "expr");
            match parse_cron(&expr) {
                Mode::Daily(h, m) => format!("每天 {h:02}:{m:02}"),
                Mode::Weekly(days, h, m) => {
                    let names: Vec<&str> = WEEK.iter().filter(|(_, d)| days.contains(d)).map(|(n, _)| *n).collect();
                    format!("每周{} {h:02}:{m:02}", names.join("、"))
                }
                Mode::Hourly(m) => format!("每小时第 {m} 分"),
                Mode::Cron => format!("Cron {expr}"),
            }
        }
    }
}

#[derive(Clone, PartialEq)]
enum Mode {
    Daily(u32, u32),
    Weekly(Vec<u32>, u32, u32),
    Hourly(u32),
    Cron,
}

fn parse_cron(expr: &str) -> Mode {
    let f: Vec<&str> = expr.split_whitespace().collect();
    if f.len() != 5 {
        return Mode::Cron;
    }
    let num = |x: &str| x.parse::<u32>().ok();
    match (num(f[0]), num(f[1]), f[2], f[3], f[4]) {
        (Some(m), Some(h), "*", "*", "*") => Mode::Daily(h, m),
        (Some(m), Some(h), "*", "*", dow) => {
            let days: Option<Vec<u32>> = dow.split(',').map(|d| num(d).map(|x| x % 7)).collect();
            match days {
                Some(d) if !d.is_empty() => Mode::Weekly(d, h, m),
                _ => Mode::Cron,
            }
        }
        (Some(m), None, "*", "*", "*") if f[1] == "*" => Mode::Hourly(m),
        _ => Mode::Cron,
    }
}

/// 接下来几次执行时间（本地预览）。
fn next_runs(sch: &Value, n: usize) -> Result<Vec<i64>, String> {
    match s(sch, "kind").as_str() {
        "interval" => {
            let m = i(sch, "minutes");
            if m <= 0 {
                return Err("间隔要大于 0".into());
            }
            let now = util::now_ms();
            Ok((1..=n as i64).map(|k| now + k * m * 60_000).collect())
        }
        "once" => Ok(vec![i(sch, "at")]),
        _ => {
            let expr = s(sch, "expr");
            if expr.split_whitespace().count() != 5 {
                return Err("Cron 表达式要 5 段（分 时 日 月 周）".into());
            }
            let c = croner::Cron::new(&expr).parse().map_err(|_| "Cron 表达式不对".to_string())?;
            Ok(c.iter_after(Local::now()).take(n).map(|t| t.timestamp_millis()).collect())
        }
    }
}

fn local_tz() -> String {
    iana_time_zone::get_timezone().unwrap_or_default()
}

pub struct TasksPage {
    pub root: adw::ToolbarView,
    nav: adw::NavigationView,
    list: gtk::ListBox,
    stack: gtk::Stack,
}

impl TasksPage {
    pub fn new() -> Rc<TasksPage> {
        let nav = adw::NavigationView::new();
        let list = gtk::ListBox::new();
        list.add_css_class("boxed-list");
        list.set_selection_mode(gtk::SelectionMode::None);
        let clamp = adw::Clamp::new();
        clamp.set_maximum_size(760);
        clamp.set_child(Some(&list));
        clamp.set_margin_top(18);
        clamp.set_valign(gtk::Align::Start);
        clamp.set_margin_bottom(18);
        clamp.set_margin_start(12);
        clamp.set_margin_end(12);
        let sc = gtk::ScrolledWindow::new();
        sc.set_hscrollbar_policy(gtk::PolicyType::Never);
        sc.set_child(Some(&clamp));
        let stack = gtk::Stack::new();
        stack.add_named(&sc, Some("list"));
        stack.add_named(&util::empty_state("calendarClock", "还没有定时任务"), Some("empty"));
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        hb.pack_start(&crate::shell::sidebar_toggle());
        hb.set_title_widget(Some(&adw::WindowTitle::new("定时任务", "")));
        let add = gtk::Button::new();
        add.set_child(Some(&icons::label_box("plus", "新建", 16)));
        add.add_css_class("flat");
        hb.pack_end(&add);
        tv.add_top_bar(&hb);
        tv.set_content(Some(&stack));
        let lp = adw::NavigationPage::new(&tv, "定时任务");
        nav.add(&lp);
        let root = adw::ToolbarView::new();
        root.set_content(Some(&nav));
        let p = Rc::new(TasksPage { root, nav, list, stack });
        let w = Rc::downgrade(&p);
        add.connect_clicked(move |_| {
            if let Some(p) = w.upgrade() {
                p.edit(None);
            }
        });
        p
    }

    pub fn reload(self: &Rc<Self>) {
        let me = self.clone();
        call("GET", "/api/tasks", None, move |v| me.render(v.as_array().cloned().unwrap_or_default()));
    }

    fn render(self: &Rc<Self>, tasks: Vec<Value>) {
        self.list.remove_all();
        self.stack.set_visible_child_name(if tasks.is_empty() { "empty" } else { "list" });
        let workers = app().workers.borrow().clone();
        for t in tasks {
            let r = adw::ActionRow::new();
            r.set_activatable(true);
            r.set_title(&mcp::glib_escape(&s(&t, "name")));
            let ws: Vec<String> = util::strs(&t, "workers").iter().map(|id| workers.iter().find(|w| s(w, "id") == *id).map(|w| s(w, "name")).unwrap_or_else(|| "Worker".into())).collect();
            let mut sub = describe(&t["schedule"]);
            if let Some(n) = t.get("next_run_at").and_then(|x| x.as_i64()) {
                sub += &format!(" · 下次 {}", util::fmt_datetime(n));
            }
            if !ws.is_empty() {
                sub += &format!("\n{}", ws.join("、"));
            }
            r.set_subtitle(&mcp::glib_escape(&sub));
            r.set_subtitle_lines(2);
            let last = &t["last_run"];
            let (ic, tip, cls) = match s(last, "status").as_str() {
                "success" => ("circleCheck", "上次成功", "ok-fg"),
                "failed" => ("circleX", "上次失败", "err-fg"),
                "skipped" => ("circleSlash", "上次跳过", "dim-label"),
                "running" => ("loader", "运行中", "dim-label"),
                "cancelled" => ("circleSlash", "上次已停止", "dim-label"),
                _ => ("clock", "还没执行过", "dim-label"),
            };
            let li = LIcon::new(ic, 20);
            li.add_css_class(cls);
            li.set_tooltip_text(Some(tip));
            r.add_prefix(&li);
            let sw = gtk::Switch::new();
            sw.set_valign(gtk::Align::Center);
            sw.set_active(b(&t, "enabled"));
            let (tt, me) = (t.clone(), self.clone());
            sw.connect_state_set(move |_, on| {
                let mut body = task_input(&tt);
                body["enabled"] = Value::Bool(on);
                let me = me.clone();
                call("PUT", format!("/api/tasks/{}", s(&tt, "id")), Some(body), move |_| me.reload());
                gtk::glib::Propagation::Proceed
            });
            r.add_suffix(&sw);
            r.add_suffix(&LIcon::new("chevronRight", 16));
            let (tt, me) = (t.clone(), self.clone());
            r.connect_activated(move |_| me.edit(Some(tt.clone())));
            self.list.append(&r);
        }
    }

    fn edit(self: &Rc<Self>, task: Option<Value>) {
        let form = TaskForm::new(task.clone(), self.clone());
        let title = if task.is_some() { "编辑任务" } else { "新建任务" };
        let tv = adw::ToolbarView::new();
        let hb = adw::HeaderBar::new();
        hb.set_title_widget(Some(&adw::WindowTitle::new(title, "")));
        let save = gtk::Button::with_label("保存");
        save.add_css_class("suggested-action");
        hb.pack_end(&save);
        tv.add_top_bar(&hb);
        tv.set_content(Some(&form.page));
        let np = adw::NavigationPage::new(&tv, title);
        let f = form.clone();
        save.connect_clicked(move |_| f.save());
        self.nav.push(&np);
    }

    fn pop(&self) {
        self.nav.pop();
    }
}

fn task_input(t: &Value) -> Value {
    json!({
        "name": s(t, "name"), "workers": t.get("workers").cloned().unwrap_or(json!([])), "model": t["model"].clone(), "prompt": s(t, "prompt"),
        "permission": s(t, "permission"), "disabled_mcp": t.get("disabled_mcp").cloned().unwrap_or(json!([])), "schedule": t["schedule"].clone(),
        "missed": s(t, "missed"), "reuse_session": b(t, "reuse_session"), "notify": t.get("notify").cloned().unwrap_or(json!({"on_success": false, "on_failure": true})), "enabled": b(t, "enabled")
    })
}

struct TaskForm {
    page: adw::PreferencesPage,
    owner: Rc<TasksPage>,
    id: Option<String>,
    name: adw::EntryRow,
    prompt: gtk::TextView,
    model: adw::ComboRow,
    models: Vec<Value>,
    perm: adw::ComboRow,
    workers: RefCell<Vec<String>>,
    disabled_mcp: RefCell<Vec<String>>,
    mcp_list: gtk::ListBox,
    kind: RefCell<String>,
    kind_btns: Vec<(String, gtk::ToggleButton)>,
    hour: gtk::SpinButton,
    minute: gtk::SpinButton,
    days: Vec<(u32, gtk::ToggleButton)>,
    interval: adw::SpinRow,
    cron: adw::EntryRow,
    date: gtk::Calendar,
    date_btn: gtk::MenuButton,
    time_row: adw::ActionRow,
    days_row: adw::ActionRow,
    date_row: adw::ActionRow,
    preview: gtk::Label,
    missed: adw::ComboRow,
    reuse: adw::ComboRow,
    on_success: adw::SwitchRow,
    on_failure: adw::SwitchRow,
    enabled: adw::SwitchRow,
}

impl TaskForm {
    fn new(task: Option<Value>, owner: Rc<TasksPage>) -> Rc<TaskForm> {
        let t = task.clone().unwrap_or(Value::Null);
        let page = adw::PreferencesPage::new();
        let a = app();
        let cfg = a.cfg.borrow().clone();

        let g = adw::PreferencesGroup::new();
        let name = adw::EntryRow::new();
        name.set_title("名字");
        name.set_text(&s(&t, "name"));
        g.add(&name);
        let models = a.models.borrow().clone();
        let model = adw::ComboRow::new();
        model.set_title("模型");
        let names: Vec<String> = models.iter().map(|m| format!("{} · {}", s(m, "provider_name"), if s(m, "name").is_empty() { s(m, "model_id") } else { s(m, "name") })).collect();
        let nrefs: Vec<&str> = names.iter().map(|x| x.as_str()).collect();
        model.set_model(Some(&gtk::StringList::new(&nrefs)));
        let cur = if t.is_null() { cfg.last_model.clone().unwrap_or(Value::Null) } else { t["model"].clone() };
        if let Some(pos) = models.iter().position(|m| s(m, "provider_id") == s(&cur, "provider_id") && s(m, "model_id") == s(&cur, "model_id")) {
            model.set_selected(pos as u32);
        }
        g.add(&model);
        let perm = adw::ComboRow::new();
        perm.set_title("权限档位");
        perm.set_model(Some(&gtk::StringList::new(&["完全信任", "危险操作需确认", "只读"])));
        perm.set_selected(match s(&t, "permission").as_str() {
            "full" => 0,
            "readonly" => 2,
            _ => 1,
        });
        g.add(&perm);
        page.add(&g);

        let gp = adw::PreferencesGroup::new();
        gp.set_title("提示词");
        let prompt = gtk::TextView::new();
        prompt.set_wrap_mode(gtk::WrapMode::WordChar);
        prompt.add_css_class("card");
        prompt.set_top_margin(10);
        prompt.set_bottom_margin(10);
        prompt.set_left_margin(10);
        prompt.set_right_margin(10);
        prompt.set_size_request(-1, 120);
        prompt.buffer().set_text(&s(&t, "prompt"));
        gp.add(&prompt);
        page.add(&gp);

        let gw = adw::PreferencesGroup::new();
        gw.set_title("引用的 Worker");
        let wl = gtk::ListBox::new();
        wl.add_css_class("boxed-list");
        wl.set_selection_mode(gtk::SelectionMode::None);
        gw.add(&wl);
        page.add(&gw);
        let gm = adw::PreferencesGroup::new();
        gm.set_title("MCP");
        let mcp_list = gtk::ListBox::new();
        mcp_list.add_css_class("boxed-list");
        mcp_list.set_selection_mode(gtk::SelectionMode::None);
        gm.add(&mcp_list);
        page.add(&gm);

        // 计划
        let gs = adw::PreferencesGroup::new();
        gs.set_title("计划");
        let seg = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        seg.add_css_class("linked");
        seg.set_halign(gtk::Align::Start);
        seg.set_margin_bottom(8);
        let mut kind_btns = vec![];
        let mut first: Option<gtk::ToggleButton> = None;
        for (k, label) in [("daily", "每天"), ("weekly", "每周"), ("hourly", "每小时"), ("interval", "间隔"), ("cron", "Cron"), ("once", "一次")] {
            let bt = gtk::ToggleButton::with_label(label);
            if let Some(f) = &first {
                bt.set_group(Some(f));
            } else {
                first = Some(bt.clone());
            }
            seg.append(&bt);
            kind_btns.push((k.to_string(), bt));
        }
        gs.add(&seg);
        let hour = gtk::SpinButton::with_range(0.0, 23.0, 1.0);
        let minute = gtk::SpinButton::with_range(0.0, 59.0, 1.0);
        for sp in [&hour, &minute] {
            sp.set_valign(gtk::Align::Center);
            sp.set_numeric(true);
            sp.connect_output(|sp| {
                sp.set_text(&format!("{:02}", sp.value() as i64));
                gtk::glib::Propagation::Stop
            });
        }
        let time_row = adw::ActionRow::new();
        time_row.set_title("时间");
        let tb = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        tb.append(&hour);
        tb.append(&gtk::Label::new(Some(":")));
        tb.append(&minute);
        time_row.add_suffix(&tb);
        let days_row = adw::ActionRow::new();
        days_row.set_title("星期");
        let db = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        db.add_css_class("linked");
        db.set_valign(gtk::Align::Center);
        let mut days = vec![];
        for (n, d) in WEEK {
            let bt = gtk::ToggleButton::with_label(n);
            db.append(&bt);
            days.push((d, bt));
        }
        days_row.add_suffix(&db);
        let interval = adw::SpinRow::with_range(1.0, 10080.0, 5.0);
        interval.set_title("间隔（分钟）");
        let cron = adw::EntryRow::new();
        cron.set_title("Cron 表达式（分 时 日 月 周）");
        let date = gtk::Calendar::new();
        let date_btn = gtk::MenuButton::new();
        let dpop = gtk::Popover::new();
        dpop.set_child(Some(&date));
        date_btn.set_popover(Some(&dpop));
        date_btn.set_valign(gtk::Align::Center);
        let date_row = adw::ActionRow::new();
        date_row.set_title("日期");
        date_row.add_suffix(&date_btn);
        let lb = gtk::ListBox::new();
        lb.add_css_class("boxed-list");
        lb.set_selection_mode(gtk::SelectionMode::None);
        lb.append(&date_row);
        lb.append(&days_row);
        lb.append(&time_row);
        lb.append(&interval);
        lb.append(&cron);
        gs.add(&lb);
        let preview = util::label("", &["caption", "dim-label"]);
        preview.set_margin_top(8);
        preview.set_wrap(true);
        gs.add(&preview);
        page.add(&gs);

        let go = adw::PreferencesGroup::new();
        go.set_title("选项");
        let missed = adw::ComboRow::new();
        missed.set_title("错过时");
        missed.set_model(Some(&gtk::StringList::new(&["上线后补跑", "跳过"])));
        missed.set_selected(if s(&t, "missed") == "skip" { 1 } else { 0 });
        go.add(&missed);
        let reuse = adw::ComboRow::new();
        reuse.set_title("会话");
        reuse.set_model(Some(&gtk::StringList::new(&["每次新开会话", "沿用同一会话"])));
        reuse.set_selected(if b(&t, "reuse_session") { 1 } else { 0 });
        go.add(&reuse);
        let on_success = adw::SwitchRow::new();
        on_success.set_title("成功时通知");
        on_success.set_active(b(&t["notify"], "on_success"));
        go.add(&on_success);
        let on_failure = adw::SwitchRow::new();
        on_failure.set_title("失败时通知");
        on_failure.set_active(if t.is_null() { true } else { b(&t["notify"], "on_failure") });
        go.add(&on_failure);
        let enabled = adw::SwitchRow::new();
        enabled.set_title("启用");
        enabled.set_active(t.is_null() || b(&t, "enabled"));
        go.add(&enabled);
        page.add(&go);

        let f = Rc::new(TaskForm {
            page,
            owner,
            id: task.as_ref().map(|t| s(t, "id")),
            name,
            prompt,
            model,
            models,
            perm,
            workers: RefCell::new(if t.is_null() { cfg.last_workers.clone() } else { util::strs(&t, "workers") }),
            disabled_mcp: RefCell::new(util::strs(&t, "disabled_mcp")),
            mcp_list,
            kind: RefCell::new("daily".into()),
            kind_btns,
            hour,
            minute,
            days,
            interval,
            cron,
            date,
            date_btn,
            time_row,
            days_row,
            date_row,
            preview,
            missed,
            reuse,
            on_success,
            on_failure,
            enabled,
        });

        // worker 勾选
        for w in a.workers.borrow().iter() {
            let r = adw::ActionRow::new();
            r.set_title(&mcp::glib_escape(&s(w, "name")));
            r.set_subtitle(if b(w, "online") { "在线" } else { "离线" });
            let cb = gtk::CheckButton::new();
            cb.set_active(f.workers.borrow().contains(&s(w, "id")));
            r.add_prefix(&cb);
            r.set_activatable_widget(Some(&cb));
            let (ff, id) = (f.clone(), s(w, "id"));
            cb.connect_toggled(move |c| {
                let mut ws = ff.workers.borrow().clone();
                ws.retain(|x| *x != id);
                if c.is_active() {
                    ws.push(id.clone());
                }
                ff.workers.replace(ws);
                ff.load_mcp();
            });
            wl.append(&r);
        }
        if a.workers.borrow().is_empty() {
            let r = adw::ActionRow::new();
            r.set_title("不引用 Worker（纯对话）");
            wl.append(&r);
        }

        // 计划初值
        let sch = t.get("schedule").cloned().unwrap_or(json!({"kind": "cron", "expr": "0 9 * * *"}));
        let now = Local::now();
        f.hour.set_value(9.0);
        f.minute.set_value(0.0);
        f.interval.set_value(30.0);
        let k = match s(&sch, "kind").as_str() {
            "interval" => {
                f.interval.set_value(i(&sch, "minutes") as f64);
                "interval"
            }
            "once" => {
                if let Some(at) = Local.timestamp_millis_opt(i(&sch, "at")).single() {
                    if let Ok(d) = gtk::glib::DateTime::from_unix_local(at.timestamp()) {
                        f.date.select_day(&d);
                    }
                    f.hour.set_value(at.hour() as f64);
                    f.minute.set_value(at.minute() as f64);
                }
                "once"
            }
            _ => {
                let expr = s(&sch, "expr");
                f.cron.set_text(&expr);
                match parse_cron(&expr) {
                    Mode::Daily(h, m) => {
                        f.hour.set_value(h as f64);
                        f.minute.set_value(m as f64);
                        "daily"
                    }
                    Mode::Weekly(ds, h, m) => {
                        f.hour.set_value(h as f64);
                        f.minute.set_value(m as f64);
                        for (d, bt) in f.days.iter() {
                            bt.set_active(ds.contains(d));
                        }
                        "weekly"
                    }
                    Mode::Hourly(m) => {
                        f.minute.set_value(m as f64);
                        "hourly"
                    }
                    Mode::Cron => "cron",
                }
            }
        };
        if !t.is_null() && s(&sch, "kind") != "once" {
            let _ = now;
        }
        f.kind.replace(k.to_string());
        for (kk, bt) in f.kind_btns.iter() {
            bt.set_active(kk == k);
            let (ff, kk) = (f.clone(), kk.clone());
            bt.connect_toggled(move |b| {
                if b.is_active() {
                    ff.kind.replace(kk.clone());
                    ff.sync();
                }
            });
        }
        let ff = f.clone();
        f.hour.connect_value_changed(move |_| ff.sync());
        let ff = f.clone();
        f.minute.connect_value_changed(move |_| ff.sync());
        let ff = f.clone();
        f.interval.connect_value_notify(move |_| ff.sync());
        let ff = f.clone();
        f.cron.connect_changed(move |_| ff.sync());
        let ff = f.clone();
        f.date.connect_day_selected(move |_| ff.sync());
        for (_, bt) in f.days.iter() {
            let ff = f.clone();
            bt.connect_toggled(move |_| ff.sync());
        }
        f.sync();
        f.load_mcp();

        // 已有任务：立即执行、删除、执行记录
        if let Some(id) = f.id.clone() {
            let ga = adw::PreferencesGroup::new();
            let bx = gtk::Box::new(gtk::Orientation::Horizontal, 12);
            let run = gtk::Button::new();
            run.set_child(Some(&icons::label_box("play", "立即执行一次", 16)));
            run.add_css_class("pill");
            let del = gtk::Button::new();
            del.set_child(Some(&icons::label_box("trash", "删除", 16)));
            del.add_css_class("pill");
            del.add_css_class("destructive-action");
            bx.append(&run);
            bx.append(&del);
            ga.add(&bx);
            f.page.add(&ga);
            let id1 = id.clone();
            run.connect_clicked(move |_| {
                call("POST", format!("/api/tasks/{id1}/run"), None, |v| {
                    let sid = s(&v, "session_id");
                    toast("已开始执行");
                    if let (Some(m), false) = (app().main.get(), sid.is_empty()) {
                        m.open_session(&sid);
                    }
                });
            });
            let (id2, ff) = (id.clone(), f.clone());
            del.connect_clicked(move |_| {
                let d = adw::AlertDialog::new(Some("删除定时任务？"), Some("执行记录会一起删除，已产生的会话保留。"));
                d.add_responses(&[("cancel", "取消"), ("delete", "删除")]);
                d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
                d.set_close_response("cancel");
                let (id3, f3) = (id2.clone(), ff.clone());
                d.connect_response(None, move |_, r| {
                    if r == "delete" {
                        let f4 = f3.clone();
                        call("DELETE", format!("/api/tasks/{id3}"), None, move |_| {
                            f4.owner.pop();
                            f4.owner.reload();
                        });
                    }
                });
                d.present(Some(&app().win));
            });
            let gr = adw::PreferencesGroup::new();
            gr.set_title("执行记录");
            let rl = gtk::ListBox::new();
            rl.add_css_class("boxed-list");
            rl.set_selection_mode(gtk::SelectionMode::None);
            gr.add(&rl);
            f.page.add(&gr);
            call("GET", format!("/api/tasks/{id}/runs?limit=50"), None, move |v| {
                let runs = v.as_array().cloned().unwrap_or_default();
                if runs.is_empty() {
                    let r = adw::ActionRow::new();
                    r.set_title("还没有执行过");
                    rl.append(&r);
                }
                for run in runs {
                    let r = adw::ActionRow::new();
                    let st = s(&run, "status");
                    let label = match st.as_str() {
                        "success" => "成功",
                        "failed" => "失败",
                        "skipped" => "跳过",
                        "running" => "运行中",
                        "cancelled" => "已停止",
                        _ => "",
                    };
                    r.set_title(&format!("{} · {label}", util::fmt_datetime(i(&run, "started_at"))));
                    let sum = if s(&run, "error").is_empty() { s(&run, "summary") } else { s(&run, "error") };
                    r.set_subtitle(&mcp::glib_escape(&sum));
                    r.set_subtitle_lines(2);
                    let ic = LIcon::new(
                        match st.as_str() {
                            "success" => "circleCheck",
                            "failed" => "circleX",
                            "running" => "loader",
                            _ => "circleSlash",
                        },
                        18,
                    );
                    r.add_prefix(&ic);
                    if let Some(sid) = run.get("session_id").and_then(|x| x.as_str()).map(String::from) {
                        r.set_activatable(true);
                        r.add_suffix(&LIcon::new("chevronRight", 16));
                        r.connect_activated(move |_| {
                            if let Some(m) = app().main.get() {
                                m.open_session(&sid);
                            }
                        });
                    }
                    rl.append(&r);
                }
            });
        }
        f
    }

    fn time_hm(&self) -> (u32, u32) {
        (self.hour.value() as u32, self.minute.value() as u32)
    }

    fn schedule(&self) -> Value {
        let (h, m) = self.time_hm();
        let tz = local_tz();
        match self.kind.borrow().as_str() {
            "daily" => json!({"kind": "cron", "expr": format!("{m} {h} * * *"), "tz": tz}),
            "weekly" => {
                let ds: Vec<String> = self.days.iter().filter(|(_, b)| b.is_active()).map(|(d, _)| d.to_string()).collect();
                json!({"kind": "cron", "expr": format!("{m} {h} * * {}", if ds.is_empty() { "1".into() } else { ds.join(",") }), "tz": tz})
            }
            "hourly" => json!({"kind": "cron", "expr": format!("{m} * * * *"), "tz": tz}),
            "interval" => json!({"kind": "interval", "minutes": self.interval.value() as i64}),
            "cron" => json!({"kind": "cron", "expr": self.cron.text().trim(), "tz": tz}),
            _ => {
                let d = self.date.date();
                let at = Local.with_ymd_and_hms(d.year(), d.month() as u32, d.day_of_month() as u32, h, m, 0).single().map(|t| t.timestamp_millis()).unwrap_or(0);
                json!({"kind": "once", "at": at})
            }
        }
    }

    fn sync(&self) {
        let k = self.kind.borrow().clone();
        self.date_row.set_visible(k == "once");
        self.days_row.set_visible(k == "weekly");
        self.time_row.set_visible(matches!(k.as_str(), "daily" | "weekly" | "once" | "hourly"));
        self.hour.set_visible(k != "hourly");
        self.time_row.set_title(if k == "hourly" { "第几分" } else { "时间" });
        self.interval.set_visible(k == "interval");
        self.cron.set_visible(k == "cron");
        let d = self.date.date();
        self.date_btn.set_label(&format!("{}年{}月{}日", d.year(), d.month(), d.day_of_month()));
        let sch = self.schedule();
        match next_runs(&sch, 3) {
            Ok(v) if !v.is_empty() => {
                let t: Vec<String> = v.iter().map(|x| util::fmt_datetime(*x)).collect();
                self.preview.set_text(&format!("{} · 接下来：{}", describe(&sch), t.join("，")));
                self.preview.remove_css_class("error");
            }
            Ok(_) => self.preview.set_text(""),
            Err(e) => {
                self.preview.set_text(&e);
                self.preview.add_css_class("error");
            }
        }
    }

    fn load_mcp(self: &Rc<Self>) {
        let me = self.clone();
        app::spawn(async move {
            let mut items: Vec<(String, Value)> = vec![];
            if let Ok(v) = app::req("GET", "/api/mcp", None).await {
                for m in v.as_array().cloned().unwrap_or_default() {
                    items.push(("服务器".into(), m));
                }
            }
            let workers = app().workers.borrow().clone();
            let wids = me.workers.borrow().clone();
            for wid in wids {
                let wn = workers.iter().find(|w| s(w, "id") == wid).map(|w| s(w, "name")).unwrap_or_default();
                if let Ok(v) = app::req("GET", &format!("/api/workers/{wid}/mcp"), None).await {
                    for m in v.as_array().cloned().unwrap_or_default() {
                        items.push((wn.clone(), m));
                    }
                }
            }
            me.mcp_list.remove_all();
            if items.is_empty() {
                let r = adw::ActionRow::new();
                r.set_title("没有可用的 MCP");
                me.mcp_list.append(&r);
            }
            let disabled = me.disabled_mcp.borrow().clone();
            for (g, m) in items {
                let r = adw::SwitchRow::new();
                r.set_title(&mcp::glib_escape(&s(&m, "name")));
                r.set_subtitle(&mcp::glib_escape(&g));
                r.add_prefix(&mcp::state_dot(&m));
                r.set_active(b(&m, "enabled") && !disabled.contains(&s(&m, "id")));
                r.set_sensitive(b(&m, "enabled"));
                let (ff, id) = (me.clone(), s(&m, "id"));
                r.connect_active_notify(move |r| {
                    let mut d = ff.disabled_mcp.borrow().clone();
                    d.retain(|x| *x != id);
                    if !r.is_active() {
                        d.push(id.clone());
                    }
                    ff.disabled_mcp.replace(d);
                });
                me.mcp_list.append(&r);
            }
        });
    }

    fn save(self: &Rc<Self>) {
        let name = self.name.text().trim().to_string();
        if name.is_empty() {
            toast("请填写名字");
            return;
        }
        let buf = self.prompt.buffer();
        let prompt = buf.text(&buf.start_iter(), &buf.end_iter(), false).trim().to_string();
        if prompt.is_empty() {
            toast("请填写提示词");
            return;
        }
        let Some(m) = self.models.get(self.model.selected() as usize) else {
            toast("没有可用的模型");
            return;
        };
        let sch = self.schedule();
        if let Err(e) = next_runs(&sch, 1) {
            toast(&e);
            return;
        }
        let perm = ["full", "confirm", "readonly"][self.perm.selected().min(2) as usize];
        let body = json!({
            "name": name, "workers": self.workers.borrow().clone(),
            "model": {"provider_id": s(m, "provider_id"), "model_id": s(m, "model_id")},
            "prompt": prompt, "permission": perm,
            "disabled_mcp": self.disabled_mcp.borrow().clone(), "schedule": sch,
            "missed": if self.missed.selected() == 1 { "skip" } else { "catch_up" },
            "reuse_session": self.reuse.selected() == 1,
            "notify": {"on_success": self.on_success.is_active(), "on_failure": self.on_failure.is_active()},
            "enabled": self.enabled.is_active(),
        });
        let me = self.clone();
        let (method, path) = match &self.id {
            Some(id) => ("PUT", format!("/api/tasks/{id}")),
            None => ("POST", "/api/tasks".to_string()),
        };
        call(method, path, Some(body), move |_| {
            toast("已保存");
            me.owner.pop();
            me.owner.reload();
        });
    }
}
