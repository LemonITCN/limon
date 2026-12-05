//! 托盘（StatusNotifierItem，ksni 纯 Rust 实现）。托盘线程只把点击转成命令字符串交回 GTK 主线程。
//! GNOME 默认没有托盘：没有宿主时托盘不显示，窗口照常可用（关窗口即退出界面，后台服务不受影响）。
//! worker/linux 与 server-gui/linux 各有一份同样的文件。

use gtk::{gdk_pixbuf, gio, glib};
use ksni::blocking::TrayMethods;
use ksni::menu::StandardItem;
use ksni::{Icon, MenuItem, ToolTip};
use std::cell::RefCell;

pub enum TrayMsg {
    /// 菜单项或点击图标（"open" 为点图标）
    Cmd(String),
    /// 托盘宿主出现 / 消失
    Host(bool),
}

#[derive(Clone, Default, PartialEq)]
pub struct Item {
    pub label: String,
    /// 空串表示分隔线
    pub cmd: String,
    pub enabled: bool,
}

impl Item {
    pub fn new(label: &str, cmd: &str, enabled: bool) -> Item {
        Item { label: label.into(), cmd: cmd.into(), enabled }
    }
    pub fn sep() -> Item {
        Item::default()
    }
}

#[derive(Clone, Default, PartialEq)]
pub struct TrayState {
    pub tooltip: String,
    pub items: Vec<Item>,
}

struct T {
    id: String,
    title: String,
    icon_name: String,
    icons: Vec<Icon>,
    tx: async_channel::Sender<TrayMsg>,
    state: TrayState,
}

/// 把 PNG 转成 StatusNotifierItem 要的 ARGB32（网络字节序）。
pub fn png_icons(pngs: &[&'static [u8]]) -> Vec<Icon> {
    let mut v = vec![];
    for b in pngs {
        let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from_static(b));
        let Ok(pb) = gdk_pixbuf::Pixbuf::from_stream(&stream, None::<&gio::Cancellable>) else { continue };
        let pb = if pb.has_alpha() { pb } else { pb.add_alpha(false, 0, 0, 0).unwrap_or(pb) };
        let (w, h, stride, n) = (pb.width(), pb.height(), pb.rowstride() as usize, pb.n_channels() as usize);
        let bytes = pb.read_pixel_bytes();
        let mut data = Vec::with_capacity((w * h * 4) as usize);
        for y in 0..h as usize {
            for x in 0..w as usize {
                let p = &bytes[y * stride + x * n..];
                data.extend_from_slice(&[p[3], p[0], p[1], p[2]]);
            }
        }
        v.push(Icon { width: w, height: h, data });
    }
    v
}

impl ksni::Tray for T {
    fn id(&self) -> String {
        self.id.clone()
    }
    fn title(&self) -> String {
        self.title.clone()
    }
    fn category(&self) -> ksni::Category {
        ksni::Category::ApplicationStatus
    }
    fn icon_name(&self) -> String {
        self.icon_name.clone()
    }
    fn icon_pixmap(&self) -> Vec<Icon> {
        self.icons.clone()
    }
    fn tool_tip(&self) -> ToolTip {
        ToolTip { title: self.title.clone(), description: self.state.tooltip.clone(), ..Default::default() }
    }
    fn activate(&mut self, _x: i32, _y: i32) {
        let _ = self.tx.send_blocking(TrayMsg::Cmd("open".into()));
    }
    fn watcher_online(&self) {
        let _ = self.tx.send_blocking(TrayMsg::Host(true));
    }
    fn watcher_offline(&self, _reason: ksni::OfflineReason) -> bool {
        let _ = self.tx.send_blocking(TrayMsg::Host(false));
        true
    }
    fn menu(&self) -> Vec<MenuItem<Self>> {
        let mut m: Vec<MenuItem<Self>> = vec![];
        if !self.state.tooltip.is_empty() {
            m.push(StandardItem { label: self.state.tooltip.clone(), enabled: false, ..Default::default() }.into());
            m.push(MenuItem::Separator);
        }
        for it in self.state.items.iter() {
            if it.cmd.is_empty() {
                m.push(MenuItem::Separator);
                continue;
            }
            let cmd = it.cmd.clone();
            m.push(
                StandardItem {
                    label: it.label.clone(),
                    enabled: it.enabled,
                    activate: Box::new(move |t: &mut Self| {
                        let _ = t.tx.send_blocking(TrayMsg::Cmd(cmd.clone()));
                    }),
                    ..Default::default()
                }
                .into(),
            );
        }
        m
    }
}

pub struct Tray {
    handle: ksni::blocking::Handle<T>,
    last: RefCell<TrayState>,
}

impl Tray {
    /// 连不上会话总线时返回 None；宿主在不在经 `TrayMsg::Host` 通知。
    pub fn start(id: &str, title: &str, icon_name: &str, icons: Vec<Icon>, tx: async_channel::Sender<TrayMsg>) -> Option<Tray> {
        let t = T { id: id.into(), title: title.into(), icon_name: icon_name.into(), icons, tx, state: TrayState::default() };
        match t.assume_sni_available(true).spawn() {
            Ok(handle) => Some(Tray { handle, last: Default::default() }),
            Err(e) => {
                eprintln!("托盘不可用：{e}");
                None
            }
        }
    }

    pub fn update(&self, st: TrayState) {
        if *self.last.borrow() == st {
            return;
        }
        *self.last.borrow_mut() = st.clone();
        self.handle.update(move |t| t.state = st);
    }

    pub fn shutdown(&self) {
        self.handle.shutdown().wait();
    }
}
