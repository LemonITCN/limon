//! 线条图标（Lucide 形状，24×24 描边）。和对话渲染器 control/shared/renderer/src/icons.ts 是同一套。
//!
//! GTK 的 symbolic 图标只会给填充上色，描边图标上不了色，所以这里自己画：按控件当前的前景色
//! （跟随深浅色、悬停、禁用）把 SVG 渲染成纹理并缓存。

use gtk::{gdk, gdk_pixbuf, gio, glib, graphene, prelude::*, subclass::prelude::*};
use std::cell::RefCell;
use std::collections::HashMap;

/// 智能体图标（Lucide 全名，如 "file-text"）。worker / server 小窗口经 #[path] 引入本文件时也能用。
#[path = "agent_icons.rs"]
#[allow(dead_code)]
pub mod agent_icons;

pub fn path(name: &str) -> &'static str {
    match name {
        "terminal" => r#"<polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/>"#,
        "file" => r#"<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/>"#,
        "folder" => r#"<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>"#,
        "search" => r#"<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>"#,
        "trash" => r#"<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>"#,
        "monitor" => r#"<rect width="20" height="14" x="2" y="3" rx="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/>"#,
        "laptop" => r#"<path d="M20 16V7a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v9m16 0H4m16 0 1.28 2.55a1 1 0 0 1-.9 1.45H3.62a1 1 0 0 1-.9-1.45L4 16"/>"#,
        "server" => r#"<rect width="20" height="8" x="2" y="2" rx="2" ry="2"/><rect width="20" height="8" x="2" y="14" rx="2" ry="2"/><line x1="6" x2="6.01" y1="6" y2="6"/><line x1="6" x2="6.01" y1="18" y2="18"/>"#,
        "external" => r#"<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>"#,
        "clipboard" => r#"<rect width="8" height="4" x="8" y="2" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>"#,
        "x" => r#"<path d="M18 6 6 18"/><path d="m6 6 12 12"/>"#,
        "check" => r#"<path d="M20 6 9 17l-5-5"/>"#,
        "checkCheck" => r#"<path d="M18 6 7 17l-5-5"/><path d="m22 10-7.5 7.5L13 16"/>"#,
        "clock" => r#"<circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/>"#,
        "globe" => r#"<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/>"#,
        "image" => r#"<rect width="18" height="18" x="3" y="3" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"/>"#,
        "link" => r#"<path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7"/><path d="M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7"/>"#,
        "puzzle" => r#"<path d="M19.4 14.9c-.3.3-.4.8-.3 1.2l1.5 3.8c.1.4-.1.8-.5.9l-3.8 1.5c-.4.1-.9 0-1.2-.3l-.6-.6a2 2 0 1 0-2.9 2.9"/><path d="M4.6 9.1c.3-.3.4-.8.3-1.2L3.4 4.1c-.1-.4.1-.8.5-.9l3.8-1.5c.4-.1.9 0 1.2.3l.6.6a2 2 0 1 0 2.9-2.9"/><rect x="7" y="7" width="10" height="10" rx="2"/>"#,
        "sparkle" => r#"<path d="M12 3l1.9 5.8L20 11l-6.1 2.2L12 19l-1.9-5.8L4 11l6.1-2.2z"/>"#,
        "copy" => r#"<rect width="14" height="14" x="8" y="8" rx="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>"#,
        "shield" => r#"<path d="M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.6 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z"/>"#,
        "shieldAlert" => r#"<path d="M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.6 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z"/><path d="M12 8v4"/><path d="M12 16h.01"/>"#,
        "eye" => r#"<path d="M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"/><circle cx="12" cy="12" r="3"/>"#,
        "alert" => r#"<circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/>"#,
        "info" => r#"<circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/>"#,
        "circleCheck" => r#"<circle cx="12" cy="12" r="10"/><path d="m9 12 2 2 4-4"/>"#,
        "circleX" => r#"<circle cx="12" cy="12" r="10"/><path d="m15 9-6 6"/><path d="m9 9 6 6"/>"#,
        "circleSlash" => r#"<circle cx="12" cy="12" r="10"/><line x1="9" x2="15" y1="15" y2="9"/>"#,
        "plus" => r#"<path d="M5 12h14"/><path d="M12 5v14"/>"#,
        "arrowUp" => r#"<path d="m5 12 7-7 7 7"/><path d="M12 19V5"/>"#,
        "square" => r#"<rect width="12" height="12" x="6" y="6" rx="2"/>"#,
        "panelLeft" => r#"<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M9 3v18"/>"#,
        "panelRight" => r#"<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M15 3v18"/>"#,
        "settings" => r#"<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>"#,
        "sliders" => r#"<line x1="21" x2="14" y1="4" y2="4"/><line x1="10" x2="3" y1="4" y2="4"/><line x1="21" x2="12" y1="12" y2="12"/><line x1="8" x2="3" y1="12" y2="12"/><line x1="21" x2="16" y1="20" y2="20"/><line x1="12" x2="3" y1="20" y2="20"/><line x1="14" x2="14" y1="2" y2="6"/><line x1="8" x2="8" y1="10" y2="14"/><line x1="16" x2="16" y1="18" y2="22"/>"#,
        "bell" => r#"<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.94 1.94 0 0 0 3.4 0"/>"#,
        "message" => r#"<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>"#,
        "squarePen" => r#"<path d="M12 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/><path d="M18.375 2.625a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-.853.505l-2.873.84a.5.5 0 0 1-.62-.62l.84-2.873a2 2 0 0 1 .506-.852z"/>"#,
        "calendarClock" => r#"<path d="M21 7.5V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h3.5"/><path d="M16 2v4"/><path d="M8 2v4"/><path d="M3 10h5"/><path d="M17.5 17.5 16 16.3V14"/><circle cx="16" cy="16" r="6"/>"#,
        "blank" => "",
        "menu" => r#"<line x1="4" x2="20" y1="12" y2="12"/><line x1="4" x2="20" y1="6" y2="6"/><line x1="4" x2="20" y1="18" y2="18"/>"#,
        "more" => r#"<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>"#,
        "pin" => r#"<path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/>"#,
        "pencil" => r#"<path d="M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z"/>"#,
        "logOut" => r#"<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><polyline points="16 17 21 12 16 7"/><line x1="21" y1="12" x2="9" y2="12"/>"#,
        "refresh" => r#"<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>"#,
        "download" => r#"<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/>"#,
        "chevronRight" => r#"<path d="m9 18 6-6-6-6"/>"#,
        "chevronLeft" => r#"<path d="m15 18-6-6 6-6"/>"#,
        "chevronDown" => r#"<path d="m6 9 6 6 6-6"/>"#,
        "lock" => r#"<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>"#,
        "at" => r#"<circle cx="12" cy="12" r="4"/><path d="M16 8v5a3 3 0 0 0 6 0v-1a10 10 0 1 0-4 8"/>"#,
        "play" => r#"<polygon points="6 3 20 12 6 21 6 3"/>"#,
        "power" => r#"<path d="M12 2v10"/><path d="M18.4 6.6a9 9 0 1 1-12.77.04"/>"#,
        "user" => r#"<path d="M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/>"#,
        "cpu" => r#"<rect width="16" height="16" x="4" y="4" rx="2"/><rect width="6" height="6" x="9" y="9" rx="1"/><path d="M15 2v2M15 20v2M2 15h2M2 9h2M20 15h2M20 9h2M9 2v2M9 20v2"/>"#,
        "loader" => r#"<path d="M21 12a9 9 0 1 1-6.219-8.56"/>"#,
        _ => agent_icons::path(name).unwrap_or(r#"<rect x="7" y="7" width="10" height="10" rx="2"/>"#),
    }
}

thread_local! {
    static CACHE: RefCell<HashMap<String, gdk::Texture>> = RefCell::new(HashMap::new());
}

fn hex(c: &gdk::RGBA) -> (String, f32) {
    let to = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u8;
    (format!("#{:02x}{:02x}{:02x}", to(c.red()), to(c.green()), to(c.blue())), c.alpha())
}

/// 把图标按颜色与像素尺寸渲染成纹理（缓存）。
pub fn texture(name: &str, color: &gdk::RGBA, px: i32, stroke: f32) -> Option<gdk::Texture> {
    let (h, a) = hex(color);
    let key = format!("{name}|{h}|{a:.2}|{px}|{stroke}");
    if let Some(t) = CACHE.with(|c| c.borrow().get(&key).cloned()) {
        return Some(t);
    }
    let svg = format!(
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{px}" height="{px}" viewBox="0 0 24 24" fill="none" stroke="{h}" stroke-opacity="{a}" stroke-width="{stroke}" stroke-linecap="round" stroke-linejoin="round">{}</svg>"#,
        path(name)
    );
    let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from_owned(svg.into_bytes()));
    let pb = gdk_pixbuf::Pixbuf::from_stream_at_scale(&stream, px, px, true, None::<&gio::Cancellable>).ok()?;
    #[allow(deprecated)]
    let t = gdk::Texture::for_pixbuf(&pb);
    CACHE.with(|c| c.borrow_mut().insert(key, t.clone()));
    Some(t)
}

mod imp {
    use super::*;
    use std::cell::Cell;

    #[derive(Default)]
    pub struct LIcon {
        pub name: RefCell<String>,
        pub size: Cell<i32>,
        /// 固定颜色（状态点等）；None 表示跟随前景色
        pub color: RefCell<Option<gdk::RGBA>>,
        /// 圆角底色（智能体徽标）；有底色时图标缩小居中
        pub bg: RefCell<Option<gdk::RGBA>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for LIcon {
        const NAME: &'static str = "LimonIcon";
        type Type = super::LIcon;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for LIcon {}

    impl WidgetImpl for LIcon {
        fn measure(&self, _o: gtk::Orientation, _for_size: i32) -> (i32, i32, i32, i32) {
            let s = self.size.get().max(1);
            (s, s, -1, -1)
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let w = self.obj();
            let full = self.size.get().max(1);
            let mut s = full;
            if let Some(bg) = *self.bg.borrow() {
                let x = ((w.width() - full) as f32 / 2.0).max(0.0);
                let y = ((w.height() - full) as f32 / 2.0).max(0.0);
                let r = graphene::Rect::new(x, y, full as f32, full as f32);
                let rr = gtk::gsk::RoundedRect::from_rect(r, full as f32 * 0.28);
                snapshot.push_rounded_clip(&rr);
                snapshot.append_color(&bg, &r);
                snapshot.pop();
                s = ((full as f32) * 0.62).round() as i32;
            }
            let color = self.color.borrow().unwrap_or_else(|| w.color());
            let px = s * w.scale_factor().max(1);
            let stroke = if s <= 14 { 2.25 } else { 2.0 };
            let Some(t) = texture(&self.name.borrow(), &color, px, stroke) else { return };
            let x = ((w.width() - s) as f32 / 2.0).max(0.0);
            let y = ((w.height() - s) as f32 / 2.0).max(0.0);
            snapshot.append_texture(&t, &graphene::Rect::new(x, y, s as f32, s as f32));
        }
    }
}

glib::wrapper! {
    pub struct LIcon(ObjectSubclass<imp::LIcon>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl LIcon {
    pub fn new(name: &str, size: i32) -> Self {
        let o: Self = glib::Object::new();
        o.imp().name.replace(name.to_string());
        o.imp().size.set(size);
        o.set_valign(gtk::Align::Center);
        o.set_halign(gtk::Align::Center);
        o
    }

    pub fn set_name(&self, name: &str) {
        self.imp().name.replace(name.to_string());
        self.queue_draw();
    }

    /// 智能体徽标：颜色圆角方块 + 白色线条图标（docs/platform.md 1.1，图标、颜色都是名字）。
    pub fn badge(icon: &str, color: &str, size: i32) -> Self {
        let o = Self::new(if icon.is_empty() { "bot" } else { icon }, size);
        o.set_badge(icon, color);
        o
    }

    pub fn set_badge(&self, icon: &str, color: &str) {
        let c = agent_icons::color_hex(color);
        let known = icon == "blank" || agent_icons::AGENT_ICONS.contains(&icon);
        self.imp().name.replace(if known { icon.to_string() } else { "bot".into() });
        self.imp().bg.replace(gdk::RGBA::parse(c).ok());
        self.imp().color.replace(gdk::RGBA::parse("#FFFFFF").ok());
        self.queue_draw();
    }

    pub fn set_fixed_color(&self, c: Option<&str>) {
        self.imp().color.replace(c.and_then(|c| gdk::RGBA::parse(c).ok()));
        self.queue_draw();
    }
}

/// 只有图标的扁平按钮（带悬停提示）。
pub fn button(name: &str, tip: &str) -> gtk::Button {
    let b = gtk::Button::new();
    b.set_child(Some(&LIcon::new(name, 18)));
    b.add_css_class("flat");
    if !tip.is_empty() {
        b.set_tooltip_text(Some(tip));
    }
    b.set_valign(gtk::Align::Center);
    b
}

/// 图标 + 文字的按钮内容。
pub fn label_box(name: &str, text: &str, size: i32) -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Horizontal, 6);
    b.append(&LIcon::new(name, size));
    let l = gtk::Label::new(Some(text));
    b.append(&l);
    b
}

/// 状态小圆点。
pub fn dot(color: &str) -> gtk::Box {
    let d = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    d.add_css_class("dot");
    d.add_css_class(color);
    d.set_valign(gtk::Align::Center);
    d
}
