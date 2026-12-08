import Foundation
import SwiftUI

/// 输入区里待发送的附件。
public struct PendingAttachment: Identifiable, Equatable {
    public enum State: Equatable { case uploading, done(AttachmentInfo), failed(String) }
    public let id = UUID()
    public var name: String
    public var mime: String
    public var size: Int
    public var preview: Data?
    public var state: State
    public var progress: Double = 0
    var isImage: Bool { mime.hasPrefix("image/") }
}

/// MCP 开关面板的一组。
public struct McpGroup: Identifiable {
    public var id: String
    public var title: String
    public var items: [SessionMcp]
}

/// 一个会话页的状态：消息交给渲染器，外围是原生的输入区与设置。
@MainActor
public final class SessionModel: ObservableObject {
    unowned let store: AppStore
    var key: String
    @Published public var session: Session?
    @Published public var text = ""
    @Published public var attachments: [PendingAttachment] = []
    @Published public var workers: [String] = []
    @Published public var model: ModelRef?
    @Published public var permission: Permission = .full
    @Published public var disabledMcp: [String] = []
    @Published public var busy = false
    @Published public var queued = 0
    @Published public var sending = false
    @Published public var mcpGroups: [McpGroup] = []
    @Published public var mcpLoading = false
    @Published public var isEmpty = true
    /// 新会话选的智能体（nil = 默认智能体 Limon）
    @Published public var agentId: String?
    @Published public var useMemory = true
    @Published public var contributeMemory = true
    /// 联网搜索：需要时上网搜索最新信息
    @Published public var webSearch = true
    /// 思考等级（空 = 模型默认）
    @Published public var reasoningEffort = ""
    /// 输入框上方的电脑文件引用
    @Published public var refs: [FileRef] = []
    /// 「同时存到」哪台电脑（nil = 不存）
    @Published public var deliverWorker: String?
    let bridge = RendererBridge()
    var all: [[String: Any]] = []
    var hasMore = false
    var loaded = false
    var loading = false
    var lastUser: (String, [String])?

    init(store: AppStore, key: String, session: Session?) {
        self.store = store
        self.key = key
        self.session = session
        let p = store.prefs
        if let s = session {
            apply(s)
        } else {
            model = p.lastModel
            workers = p.lastWorkers.filter { id in store.workers.isEmpty || store.workers.contains { $0.id == id } }
            permission = p.lastPermission
        }
        bridge.onMessage = { [weak self] o in self?.fromPage(o) }
        bridge.onReady = { [weak self] in self?.pageReady() }
        pushWorkers()
        if session == nil { bridge.call("clear") }
    }

    var isNew: Bool { session == nil }
    public var title: String {
        guard let s = session else { return "新会话" }
        return s.title.isEmpty ? "新会话" : s.title
    }

    func apply(_ s: Session) {
        workers = s.workers
        model = s.model
        permission = s.permission
        disabledMcp = s.disabledMcp
        busy = s.status == "running" || s.status == "waiting_confirm"
        agentId = s.agentId
        pushAssistant()
        useMemory = s.useMemory ?? true
        contributeMemory = s.contributeMemory ?? true
        webSearch = s.webSearch ?? true
        reasoningEffort = s.reasoningEffort ?? ""
    }

    /// 当前会话 / 新会话所属的智能体定义。
    public var agent: AgentDef? { agentId.flatMap { id in store.agents.first { $0.id == id } } }

    /// 默认智能体 Limon（没有 agent_id）。
    public var isDefaultAgent: Bool { (agentId ?? "").isEmpty }

    var lastAssistant = ""

    /// 告诉渲染器回复者是谁：默认智能体显示柠檬宝宝，自定义智能体显示名字首字与颜色（docs/renderer.md setAssistant）。
    /// 智能体定义还没取到时先不发，等列表到了（会话页监听 store.agents）再发；内容没变不重复发。
    func pushAssistant() {
        let payload: [String: Any]
        if isDefaultAgent {
            payload = ["name": "Limon"]
        } else if let a = agent {
            // 颜色没设也明确不用宝宝（mascot: false），免得自定义智能体被当成默认智能体
            payload = ["name": a.input.name.isEmpty ? "智能体" : a.input.name, "color": a.input.color, "mascot": false]
        } else {
            return
        }
        let json = toJSON(payload)
        guard json != lastAssistant else { return }
        lastAssistant = json
        bridge.call("setAssistant", json)
    }

    /// 智能体关闭了「操作电脑」时不显示 worker。
    public var computerAllowed: Bool { agent?.input.capabilities.computer ?? true }

    /// 新会话选智能体：套用它的默认值（没设的沿用上次）。
    public func selectAgent(_ a: AgentDef?) {
        guard session == nil else { return }
        agentId = a?.id
        pushAssistant()
        let p = store.prefs
        if let a {
            model = a.input.model ?? p.lastModel ?? model
            permission = a.input.permission ?? p.lastPermission
            workers = a.input.capabilities.computer ? (a.input.workers.isEmpty ? p.lastWorkers.filter { id in store.workers.contains { $0.id == id } } : a.input.workers) : []
            if !a.input.capabilities.memory {
                useMemory = false
                contributeMemory = false
            }
        } else {
            model = p.lastModel
            permission = p.lastPermission
            workers = p.lastWorkers.filter { id in store.workers.contains { $0.id == id } }
        }
        Task { await loadMcp() }
    }

    public var incognito: Bool {
        get { !useMemory && !contributeMemory }
        set {
            useMemory = !newValue
            contributeMemory = !newValue
        }
    }

    func fetchSession(id: String) {
        guard let api = store.api else { return }
        Task {
            if let s: Session = try? await api.get("/api/sessions/\(id)") {
                session = s
                apply(s)
                reload()
            }
        }
    }

    // MARK: 生命周期

    /// 会话页出现在屏幕上。
    /// 同一个模型可能同时挂在两个视图上（切换时新视图先出现、旧视图后消失），按计数决定何时取消订阅。
    var views = 0

    func activate() {
        views += 1
        store.active = self
        if let sid = session?.id {
            store.api?.client.subscribe(sessionId: sid)
            reload()
        }
    }

    func deactivate() {
        views = max(0, views - 1)
        guard views == 0 else { return }
        if store.active === self { store.active = nil }
        if let sid = session?.id { store.api?.client.unsubscribe(sessionId: sid) }
    }

    func pageReady() {
        pushWorkers()
        // 网页可能重新加载过（进程被系统回收），回复者要重新告诉它
        lastAssistant = ""
        pushAssistant()
        if session == nil {
            bridge.call("clear")
        } else if loaded {
            pushMessages()
        }
    }

    static let page = 200

    /// 重新取最近的消息（打开会话、重连后），更早的用 before_seq 往前翻。
    func reload() {
        guard let api = store.api, let sid = session?.id, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let s = try await api.raw("GET", "/api/sessions/\(sid)/messages?before_seq=\(Int64.max)&limit=\(Self.page)")
                all = (parseJSON(s) as? [[String: Any]]) ?? []
            } catch {
                store.showToast(APIError.from(error).message)
                return
            }
            hasMore = all.count >= Self.page
            loaded = true
            isEmpty = all.isEmpty
            scanLastUser()
            pushMessages()
            if let s: Session = try? await api.get("/api/sessions/\(sid)") {
                session = s
                apply(s)
                store.upsert(session: s)
            }
            bridge.call("setBusy", busy ? "true" : "false")
            bridge.call("setPendingConfirm", session?.pendingConfirm.map { encodeJSON($0) } ?? "null")
        }
    }

    func pushMessages() {
        bridge.call("setMessages", toJSON(all), hasMore ? "true" : "false")
        bridge.call("setBusy", busy ? "true" : "false")
    }

    var loadingMore = false

    func loadMore() {
        guard hasMore, !loadingMore, let api = store.api, let sid = session?.id else { return }
        let first = (all.first?["seq"] as? NSNumber)?.int64Value ?? Int64.max
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let s = try? await api.raw("GET", "/api/sessions/\(sid)/messages?before_seq=\(first)&limit=\(Self.page)") else { return }
            let chunk = (parseJSON(s) as? [[String: Any]]) ?? []
            hasMore = chunk.count >= Self.page
            all = chunk + all
            bridge.call("prependMessages", toJSON(chunk), hasMore ? "true" : "false")
        }
    }

    func pushWorkers() {
        var map: [String: String] = [:]
        for w in store.workers { map[w.id] = w.name }
        bridge.call("setWorkers", toJSON(map))
    }

    func workersChanged() {
        pushWorkers()
        objectWillChange.send()
    }

    func sessionUpdated(_ s: Session) {
        let wasBusy = busy
        session = s
        apply(s)
        if wasBusy != busy { bridge.call("setBusy", busy ? "true" : "false") }
    }

    func scanLastUser() {
        if let m = all.last(where: { ($0["role"] as? String) == "user" }) {
            let ids = ((m["attachments"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            lastUser = ((m["text"] as? String) ?? "", ids)
        }
    }

    // MARK: 事件

    func handle(event e: [String: Any]) {
        let kind = e["kind"] as? String ?? ""
        switch kind {
        case "message":
            guard let m = e["message"] as? [String: Any] else { return }
            upsertLocal(m)
            bridge.call("upsertMessage", toJSON(m))
            isEmpty = false
        case "run_started":
            busy = true
            if queued > 0 { queued -= 1 }
            bridge.call("event", toJSON(e))
        case "run_finished":
            busy = false
            bridge.call("event", toJSON(e))
            bridge.call("setBusy", "false")
        default:
            bridge.call("event", toJSON(e))
        }
        store.onSessionEventHook?(kind, e)
    }

    func upsertLocal(_ m: [String: Any]) {
        guard let id = m["id"] as? String else { return }
        if let i = all.lastIndex(where: { ($0["id"] as? String) == id }) {
            all[i] = m
        } else {
            all.append(m)
        }
        if (m["role"] as? String) == "user" {
            let ids = ((m["attachments"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            lastUser = ((m["text"] as? String) ?? "", ids)
        }
    }

    // MARK: 网页消息

    func fromPage(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "needImage":
            guard let id = o["id"] as? String else { return }
            let thumb = (o["thumb"] as? Bool) ?? false
            Task { await loadImage(id, thumb: thumb) }
        case "needMedia":
            guard let id = o["id"] as? String else { return }
            Task { await loadMedia(id) }
        case "saveImage":
            // 查看器里网页生成的图片（SVG、流程图转的 PNG），data 是 base64
            guard let b64 = o["data"] as? String, let d = Data(base64Encoded: b64) else { return }
            let name = (o["name"] as? String) ?? "图片.png"
            Task {
                if let t = await Platform.saveImage(data: d, name: name) { store.showToast(t) }
            }
        case "confirm":
            guard let id = o["id"] as? String, let sid = session?.id, let api = store.api else { return }
            let approve = (o["approve"] as? Bool) ?? false
            // 有选项的卡片（如网站授权）多带 choice；没有就不带（docs/api.md）
            var body: [String: Any] = ["confirm_id": id, "approve": approve]
            if let choice = o["choice"] as? String { body["choice"] = choice }
            Task {
                do { try await api.send("POST", "/api/sessions/\(sid)/confirm", body) } catch { store.showToast(APIError.from(error).message) }
            }
        case "secret":
            // 「填写登录信息」卡片：answer 原样作为请求体（含密码，只在内存里转发，不记日志不存盘；docs/worker-browser.md 3.4）
            guard let answer = o["answer"] as? [String: Any], let sid = session?.id, let api = store.api else { return }
            Task {
                do { try await api.send("POST", "/api/sessions/\(sid)/secret", answer) } catch { store.showToast(APIError.from(error).message) }
            }
        case "uiAnswer":
            // 交互组件作答（docs/ui-components.md）：value 原样转发；成功后服务器推来组件更新与用户消息，失败时让组件恢复可操作。
            // 会话正在运行时也照常提交，服务器会排队。
            guard let id = o["id"] as? String else { return }
            let value = o["value"] ?? NSNull()
            guard let sid = session?.id, let api = store.api else {
                bridge.call("uiAnswerFailed", toJSON(id), toJSON("会话还没有建立"))
                return
            }
            let path = "/api/sessions/\(sid)/ui/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)/answer"
            Task {
                do {
                    try await api.send("POST", path, ["value": value] as [String: Any])
                } catch {
                    bridge.call("uiAnswerFailed", toJSON(id), toJSON(APIError.from(error).message))
                }
            }
        case "retry":
            retry()
        case "loadMore":
            loadMore()
        case "copy":
            if let t = o["text"] as? String {
                Platform.copy(t)
                store.showToast("已复制")
            }
        case "openLink":
            if let s = o["url"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") { Platform.open(u) }
        case "download":
            guard let id = o["id"] as? String, let api = store.api else { return }
            let name = (o["name"] as? String) ?? "文件"
            Task {
                do {
                    let d = try await api.download("/api/attachments/\(id)")
                    Platform.save(data: d, name: name)
                } catch { store.showToast(APIError.from(error).message) }
            }
        default:
            break
        }
    }

    static var imageCache: [String: String] = [:]

    func loadImage(_ id: String, thumb: Bool) async {
        let k = id + (thumb ? "#t" : "")
        if let u = Self.imageCache[k] {
            bridge.call("setImage", toJSON(id), toJSON(u))
            return
        }
        guard let api = store.api else { return }
        guard let d = try? await api.download("/api/attachments/\(id)" + (thumb ? "?thumb=1" : "")) else { return }
        let url = "data:\(ImageUtil.mime(d) ?? "image/png");base64," + d.base64EncodedString()
        if Self.imageCache.count > 200 { Self.imageCache.removeAll() }
        Self.imageCache[k] = url
        bridge.call("setImage", toJSON(id), toJSON(url))
    }

    /// 查看器要播放的视频附件：整个下载后按 1 MB 原始数据一块依次送回（docs/renderer.md）。视频不缓存。
    func loadMedia(_ id: String) async {
        guard let api = store.api else {
            bridge.call("mediaFailed", toJSON(id), toJSON("未连接服务器"))
            return
        }
        let d: Data
        do { d = try await api.download("/api/attachments/\(id)") } catch {
            bridge.call("mediaFailed", toJSON(id), toJSON(APIError.from(error).message))
            return
        }
        if d.isEmpty {
            bridge.call("mediaChunk", toJSON(id), toJSON(""), "true")
            return
        }
        let size = 1 << 20
        var i = 0
        while i < d.count {
            let end = min(i + size, d.count)
            let b64 = d.subdata(in: i..<end).base64EncodedString()
            bridge.call("mediaChunk", toJSON(id), toJSON(b64), end == d.count ? "true" : "false")
            i = end
        }
    }

    // MARK: 发送

    public var canSend: Bool {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = attachments.allSatisfy { if case .done = $0.state { return true } else { return false } }
        let hasAtt = attachments.contains { if case .done = $0.state { return true } else { return false } }
        return (hasText || hasAtt || !refs.isEmpty) && ready && !sending
    }

    public func send() {
        guard canSend else { return }
        let t = text
        let ids = attachments.compactMap { a -> String? in if case let .done(i) = a.state { return i.id } else { return nil } }
        let r = refs
        let deliver = ids.isEmpty ? nil : deliverWorker.flatMap { w in workers.contains(w) ? w : nil }
        Task { await send(text: t, attachmentIds: ids, refs: r, deliver: deliver, clear: true) }
    }

    func retry() {
        guard let (t, ids) = lastUser else { return }
        Task { await send(text: t, attachmentIds: ids, clear: false) }
    }

    @discardableResult
    func send(text t: String, attachmentIds ids: [String], refs r: [FileRef] = [], deliver: String? = nil, clear: Bool) async -> Bool {
        guard let api = store.api else { return false }
        sending = true
        defer { sending = false }
        do {
            if session == nil {
                // 上次用的模型可能不在这台服务器 / 已被停用：换成第一个可用的
                let usable = model.flatMap { m in store.models.isEmpty || store.model(m) != nil ? m : nil }
                guard let model = usable ?? store.models.first(where: { !$0.isImage })?.ref ?? store.models.first?.ref else {
                    store.showToast("没有可用的模型，请联系管理员")
                    return false
                }
                self.model = model
                var body: [String: Any] = ["model": ["provider_id": model.providerId, "model_id": model.modelId], "permission": permission.rawValue, "workers": workers]
                if !disabledMcp.isEmpty { body["disabled_mcp"] = disabledMcp }
                if let a = agentId { body["agent_id"] = a }
                body["use_memory"] = useMemory
                body["contribute_memory"] = contributeMemory
                body["web_search"] = webSearch
                if !reasoningEffort.isEmpty, store.model(model)?.effortList.contains(reasoningEffort) == true { body["reasoning_effort"] = reasoningEffort }
                let s: Session = try await api.call("POST", "/api/sessions", body)
                let old = key
                session = s
                loaded = true
                all = []
                hasMore = false
                store.upsert(session: s)
                store.created(self, old: old, id: s.id)
                api.client.subscribe(sessionId: s.id)
            }
            guard let sid = session?.id else { return false }
            if clear {
                text = ""
                attachments = []
                refs = []
            }
            var mb: [String: Any] = ["text": t, "attachments": ids]
            if !r.isEmpty { mb["refs"] = r.map { ["worker_id": $0.workerId, "path": $0.path, "is_dir": $0.isDir] as [String: Any] } }
            if let deliver { mb["deliver_worker"] = deliver }
            let s = try await api.raw("POST", "/api/sessions/\(sid)/messages", json: toJSON(mb))
            if let m = parseJSON(s) as? [String: Any] {
                upsertLocal(m)
                bridge.call("upsertMessage", toJSON(m))
                isEmpty = false
                if (m["queued"] as? Bool) == true { queued += 1 } else if !busy {
                    busy = true
                    bridge.call("setBusy", "true")
                }
            }
            store.prefs.lastModel = model
            store.prefs.lastWorkers = workers
            store.prefs.lastPermission = permission
            return true
        } catch {
            if clear && text.isEmpty {
                text = t
                refs = r
            }
            store.showToast(APIError.from(error).message)
            return false
        }
    }

    public func stop() {
        guard let sid = session?.id, let api = store.api else { return }
        Task {
            do {
                try await api.send("POST", "/api/sessions/\(sid)/cancel")
                queued = 0
            } catch { store.showToast(APIError.from(error).message) }
        }
    }

    // MARK: 附件

    /// `raw`：原样上传（「上传文件」选的文件，不转格式、不缩小）。
    public func addFile(data: Data, name: String, mime: String, raw: Bool = false) {
        var data = data, name = name, mime = mime
        if !raw && (mime.hasPrefix("image/") || ImageUtil.mime(data) != nil) {
            guard let p = ImageUtil.prepare(data, name: name) else {
                store.showToast("图片太大或格式不支持")
                return
            }
            (data, name, mime) = p
        }
        let limitMb = Int(store.me?.maxUploadMb ?? 100)
        if data.count > limitMb << 20 {
            store.showToast("单个文件最大 \(limitMb) MB")
            return
        }
        let a = PendingAttachment(name: name, mime: mime, size: data.count, preview: mime.hasPrefix("image/") && data.count < 20 << 20 ? data : nil, state: .uploading)
        attachments.append(a)
        guard let api = store.api else { return }
        Task {
            let st: PendingAttachment.State
            do {
                let id = a.id
                st = .done(try await api.uploadAttachment(name: name, mime: mime, data: data) { p in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if let i = self.attachments.firstIndex(where: { $0.id == id }) { self.attachments[i].progress = p }
                        }
                    }
                })
            } catch {
                st = .failed(APIError.from(error).message)
            }
            if let i = attachments.firstIndex(where: { $0.id == a.id }) { attachments[i].state = st }
            if case let .failed(m) = st { store.showToast(m) }
        }
    }

    public func addFile(url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else {
            store.showToast("读不了这个文件")
            return
        }
        addFile(data: d, name: url.lastPathComponent, mime: ImageUtil.mime(forFile: url), raw: true)
    }

    public func removeAttachment(_ a: PendingAttachment) {
        attachments.removeAll { $0.id == a.id }
    }

    public func pasteImage() -> Bool {
        guard let d = Platform.pasteboardImage() else { return false }
        addFile(data: d, name: "粘贴的图片.png", mime: "image/png")
        return true
    }

    // MARK: 会话设置（已有会话立即保存）

    func patch(_ body: [String: Any]) {
        guard let sid = session?.id, let api = store.api else { return }
        Task {
            do {
                let s: Session = try await api.call("PATCH", "/api/sessions/\(sid)", body)
                store.upsert(session: s)
            } catch {
                store.showToast(APIError.from(error).message)
                if let s = session { apply(s) }
            }
        }
    }

    public func setWorkers(_ ids: [String]) {
        workers = ids
        patch(["workers": ids])
        if session == nil { store.prefs.lastWorkers = ids }
        Task { await loadMcp() }
    }

    public func toggleWorker(_ id: String) {
        if workers.contains(id) { setWorkers(workers.filter { $0 != id }) } else { setWorkers(workers + [id]) }
    }

    public func setModel(_ m: ModelRef) {
        model = m
        // 新模型没有当前这一档就回到模型默认（已有会话由服务器清，推送回来再刷新）
        if session == nil, store.model(m)?.effortList.contains(reasoningEffort) != true { reasoningEffort = "" }
        patch(["model": ["provider_id": m.providerId, "model_id": m.modelId]])
        store.prefs.lastModel = m
    }

    public func setPermission(_ p: Permission) {
        permission = p
        patch(["permission": p.rawValue])
        if session == nil { store.prefs.lastPermission = p }
    }

    public func setUseMemory(_ on: Bool) {
        useMemory = on
        patch(["use_memory": on])
    }

    public func setContributeMemory(_ on: Bool) {
        contributeMemory = on
        patch(["contribute_memory": on])
    }

    /// 当前模型可调的思考等级（空 = 不能调，不显示选项）。
    public var efforts: [String] { model.flatMap { store.model($0) }?.effortList ?? [] }

    public func setReasoningEffort(_ e: String) {
        reasoningEffort = e
        patch(["reasoning_effort": e])
    }

    public func setWebSearch(_ on: Bool) {
        webSearch = on
        patch(["web_search": on])
    }

    public func addRefs(_ r: [FileRef]) {
        for x in r where !refs.contains(x) { refs.append(x) }
        // 引用了哪台电脑的文件，那台电脑就加入会话引用（服务器也会自动加）
        for w in Set(r.map(\.workerId)) where !workers.contains(w) { setWorkers(workers + [w]) }
    }

    public func setMcp(_ id: String, on: Bool) {
        var d = Set(disabledMcp)
        if on { d.remove(id) } else { d.insert(id) }
        disabledMcp = Array(d)
        patch(["disabled_mcp": disabledMcp])
    }

    public var enabledMcpCount: Int {
        mcpGroups.flatMap(\.items).filter { $0.enabled && !disabledMcp.contains($0.id) }.count
    }

    /// MCP 面板：服务器的 + 引用的每台 worker 的。
    public func loadMcp() async {
        guard let api = store.api else { return }
        mcpLoading = true
        defer { mcpLoading = false }
        var items: [SessionMcp] = []
        if let sid = session?.id {
            if let l: [SessionMcp] = try? await api.get("/api/sessions/\(sid)/mcp") { items = l }
        } else {
            if let l: [McpServer] = try? await api.get("/api/mcp") {
                items += l.map { SessionMcp(id: $0.id, scope: $0.scope, workerId: nil, name: $0.name, enabled: $0.enabled, status: $0.status, enabledInSession: nil) }
            }
            for w in workers {
                if let l: [McpServer] = try? await api.get("/api/workers/\(w)/mcp") {
                    items += l.map { SessionMcp(id: $0.id, scope: "worker", workerId: w, name: $0.name, enabled: $0.enabled, status: $0.status, enabledInSession: nil) }
                }
            }
        }
        var groups: [McpGroup] = []
        let server = items.filter { $0.workerId == nil }
        if !server.isEmpty { groups.append(McpGroup(id: "server", title: "服务器", items: server)) }
        for w in workers {
            let l = items.filter { $0.workerId == w }
            groups.append(McpGroup(id: w, title: store.worker(w)?.name ?? "Worker", items: l))
        }
        mcpGroups = groups
    }
}
