import Foundation
import CoreLocation
#if os(iOS)
import UIKit
#endif

// 定位（docs/location.md）：服务器经事件流发 location_call，这里用 CoreLocation 拿一次位置、
// CLGeocoder 反查城市，结果 POST /api/location/calls/{id}/result。只申请「使用 App 期间」权限。

/// 一次定位请求：自己的 CLLocationManager（主线程创建，回调也在主线程），多个请求互不影响。
@MainActor
final class LocationCall: NSObject, CLLocationManagerDelegate {
    let id: String
    let precise: Bool
    let timeoutMs: Int
    let manager = CLLocationManager()
    var cancelled = false
    var authWaiter: Once<Bool>?
    var locWaiter: Once<Result<CLLocation, Error>?>?
    var geocoder: CLGeocoder?

    init(id: String, precise: Bool, timeoutMs: Int) {
        self.id = id
        self.precise = precise
        self.timeoutMs = timeoutMs
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = precise ? kCLLocationAccuracyBest : kCLLocationAccuracyKilometer
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        manager.stopUpdatingLocation()
        geocoder?.cancelGeocode()
        authWaiter?.resume(false)
        locWaiter?.resume(nil)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            if manager.authorizationStatus != .notDetermined { authWaiter?.resume(true) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if let l = locations.last { locWaiter?.resume(.success(l)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { locWaiter?.resume(.failure(error)) }
    }
}

@MainActor
public final class LocationController: ObservableObject {
    weak var store: AppStore?
    let ud = UserDefaults.standard
    var calls: [String: LocationCall] = [:]

    /// 设置：允许 AI 获取位置（存设备本地，默认打开）
    @Published public var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            ud.set(enabled, forKey: "location.enabled")
            if !enabled {
                for c in calls.values {
                    c.cancel()
                    post(c.id, fail("off", "用户关闭了「允许 AI 获取位置」"))
                }
                calls = [:]
            }
            report()
        }
    }

    init() {
        enabled = UserDefaults.standard.object(forKey: "location.enabled") as? Bool ?? true
    }

    /// PUT /api/me/location：登录后、每次连上事件流、改开关时。
    func report() {
        guard let api = store?.api else { return }
        let on = enabled
        Task { try? await api.send("PUT", "/api/me/location", ["enabled": on]) }
    }

    // MARK: 事件流

    func handleCall(_ o: [String: Any]) {
        guard let id = o["call_id"] as? String, calls[id] == nil else { return }
        if !enabled { return post(id, fail("off", "用户关闭了「允许 AI 获取位置」")) }
        #if os(iOS)
        if UIApplication.shared.applicationState != .active {
            return post(id, fail("background", "设备上的 Limon 在后台，请打开 App"))
        }
        #endif
        let c = LocationCall(
            id: id,
            precise: (o["precision"] as? String) == "precise",
            timeoutMs: (o["timeout_ms"] as? NSNumber)?.intValue ?? 90000
        )
        calls[id] = c
        Task {
            let r = await run(c)
            if calls[id] === c { calls[id] = nil }
            if !c.cancelled { post(id, r) }
        }
    }

    func handleCancel(_ id: String?) {
        guard let id, let c = calls.removeValue(forKey: id) else { return }
        c.cancel()
    }

    func post(_ id: String, _ r: [String: Any]) {
        guard let api = store?.api else { return }
        Task { try? await api.send("POST", "/api/location/calls/\(q(id))/result", r) }
    }

    func fail(_ code: String, _ error: String) -> [String: Any] { ["ok": false, "code": code, "error": error] }

    // MARK: 一次定位

    func run(_ c: LocationCall) async -> [String: Any] {
        // 系统定位总开关（主线程上调用会被系统警告卡界面，放到后台查）
        let servicesOn = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        if c.cancelled { return fail("timeout", "已停止") }
        if !servicesOn { return fail("disabled", "设备的系统定位服务没有打开") }

        // 授权：只在还没决定时请求，等用户点系统框（留出定位与反查的时间）
        if c.manager.authorizationStatus == .notDetermined {
            let budget = max(Double(c.timeoutMs) / 1000 - 30, 10)
            let decided = await wait(budget, onTimeout: false) { o in
                c.authWaiter = o
                c.manager.requestWhenInUseAuthorization()
            }
            c.authWaiter = nil
            if c.cancelled { return fail("timeout", "已停止") }
            if !decided { return fail("timeout", "等待系统定位授权超时") }
        }
        switch c.manager.authorizationStatus {
        case .notDetermined:
            return fail("timeout", "等待系统定位授权超时")
        case .denied:
            return fail("denied", "用户没有允许 Limon 使用位置（可以在系统设置里打开）")
        case .restricted:
            return fail("restricted", "系统限制了这台设备使用定位")
        default:
            break // iOS authorizedWhenInUse / authorizedAlways；macOS authorized(Always)；降低精度时照样定位
        }

        // 定位：城市级先用 2 分钟内的系统缓存
        var loc: CLLocation?
        if !c.precise, let l = c.manager.location, l.horizontalAccuracy >= 0, -l.timestamp.timeIntervalSinceNow < 120 {
            loc = l
        }
        if loc == nil {
            let r: Result<CLLocation, Error>? = await wait(20, onTimeout: nil) { o in
                c.locWaiter = o
                c.manager.requestLocation()
            }
            c.locWaiter = nil
            c.manager.stopUpdatingLocation()
            if c.cancelled { return fail("timeout", "已停止") }
            switch r {
            case .none:
                return fail("timeout", "定位超时（可能在室内或信号不好）")
            case .failure(let e):
                if let ce = e as? CLError, ce.code == .denied {
                    return fail("denied", "用户没有允许 Limon 使用位置（可以在系统设置里打开）")
                }
                return fail("unavailable", "暂时定位不到")
            case .success(let l):
                loc = l
            }
        }
        guard let loc else { return fail("unavailable", "暂时定位不到") }

        var out: [String: Any] = [
            "ok": true,
            "latitude": loc.coordinate.latitude,
            "longitude": loc.coordinate.longitude,
            "accuracy_m": max(loc.horizontalAccuracy, 0),
            "coord_system": "WGS-84",
            "timestamp": Int64(loc.timestamp.timeIntervalSince1970 * 1000),
            "country": "", "province": "", "city": "", "district": "", "address": "",
        ]

        // 反查：最多等 5 秒，失败只回经纬度
        let g = CLGeocoder()
        c.geocoder = g
        let pm: CLPlacemark? = await wait(5, onTimeout: nil) { o in
            g.reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "zh_CN")) { ps, _ in
                MainActor.assumeIsolated { o.resume(ps?.first) }
            }
        }
        if g.isGeocoding { g.cancelGeocode() }
        c.geocoder = nil
        if c.cancelled { return fail("timeout", "已停止") }
        if let p = pm {
            out["country"] = p.country ?? ""
            out["province"] = p.administrativeArea ?? ""
            // 直辖市有时只给 administrativeArea
            out["city"] = p.locality ?? p.administrativeArea ?? ""
            out["district"] = p.subLocality ?? ""
            out["address"] = Self.address(p)
        }
        return out
    }

    static func address(_ p: CLPlacemark) -> String {
        let street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined()
        if let n = p.name, !n.isEmpty, ![p.country, p.administrativeArea, p.locality, p.subLocality].contains(n) {
            return n
        }
        return street
    }

    func wait<T>(_ seconds: Double, onTimeout: T, _ register: (Once<T>) -> Void) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            let o = Once(c)
            register(o)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                o.resume(onTimeout)
            }
        }
    }
}
