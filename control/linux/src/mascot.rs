//! 吉祥物「柠檬宝宝」（默认智能体 Limon 的形象）。
//!
//! 素材是 assets/brand/limon-mascot-<尺寸>.png（透明底，由 scripts/brand/gen-brand.py 生成，不手改）。
//! 显示时按「逻辑尺寸 × 屏幕缩放」算出要的像素数，取不小于它的最小一张原图，再用高质量插值缩到正好大小，
//! 这样 1 倍屏、2 倍屏都是 1:1 像素绘制，不糊也不出锯齿；缩放变了（拖到另一块屏）会重新取。

use gtk::prelude::*;
use gtk::{gdk, gdk_pixbuf, glib};
use std::cell::RefCell;
use std::collections::HashMap;

const SOURCES: &[(i32, &[u8])] = &[
    (32, include_bytes!("../../../assets/brand/limon-mascot-32.png")),
    (48, include_bytes!("../../../assets/brand/limon-mascot-48.png")),
    (64, include_bytes!("../../../assets/brand/limon-mascot-64.png")),
    (96, include_bytes!("../../../assets/brand/limon-mascot-96.png")),
    (128, include_bytes!("../../../assets/brand/limon-mascot-128.png")),
    (192, include_bytes!("../../../assets/brand/limon-mascot-192.png")),
    (256, include_bytes!("../../../assets/brand/limon-mascot-256.png")),
    (512, include_bytes!("../../../assets/brand/limon-mascot-512.png")),
];

thread_local! {
    static CACHE: RefCell<HashMap<i32, gdk::Texture>> = RefCell::new(HashMap::new());
}

/// 正好 `px` × `px` 像素的宝宝贴图（同尺寸只做一次）。
pub fn texture(px: i32) -> Option<gdk::Texture> {
    let px = px.clamp(8, 1024);
    if let Some(t) = CACHE.with(|c| c.borrow().get(&px).cloned()) {
        return Some(t);
    }
    let (size, bytes) = SOURCES.iter().find(|(s, _)| *s >= px).or(SOURCES.last()).copied()?;
    let t = if size == px {
        gdk::Texture::from_bytes(&glib::Bytes::from_static(bytes)).ok()?
    } else {
        let pb = gdk_pixbuf::Pixbuf::from_read(std::io::Cursor::new(bytes)).ok()?;
        let pb = pb.scale_simple(px, px, gdk_pixbuf::InterpType::Hyper)?;
        gdk::Texture::for_pixbuf(&pb)
    };
    CACHE.with(|c| c.borrow_mut().insert(px, t.clone()));
    Some(t)
}

fn refresh(img: &gtk::Image, size: i32) {
    if let Some(t) = texture(size * img.scale_factor().max(1)) {
        img.set_paintable(Some(&t));
    }
}

/// 逻辑尺寸 `size` 的宝宝图片。
pub fn image(size: i32) -> gtk::Image {
    let img = gtk::Image::new();
    img.set_pixel_size(size);
    img.add_css_class("mascot");
    img.update_property(&[gtk::accessible::Property::Label("Limon")]);
    // 先按 2 倍屏准备（大多数 HiDPI），显示到屏幕上后按实际缩放换
    if let Some(t) = texture(size * 2) {
        img.set_paintable(Some(&t));
    }
    img.connect_realize(move |i| refresh(i, size));
    img.connect_scale_factor_notify(move |i| refresh(i, size));
    img
}
