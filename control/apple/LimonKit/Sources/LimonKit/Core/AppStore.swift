import Foundation
import SwiftUI
import LimonCore

public enum Phase: Equatable {
    case launching
    case offline(String)
    case login
    case changePassword
    case locked
    case main
}

/// 宽屏主区 / 手机导航栈里的页面。会话用 key：已有会话是会话 ID，新会话是 `new:<随机>`。
public enum Route: Hashable {
    case session(String)
    case workers
    case tasks
    case notifications
    case settings
}

public enum PhoneTab: Hashable { case chat, workers, tasks, notifications, settings }

/// 全局状态：登录、事件流、会话列表、worker、模型、通知。
@MainActor
public final class AppStore: ObservableObject {
    @Published public var phase: Phase = .launching
    @Published public var me: Me?
    @Published public var creds: Credentials?
    @Published public var sessions: [Session] = []
    @Published public var sessionsMore = false
    @Published public var sessionsLoading = false
    @Published public var workers: [WorkerInfo] = []
    @Published public var models: [ModelInfo] = []
    @Published public var agents: [AgentDef] = []
    @Published public var unread = 0
    @Published public var conn = "disconnected"
    @Published public var route: Route?
    @Published public var phoneTab: PhoneTab = .chat
    @Published public var chatPath: [Route] = []
    @Published public var workersPath: [String] = []
    @Published public var compact = false
    @Published public var toast: String?
    @Published public var serverVersion = ""
    @Published public var update: UpdateLatest?
    /// 登录后要改初始密码时，带过去当旧密码
    var loginPassword: String?

    public private(set) var api: API?
    public weak var active: SessionModel?
    var cache: [String: SessionModel] = [:]
    var cacheOrder: [String] = []
    var gen = 0
    var everConnected = false
    var foreground = true
    var toastTask: Task<Void, Never>?
    let prefs = Prefs.shared
    public let notifier = Notifier()
    /// 内置浏览器（整个 App 一个，docs/browser.md）
    public let browser = BrowserController()
    /// 定位（docs/location.md）
    public let location = LocationController()
    public var onEventHook: ((String) -> Void)?
    /// 自测用：会话事件
    public var onSessionEventHook: ((String, [String: Any]) -> Void)?

    public init() {
        notifier.onOpen = { [weak self] sid in self?.openSession(sid) }
        browser.store = self
        location.store = self
    }

    // MARK: 启动与登录

    var started = false

    public func start() {
        guard !started else { return }
        started = true
        guard let c = Keychain.load() else {
            phase = .login
            return
        }
        creds = c
        do {
            let a = try API(server: c.server)
            a.setToken(c.token)
            api = a
        } catch {
            phase = .login
            return
        }
        Task { await resume(cold: true) }
    }

    /// 冷启动或回到前台：查 /api/me，按 docs/security.md 2.3 决定解锁 / 改密码 / 进主界面。
    func resume(cold: Bool) async {
        guard let api else { return }
        do {
            let me: Me = try await api.get("/api/me")
            self.me = me
            if me.mustChangePassword == true {
                phase = .changePassword
                return
            }
            if cold && me.security.twofaMode == "launch" {
                try? await api.send("POST", "/api/auth/lock")
                phase = .locked
                return
            }
            if me.locked {
                api.client.disconnectEvents()
                phase = .locked
                return
            }
            enterMain()
        } catch let e as APIError {
            switch e.code {
            case "unauthorized": signOutLocal(message: "登录已失效，请重新登录")
            case "password_change_required": phase = .changePassword
            case "locked": phase = .locked
            default:
                if phase != .main { phase = .offline(e.message) } else { showToast(e.message) }
            }
        } catch {
            phase = .offline(error.localizedDescription)
        }
    }

    public func retryLaunch() {
        phase = .launching
        Task { await resume(cold: true) }
    }

    /// 登录成功（拿到令牌）。
    func completeLogin(api: API, result: LoginResult, username: String, password: String) {
        guard let token = result.token else { return }
        api.setToken(token)
        self.api = api
        let c = Credentials(server: api.server, token: token, tokenId: nil, username: username)
        creds = c
        Keychain.save(c)
        prefs.remember(server: api.server)
        prefs.lastUsername = username
        if result.mustChangePassword == true {
            loginPassword = password
            phase = .changePassword
            return
        }
        Task { await resume(cold: false) }
    }

    func passwordChanged() {
        loginPassword = nil
        Task { await resume(cold: false) }
    }

    func unlocked() {
        Task { await resume(cold: false) }
    }

    func enterMain() {
        phase = .main
        if route == nil && !compact { route = .session(newKey()) }
        connect()
        browser.report()
        location.report()
        Task { await refreshAll() }
        Task { await ensureTokenId() }
        notifier.requestIfNeeded(enabled: prefs.systemNotify)
        #if os(macOS)
        Updater.start(self)
        #endif
    }

    func refreshAll() async {
        async let a: Void = loadSessions(reset: true)
        async let b: Void = loadWorkers()
        async let c: Void = loadModels()
        async let d: Void = loadUnread()
        async let e: Void = loadServerInfo()
        async let f: Void = loadAgents()
        _ = await (a, b, c, d, e, f)
    }

    /// 生物识别签名要用当前令牌 ID（GET /api/me 的 token_id，锁定时也能取）。
    func ensureTokenId() async {
        guard let api, var c = creds else { return }
        if me?.tokenId?.isEmpty ?? true, let m: Me = try? await api.get("/api/me") { me = m }
        guard let tid = me?.tokenId, !tid.isEmpty, c.tokenId != tid else { return }
        c.tokenId = tid
        creds = c
        Keychain.save(c)
    }

    func updateCreds(_ f: (inout Credentials) -> Void) {
        guard var c = creds else { return }
        f(&c)
        creds = c
        Keychain.save(c)
    }

    public func logout() {
        let a = api
        Task { try? await a?.send("POST", "/api/auth/logout") }
        signOutLocal(message: nil)
    }

    func signOutLocal(message: String?) {
        api?.client.disconnectEvents()
        gen += 1
        Keychain.save(nil)
        creds = nil
        me = nil
        sessions = []
        workers = []
        models = []
        unread = 0
        route = nil
        chatPath = []
        workersPath = []
        cache = [:]
        cacheOrder = []
        active = nil
        everConnected = false
        notifier.setBadge(0)
        phase = .login
        if let message { showToast(message) }
    }

    // MARK: 前后台（iOS：进后台断开事件流，回前台重连并按需解锁）

    public func enteredBackground() {
        foreground = false
        #if os(iOS)
        if phase == .main {
            gen += 1
            api?.client.disconnectEvents()
            conn = "disconnected"
        }
        #endif
    }

    public func enteredForeground() {
        let was = foreground
        foreground = true
        #if os(iOS)
        if !was && (phase == .main || phase == .locked) {
            Task { await resume(cold: false) }
        }
        #else
        _ = was
        #endif
    }

    // MARK: 事件流

    func connect() {
        guard let api else { return }
        gen += 1
        let l = Listener(store: self, gen: gen)
        api.client.connectEvents(listener: l)
        // 当前打开的会话重新订阅
        if let a = active, let sid = a.session?.id { api.client.subscribe(sessionId: sid) }
    }

    final class Listener: EventListener, @unchecked Sendable {
        weak var store: AppStore?
        let gen: Int
        init(store: AppStore, gen: Int) {
            self.store = store
            self.gen = gen
        }
        // 回调在内核线程上，按顺序投到主线程（流式文字不能乱序）
        func onEvent(json: String) {
            let g = gen
            DispatchQueue.main.async { [weak store] in
                MainActor.assumeIsolated { store?.onEvent(json, gen: g) }
            }
        }
        func onState(state: String) {
            let g = gen
            DispatchQueue.main.async { [weak store] in
                MainActor.assumeIsolated { store?.onState(state, gen: g) }
            }
        }
    }

    func onState(_ s: String, gen g: Int) {
        guard g == gen else { return }
        conn = s
        switch s {
        case "connected":
            if everConnected {
                // 断线重连：列表与打开的会话可能漏了事件
                Task { await loadSessions(reset: true) }
                Task { await loadWorkers() }
                active?.reload()
            } else if let a = active, a.session != nil, !a.loaded {
                a.reload()
            }
            everConnected = true
            browser.report()
            location.report()
            if let a = active, let sid = a.session?.id { api?.client.subscribe(sessionId: sid) }
        case "locked":
            if phase == .main { phase = .locked }
        case "unauthorized":
            signOutLocal(message: "登录已失效，请重新登录")
        default:
            break
        }
    }

    func onEvent(_ json: String, gen g: Int) {
        guard g == gen, let o = parseJSON(json) as? [String: Any], let type = o["type"] as? String else { return }
        onEventHook?(json)
        switch type {
        case "hello":
            unread = (o["unread"] as? Int) ?? unread
            notifier.setBadge(unread)
        case "event":
            guard let sid = o["session_id"] as? String, let ev = o["event"] as? [String: Any] else { return }
            if let m = cache[sid] { m.handle(event: ev) }
        case "session":
            guard let d = o["session"], let s = decode(Session.self, d) else { return }
            upsert(session: s)
        case "browser_call":
            browser.handleCall(o)
        case "browser_cancel":
            browser.handleCancel(o["call_id"] as? String)
        case "location_call":
            location.handleCall(o)
        case "location_cancel":
            location.handleCancel(o["call_id"] as? String)
        case "session_deleted":
            guard let sid = o["session_id"] as? String else { return }
            removeSession(sid)
        case "worker":
            guard let d = o["worker"], let w = decode(WorkerInfo.self, d) else { return }
            if let i = workers.firstIndex(where: { $0.id == w.id }) { workers[i] = w } else { workers.append(w) }
            for m in cache.values { m.workersChanged() }
        case "notification":
            guard let d = o["notification"], let n = decode(LimonNotification.self, d) else { return }
            NotificationCenter.default.post(name: .limonNotification, object: nil, userInfo: ["n": n])
            unread += 1
            notifier.setBadge(unread)
            let viewing = foreground && active?.session?.id != nil && active?.session?.id == n.sessionId
            if prefs.systemNotify && !viewing { notifier.post(n) }
        default:
            break
        }
    }

    func decode<T: Decodable>(_ t: T.Type, _ any: Any) -> T? {
        guard JSONSerialization.isValidJSONObject(any), let d = try? JSONSerialization.data(withJSONObject: any) else { return nil }
        return try? jsonDecoder.decode(T.self, from: d)
    }

    // MARK: 数据

    public func loadSessions(reset: Bool) async {
        guard let api, !sessionsLoading || reset else { return }
        sessionsLoading = true
        defer { sessionsLoading = false }
        var path = "/api/sessions?limit=50"
        if !reset, let last = sessions.filter({ !$0.pinned }).map(\.updatedAt).min() { path += "&before=\(last)" }
        do {
            let list: [Session] = try await api.get(path)
            if reset {
                sessions = list
            } else {
                for s in list where !sessions.contains(where: { $0.id == s.id }) { sessions.append(s) }
            }
            sessionsMore = list.filter { !$0.pinned }.count >= 50
            sortSessions()
        } catch {
            if reset { showToast((error as? APIError)?.message ?? "加载会话失败") }
        }
    }

    func sortSessions() {
        sessions.sort { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return a.updatedAt > b.updatedAt
        }
    }

    func upsert(session s: Session) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
        sortSessions()
        cache[s.id]?.sessionUpdated(s)
    }

    func removeSession(_ id: String) {
        sessions.removeAll { $0.id == id }
        if let m = cache[id] {
            let keys = cache.filter { $0.value === m }.map(\.key)
            for k in keys {
                cache[k] = nil
                cacheOrder.removeAll { $0 == k }
                if route == .session(k) { route = .session(newKey()) }
                chatPath.removeAll { $0 == .session(k) }
            }
            if active === m { active = nil }
        }
        if route == .session(id) { route = .session(newKey()) }
        chatPath.removeAll { $0 == .session(id) }
    }

    public func loadWorkers() async {
        guard let api else { return }
        if let list: [WorkerInfo] = try? await api.get("/api/workers") {
            workers = list.sorted { ($0.online ? 0 : 1, $0.name) < ($1.online ? 0 : 1, $1.name) }
            for m in cache.values { m.workersChanged() }
        }
    }

    public func loadModels() async {
        guard let api else { return }
        if let list: [ModelInfo] = try? await api.get("/api/models") { models = list }
    }

    public func loadAgents() async {
        guard let api else { return }
        if let list: [AgentDef] = try? await api.get("/api/agents") { agents = list }
    }

    public func agent(_ id: String?) -> AgentDef? {
        guard let id else { return nil }
        return agents.first { $0.id == id }
    }

    func loadUnread() async {
        guard let api else { return }
        if let l: NotificationList = try? await api.get("/api/notifications?limit=1") {
            unread = Int(l.unread)
            notifier.setBadge(unread)
        }
    }

    func loadServerInfo() async {
        guard let api else { return }
        if let i: ServerInfo = try? await api.get("/api/info") { serverVersion = i.version }
    }

    public func worker(_ id: String) -> WorkerInfo? { workers.first { $0.id == id } }

    public func model(_ ref: ModelRef?) -> ModelInfo? {
        guard let ref else { return nil }
        return models.first { $0.providerId == ref.providerId && $0.modelId == ref.modelId }
    }

    // MARK: 会话操作

    public func rename(_ s: Session, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let api else { return }
        Task {
            do {
                let n: Session = try await api.call("PATCH", "/api/sessions/\(s.id)", ["title": t])
                upsert(session: n)
            } catch { showToast(APIError.from(error).message) }
        }
    }

    public func togglePin(_ s: Session) {
        guard let api else { return }
        Task {
            do {
                let n: Session = try await api.call("PATCH", "/api/sessions/\(s.id)", ["pinned": !s.pinned])
                upsert(session: n)
            } catch { showToast(APIError.from(error).message) }
        }
    }

    public func delete(_ s: Session) {
        guard let api else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/sessions/\(s.id)")
                removeSession(s.id)
            } catch { showToast(APIError.from(error).message) }
        }
    }

    // MARK: 导航

    func newKey() -> String { "new:" + UUID().uuidString }

    /// 新会话；`workers` 给出时引用这些 worker（worker 详情的「用它开新会话」）。
    public func newSession(workers: [String]? = nil, agentId: String? = nil) {
        let key = newKey()
        let m = sessionModel(key)
        if let agentId { m.selectAgent(agent(agentId)) }
        if let workers { m.workers = workers }
        if compact {
            phoneTab = .chat
            chatPath = [.session(key)]
        } else {
            route = .session(key)
        }
    }

    public func openSession(_ id: String) {
        if compact {
            phoneTab = .chat
            if chatPath.last != .session(id) { chatPath = [.session(id)] }
        } else {
            route = .session(id)
        }
    }

    public func open(_ r: Route) {
        if compact {
            switch r {
            case .workers: phoneTab = .workers
            case .tasks: phoneTab = .tasks
            case .notifications: phoneTab = .notifications
            case .settings: phoneTab = .settings
            case let .session(id): openSession(id)
            }
        } else {
            route = r
        }
    }

    /// 会话页的模型（缓存几页，切换时网页不用重新加载）。
    public func sessionModel(_ key: String) -> SessionModel {
        if let m = cache[key] {
            touch(key)
            return m
        }
        let m: SessionModel
        if key.hasPrefix("new:") {
            m = SessionModel(store: self, key: key, session: nil)
        } else {
            m = SessionModel(store: self, key: key, session: sessions.first { $0.id == key })
            if m.session == nil { m.fetchSession(id: key) }
        }
        cache[key] = m
        touch(key)
        return m
    }

    func touch(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > 6 {
            let k = cacheOrder.removeFirst()
            if let m = cache[k], m !== active {
                cache[k] = nil
            } else {
                cacheOrder.append(k)
                break
            }
        }
    }

    /// 新会话创建后也能按真实 ID 找到同一个模型。页面仍用原来的 key，不重建视图（避免取消订阅与重新订阅的先后乱掉）。
    func created(_ m: SessionModel, old: String, id: String) {
        cache[id] = m
    }

    /// 侧边栏选中项：新会话页创建后对应真实会话。
    func sessionId(forKey k: String) -> String {
        cache[k]?.session?.id ?? k
    }

    // MARK: 提示

    public func showToast(_ s: String) {
        toast = s
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}

extension Notification.Name {
    static let limonNotification = Notification.Name("limon.notification")
}
