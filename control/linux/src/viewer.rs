//! 原生看图（可缩放、保存）与附件另存为。

use crate::app::{self, app, spawn, toast};
use crate::icons;
use adw::prelude::*;
use gtk::{gdk, gio, glib};
use std::cell::Cell;
use std::rc::Rc;

pub fn open_image(id: &str, name: &str) {
    let id = id.to_string();
    let name = if name.is_empty() { "图片".to_string() } else { name.to_string() };
    let win = adw::Window::builder().transient_for(&app().win).modal(false).default_width(960).default_height(720).title(&name).build();
    let tv = adw::ToolbarView::new();
    let hb = adw::HeaderBar::new();
    let minus = gtk::Button::with_label("−");
    minus.add_css_class("flat");
    minus.set_tooltip_text(Some("缩小"));
    let fit = gtk::Button::with_label("适应窗口");
    fit.add_css_class("flat");
    let plus = gtk::Button::with_label("+");
    plus.add_css_class("flat");
    plus.set_tooltip_text(Some("放大"));
    let save = icons::button("download", "保存");
    hb.pack_start(&minus);
    hb.pack_start(&fit);
    hb.pack_start(&plus);
    hb.pack_end(&save);
    tv.add_top_bar(&hb);
    let pic = gtk::Picture::new();
    pic.set_can_shrink(true);
    pic.set_content_fit(gtk::ContentFit::Contain);
    let sc = gtk::ScrolledWindow::new();
    sc.set_child(Some(&pic));
    let sp = crate::util::spinner();
    sp.set_size_request(32, 32);
    let stack = gtk::Stack::new();
    stack.add_named(&sp, Some("loading"));
    stack.add_named(&sc, Some("pic"));
    tv.set_content(Some(&stack));
    win.set_content(Some(&tv));
    win.present();

    let scale = Rc::new(Cell::new(0.0f64)); // 0 = 适应窗口
    let size = Rc::new(Cell::new((0, 0)));
    let apply = {
        let (pic, scale, size) = (pic.clone(), scale.clone(), size.clone());
        Rc::new(move || {
            let (w, h) = size.get();
            let s = scale.get();
            if s <= 0.0 {
                pic.set_can_shrink(true);
                pic.set_size_request(-1, -1);
            } else {
                pic.set_can_shrink(false);
                pic.set_size_request((w as f64 * s) as i32, (h as f64 * s) as i32);
            }
        })
    };
    let step = |a: Rc<dyn Fn()>, sc: Rc<Cell<f64>>, f: f64| {
        move |_: &gtk::Button| {
            let cur = if sc.get() <= 0.0 { 1.0 } else { sc.get() };
            sc.set((cur * f).clamp(0.1, 8.0));
            a()
        }
    };
    minus.connect_clicked(step(apply.clone(), scale.clone(), 0.8));
    plus.connect_clicked(step(apply.clone(), scale.clone(), 1.25));
    {
        let (a, sc) = (apply.clone(), scale.clone());
        fit.connect_clicked(move |_| {
            sc.set(0.0);
            a()
        });
    }
    // Ctrl + 滚轮缩放
    let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
    {
        let (a, sc2) = (apply.clone(), scale.clone());
        scroll.connect_scroll(move |c, _, dy| {
            if !c.current_event_state().contains(gdk::ModifierType::CONTROL_MASK) {
                return glib::Propagation::Proceed;
            }
            let cur = if sc2.get() <= 0.0 { 1.0 } else { sc2.get() };
            sc2.set((cur * if dy < 0.0 { 1.1 } else { 0.9 }).clamp(0.1, 8.0));
            a();
            glib::Propagation::Stop
        });
    }
    sc.add_controller(scroll);

    let bytes_cell: Rc<std::cell::RefCell<Option<Vec<u8>>>> = Rc::default();
    {
        let (bc, name) = (bytes_cell.clone(), name.clone());
        save.connect_clicked(move |_| {
            if let Some(b) = bc.borrow().clone() {
                save_bytes(&name, b);
            }
        });
    }
    spawn(async move {
        match app::download(&format!("/api/attachments/{id}")).await {
            Ok(b) => {
                if let Ok(t) = gdk::Texture::from_bytes(&glib::Bytes::from(&b[..])) {
                    size.set((t.width(), t.height()));
                    pic.set_paintable(Some(&t));
                }
                bytes_cell.replace(Some(b));
                stack.set_visible_child_name("pic");
            }
            Err(e) => {
                e.show();
                win.close();
            }
        }
    });
}

pub fn save_attachment(id: &str, name: &str) {
    let id = id.to_string();
    let name = if name.is_empty() { "附件".to_string() } else { name.to_string() };
    spawn(async move {
        match app::download(&format!("/api/attachments/{id}")).await {
            Ok(b) => save_bytes(&name, b),
            Err(e) => e.show(),
        }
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
