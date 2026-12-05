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
    let bridge = RendererBridge()
    var all: [[String: Any]] = []
    var shown = 0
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
        if session == nil {
            bridge.call("clear")
        } else if loaded {
            pushMessages()
        }
    }

    /// 重新取全部消息（打开会话、重连后）。服务器只能按 seq 往后翻，所以一次取完，先显示最近 200 条。
    func reload() {
        guard let api = store.api, let sid = session?.id, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            var out: [[String: Any]] = []
            var after: Int64 = 0
            do {
                while true {
                    let s = try await api.raw("GET", "/api/sessions/\(sid)/messages?after_seq=\(after)&limit=1000")
                    let page = (parseJSON(s) as? [[String: Any]]) ?? []
                    out += page
                    if page.count < 1000 { break }
                    after = (page.last?["seq"] as? NSNumber)?.int64Value ?? after
                }
            } catch {
                store.showToast(APIError.from(error).message)
                return
            }
            all = out
            shown = min(200, all.count)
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
        let visible = Array(all.suffix(shown))
        bridge.call("setMessages", toJSON(visible), shown < all.count ? "true" : "false")
        bridge.call("setBusy", busy ? "true" : "false")
    }

    func loadMore() {
        guard shown < all.count else { return }
        let n = min(200, all.count - shown)
        let start = all.count - shown - n
        let chunk = Array(all[start..<(start + n)])
        shown += n
        bridge.call("prependMessages", toJSON(chunk), shown < all.count ? "true" : "false")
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
            shown += 1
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
        case "openImage":
            if let id = o["id"] as? String { store.imageViewer = ImageRef(id: id, name: (o["name"] as? String) ?? "") }
        case "confirm":
            guard let id = o["id"] as? String, let sid = session?.id, let api = store.api else { return }
            let approve = (o["approve"] as? Bool) ?? false
            Task {
                do { try await api.send("POST", "/api/sessions/\(sid)/confirm", ["confirm_id": id, "approve": approve]) } catch { store.showToast(APIError.from(error).message) }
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

    // MARK: 发送

    public var canSend: Bool {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = attachments.allSatisfy { if case .done = $0.state { return true } else { return false } }
        let hasAtt = attachments.contains { if case .done = $0.state { return true } else { return false } }
        return (hasText || hasAtt) && ready && !sending
    }

    public func send() {
        guard canSend else { return }
        let t = text
        let ids = attachments.compactMap { a -> String? in if case let .done(i) = a.state { return i.id } else { return nil } }
        Task { await send(text: t, attachmentIds: ids, clear: true) }
    }

    func retry() {
        guard let (t, ids) = lastUser else { return }
        Task { await send(text: t, attachmentIds: ids, clear: false) }
    }

    @discardableResult
    func send(text t: String, attachmentIds ids: [String], clear: Bool) async -> Bool {
        guard let api = store.api else { return false }
        sending = true
        defer { sending = false }
        do {
            if session == nil {
                guard let model = model ?? store.models.first(where: { !$0.isImage })?.ref ?? store.models.first?.ref else {
                    store.showToast("没有可用的模型，请联系管理员")
                    return false
                }
                self.model = model
                var body: [String: Any] = ["model": ["provider_id": model.providerId, "model_id": model.modelId], "permission": permission.rawValue, "workers": workers]
                if !disabledMcp.isEmpty { body["disabled_mcp"] = disabledMcp }
                let s: Session = try await api.call("POST", "/api/sessions", body)
                let old = key
                session = s
                loaded = true
                all = []
                shown = 0
                store.upsert(session: s)
                store.created(self, old: old, id: s.id)
                api.client.subscribe(sessionId: s.id)
            }
            guard let sid = session?.id else { return false }
            if clear {
                text = ""
                attachments = []
            }
            let s = try await api.raw("POST", "/api/sessions/\(sid)/messages", json: toJSON(["text": t, "attachments": ids] as [String: Any]))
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

    public func addFile(data: Data, name: String, mime: String) {
        var data = data, name = name, mime = mime
        if mime.hasPrefix("image/") || ImageUtil.mime(data) != nil {
            guard let p = ImageUtil.prepare(data, name: name) else {
                store.showToast("图片太大或格式不支持")
                return
            }
            (data, name, mime) = p
        } else if data.count > 10 << 20 {
            store.showToast("文件超过 10 MB")
            return
        }
        let a = PendingAttachment(name: name, mime: mime, size: data.count, preview: mime.hasPrefix("image/") ? data : nil, state: .uploading)
        attachments.append(a)
        guard let api = store.api else { return }
        Task {
            let st: PendingAttachment.State
            do {
                st = .done(try await api.upload(name: name, mime: mime, data: data))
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
        addFile(data: d, name: url.lastPathComponent, mime: ImageUtil.mime(forFile: url))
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
        patch(["model": ["provider_id": m.providerId, "model_id": m.modelId]])
        store.prefs.lastModel = m
    }

    public func setPermission(_ p: Permission) {
        permission = p
        patch(["permission": p.rawValue])
        if session == nil { store.prefs.lastPermission = p }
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
