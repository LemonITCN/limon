# 定位（AI 获取用户位置）

模型在需要知道用户在哪里时（例如问当地天气、附近的地方），自己调用 `get_location` 工具。服务器把请求发给发起这轮对话的设备，由 control 客户端用系统定位拿到位置后传回。服务器不另外保存位置，只把这一次的结果作为工具结果交给模型（会和其他工具结果一样留在会话记录里）。

## 1. 用户口径（已拍板）

- **模型自己决定什么时候定位**：系统提示词只说明原则（答案取决于用户在哪里、用户又没说时才定位），不写关键词规则。
- **精度由模型选**：`precision` 为 `city`（默认，城市级）或 `precise`（精确）。城市级时服务器只把城市和保留 2 位小数（约 1 公里）的经纬度交给模型，不给详细地址；精确时给 5 位小数经纬度、精度半径和详细地址。
- **不额外确认**：系统授权过就直接定位，Limon 不再弹确认卡。第一次定位时由系统弹授权框。对话里照常显示工具卡片「获取位置」。
- **每台设备一个开关**：设置里「允许 AI 获取位置」，默认打开，存在设备本地，通过 `PUT /api/me/location` 报给服务器（记在这台设备的登录令牌上）。上报过（开或关）也说明这台设备的 Limon 支持定位；从没上报过的设备（旧版本、网页）算不支持，服务器直接回原因，不会干等超时。
- **城市反查只在端上做**：用系统自带的反地理编码（Apple `CLGeocoder`、安卓 `Geocoder`、鸿蒙 `geoLocationManager.getAddressesFromLocation`、Windows / Linux 有就用）。反查失败只回经纬度，服务器会提示模型拿经纬度配合 `web_search` 查，或者问用户。服务器不调用第三方反查服务。
- **拿不到位置**（定时任务、网页聊天、设备不在线、关了开关、不支持、用户拒绝授权、超时）：模型都会拿到中文原因，并被提示直接问用户在哪个城市。

## 2. 协议

### 2.1 设备上报

`PUT /api/me/location {enabled: bool}` → `{}`。客户端在登录后、每次事件流连上（`on_state("connected")`）后、用户改开关时调用（和内置浏览器的 `PUT /api/me/browser` 一样的时机）。服务器在 `tokens.location` 记 1（允许）/ 2（关闭）；0 = 没上报过。

`GET /api/me` 返回里有 `location: bool`（当前令牌是否允许）。

**不支持定位的客户端**（桌面端系统实在没有定位能力）：同样上报 `enabled` = 本地开关的值，收到请求时回 `{ok:false, code:"unsupported", error:"这个客户端不支持定位"}`；设置里开关可以照常显示，也可以隐藏（但仍要上报，避免服务器干等）。

### 2.2 下发

服务器在事件流上只发给那台设备（那个令牌的连接）：

```json
{"type": "location_call", "call_id": "…", "session_id": "…", "precision": "city", "timeout_ms": 90000}
```

`precision`：`city` / `precise`。`city` 时客户端可以用低精度、更快的定位方式（iOS `kCLLocationAccuracyKilometer` 或 `reducedAccuracy`、安卓 `PRIORITY_BALANCED_POWER_ACCURACY` / `COARSE`、鸿蒙 `PRIORITY_LOCATING_SPEED`），也可以照样精确定位（服务器会自己降精度）。

`timeout_ms` 是这一步的总时限（含等用户点系统授权框的时间）。客户端自己的定位等待一般 20 秒内给出结果（城市级可以先用 2 分钟内的系统缓存位置），超时回 `code:"timeout"`。服务器等 `timeout_ms` + 10 秒，超时或设备断线（每 3 秒检查）按失败返回给模型。

`{"type": "location_cancel", "call_id": "…"}`：用户停止了这一轮或服务器超时，客户端停止定位，不用回结果。

### 2.3 回报

`POST /api/location/calls/{call_id}/result`

```json
{"ok": true, "latitude": 30.274151, "longitude": 120.155153, "accuracy_m": 35,
 "coord_system": "WGS-84", "timestamp": 1765180800000,
 "country": "中国", "province": "浙江省", "city": "杭州市", "district": "西湖区", "address": "文三路 100 号"}
```

- `latitude` / `longitude` 用系统给的原始值（Apple、安卓、鸿蒙、Windows 默认都是 WGS-84）；`coord_system` 不填就是 WGS-84。
- `timestamp`：这次位置的定位时间（毫秒），用了系统缓存位置时填缓存的时间。
- 反查拿不到的字段留空字符串。`address` 是街道门牌或地点名（城市级时服务器不交给模型，客户端也可以不查）。直辖市省、市同名时照样填，服务器会去重。

失败：

```json
{"ok": false, "code": "denied", "error": "用户没有允许 Limon 使用位置"}
```

| code | 什么时候 | error 示例 |
|---|---|---|
| `denied` | 用户在系统授权框点了拒绝，或之前拒绝过 | 用户没有允许 Limon 使用位置（可以在系统设置里打开） |
| `restricted` | 家长控制、企业策略限制 | 系统限制了这台设备使用定位 |
| `disabled` | 系统定位服务总开关关着 | 设备的系统定位服务没有打开 |
| `timeout` | 等不到位置 | 定位超时（可能在室内或信号不好） |
| `unavailable` | 系统报定位失败 | 暂时定位不到 |
| `unsupported` | 客户端或设备没有定位能力 | 这个客户端不支持定位 |
| `background` | 手机 App 在后台，系统不允许后台定位 | 设备上的 Limon 在后台，请打开 App |
| `off` | 本地开关关着（上报还没同步到服务器时） | 用户关闭了「允许 AI 获取位置」 |

客户端只能请求「使用 App 期间」的定位权限，不申请后台定位。

## 3. 各端实现

| 端 | 定位 | 授权 | 反查 |
|---|---|---|---|
| iOS | CoreLocation `CLLocationManager.requestLocation()` | `requestWhenInUseAuthorization()`，Info.plist `NSLocationWhenInUseUsageDescription` | `CLGeocoder.reverseGeocodeLocation` |
| macOS | CoreLocation | 首次使用时系统弹框；Info.plist 写 `NSLocationUsageDescription`、`NSLocationWhenInUseUsageDescription`；沙盒应用要 `com.apple.security.personal-information.location` | `CLGeocoder` |
| 安卓 | `LocationManager`（不依赖 Google Play 服务），`getCurrentLocation`（API 30+）或 `requestSingleUpdate`；先看 `getLastKnownLocation` 是否够新 | `ACCESS_COARSE_LOCATION` + `ACCESS_FINE_LOCATION` 运行时申请（Activity 的权限框） | `android.location.Geocoder`（国内很多设备没有后端，失败就只回经纬度） |
| 鸿蒙 | `@kit.LocationKit` `geoLocationManager.getCurrentLocation` | `ohos.permission.APPROXIMATELY_LOCATION` + `ohos.permission.LOCATION`，`abilityAccessCtrl.requestPermissionsFromUser` | `geoLocationManager.getAddressesFromLocation` |
| Windows | `Windows.Devices.Geolocation.Geolocator`（`RequestAccessAsync` + `GetGeopositionAsync`，net48 经 `Microsoft.Windows.SDK.Contracts`） | 系统「隐私和安全性 → 位置」；拒绝时回 denied 并说明在系统设置里打开；整机定位总开关关着（注册表 `CapabilityAccessManager\ConsentStore\location` 为 Deny）回 disabled。Windows 10 未打包桌面程序一般不弹框，只看「允许桌面应用访问你的位置」 | `Windows.Services.Maps.MapLocationFinder` 需要地图 Key，一般拿不到：不查，只回经纬度 |
| Linux | GeoClue2（D-Bus `org.freedesktop.GeoClue2`）；没有 GeoClue 回 unsupported；桌面没运行 GeoClue 授权代理时 CreateClient 会一直挂着，10 秒后回 unsupported「这台电脑没有运行 GeoClue 定位授权代理，这个客户端暂时不能定位」 | GeoClue 代理（如 GNOME Shell）按 DesktopId `cn.lemonit.Limon` 授权；以后出 Flatpak 包要加 `--system-talk-name=org.freedesktop.GeoClue2` 或改走 Location 门户 | 没有系统反查，只回经纬度 |

客户端收到 `location_call` 时：本地开关关着就回 `off`；App 在后台（手机）回 `background`；否则请求权限（只在「还没决定」时弹系统框）→ 定位 → 反查（反查最多等 5 秒，失败不影响结果）→ 回报。同一时刻多个请求可以并行，也可以排队。所有异常都要回 `{ok:false}`，不要让服务器干等。

## 4. 测试

- 服务器单元测试：`cargo test -p limon-server location`。
- 端到端：`scripts/e2e_location.py <二进制目录>`（假设备回位置，覆盖城市级 / 精确 / 拒绝 / 关开关 / 不支持 / 网页 / 断线）。
