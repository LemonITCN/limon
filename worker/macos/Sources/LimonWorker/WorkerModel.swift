import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
@preconcurrency import UserNotifications

/// 调用 App 包里的 limon-worker（docs/client-dev.md：界面只是它的外壳）。
enum CLI {
    static var path: String {
        if let p = ProcessInfo.processInfo.environment["LIMON_WORKER_BIN"] { return p }
        if let u = Bundle.main.url(forAuxiliaryExecutable: "limon-worker") { return u.path }
        return "/usr/local/bin/limon-worker"
    }

    struct Result {
        var code: Int32
        var out: String
        var err: String
        var ok: Bool { code == 0 }
        /// 给用户看的输出（错误优先）
        var message: String {
            let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
            let o = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ok { return (e.isEmpty ? o : e).replacingOccurrences(of: "错误：", with: "") }
            return o
        }
    }

    static func run(_ args: [String]) async -> Result {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["NO_COLOR"] = "1"
                p.environment = env
                let o = Pipe(), e = Pipe()
                p.standardOutput = o
                p.standardError = e
                p.standardInput = FileHandle.nullDevice
                do {
                    try p.run()
                } catch {
                    c.resume(returning: Result(code: -1, out: "", err: "找不到 limon-worker（\(path)）"))
                    return
                }
                // 先读完再等退出，避免输出塞满管道
                let od = o.fileHandleForReading.readDataToEndOfFile()
                let ed = e.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: Result(code: p.terminationStatus, out: String(decoding: od, as: UTF8.self), err: String(decoding: ed, as: UTF8.self)))
            }
        }
    }
}

/// worker 本机控制接口：服务运行时在 127.0.0.1 上开，端口与令牌在数据目录 control.json（docs/spec.md）。
enum Control {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c)
    }()

    static func call(_ dataDir: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        let file = URL(fileURLWithPath: dataDir).appendingPathComponent("control.json")
        guard !dataDir.isEmpty, let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let port = o["port"] as? Int, port > 0, let token = o["token"] as? String,
              let url = URL(string: "http://127.0.0.1:\(port)\(path)")
        else { throw Failure(message: "worker 服务没有在运行") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw Failure(message: "worker 服务没有在运行") }
        let v = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Failure(message: v["error"] as? String ?? "worker 服务返回 \(code)") }
        return v
    }
}

struct BrowserInfo: Equatable {
    var enabled = false
    var engine = ""
    var headed = false
    var canShow = true
    var running = false
    var alwaysSites: [String] = []

    init(_ v: [String: Any]) {
        let s = v["status"] as? [String: Any] ?? [:]
        enabled = s["enabled"] as? Bool ?? false
        engine = s["engine"] as? String ?? ""
        headed = s["headed"] as? Bool ?? false
        canShow = s["can_show"] as? Bool ?? true
        running = s["running"] as? Bool ?? false
        alwaysSites = v["always_sites"] as? [String] ?? []
    }
}

struct McpItem: Identifiable, Equatable {
    var id: String
    var name: String
    var enabled: Bool
    var transport: String
    var command: String
    var args: [String]
    var url: String
    var state: String
    var error: String
    var tools: Int
    // 编辑用（从本机缓存补齐）
    var env: [(String, String)] = []
    var headers: [(String, String)] = []
    var cwd = ""
    var trusted = false

    static func == (a: McpItem, b: McpItem) -> Bool {
        a.id == b.id && a.name == b.name && a.enabled == b.enabled && a.state == b.state && a.error == b.error && a.tools == b.tools && a.url == b.url && a.command == b.command && a.args == b.args
    }
}

@MainActor
final class WorkerModel: ObservableObject {
    @Published var loaded = false
    @Published var version = ""
    @Published var joined = false
    @Published var server = ""
    @Published var name = ""
    @Published var permission = "full"
    @Published var serverPermission: String?
    @Published var service: String?
    @Published var running = false
    @Published var connected = false
    @Published var lastError = ""
    @Published var hasGui = true
    @Published var dataDir = ""
    @Published var pending = 0
    @Published var mcp: [McpItem] = []
    @Published var screenOK = false
    @Published var axOK = false
    @Published var busy = false
    @Published var message: String?
    @Published var messageIsError = false
    /// 升级状态（live.update；服务没在运行时为 nil）
    @Published var update: UpdateInfo?
    /// worker 配置 auto_update（默认打开）
    @Published var autoUpdate = true
    @Published var installKind = ""
    /// 空闲了多少秒（live.idle_secs；正在执行工具调用时为 nil）
    @Published var idleSecs: Int?
    @Published var checkStarted: Date?
    var checkSeen = false
    var updateDoneChecked = false
    var ticks = 0
    /// 内置浏览器设置（本机控制接口 GET /browser；服务没在运行时为 nil）
    @Published var browser: BrowserInfo?
    var timer: Timer?

    init() {
        refreshPermissions()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.busy else { return }
                self.ticks += 1
                guard self.updateActive || self.ticks % 3 == 0 else { return }
                await self.refresh()
            }
        }
    }

    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? version }

    func refreshPermissions() {
        screenOK = CGPreflightScreenCaptureAccess()
        axOK = AXIsProcessTrusted()
    }

    func refresh() async {
        refreshPermissions()
        let r = await CLI.run(["status", "--json"])
        guard r.ok, let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] else {
            if !r.ok && !loaded { show(r.message, error: true) }
            return
        }
        loaded = true
        version = o["version"] as? String ?? ""
        joined = o["joined"] as? Bool ?? false
        server = o["server"] as? String ?? ""
        name = o["name"] as? String ?? ""
        permission = o["local_max_permission"] as? String ?? "full"
        service = o["service"] as? String
        running = o["running"] as? Bool ?? false
        hasGui = o["has_gui"] as? Bool ?? true
        dataDir = o["data_dir"] as? String ?? ""
        autoUpdate = o["auto_update"] as? Bool ?? true
        installKind = o["install_kind"] as? String ?? ""
        let live = o["live"] as? [String: Any]
        update = (live?["update"] as? [String: Any]).map(UpdateInfo.init)
        idleSecs = live?["idle_secs"] as? Int
        followCheck()
        consumeUpdateDone()
        // 授权状态由 worker 进程自己报（服务在跑时取它的，否则取命令行这次查的）
        if let p = (live?["permissions"] as? [String: Any]) ?? (o["permissions"] as? [String: Any]) {
            screenOK = p["screen_recording"] as? Bool ?? screenOK
            axOK = p["accessibility"] as? Bool ?? axOK
        }
        let st = live?["status"] as? [String: Any]
        connected = st?["connected"] as? Bool ?? false
        lastError = st?["last_error"] as? String ?? ""
        serverPermission = st?["server_max_permission"] as? String
        pending = live?["pending_changes"] as? Int ?? 0
        var items: [[String: Any]] = (live?["mcp"] as? [[String: Any]]) ?? []
        if live == nil {
            let l = await CLI.run(["mcp", "list", "--json"])
            items = (try? JSONSerialization.jsonObject(with: Data(l.out.utf8)) as? [[String: Any]]) ?? []
        }
        mcp = items.map { x in
            let id = x["id"] as? String ?? ""
            let c = x
            func kv(_ k: String) -> [(String, String)] {
                ((c[k] as? [[String: Any]]) ?? []).map { ($0["key"] as? String ?? "", $0["value"] as? String ?? "") }
            }
            return McpItem(id: id, name: x["name"] as? String ?? "", enabled: x["enabled"] as? Bool ?? true,
                           transport: x["transport"] as? String ?? "stdio", command: x["command"] as? String ?? "",
                           args: x["args"] as? [String] ?? [], url: x["url"] as? String ?? "",
                           state: x["state"] as? String ?? (running ? "" : "未运行"), error: x["error"] as? String ?? "",
                           tools: (x["tools"] as? Int) ?? ((x["tools"] as? [Any])?.count ?? 0),
                           env: kv("env"), headers: kv("headers"), cwd: c["cwd"] as? String ?? "", trusted: c["trusted"] as? Bool ?? (x["trusted"] as? Bool ?? false))
        }
        if running, let v = try? await Control.call(dataDir, "GET", "/browser") {
            browser = BrowserInfo(v)
        } else {
            browser = nil
        }
    }

    // MARK: 内置浏览器（本机控制接口，docs/worker-browser.md）

    func setBrowser(enabled: Bool? = nil, headed: Bool? = nil) async {
        var body: [String: Any] = [:]
        if let enabled { body["enabled"] = enabled }
        if let headed { body["headed"] = headed }
        await browserCall("PUT", "/browser", body)
    }

    func removeSite(_ site: String) async {
        let s = site.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? site
        await browserCall("DELETE", "/browser/sites/\(s)")
    }

    func clearBrowser() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Control.call(dataDir, "POST", "/browser/clear")
            show("已清除浏览器数据")
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func browserCall(_ method: String, _ path: String, _ body: [String: Any]? = nil) async {
        busy = true
        defer { busy = false }
        do {
            browser = BrowserInfo(try await Control.call(dataDir, method, path, body))
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func show(_ s: String, error: Bool = false) {
        message = s.isEmpty ? nil : s
        messageIsError = error
    }

    /// 执行一条命令并刷新。
    @discardableResult
    func exec(_ args: [String], okMessage: String? = nil) async -> Bool {
        busy = true
        defer { busy = false }
        let r = await CLI.run(args)
        if r.ok { show(okMessage ?? r.message) } else { show(r.message, error: true) }
        await refresh()
        return r.ok
    }

    func join(code: String, name: String) async {
        var a = ["join", code.trimmingCharacters(in: .whitespacesAndNewlines)]
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { a += ["--name", n] }
        if await exec(a), service == nil, !WorkerSelfTest.enabled {
            // 加入后直接装成登录自启，这样马上连上服务器
            await exec(["install-service"], okMessage: "已加入服务器，并设为登录时启动")
        }
    }

    func leave() async { await exec(["leave"]) }

    func setLoginStart(_ on: Bool) async {
        await exec(on ? ["install-service"] : ["uninstall-service"], okMessage: on ? "已设为登录时启动" : "已取消登录时启动")
    }

    func restart() async { await exec(["restart-service"], okMessage: "已重启") }

    func setPermission(_ p: String) async { await exec(["permission", p]) }

    func toggle(_ m: McpItem, _ on: Bool) async { await exec(["mcp", on ? "enable" : "disable", m.id]) }

    func remove(_ m: McpItem) async { await exec(["mcp", "rm", m.id]) }

    func add(_ f: McpForm) async -> Bool {
        var a = ["mcp", "add", f.name.trimmingCharacters(in: .whitespaces)]
        if f.transport == "http" {
            a += ["--url", f.url.trimmingCharacters(in: .whitespaces)]
            for h in f.headers where !h.key.isEmpty { a += ["--header", "\(h.key)=\(h.value)"] }
        } else {
            for e in f.env where !e.key.isEmpty { a += ["--env", "\(e.key)=\(e.value)"] }
            if !f.cwd.isEmpty { a += ["--cwd", f.cwd] }
        }
        if f.trusted { a.append("--trusted") }
        if f.transport != "http" {
            a.append("--")
            a.append(f.command.trimmingCharacters(in: .whitespaces))
            a += f.args.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return await exec(a)
    }

    /// limon-worker mcp edit：按 ID 改（只改给出的项；环境变量、请求头给了就整体替换）。
    func edit(_ old: McpItem, _ f: McpForm) async -> Bool {
        var a = ["mcp", "edit", old.id]
        let n = f.name.trimmingCharacters(in: .whitespaces)
        if n != old.name { a += ["--rename", n] }
        if f.transport == "http" {
            a += ["--url", f.url.trimmingCharacters(in: .whitespaces)]
            for h in f.headers where !h.key.isEmpty { a += ["--header", "\(h.key)=\(h.value)"] }
        } else {
            for e in f.env where !e.key.isEmpty { a += ["--env", "\(e.key)=\(e.value)"] }
            a += ["--cwd", f.cwd]
        }
        a += ["--trusted", f.trusted ? "true" : "false"]
        if f.transport != "http" {
            a.append("--")
            a.append(f.command.trimmingCharacters(in: .whitespaces))
            a += f.args.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return await exec(a)
    }

    func logs() async -> String {
        let r = await CLI.run(["logs"])
        return r.ok ? r.out : r.message
    }

    // MARK: 升级（docs/worker-update.md：由后台 limon-worker 下载验签并换上，界面只显示状态和发指令）

    /// 检查更新：只检查下载，按自动升级规则换上。
    func checkUpdate() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Control.call(dataDir, "POST", "/update", ["check": true])
            checkStarted = Date()
            checkSeen = false
        } catch {
            show(error.localizedDescription, error: true)
        }
        await refresh()
    }

    /// 立即升级：不看是否空闲，马上换。
    func upgradeNow() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Control.call(dataDir, "POST", "/update", [:])
        } catch {
            show(error.localizedDescription, error: true)
        }
        await refresh()
    }

    func setAutoUpdate(_ on: Bool) async {
        await exec(["auto-update", on ? "on" : "off"], okMessage: on ? "已打开自动升级" : "已关闭自动升级")
    }

    /// 正在检查、下载、升级时刷快一点。
    var updateActive: Bool { ["checking", "downloading", "installing"].contains(update?.state ?? "") || checkStarted != nil }

    /// 点了「检查更新」后，等这次检查结束给一句结果（有新版本、失败原因由版本区域显示）。
    func followCheck() {
        guard let t = checkStarted else { return }
        let st = update?.state ?? ""
        if st == "checking" || st == "downloading" { checkSeen = true; return }
        if !checkSeen && (update?.checkedAt ?? 0) < Int64(t.timeIntervalSince1970 * 1000) {
            if Date().timeIntervalSince(t) > 30 { checkStarted = nil }
            return
        }
        checkStarted = nil
        if st.isEmpty { show("已是最新版本") }
    }

    /// 升级后界面被重新打开时：数据目录里有 update-done.json 就发一条系统通知，然后删掉。
    func consumeUpdateDone() {
        guard !updateDoneChecked, !dataDir.isEmpty else { return }
        updateDoneChecked = true
        let f = URL(fileURLWithPath: dataDir).appendingPathComponent("update-done.json")
        guard let d = try? Data(contentsOf: f) else { return }
        try? FileManager.default.removeItem(at: f)
        let o = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        let to = o["to"] as? String ?? appVersion
        UpdateNotice.post("Limon Worker 已升级到 \(to)")
    }

    // MARK: 授权

    func requestScreen() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        openPane("Privacy_ScreenCapture")
    }

    func requestAX() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { openPane("Privacy_Accessibility") }
    }

    func openPane(_ p: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)") { NSWorkspace.shared.open(u) }
    }
}

struct UpdateInfo: Equatable {
    var state: String
    var latest: String
    var error: String
    var checkedAt: Int64

    init(_ v: [String: Any]) {
        state = v["state"] as? String ?? ""
        latest = v["latest"] as? String ?? ""
        error = v["error"] as? String ?? ""
        checkedAt = (v["checked_at"] as? NSNumber)?.int64Value ?? 0
    }

    /// 有新版本：latest 不为空且已下载好或正在下载。
    var hasNew: Bool { !latest.isEmpty && (state == "ready" || state == "downloading") }
}

/// 系统通知（UserNotifications）：第一次要授权，拒绝了就不发。没有打包成 .app（swift run）时通知中心不可用。
@MainActor
final class UpdateNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotice()
    static var usable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    static func post(_ body: String) {
        guard usable else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = shared
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent()
            n.title = "Limon Worker"
            n.body = body
            n.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "limon-worker-updated", content: n, trigger: nil)) { _ in }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

struct KV: Identifiable, Equatable {
    let id = UUID()
    var key: String
    var value: String
}

struct McpForm: Equatable {
    var name = ""
    var transport = "stdio"
    var command = ""
    var args = ""
    var env: [KV] = []
    var cwd = ""
    var url = ""
    var headers: [KV] = []
    var trusted = false

    init() {}
    init(_ m: McpItem) {
        name = m.name
        transport = m.transport
        command = m.command
        args = m.args.joined(separator: "\n")
        env = m.env.map { KV(key: $0.0, value: $0.1) }
        cwd = m.cwd
        url = m.url
        headers = m.headers.map { KV(key: $0.0, value: $0.1) }
        trusted = m.trusted
    }
}
