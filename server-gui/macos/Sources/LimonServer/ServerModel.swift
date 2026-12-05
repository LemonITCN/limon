import Foundation
import AppKit
import ServiceManagement

/// Limon Server 有头版的状态：前台子进程或系统服务。
@MainActor
final class ServerModel: ObservableObject {
    enum Mode: Equatable { case stopped, starting, foreground(Int32), service(String) }

    @Published var mode: Mode = .stopped
    @Published var address = ""
    @Published var setupURL: String?
    @Published var version = ""
    @Published var serviceInstalled = false
    @Published var serviceState = ""
    @Published var logs: [String] = []
    @Published var message: String?
    @Published var messageIsError = false
    @Published var busy = false
    @Published var loginItem = false
    @Published var port: String { didSet { d.set(port, forKey: "port") } }
    @Published var publicHost: String { didSet { d.set(publicHost, forKey: "publicHost") } }
    /// 打开 App 时自动以前台模式启动服务器（配合登录项实现开机自动启动）
    @Published var autoStart: Bool { didSet { d.set(autoStart, forKey: "autoStart") } }

    let d = UserDefaults.standard
    var child: Process?
    var startedAt: Int64 = 0
    var timer: Timer?
    var stopping = false

    static let serviceLabel = "cn.lemonit.limon.server"
    static let servicePlist = "/Library/LaunchDaemons/cn.lemonit.limon.server.plist"
    static let serviceConfig = "/usr/local/lib/limon-server/service.json"

    init() {
        port = d.string(forKey: "port") ?? "8443"
        publicHost = d.string(forKey: "publicHost") ?? ""
        autoStart = d.object(forKey: "autoStart") as? Bool ?? false
        loginItem = SMAppService.mainApp.status == .enabled
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        Task {
            let r = await Shell.run(Self.bin, ["version"])
            version = r.out.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "limon-server ", with: "")
            await refreshService()
            if !serviceInstalled && autoStart && !ServerSelfTest.enabled && ServerSelfTest.snapshotDir == nil { start() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    static var bin: String {
        if let p = ProcessInfo.processInfo.environment["LIMON_SERVER_BIN"] { return p }
        return Bundle.main.url(forAuxiliaryExecutable: "limon-server")?.path ?? "/usr/local/bin/limon-server"
    }

    var dataDir: URL {
        if let p = ProcessInfo.processInfo.environment["LIMON_SERVER_GUI_DATA"] { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Limon/server-gui")
    }

    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? version }

    var running: Bool {
        switch mode {
        case .foreground, .starting: return true
        case let .service(s): return s.contains("运行中")
        case .stopped: return false
        }
    }

    func show(_ s: String, error: Bool = false) {
        message = s.isEmpty ? nil : s
        messageIsError = error
    }

    func tick() async {
        if case .foreground = mode { readRunInfo() }
        if case .starting = mode { readRunInfo() }
        if serviceInstalled || FileManager.default.fileExists(atPath: Self.servicePlist) { await refreshService() }
    }

    // MARK: 前台运行

    func start() {
        guard child == nil else { return }
        guard let p = Int(port), (1...65535).contains(p) else { show("端口不对", error: true); return }
        if serviceInstalled { show("已经装成系统服务，前台运行会和它抢端口", error: true); return }
        var args = ["run", "--data-dir", dataDir.path, "--port", "\(p)"]
        let h = publicHost.trimmingCharacters(in: .whitespaces)
        if !h.isEmpty { args += ["--public-host", h] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.bin)
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["NO_COLOR"] = "1"
        proc.environment = env
        proc.currentDirectoryURL = dataDir
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            let s = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(s) } }
        }
        proc.terminationHandler = { [weak self] p in
            let code = p.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.child = nil
                    self.mode = .stopped
                    if !self.stopping && code != 0 { self.show("服务器退出了（\(code)），看日志", error: true) }
                    self.stopping = false
                }
            }
        }
        do {
            startedAt = Int64(Date().timeIntervalSince1970 * 1000) - 1000
            try proc.run()
            child = proc
            mode = .starting
            address = ""
            setupURL = nil
            show("")
        } catch {
            show("启动失败：\(error.localizedDescription)", error: true)
        }
    }

    func stop() {
        guard let c = child else { return }
        stopping = true
        c.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if c.isRunning { c.terminate() } }
    }

    func restart() {
        guard child != nil else { return start() }
        stop()
        Task {
            for _ in 0..<50 where child != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            start()
        }
    }

    func stopSync() {
        guard let c = child, c.isRunning else { return }
        stopping = true
        c.interrupt()
        let end = Date().addingTimeInterval(5)
        while c.isRunning && Date() < end { usleep(50_000) }
        if c.isRunning { c.terminate() }
    }

    func append(_ s: String) {
        for l in s.split(separator: "\n", omittingEmptySubsequences: true) {
            logs.append(String(l))
        }
        if logs.count > 1000 { logs.removeFirst(logs.count - 1000) }
    }

    /// 服务器启动后把客户端地址与初始化网址写进数据目录 run-info.json（server/src/service/mod.rs RunInfo）。
    func readRunInfo() {
        guard let d = try? Data(contentsOf: dataDir.appendingPathComponent("run-info.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        let started = (o["started_at"] as? NSNumber)?.int64Value ?? 0
        guard started >= startedAt else { return }
        address = o["address"] as? String ?? ""
        // 初始化完成后一次性令牌文件会被删掉
        let pending = FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("keys/setup.token").path)
        setupURL = pending ? o["setup_url"] as? String : nil
        if let pid = (o["pid"] as? NSNumber)?.int32Value, case .starting = mode { mode = .foreground(pid) }
    }

    // MARK: 系统服务（需要管理员权限）

    func refreshService() async {
        serviceInstalled = FileManager.default.fileExists(atPath: Self.servicePlist)
        guard serviceInstalled else {
            if case .service = mode { mode = .stopped }
            return
        }
        let r = await Shell.run(Self.bin, ["status"])
        let line = r.out.split(separator: "\n").first { $0.hasPrefix("服务：") }.map(String.init) ?? ""
        serviceState = line.replacingOccurrences(of: "服务：\(Self.serviceLabel) ", with: "").replacingOccurrences(of: "服务：", with: "")
        if child == nil { mode = .service(serviceState) }
        if let d = try? Data(contentsOf: URL(fileURLWithPath: Self.serviceConfig)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if let p = o["port"] as? Int { port = "\(p)" }
            if let h = o["public_host"] as? String { publicHost = h }
        }
        if address.isEmpty, let a = d.string(forKey: "serviceAddress") { address = a }
    }

    func installService() {
        guard let p = Int(port), (1...65535).contains(p) else { show("端口不对", error: true); return }
        var args = ["install-service", "--port", "\(p)"]
        let h = publicHost.trimmingCharacters(in: .whitespaces)
        if !h.isEmpty { args += ["--public-host", h] }
        stopSync()
        runAdmin(args) { [weak self] out in
            guard let self else { return }
            // 安装命令会打印客户端地址与初始化网址
            for l in out.split(separator: "\n").map(String.init) {
                if let r = l.range(of: "客户端填写的服务器地址：") {
                    self.address = String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                    self.d.set(self.address, forKey: "serviceAddress")
                }
                if let r = l.range(of: "请打开 "), let e = l.range(of: " 完成初始化") {
                    self.setupURL = String(l[r.upperBound..<e.lowerBound])
                }
            }
        }
    }

    func uninstallService() {
        runAdmin(["uninstall-service"]) { [weak self] _ in
            self?.d.removeObject(forKey: "serviceAddress")
            self?.address = ""
            self?.setupURL = nil
        }
    }

    func serviceControl(_ c: String) { runAdmin([c]) { _ in } }

    func serviceLogs() {
        runAdmin(["__tail"]) { [weak self] out in
            self?.logs = out.split(separator: "\n").map(String.init)
        }
    }

    /// 用 osascript 提权执行（系统会弹管理员密码框）。
    func runAdmin(_ args: [String], done: @escaping (String) -> Void) {
        busy = true
        let cmd: String
        if args == ["__tail"] {
            cmd = "tail -n 300 " + Shell.quote("/Library/Application Support/Limon/server/logs/server.log")
        } else {
            cmd = ([Self.bin] + args).map(Shell.quote).joined(separator: " ") + " 2>&1"
        }
        let script = "do shell script \"\(Shell.appleScriptEscape(cmd))\" with administrator privileges"
        Task {
            let r = await Shell.run("/usr/bin/osascript", ["-e", script])
            busy = false
            if r.code == 0 {
                show(r.out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").prefix(3).joined(separator: "\n"))
                done(r.out)
            } else if r.err.contains("-128") {
                show("")
            } else {
                show((r.err.isEmpty ? r.out : r.err).replacingOccurrences(of: "错误：", with: ""), error: true)
            }
            await refreshService()
        }
    }

    // MARK: 开机自动启动

    func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            autoStart = on
        } catch {
            show("设置登录项失败：\(error.localizedDescription)", error: true)
        }
        loginItem = SMAppService.mainApp.status == .enabled
        if on && SMAppService.mainApp.status == .requiresApproval {
            show("请在「系统设置 → 通用 → 登录项」里允许 Limon Server")
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // MARK: 管理网页

    var adminURL: URL? {
        let a = address.isEmpty ? "127.0.0.1:\(port)" : address
        let hostPort = String(a.split(separator: "#").first ?? "")
        return URL(string: "https://\(hostPort)/")
    }

    /// 本机的局域网地址（对外地址的候选）。
    static func localAddresses() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let flags = Int32(cur.pointee.ifa_flags)
            if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let s = String(cString: host)
                    if !s.hasPrefix("169.254.") && !out.contains(s) { out.append(s) }
                }
            }
            p = cur.pointee.ifa_next
        }
        if let h = Host.current().localizedName { out.append(h.replacingOccurrences(of: " ", with: "-") + ".local") }
        return out
    }
}

enum Shell {
    struct Result {
        var code: Int32
        var out: String
        var err: String
    }

    static func run(_ exe: String, _ args: [String]) async -> Result {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let o = Pipe(), e = Pipe()
                p.standardOutput = o
                p.standardError = e
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    c.resume(returning: Result(code: -1, out: "", err: "无法运行 \(exe)"))
                    return
                }
                let od = o.fileHandleForReading.readDataToEndOfFile()
                let ed = e.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: Result(code: p.terminationStatus, out: String(decoding: od, as: UTF8.self), err: String(decoding: ed, as: UTF8.self)))
            }
        }
    }

    /// shell 单引号转义
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// AppleScript 字符串转义
    static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
