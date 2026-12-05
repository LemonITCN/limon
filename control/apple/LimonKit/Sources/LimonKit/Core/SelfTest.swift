import Foundation
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 自测（只给开发与 CI 用）：用环境变量给出服务器、账号与一句话，走一遍真实的登录 → 新会话（引用全部在线 worker）→ 发送 →
/// 等这一轮结束 → 读对话区网页里的文字，结果写到 LIMON_SELFTEST_OUT 目录（report.txt、对话区截图）。
///
///   LIMON_SELFTEST=1 LIMON_SELFTEST_SERVER=127.0.0.1:18543#sha256-… LIMON_SELFTEST_USER=… LIMON_SELFTEST_PASS=…
///   LIMON_SELFTEST_PROMPT="在 worker 上执行 echo hi" LIMON_SELFTEST_OUT=/tmp/x  Limon.app/Contents/MacOS/Limon
@MainActor
public enum SelfTest {
    public static var enabled: Bool { ProcessInfo.processInfo.environment["LIMON_SELFTEST"] == "1" }
    /// 由 App 壳提供：整个窗口的截图（PNG）
    public static var windowSnapshot: (() -> Data?)?

    static var log: [String] = []
    static func say(_ s: String) {
        let line = "[selftest] " + s
        log.append(line)
        print(line)
        fflush(stdout)
    }

    static var running = false

    public static func run(_ store: AppStore) {
        guard !running else { return }
        running = true
        Keychain.memoryOnly = true
        Task { await go(store) }
    }

    static func wait(_ secs: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(secs)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return cond()
    }

    static func go(_ store: AppStore) async {
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["LIMON_SELFTEST_OUT"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var ok = false
        defer {
            say(ok ? "结果：通过" : "结果：失败")
            try? log.joined(separator: "\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            // LIMON_SELFTEST_KEEP=1：跑完不退出，留着界面截图
            if env["LIMON_SELFTEST_KEEP"] != "1" { exit(ok ? 0 : 1) }
        }
        guard let server = env["LIMON_SELFTEST_SERVER"], let user = env["LIMON_SELFTEST_USER"], let pass = env["LIMON_SELFTEST_PASS"] else {
            say("缺少 LIMON_SELFTEST_SERVER / USER / PASS")
            return
        }
        let prompt = env["LIMON_SELFTEST_PROMPT"] ?? "在 worker 上执行 echo limon-selftest"
        say("内核 \(ClientInfo.coreVer)，连接 \(server)")
        // 1. 登录（与登录页同一条路径）
        do {
            let addr = try API.normalize(server)
            let api = try API(server: addr)
            let r: LoginResult = try await api.call("POST", "/api/auth/login", ["username": user, "password": pass, "device_name": "selftest", "platform": ClientInfo.platform])
            guard r.token != nil else {
                say("登录需要验证码，自测账号请不要开两步验证")
                return
            }
            store.completeLogin(api: api, result: r, username: user, password: pass)
            say("登录成功")
        } catch {
            say("登录失败：\(APIError.from(error).message)")
            return
        }
        guard await wait(20, { store.phase == .main && store.conn == "connected" }) else {
            say("没有进入主界面或事件流没连上：phase=\(store.phase) conn=\(store.conn)")
            return
        }
        say("事件流已连接")
        _ = await wait(10, { !store.workers.isEmpty && !store.models.isEmpty })
        let online = store.workers.filter(\.online).map(\.id)
        say("worker \(store.workers.count) 台（在线 \(online.count)），模型 \(store.models.count) 个，会话 \(store.sessions.count) 个")
        // 2. 新会话
        try? await Task.sleep(nanoseconds: 500_000_000)
        store.newSession(workers: online)
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard case let .session(key)? = (store.compact ? store.chatPath.last : store.route) else {
            say("没打开新会话页")
            return
        }
        let m = store.sessionModel(key)
        guard await wait(15, { m.bridge.ready }) else {
            say("对话区网页没有就绪（renderer.html 没打进 App？）")
            return
        }
        say("对话区就绪")
        var kinds: [String] = []
        var tools: [String] = []
        var finished = false
        store.onSessionEventHook = { kind, e in
            kinds.append(kind)
            if kind == "tool_call", let c = e["call"] as? [String: Any] { tools.append("\(c["name"] ?? "")：\(c["summary"] ?? "")") }
            if kind == "run_finished" { finished = true }
        }
        m.text = prompt
        m.send()
        say("已发送：\(prompt)")
        guard await wait(180, { finished }) else {
            say("等这一轮结束超时，收到事件：\(kinds)")
            return
        }
        say("这一轮结束，事件：\(Array(Set(kinds)).sorted().joined(separator: ", "))")
        for t in tools { say("工具调用 \(t)") }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let diag = await m.bridge.eval("JSON.stringify({list: document.getElementById('list').children.length, limon: typeof window.limon, w: innerWidth, h: innerHeight, len: document.body.innerText.length, vis: document.visibilityState})")
        say("网页状态：\(diag)")
        let text = await m.bridge.pageText()
        say("对话区文字：\n" + text.split(separator: "\n").prefix(40).joined(separator: "\n"))
        if let png = await webSnapshot(m.bridge.webView) {
            try? png.write(to: out.appendingPathComponent("conversation.png"))
            say("对话区截图：\(out.appendingPathComponent("conversation.png").path)")
        }
        if let png = windowSnapshot?() {
            try? png.write(to: out.appendingPathComponent("window.png"))
            say("窗口截图：\(out.appendingPathComponent("window.png").path)")
        }
        ok = !tools.isEmpty && kinds.contains("message") && !text.isEmpty
        if tools.isEmpty { say("没有看到工具调用") }
        // 逐个打开其他页面截图（宽屏布局），确认能正常显示
        if !store.compact, windowSnapshot != nil {
            var pages: [(String, () -> Void)] = [
                ("workers", { store.route = .workers; store.workersPath = [] }),
                ("tasks", { store.route = .tasks }),
                ("notifications", { store.route = .notifications }),
                ("settings", { store.route = .settings }),
            ]
            if let w = store.workers.first { pages.insert(("worker-detail", { store.route = .workers; store.workersPath = [w.id] }), at: 1) }
            for (name, go) in pages {
                go()
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                if let png = windowSnapshot?() {
                    try? png.write(to: out.appendingPathComponent("page-\(name).png"))
                    say("页面截图：page-\(name).png")
                }
            }
            store.route = .session(key)
        }
    }

    static func webSnapshot(_ w: WKWebView) async -> Data? {
        await withCheckedContinuation { c in
            w.takeSnapshot(with: nil) { img, _ in
                #if os(macOS)
                guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return c.resume(returning: nil) }
                c.resume(returning: rep.representation(using: .png, properties: [:]))
                #else
                c.resume(returning: img?.pngData())
                #endif
            }
        }
    }
}
