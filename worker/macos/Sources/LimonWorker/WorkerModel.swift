import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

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
    @Published var latest: (String, URL)?
    /// 内置浏览器设置（本机控制接口 GET /browser；服务没在运行时为 nil）
    @Published var browser: BrowserInfo?
    var timer: Timer?

    init() {
        refreshPermissions()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.busy else { return }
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
        let live = o["live"] as? [String: Any]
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

    /// 有头版不参与自动升级（docs/release.md）：同时查官网镜像与 GitHub 的最新正式版，取版本号大的（一样新用官网），
    /// 有新版本时提示，下载页用官网下载页（官网查不到时用 GitHub 发布页）。
    func checkUpdate() async {
        busy = true
        defer { busy = false }
        async let p = UpdateSource.portalLatest()
        async let g = UpdateSource.githubLatest()
        let (portal, github) = await (p, g)
        guard let best = UpdateSource.pick(portal: portal, github: github) else {
            // 官网没有（还没上线或查不到）时，GitHub 查不了要报错，不能说成「已是最新」
            if case .failure(let e) = github {
                show("检查更新失败：\(e.localizedDescription)", error: true)
            } else {
                show("暂时查不到新版本", error: true)
            }
            return
        }
        if newer(best.version, than: appVersion) {
            latest = (best.version, best.page)
            show("有新版本 \(best.version)")
        } else {
            latest = nil
            show("已是最新版本")
        }
    }

    func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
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
