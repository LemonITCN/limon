//! 定位（docs/location.md）：服务器经事件流下发 location_call，这里用 GeoClue2（D-Bus 系统总线
//! org.freedesktop.GeoClue2）取一次位置，结果 POST /api/location/calls/{call_id}/result。
//!
//! - 只用 gtk4-rs 自带的 gio D-Bus，不加依赖。
//! - 流程：Manager.CreateClient（旧版只有 GetClient）→ 设 DesktopId、RequestedAccuracyLevel → Start
//!   （GeoClue 在这里问桌面的定位代理要授权，第一次会弹系统框，可能要等用户点）→ 等 LocationUpdated →
//!   读 Location 对象的 Latitude / Longitude / Accuracy / Timestamp → Stop（CreateClient 建的再 DeleteClient）。
//! - Linux 没有系统反地理编码：只回经纬度，地址字段留空。
//! - 授权由 GeoClue 代理 / 设置决定：AccessDenied 且说是总开关关着 → disabled，其他 → denied；
//!   系统里没有 GeoClue → unsupported。

use crate::app::{self, app};
use crate::util::{i, s};
use gtk::{gio, glib};
use gtk::glib::prelude::*;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::collections::HashMap;
use std::future::Future;
use std::pin::pin;
use std::task::Poll;
use std::time::Duration;

const BUS: &str = "org.freedesktop.GeoClue2";
const MANAGER_PATH: &str = "/org/freedesktop/GeoClue2/Manager";
const MANAGER: &str = "org.freedesktop.GeoClue2.Manager";
const CLIENT: &str = "org.freedesktop.GeoClue2.Client";
const LOCATION: &str = "org.freedesktop.GeoClue2.Location";
const PROPS: &str = "org.freedesktop.DBus.Properties";
/// GeoClue 精度等级：CITY = 4，EXACT = 8
const LEVEL_CITY: u32 = 4;
const LEVEL_EXACT: u32 = 8;
/// Start 之后自己等位置的时间
const FIX_WAIT: Duration = Duration::from_secs(20);
const NO_AGENT: &str = "这台电脑没有运行 GeoClue 定位授权代理，这个客户端暂时不能定位";
/// 普通 D-Bus 调用的超时（毫秒）
const CALL_MS: i32 = 10_000;

thread_local! {
    /// 进行中的请求：call_id → 取消通道
    static CALLS: RefCell<HashMap<String, async_channel::Sender<()>>> = RefCell::new(HashMap::new());
}

/// 设备开关上报：登录后（事件流连上时）、每次重连、改开关时调用（和内置浏览器上报一起）。
pub fn report() {
    let enabled = !app().cfg.borrow().location_off;
    app::spawn(async move {
        let _ = app::req("PUT", "/api/me/location", Some(json!({ "enabled": enabled }))).await;
    });
}

/// 事件流 location_call。
pub fn on_call(v: &Value) {
    let id = s(v, "call_id");
    if id.is_empty() {
        return;
    }
    if app().cfg.borrow().location_off {
        post(&id, fail("off", "用户关闭了「允许 AI 获取位置」"));
        return;
    }
    let level = accuracy_level(&s(v, "precision"));
    let total = Duration::from_millis(match i(v, "timeout_ms") {
        n if n > 0 => n as u64,
        _ => 90_000,
    });
    let (tx, rx) = async_channel::bounded::<()>(1);
    CALLS.with(|c| c.borrow_mut().insert(id.clone(), tx));
    app::spawn(async move {
        let client: RefCell<Option<Client>> = RefCell::new(None);
        let r = race(locate(level, total, &client), async {
            let _ = rx.recv().await;
        })
        .await;
        // 无论成功、失败还是取消，都把 GeoClue 客户端停掉，别让定位一直开着
        if let Some(c) = client.take() {
            c.stop().await;
        }
        let live = CALLS.with(|c| c.borrow_mut().remove(&id).is_some());
        match r {
            Some(body) if live => post(&id, body),
            // 取消了：不用回结果
            _ => {}
        }
    });
}

/// 事件流 location_cancel：停止对应请求，不回结果。
pub fn on_cancel(call_id: &str) {
    if let Some(tx) = CALLS.with(|c| c.borrow_mut().remove(call_id)) {
        let _ = tx.try_send(());
    }
}

fn post(call_id: &str, body: Value) {
    let path = format!("/api/location/calls/{}/result", crate::net::encode_query(call_id));
    app::spawn(async move {
        let _ = app::req("POST", &path, Some(body)).await;
    });
}

fn fail(code: &str, error: &str) -> Value {
    json!({ "ok": false, "code": code, "error": error })
}

fn accuracy_level(precision: &str) -> u32 {
    if precision == "precise" {
        LEVEL_EXACT
    } else {
        LEVEL_CITY
    }
}

/// D-Bus 报错 → 失败代码。GeoClue 的 AccessDenied 里写「Geolocation disabled」的是系统定位总开关关着。
fn classify(err: &str) -> (&'static str, &'static str) {
    if err.contains("ServiceUnknown") || err.contains("NameHasNoOwner") || err.contains("ServiceNotFound") || err.contains("SpawnFailed") {
        ("unsupported", "这台电脑没有安装 GeoClue 定位服务，这个客户端不支持定位")
    } else if err.contains("AccessDenied") {
        if err.contains("disabled") {
            ("disabled", "设备的系统定位服务没有打开")
        } else {
            ("denied", "用户没有允许 Limon 使用位置（可以在系统设置里打开）")
        }
    } else if err.contains("Timeout") || err.contains("NoReply") || err.contains("超时") {
        ("timeout", "定位超时（可能在室内或信号不好）")
    } else {
        ("unavailable", "暂时定位不到")
    }
}

fn fail_from(e: &glib::Error) -> Value {
    let (code, msg) = classify(&e.to_string());
    fail(code, msg)
}

/// GeoClue 的 Location 对象属性 → 成功结果。坐标是 WGS-84；没有反查，地址字段留空。
fn ok_body(lat: f64, lon: f64, accuracy: f64, ts_sec: u64, ts_usec: u64, now_ms: i64) -> Value {
    let ts = if ts_sec > 0 { (ts_sec * 1000 + ts_usec / 1000) as i64 } else { now_ms };
    let acc = if accuracy.is_finite() && accuracy > 0.0 { accuracy.round() } else { 0.0 };
    json!({
        "ok": true,
        "latitude": lat,
        "longitude": lon,
        "accuracy_m": acc,
        "coord_system": "WGS-84",
        "timestamp": ts,
        "country": "", "province": "", "city": "", "district": "", "address": "",
    })
}

fn valid_coord(lat: f64, lon: f64) -> bool {
    lat.is_finite() && lon.is_finite() && (-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon)
}

fn now_ms() -> i64 {
    glib::real_time() / 1000
}

/// GeoClue 客户端（停掉时用）
struct Client {
    conn: gio::DBusConnection,
    path: String,
    created: bool,
    started: bool,
}

impl Client {
    async fn stop(self) {
        if self.started {
            let _ = call(&self.conn, &self.path, CLIENT, "Stop", None).await;
        }
        if self.created {
            if let Ok(p) = glib::variant::ObjectPath::try_from(self.path.clone()) {
                let _ = call(&self.conn, MANAGER_PATH, MANAGER, "DeleteClient", Some(&(p,).to_variant())).await;
            }
        }
    }
}

async fn call(conn: &gio::DBusConnection, path: &str, iface: &str, method: &str, args: Option<&glib::Variant>) -> Result<glib::Variant, glib::Error> {
    call_ms(conn, path, iface, method, args, CALL_MS).await
}

async fn call_ms(
    conn: &gio::DBusConnection,
    path: &str,
    iface: &str,
    method: &str,
    args: Option<&glib::Variant>,
    ms: i32,
) -> Result<glib::Variant, glib::Error> {
    conn.call_future(Some(BUS), path, iface, method, args, None, gio::DBusCallFlags::NONE, ms).await
}

async fn set_prop(conn: &gio::DBusConnection, path: &str, iface: &str, name: &str, value: glib::Variant) -> Result<(), glib::Error> {
    let args = (iface, name, value).to_variant();
    call(conn, path, PROPS, "Set", Some(&args)).await.map(|_| ())
}

async fn get_prop(conn: &gio::DBusConnection, path: &str, iface: &str, name: &str) -> Result<glib::Variant, glib::Error> {
    let r = call(conn, path, PROPS, "Get", Some(&(iface, name).to_variant())).await?;
    Ok(r.child_value(0).as_variant().unwrap_or(r))
}

/// 客户端当前的 Location 对象路径（还没有位置时是 "/"）
async fn location_path(conn: &gio::DBusConnection, client: &str) -> Option<String> {
    let v = get_prop(conn, client, CLIENT, "Location").await.ok()?;
    let p = v.str().map(str::to_string)?;
    (p != "/" && !p.is_empty()).then_some(p)
}

async fn read_location(conn: &gio::DBusConnection, path: &str) -> Result<Value, glib::Error> {
    let r = call(conn, path, PROPS, "GetAll", Some(&(LOCATION,).to_variant())).await?;
    let d = glib::VariantDict::new(Some(&r.child_value(0)));
    let f = |k: &str| d.lookup::<f64>(k).ok().flatten().unwrap_or(f64::NAN);
    let (lat, lon, acc) = (f("Latitude"), f("Longitude"), f("Accuracy"));
    let (sec, usec) = d.lookup::<(u64, u64)>("Timestamp").ok().flatten().unwrap_or((0, 0));
    if !valid_coord(lat, lon) {
        return Ok(fail("unavailable", "暂时定位不到"));
    }
    Ok(ok_body(lat, lon, acc, sec, usec, now_ms()))
}

/// 取一次位置，返回要回报的 JSON（成功或失败）。建好的客户端放进 slot，调用方负责停掉。
async fn locate(level: u32, total: Duration, slot: &RefCell<Option<Client>>) -> Value {
    let conn = match gio::bus_get_future(gio::BusType::System).await {
        Ok(c) => c,
        Err(_) => return fail("unsupported", "这台电脑没有安装 GeoClue 定位服务，这个客户端不支持定位"),
    };
    // 新版 GeoClue 每次 CreateClient 一个新客户端（可以并行）；旧版只有 GetClient（同一连接共用一个）。
    // 桌面没有运行定位代理（agent）时 GeoClue 会一直挂着这一步等代理出现，超时按不支持处理。
    let created_client = match call(&conn, MANAGER_PATH, MANAGER, "CreateClient", None).await {
        Err(e) if e.to_string().contains("UnknownMethod") => call(&conn, MANAGER_PATH, MANAGER, "GetClient", None).await.map(|v| (v, false)),
        r => r.map(|v| (v, true)),
    };
    let (path, created) = match created_client {
        Ok((v, created)) => (v.child_value(0).str().unwrap_or_default().to_string(), created),
        Err(e) if e.matches(gio::IOErrorEnum::TimedOut) => return fail("unsupported", NO_AGENT),
        Err(e) => return fail_from(&e),
    };
    if path.is_empty() {
        return fail("unavailable", "暂时定位不到");
    }
    *slot.borrow_mut() = Some(Client { conn: conn.clone(), path: path.clone(), created, started: false });

    if let Err(e) = set_prop(&conn, &path, CLIENT, "DesktopId", app::APP_ID.to_variant()).await {
        return fail_from(&e);
    }
    if let Err(e) = set_prop(&conn, &path, CLIENT, "RequestedAccuracyLevel", level.to_variant()).await {
        return fail_from(&e);
    }

    // 先订阅 LocationUpdated 再 Start，免得漏掉第一次更新
    let (tx, rx) = async_channel::unbounded::<()>();
    let _sub = conn.subscribe_to_signal(None, Some(CLIENT), Some("LocationUpdated"), Some(&path), None, gio::DBusSignalFlags::NONE, move |_| {
        let _ = tx.try_send(());
    });

    // Start 时 GeoClue 向定位代理要授权，第一次会弹系统框等用户点：给到总时限减去等位置的时间
    let start_ms = total.saturating_sub(FIX_WAIT + Duration::from_secs(5)).max(Duration::from_secs(20)).as_millis().min(i32::MAX as u128) as i32;
    if let Err(e) = call_ms(&conn, &path, CLIENT, "Start", None, start_ms).await {
        return fail_from(&e);
    }
    if let Some(c) = slot.borrow_mut().as_mut() {
        c.started = true;
    }

    let wait = async {
        // 已经有位置（GeoClue 的缓存）就直接用
        if let Some(p) = location_path(&conn, &path).await {
            return Some(p);
        }
        while rx.recv().await.is_ok() {
            if let Some(p) = location_path(&conn, &path).await {
                return Some(p);
            }
        }
        None
    };
    match race(wait, glib::timeout_future(FIX_WAIT)).await {
        Some(Some(p)) => read_location(&conn, &p).await.unwrap_or_else(|e| fail_from(&e)),
        Some(None) => fail("unavailable", "暂时定位不到"),
        None => fail("timeout", "定位超时（可能在室内或信号不好）"),
    }
}

/// 两个 future 谁先完成：a 先完成返回 Some(a 的结果)，b 先完成返回 None（a 被丢弃）。
async fn race<A: Future, B: Future>(a: A, b: B) -> Option<A::Output> {
    let mut a = pin!(a);
    let mut b = pin!(b);
    std::future::poll_fn(move |cx| {
        if let Poll::Ready(v) = a.as_mut().poll(cx) {
            return Poll::Ready(Some(v));
        }
        if b.as_mut().poll(cx).is_ready() {
            return Poll::Ready(None);
        }
        Poll::Pending
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels() {
        assert_eq!(accuracy_level("precise"), 8);
        assert_eq!(accuracy_level("city"), 4);
        assert_eq!(accuracy_level(""), 4);
    }

    #[test]
    fn classify_errors() {
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.ServiceUnknown: The name org.freedesktop.GeoClue2 was not provided by any .service files").0, "unsupported");
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.NameHasNoOwner: x").0, "unsupported");
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.AccessDenied: Geolocation disabled for UID 1000").0, "disabled");
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.AccessDenied: 'cn.lemonit.Limon' disallowed by configuration for UID 1000").0, "denied");
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.AccessDenied: 'cn.lemonit.Limon' disallowed, no agent for UID 1000").0, "denied");
        assert_eq!(classify("Timeout was reached").0, "timeout");
        assert_eq!(classify("GDBus.Error:org.freedesktop.DBus.Error.Failed: x").0, "unavailable");
    }

    #[test]
    fn body() {
        let v = ok_body(30.274151, 120.155153, 35.4, 1_765_180_800, 123_456, 1);
        assert_eq!(v["ok"], true);
        assert_eq!(v["latitude"], 30.274151);
        assert_eq!(v["longitude"], 120.155153);
        assert_eq!(v["accuracy_m"], 35.0);
        assert_eq!(v["timestamp"], 1_765_180_800_123i64);
        assert_eq!(v["coord_system"], "WGS-84");
        for k in ["country", "province", "city", "district", "address"] {
            assert_eq!(v[k], "");
        }
        // 没有时间戳用当前时间；精度不可用填 0
        let v = ok_body(1.0, 2.0, f64::NAN, 0, 0, 42);
        assert_eq!(v["timestamp"], 42);
        assert_eq!(v["accuracy_m"], 0.0);
    }

    #[test]
    fn coords() {
        assert!(valid_coord(30.0, 120.0));
        assert!(!valid_coord(f64::NAN, 120.0));
        assert!(!valid_coord(91.0, 0.0));
        assert!(!valid_coord(0.0, 181.0));
    }

    #[test]
    fn race_picks_first() {
        let ctx = glib::MainContext::new();
        assert_eq!(ctx.block_on(race(async { 1 }, std::future::pending::<()>())), Some(1));
        assert_eq!(ctx.block_on(race(std::future::pending::<i32>(), async {})), None);
    }
}
