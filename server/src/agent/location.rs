//! 定位工具（docs/location.md）：模型调用 get_location 时，服务器请发起这轮对话的那台设备
//! （会话最后发消息的设备）定位一次，把经纬度、精度、城市交给模型。服务器不另外保存位置。

use super::tools::{ExecCtx, Outcome};
use crate::db::{params, OptionalExtension};
use crate::state::{new_id, now_ms, St};
use limon_proto::api::{LocationResult, ServerWs};
use serde_json::{json, Value};
use std::time::Duration;

pub const TOOL: &str = "get_location";

/// 设备这一步给多少时间（毫秒）：含第一次弹系统授权框等用户点的时间。
const TIMEOUT_MS: u64 = 90_000;

/// 这一轮能不能定位、找哪台设备。每步重建工具时判断一次，执行时再查在线。
#[derive(Clone, Debug, PartialEq)]
pub enum Target {
    /// 定时任务：没有用户手上的设备
    Task,
    /// 找不到发消息的设备（老会话、令牌已注销）
    NoDevice,
    /// 网页聊天
    Web,
    /// 这台设备的 Limon 没上报过定位（旧版本或这个客户端不支持）
    Unsupported { device: String },
    /// 用户在这台设备上关掉了「允许 AI 获取位置」
    Off { device: String },
    /// 可以发给这台设备（令牌 ID）
    Device { token: String, device: String, platform: String },
}

pub fn def() -> (&'static str, &'static str, Value) {
    (
        TOOL,
        "获取用户此刻所在的位置：请用户正在用的设备（手机或电脑）定位一次，返回城市、经纬度和精度。回答依赖用户所在地、而用户没说在哪里时用（例如当地的天气、附近的地点、本地时间或本地的规定）；用户已经说了地点就用用户说的。precision 默认 city（城市级，够查天气、本地新闻）；只有需要附近的具体地点、路线、距离时才用 precise。第一次使用时设备上会弹系统授权框，可能要等用户点。",
        json!({"type":"object","properties":{
            "precision":{"type":"string","enum":["city","precise"],"description":"city：城市级（经纬度约 1 公里）；precise：精确位置与详细地址"}
        }}),
    )
}

/// 会话最后发消息的设备的定位状态。
pub async fn target(st: &St, session_id: &str, is_task_run: bool) -> Target {
    if is_task_run {
        return Target::Task;
    }
    let sid = session_id.to_string();
    let row: Option<(String, String, String, i64)> = st
        .db
        .call(move |c| {
            c.query_row(
                "SELECT t.id, t.device_name, t.platform, t.location FROM sessions s JOIN tokens t ON t.id = s.browser_token WHERE s.id = ?1",
                params![sid],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()
        })
        .await
        .ok()
        .flatten();
    let Some((token, device, platform, loc)) = row else { return Target::NoDevice };
    if platform == "web" {
        return Target::Web;
    }
    let device = if device.trim().is_empty() { platform_name(&platform).to_string() } else { device };
    match loc {
        1 => Target::Device { token, device, platform },
        2 => Target::Off { device },
        _ => Target::Unsupported { device },
    }
}

fn platform_name(p: &str) -> &str {
    match p {
        "macos" => "Mac",
        "ios" => "iPhone / iPad",
        "android" => "安卓设备",
        "harmony" | "harmonyos" | "ohos" => "鸿蒙设备",
        "windows" => "Windows 电脑",
        "linux" => "Linux 电脑",
        o => o,
    }
}

const ASK_USER: &str = "需要地点时请直接问用户在哪个城市（或让用户说个地址），不要猜。";

fn precision_of(args: &Value) -> &'static str {
    match args.get("precision").and_then(|v| v.as_str()).unwrap_or("city") {
        "precise" | "exact" | "fine" => "precise",
        _ => "city",
    }
}

pub async fn execute(ctx: &ExecCtx<'_>, target: &Target, args: &Value) -> Outcome {
    let (token, device, platform) = match target {
        Target::Task => return Outcome::err("这是定时任务，没有用户手上的设备可以定位。任务说明里写了地点就用那个地点；没写就在结果里说明需要用户提供地点。"),
        Target::NoDevice => return Outcome::err(format!("找不到用户发消息用的设备，拿不到位置。{ASK_USER}")),
        Target::Web => return Outcome::err(format!("用户是在网页上对话的，网页版 Limon 不支持定位。{ASK_USER}")),
        Target::Unsupported { device } => return Outcome::err(format!("用户这台设备（{device}）上的 Limon 不支持定位（版本较旧或这个客户端没有定位功能）。{ASK_USER}")),
        Target::Off { device } => return Outcome::err(format!("用户在这台设备（{device}）的 Limon 设置里关闭了「允许 AI 获取位置」。{ASK_USER}不要劝用户打开。")),
        Target::Device { token, device, platform } => (token, device, platform),
    };
    if !ctx.st.token_online(token) {
        return Outcome::err(format!("用户发消息的设备（{device}）现在不在线（App 可能已关闭或在后台），拿不到位置。{ASK_USER}"));
    }
    let precision = precision_of(args);
    match call(ctx, token, precision).await {
        Ok(r) if r.ok => match describe(&r, precision, device, platform) {
            Some(text) => Outcome { ok: true, text, ..Default::default() },
            None => Outcome::err(format!("设备没有返回有效的坐标。{ASK_USER}")),
        },
        Ok(r) => Outcome::err(failure_text(&r, device)),
        Err(e) => Outcome::err(format!("{e}。{ASK_USER}")),
    }
}

fn failure_text(r: &LocationResult, device: &str) -> String {
    let why = if !r.error.trim().is_empty() {
        r.error.trim().to_string()
    } else {
        match r.code.as_str() {
            "denied" => "用户没有允许 Limon 使用位置".into(),
            "restricted" => "系统限制了这台设备使用定位".into(),
            "disabled" => "设备的系统定位服务没有打开".into(),
            "timeout" => "定位超时".into(),
            "unsupported" => "这个客户端不支持定位".into(),
            "background" => "设备上的 Limon 在后台，定位不了".into(),
            "off" => "用户关闭了「允许 AI 获取位置」".into(),
            _ => "没能定位".into(),
        }
    };
    let tail = match r.code.as_str() {
        "denied" | "off" => format!("{ASK_USER}不要反复请求定位。"),
        _ => ASK_USER.to_string(),
    };
    format!("{device}：{why}。{tail}")
}

/// 把结果写成给模型看的文字。城市级：经纬度保留 2 位小数（约 1 公里），不给详细地址。
fn describe(r: &LocationResult, precision: &str, device: &str, _platform: &str) -> Option<String> {
    let (lat, lon) = (r.latitude?, r.longitude?);
    if !lat.is_finite() || !lon.is_finite() || !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) {
        return None;
    }
    let precise = precision == "precise";
    let mut lines = vec![format!("用户当前位置（来自{device}{}）：", age_text(r.timestamp))];
    let place: Vec<&str> = [r.country.as_str(), r.province.as_str(), r.city.as_str(), r.district.as_str()]
        .into_iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .fold(Vec::new(), |mut v, s| {
            // 直辖市省和市同名时只留一个
            if v.last() != Some(&s) {
                v.push(s);
            }
            v
        });
    if !place.is_empty() {
        lines.push(format!("地区：{}", place.join(" ")));
    }
    if precise && !r.address.trim().is_empty() {
        lines.push(format!("地址：{}", r.address.trim()));
    }
    let cs = if r.coord_system.trim().is_empty() { "WGS-84" } else { r.coord_system.trim() };
    let acc = r.accuracy_m.filter(|a| a.is_finite() && *a > 0.0);
    if precise {
        let acc_text = acc.map(|a| format!("，精度约 {} 米", a.round() as i64)).unwrap_or_default();
        lines.push(format!("经纬度：{lat:.5}, {lon:.5}（{cs}{acc_text}）"));
    } else {
        let a = acc.map(|a| a.max(1000.0)).unwrap_or(1000.0);
        lines.push(format!("大致经纬度：{lat:.2}, {lon:.2}（{cs}，城市级，误差约 {} 公里）", ((a / 1000.0).round() as i64).max(1)));
    }
    if place.is_empty() {
        lines.push("设备没能把坐标换成城市名：需要城市时用经纬度配合 web_search 查（例如搜这组经纬度是哪个城市），或者直接问用户。".into());
    }
    Some(lines.join("\n"))
}

fn age_text(ts: Option<i64>) -> String {
    let Some(ts) = ts.filter(|t| *t > 0) else { return String::new() };
    let age = (now_ms() - ts) / 1000;
    if age < 120 {
        String::new()
    } else if age < 3600 {
        format!("，{} 分钟前的定位", age / 60)
    } else if age < 86400 {
        format!("，{} 小时前的定位", age / 3600)
    } else {
        format!("，{} 天前的定位", age / 86400)
    }
}

/// 发给设备并等结果。
async fn call(ctx: &ExecCtx<'_>, token: &str, precision: &str) -> Result<LocationResult, String> {
    let st = ctx.st;
    let call_id = new_id();
    let (tx, mut rx) = tokio::sync::oneshot::channel();
    st.location_waits.lock().insert(call_id.clone(), (token.to_string(), tx));
    let msg = ServerWs::LocationCall { call_id: call_id.clone(), session_id: ctx.session_id.to_string(), precision: precision.to_string(), timeout_ms: TIMEOUT_MS };
    if !st.to_token(token, msg) {
        st.location_waits.lock().remove(&call_id);
        return Err("用户的设备已离线，拿不到位置".into());
    }
    let deadline = tokio::time::sleep(Duration::from_millis(TIMEOUT_MS + 10_000));
    tokio::pin!(deadline);
    let mut tick = tokio::time::interval(Duration::from_secs(3));
    tick.tick().await;
    let res = loop {
        tokio::select! {
            r = &mut rx => break r.map_err(|_| "设备没有返回定位结果".to_string()),
            _ = ctx.cancel.cancelled() => {
                st.to_token(token, ServerWs::LocationCancel { call_id: call_id.clone() });
                break Err("已停止".into());
            }
            _ = &mut deadline => {
                st.to_token(token, ServerWs::LocationCancel { call_id: call_id.clone() });
                break Err("设备没有在规定时间内返回位置（可能在等用户点授权，或 App 在后台）".into());
            }
            _ = tick.tick() => {
                if !st.token_online(token) {
                    break Err("用户的设备断线了，拿不到位置".into());
                }
            }
        }
    };
    st.location_waits.lock().remove(&call_id);
    res
}

#[cfg(test)]
mod tests {
    use super::*;

    fn r() -> LocationResult {
        LocationResult { ok: true, latitude: Some(30.274_151), longitude: Some(120.155_153), accuracy_m: Some(35.0), country: "中国".into(), province: "浙江省".into(), city: "杭州市".into(), district: "西湖区".into(), address: "文三路 100 号".into(), ..Default::default() }
    }

    #[test]
    fn city_level_hides_address_and_rounds() {
        let t = describe(&r(), "city", "iPhone", "ios").unwrap();
        assert!(t.contains("中国 浙江省 杭州市 西湖区"), "{t}");
        assert!(t.contains("30.27, 120.16"), "{t}");
        assert!(!t.contains("文三路"), "{t}");
        assert!(!t.contains("30.27415"), "{t}");
    }

    #[test]
    fn precise_has_address() {
        let t = describe(&r(), "precise", "iPhone", "ios").unwrap();
        assert!(t.contains("文三路 100 号") && t.contains("30.27415, 120.15515") && t.contains("约 35 米"), "{t}");
    }

    #[test]
    fn no_city_hints_search_and_dedups() {
        let mut x = r();
        x.country.clear();
        x.province.clear();
        x.city.clear();
        x.district.clear();
        let t = describe(&x, "city", "Mac", "macos").unwrap();
        assert!(t.contains("web_search"), "{t}");
        let mut y = r();
        y.province = "北京市".into();
        y.city = "北京市".into();
        y.district = "海淀区".into();
        let t = describe(&y, "city", "Mac", "macos").unwrap();
        assert!(t.contains("中国 北京市 海淀区"), "{t}");
    }

    #[test]
    fn bad_coords_rejected() {
        let mut x = r();
        x.latitude = Some(200.0);
        assert!(describe(&x, "city", "a", "b").is_none());
        x.latitude = None;
        assert!(describe(&x, "city", "a", "b").is_none());
    }
}
