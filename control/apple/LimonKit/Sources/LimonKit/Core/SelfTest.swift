import Foundation
import WebKit
import Combine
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
    static var bag: AnyCancellable?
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
        bag = store.$toast.compactMap { $0 }.sink { say("提示：" + $0) }
        say("内核 \(ClientInfo.coreVer)，连接 \(server)")
        let mascot = env["LIMON_SELFTEST_MASCOT"] == "1"
        if mascot { await authPages(store, out: out) }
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
        if mascot {
            ok = await mascotTour(store, out: out)
            return
        }
        if env["LIMON_SELFTEST_UI"] == "1" {
            ok = await uiTour(store, out: out)
            return
        }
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
        if env["LIMON_SELFTEST_PLATFORM"] == "1" {
            let p = await platform(store, out: out, env: env)
            ok = ok && p
        }
        // 逐个打开其他页面截图（宽屏布局），确认能正常显示
        if !store.compact, windowSnapshot != nil {
            var pages: [(String, () -> Void)] = [
                ("workers", { store.route = .workers; store.workersPath = [] }),
                ("tasks", { store.route = .tasks }),
                ("notifications", { store.route = .notifications }),
                ("settings", { store.route = .settings }),
            ]
            if let w = store.workers.first { pages.insert(("worker-detail", { store.route = .workers; store.workersPath = [w.id] }), at: 1) }
            if env["LIMON_SELFTEST_PLATFORM"] == "1" {
                pages.append(("new-session", { store.newSession() }))
            }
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

    /// 新会话里发一句话，等这一轮结束，返回对话区文字。
    static func turn(_ store: AppStore, _ m: SessionModel, _ text: String) async -> String {
        var finished = false
        store.onSessionEventHook = { kind, _ in if kind == "run_finished" { finished = true } }
        _ = await wait(15, { m.bridge.ready })
        _ = await wait(30, { m.attachments.allSatisfy { if case .done = $0.state { return true } else { return false } } })
        m.text = text
        m.send()
        _ = await wait(90, { finished })
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return await m.bridge.pageText()
    }

    static func newModel(_ store: AppStore, agentId: String? = nil, workers: [String]? = nil) async -> SessionModel? {
        store.newSession(workers: workers, agentId: agentId)
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard case let .session(key)? = (store.compact ? store.chatPath.last : store.route) else { return nil }
        return store.sessionModel(key)
    }

    /// 智能体、Skills、记忆、文件引用、附件转发（docs/ui.md 6），走与界面相同的代码。
    static func platform(_ store: AppStore, out: URL, env: [String: String]) async -> Bool {
        guard let api = store.api else { return false }
        var ok = true
        func check(_ c: Bool, _ what: String) {
            say((c ? "通过 " : "失败 ") + what)
            if !c { ok = false }
        }
        // 智能体：关闭操作电脑的翻译官
        var a = AgentInput()
        a.name = "翻译官"
        a.icon = "languages"
        a.color = "blue"
        a.description = "中英互译"
        a.prompt = "你是翻译官，只做中英互译。"
        a.capabilities.computer = false
        a.examples = ["把这段话翻成英文"]
        do { try await api.send("POST", "/api/agents", a) } catch { say("建智能体失败：\(APIError.from(error).message)") }
        await store.loadAgents()
        let ag = store.agents.first { $0.input.name == "翻译官" }
        check(ag != nil, "新建个人智能体并出现在列表（共 \(store.agents.count) 个）")
        if let ag, let m = await newModel(store, agentId: ag.id) {
            check(m.agentId == ag.id && m.workers.isEmpty && !m.computerAllowed, "选智能体后套用默认值、不引用 worker")
            let t = await turn(store, m, "你的角色是什么")
            check(t.contains("ROLE:翻译官") && m.session?.agentId == ag.id, "智能体会话：提示词生效（\(m.session?.agentId == ag.id ? "会话带 agent_id" : "缺 agent_id")）")
            if let png = windowSnapshot?() { try? png.write(to: out.appendingPathComponent("agent-session.png")) }
        }
        // Skill：新建、上传附件、/名字 调用
        do {
            let sk: Skill = try await api.call("POST", "/api/skills", SkillInput(name: "demo", title: "演示", description: "演示用的技能", body: "第一步：问候。"))
            _ = try await api.bytes("PUT", "/api/skills/\(sk.id)/files/notes.txt", body: Data("参考资料".utf8), contentType: "application/octet-stream")
            let s2: Skill = try await api.get("/api/skills/\(sk.id)")
            check(s2.files.map(\.path) == ["notes.txt"], "Skill 附件上传（\(s2.files.map(\.path))）")
        } catch { check(false, "新建 Skill：\(APIError.from(error).message)") }
        if let m = await newModel(store) {
            let t = await turn(store, m, "/demo 开始")
            check(t.contains("SKILL-INVOKED"), "/demo 调用 Skill")
        }
        // 记忆：模型记住 → 列表可见 → 置顶 → 无痕会话读不到 → 删除
        if let m = await newModel(store) {
            let t = await turn(store, m, "记住：我喜欢简短回答")
            check(t.contains("已记住：喜欢简短回答"), "对话里显示「已记住」")
        }
        let mems: [MemoryItem] = (try? await api.get("/api/memories")) ?? []
        check(mems.contains { $0.title == "喜欢简短回答" && $0.source == "model" }, "记忆列表里有模型记下的那条")
        if let mm = mems.first(where: { $0.title == "喜欢简短回答" }) {
            try? await api.send("PUT", "/api/memories/\(mm.id)", ["type": mm.type, "title": mm.title + "（改）", "content": mm.content ?? "", "pinned": true, "agent_id": ""] as [String: Any])
            let after: [MemoryItem] = (try? await api.get("/api/memories?type=feedback")) ?? []
            check(after.first?.pinned == true && after.first?.title.hasSuffix("（改）") == true, "编辑记忆：改标题、置顶、按类型筛选")
            if let m = await newModel(store) {
                m.incognito = true
                let t = await turn(store, m, "记忆里有什么")
                check(t.contains("MEM:无") && m.session?.useMemory == false, "无痕会话读不到记忆")
            }
            if let m = await newModel(store) {
                let t = await turn(store, m, "记忆里有什么")
                check(t.contains("MEM:有"), "普通会话读得到记忆")
                check(m.webSearch && m.session?.webSearch != false, "新会话默认打开联网搜索")
            }
            try? await api.send("POST", "/api/memories", ["type": "reference", "title": "手动记的", "content": "资料在网盘"])
            let all: [MemoryItem] = (try? await api.get("/api/memories")) ?? []
            check(all.contains { $0.title == "手动记的" && $0.source == "manual" }, "手动新增记忆")
            for x in all { try? await api.send("DELETE", "/api/memories/\(x.id)") }
            let none: [MemoryItem] = (try? await api.get("/api/memories")) ?? []
            check(none.isEmpty, "删除记忆")
        }
        // 指令
        try? await api.send("PUT", "/api/me/instructions", ["instructions": "回答尽量简短"])
        struct I: Decodable { var instructions: String? }
        let ins: I? = try? await api.get("/api/me/instructions")
        check(ins?.instructions == "回答尽量简短", "个人指令保存")
        // worker 文件浏览与引用
        guard let w = store.workers.first(where: \.online) else { check(false, "没有在线 worker"); return ok }
        let root: FsListing? = try? await api.get("/api/workers/\(w.id)/fs?path=")
        check(root?.entries.contains { $0.isDrive == true } == true, "列出驱动器（\(root?.entries.map(\.name).prefix(4).joined(separator: "、") ?? "")）")
        if let dir = env["LIMON_SELFTEST_REF_DIR"] {
            let enc = dir.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? dir
            let l: FsListing? = try? await api.get("/api/workers/\(w.id)/fs?path=\(enc)")
            let f = l?.entries.first { !$0.isDir }
            check(f != nil, "进入目录列出文件（\(l?.entries.map(\.name) ?? [])）")
            if let f, let m = await newModel(store, workers: []) {
                m.addRefs([FileRef(workerId: w.id, path: f.path, isDir: false)])
                check(m.workers.contains(w.id), "引用文件后那台电脑自动加入引用")
                let t = await turn(store, m, "看看这个文件")
                check(t.contains("REF-OK"), "带 refs 发送，模型看到引用")
                if let png = windowSnapshot?() { try? png.write(to: out.appendingPathComponent("refs.png")) }
            }
        }
        // 附件「同时存到」
        if let m = await newModel(store, workers: [w.id]) {
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg+M/AAAADAQEAGN2NtAAAAABJRU5ErkJggg==")!
            let txt = Data(repeating: 0x41, count: 3 << 20)
            m.addFile(data: png, name: "pic.png", mime: "image/png", raw: true)
            m.addFile(data: txt, name: "big.bin", mime: "application/octet-stream", raw: true)
            _ = await wait(60, { m.attachments.allSatisfy { if case .done = $0.state { return true } else { return false } } })
            check(m.attachments.count == 2 && m.attachments.allSatisfy { $0.progress >= 0.99 }, "上传任意类型附件并显示进度（\(m.attachments.map { Int($0.progress * 100) })）")
            m.deliverWorker = w.id
            let t = await turn(store, m, "把图片打印出来")
            check(t.contains("DELIVER-OK"), "带 deliver_worker 发送")
            if let sid = m.session?.id, let s = try? await api.raw("GET", "/api/sessions/\(sid)/messages?before_seq=\(Int64.max)&limit=50"),
               let arr = parseJSON(s) as? [[String: Any]], let u = arr.last(where: { ($0["role"] as? String) == "user" }),
               let d = u["delivered"] as? [[String: Any]] {
                let paths = d.compactMap { $0["path"] as? String }
                let allOk = d.allSatisfy { ($0["ok"] as? Bool) == true }
                check(allOk && paths.count == 2 && paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }, "附件原文件已存到电脑：\(paths.joined(separator: "、"))")
                for p in paths { try? FileManager.default.removeItem(atPath: p) }
            } else {
                check(false, "消息里没有 delivered")
            }
            if let png = windowSnapshot?() { try? png.write(to: out.appendingPathComponent("deliver.png")) }
        }
        return ok
    }

    // MARK: 柠檬宝宝（LIMON_SELFTEST_MASCOT=1）：各页面浅色 / 深色截图，核对回复者头像

    /// 浅色、深色各截一张窗口图（只改本进程的外观，不写进设置）。
    static func snapBoth(_ name: String, _ out: URL, wait secs: Double = 1.2) async {
        for dark in [false, true] {
            #if os(macOS)
            MacAppearance.apply(dark ? "dark" : "light")
            #endif
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            if let png = windowSnapshot?() {
                try? png.write(to: out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                say("截图：\(name)-\(dark ? "dark" : "light").png")
            }
        }
        #if os(macOS)
        MacAppearance.apply("light")
        #endif
    }

    /// 登录前：登录、启动中、解锁、强制改密码页面。
    static func authPages(_ store: AppStore, out: URL) async {
        for (name, ph) in [("login", Phase.login), ("launching", .launching), ("unlock", .locked), ("forced-password", .changePassword)] {
            store.phase = ph
            await snapBoth("auth-\(name)", out)
        }
        store.phase = .launching
    }

    /// 回复者头像：对话区里每一轮回复开头是不是宝宝 / 智能体色块，名字对不对。
    static func heads(_ m: SessionModel) async -> String {
        await m.bridge.eval("JSON.stringify([...document.querySelectorAll('.turn-head')].map(h=>(h.querySelector('.avatar.mascot')?'宝宝':'色块:'+(h.querySelector('.avatar')||{}).textContent)+'/'+(h.querySelector('.turn-name')||{}).textContent))")
    }

    static func mascotTour(_ store: AppStore, out: URL) async -> Bool {
        guard let api = store.api else { return false }
        var ok = true
        func check(_ c: Bool, _ what: String) {
            say((c ? "通过 " : "失败 ") + what)
            if !c { ok = false }
        }
        _ = await wait(10, { !store.models.isEmpty })
        try? await Task.sleep(nanoseconds: 800_000_000)
        // 空状态：没有会话、Worker、定时任务、通知；设置里的关于
        store.route = nil
        await snapBoth("empty-main", out)
        for (name, r) in [("workers", Route.workers), ("tasks", .tasks), ("notifications", .notifications), ("settings", .settings)] {
            store.route = r
            #if os(macOS)
            // 设置页把窗口拉高，截到最下面的「关于」
            let win = NSApp.windows.first(where: { $0.isVisible })
            let old = win?.frame
            if r == .settings, let win, let old { win.setFrame(NSRect(x: old.minX, y: old.maxY - 2000, width: old.width, height: 2000), display: true) }
            #endif
            await snapBoth("page-\(name)", out)
            #if os(macOS)
            if r == .settings, let win, let old { win.setFrame(old, display: true) }
            #endif
        }
        // 新会话：默认智能体
        await store.loadAgents()
        var a = AgentInput()
        a.name = "翻译官"
        a.icon = "languages"
        a.color = "blue"
        a.description = "中英互译"
        a.prompt = "你是翻译官，只做中英互译。"
        a.capabilities.computer = false
        if !store.agents.contains(where: { $0.input.name == "翻译官" }) {
            do { try await api.send("POST", "/api/agents", a) } catch { say("建智能体失败：\(APIError.from(error).message)") }
            await store.loadAgents()
        }
        guard let ag = store.agents.first(where: { $0.input.name == "翻译官" }) else { check(false, "新建智能体"); return false }
        guard let m1 = await newModel(store) else { check(false, "打开新会话"); return false }
        await snapBoth("new-session-default", out)
        // 新会话：选了自定义智能体
        m1.selectAgent(ag)
        await snapBoth("new-session-agent", out)
        m1.selectAgent(nil)
        // 默认智能体的会话：回复开头是宝宝 + Limon
        _ = await turn(store, m1, "1+1 等于几")
        let h1 = await heads(m1)
        check(h1.contains("宝宝/Limon") && !h1.contains("色块"), "默认智能体会话的回复头像（\(h1)）")
        // 自定义智能体的会话：回复开头是色块「翻」+ 翻译官
        guard let m2 = await newModel(store, agentId: ag.id) else { check(false, "打开智能体新会话"); return false }
        _ = await turn(store, m2, "你的角色是什么")
        let h2 = await heads(m2)
        check(h2.contains("色块:翻/翻译官") && !h2.contains("宝宝"), "智能体会话的回复头像（\(h2)）")
        await snapBoth("session-agent", out)
        // 切回默认会话，再切回智能体会话：各自的回复者不串
        if let k1 = m1.session?.id {
            store.route = .session(k1)
            await snapBoth("session-default", out)
            let again = await heads(store.sessionModel(k1))
            check(again.contains("宝宝/Limon") && !again.contains("色块"), "切回默认会话后头像（\(again)）")
        }
        if let k2 = m2.session?.id {
            store.route = .session(k2)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let again = await heads(store.sessionModel(k2))
            check(again.contains("色块:翻/翻译官"), "切回智能体会话后头像（\(again)）")
        }
        // 重新打开（缓存里没有，新建会话模型与网页视图，走打开已有会话的路径）也要告诉渲染器
        if let k1 = m1.session?.id, let k2 = m2.session?.id {
            store.route = .session(k1)
            try? await Task.sleep(nanoseconds: 800_000_000)
            for (k, v) in store.cache where v === m2 { store.cache[k] = nil }
            store.cacheOrder.removeAll { store.cache[$0] == nil }
            store.route = .session(k2)
            let fresh = store.sessionModel(k2)
            check(fresh !== m2, "重新打开时是新的会话模型")
            _ = await wait(15, { fresh.bridge.ready && fresh.loaded })
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let h = await heads(fresh)
            check(h.contains("色块:翻/翻译官") && !h.contains("宝宝"), "重新打开智能体会话后头像（\(h)）")
            // 会话列表：默认会话显示宝宝徽标、智能体会话显示智能体徽标
            await snapBoth("session-reopened", out)
        }
        return ok
    }

    // MARK: 交互组件（LIMON_SELFTEST_UI=1，配 scripts/fake_llm.py）：在对话区里点选择题作答、步骤条原地更新、坏组件退回

    /// 等这个会话跑完一轮（事件 run_finished）。
    static func waitRun(_ store: AppStore, _ secs: Double = 60, _ start: () -> Void) async -> Bool {
        var finished = false
        store.onSessionEventHook = { kind, _ in if kind == "run_finished" { finished = true } }
        start()
        return await wait(secs, { finished })
    }

    static func uiTour(_ store: AppStore, out: URL) async -> Bool {
        guard let api = store.api else { return false }
        var ok = true
        func check(_ c: Bool, _ what: String) {
            say((c ? "通过 " : "失败 ") + what)
            if !c { ok = false }
        }
        func snap(_ name: String) {
            if let png = windowSnapshot?() {
                try? png.write(to: out.appendingPathComponent("\(name).png"))
                say("截图：\(name).png")
            }
        }
        func messages(_ sid: String) async -> [[String: Any]] {
            guard let s = try? await api.raw("GET", "/api/sessions/\(sid)/messages?before_seq=\(Int64.max)&limit=200") else { return [] }
            return (parseJSON(s) as? [[String: Any]]) ?? []
        }
        _ = await wait(10, { !store.models.isEmpty })
        // 1. 选择题：在对话区网页里点「周三下午」（走渲染器自己的点击处理 → uiAnswer → 宿主调作答接口）
        guard let m = await newModel(store, workers: []) else { check(false, "打开新会话"); return false }
        _ = await turn(store, m, "帮我选个时间")
        try? await Task.sleep(nanoseconds: 800_000_000)
        let opts = await m.bridge.eval("[...document.querySelectorAll('[data-ua=opt]')].map(b=>b.textContent+(b.disabled?'(禁用)':'')).join('|')")
        check(opts.contains("周三下午") && !opts.contains("禁用"), "选择题已显示、可点（\(opts)）")
        snap("choice-before")
        if let png = await webSnapshot(m.bridge.webView) { try? png.write(to: out.appendingPathComponent("choice-before-web.png")) }
        // 记下渲染器收到的 uiAnswerFailed
        _ = await m.bridge.eval("window.__uiFailed=[];(function(f){window.limon.uiAnswerFailed=function(id,r){window.__uiFailed.push(id+':'+r);return f.apply(this,arguments)}})(window.limon.uiAnswerFailed);1")
        let ran = await waitRun(store, 60) {
            Task { _ = await m.bridge.eval("(document.querySelector('[data-ua=opt][data-v=wed]')||{click(){}}).click();1") }
        }
        check(ran, "作答后开始并结束新的一轮")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let text = await m.bridge.pageText()
        check(text.contains("已作答") && text.contains("周三下午"), "组件变成已作答")
        check(text.contains("选了：周三下午"), "出现「选了：周三下午」的用户消息")
        check(text.contains("UI-ANSWER:"), "假模型回复 UI-ANSWER")
        let dis = await m.bridge.eval("[...document.querySelectorAll('[data-ua=opt]')].every(b=>b.disabled)")
        check(dis == "1" || dis == "true", "作答后选项不可再点（\(dis)）")
        if let sid = m.session?.id {
            let ms = await messages(sid)
            let comp = ms.first { ($0["ui"] as? [String: Any]) != nil }?["ui"] as? [String: Any]
            let ua = ms.first { ($0["ui_answer"] as? [String: Any]) != nil }?["ui_answer"] as? [String: Any]
            check(comp?["answer"] is [String: Any] && (ua?["ui_id"] as? String) == (comp?["id"] as? String), "服务器记下作答，用户消息带 ui_answer")
            // 失败路径：同一个组件再答一次，服务器拒绝，宿主要调 uiAnswerFailed
            if let id = comp?["id"] as? String {
                _ = await m.bridge.eval("window.webkit.messageHandlers.limon.postMessage(JSON.stringify({type:'uiAnswer',id:'\(id)',value:{selected:['thu'],other:''}}));1")
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let failed = await m.bridge.eval("window.__uiFailed.join(' / ')")
                check(failed.hasPrefix(id + ":"), "重复作答被拒绝后调用 uiAnswerFailed（\(failed)）")
            }
        }
        snap("choice-answered")
        if let png = await webSnapshot(m.bridge.webView) { try? png.write(to: out.appendingPathComponent("choice-answered-web.png")) }
        // 2. 步骤条：同 key 原地更新
        guard let m2 = await newModel(store, workers: []) else { check(false, "打开新会话"); return false }
        _ = await turn(store, m2, "进度演示")
        try? await Task.sleep(nanoseconds: 600_000_000)
        snap("steps-before")
        let before = await m2.bridge.eval("document.querySelectorAll('.ui-box').length")
        _ = await turn(store, m2, "进度推进")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let after = await m2.bridge.eval("document.querySelectorAll('.ui-box').length")
        check(before == "1" && after == "1", "步骤条原地更新，没有新增组件（前 \(before) 个，后 \(after) 个）")
        if let sid = m2.session?.id {
            let comps = await messages(sid).compactMap { $0["ui"] as? [String: Any] }
            let steps = ((comps.first?["component"] as? [String: Any])?["steps"] as? [[String: Any]])?.map { "\($0["title"] ?? ""):\($0["status"] ?? "")" } ?? []
            check(comps.count == 1 && steps == ["构建:done", "上线:active"], "服务器里只有一个步骤条且已推进（\(steps)）")
        }
        snap("steps-after")
        if let png = await webSnapshot(m2.bridge.webView) { try? png.write(to: out.appendingPathComponent("steps-after-web.png")) }
        // 3. 坏组件：校验失败退回模型，对话区不显示组件
        guard let m3 = await newModel(store, workers: []) else { check(false, "打开新会话"); return false }
        _ = await turn(store, m3, "坏组件")
        try? await Task.sleep(nanoseconds: 800_000_000)
        let boxes = await m3.bridge.eval("document.querySelectorAll('.ui-box').length")
        check(boxes == "0", "坏组件不显示（组件 \(boxes) 个）")
        snap("bad-component")
        return ok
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
