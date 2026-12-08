//! 附件另存为与查看器里生成图片的保存（看图由对话渲染器自己的查看器负责）。

use crate::app::{self, app, spawn, toast};
use adw::prelude::*;
use gtk::gio;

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

pub fn save_bytes(name: &str, data: Vec<u8>) {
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
