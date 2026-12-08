import Foundation
import SwiftUI
import WebKit
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// 内置浏览器（docs/browser.md）：整个 App 一个实例、最多 8 个标签页，多个会话共用。
// 模型的每一步由事件流的 browser_call 送来，串行执行，结果 POST /api/browser/calls/{id}/result。
// 页面内操作一律调共享注入脚本 control/shared/browser/agent.js（LimonKit 资源 limon-agent.js 是指向它的符号链接）。

/// 只能恢复一次的等待（结果、超时、取消谁先到算谁）。
@MainActor
final class Once<T> {
    private var c: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { self.c = c }
    var done: Bool { c == nil }
    func resume(_ v: T) {
        guard let c else { return }
        self.c = nil
        c.resume(returning: v)
    }
}

/// 一个标签页。
@MainActor
public final class BrowserTab: NSObject, ObservableObject, Identifiable {
    public let id = UUID()
    public let webView: WKWebView
    @Published public var title = ""
    @Published public var url: URL?
    @Published public var loading = false
    @Published public var progress = 0.0
    @Published public var canBack = false
    @Published public var canForward = false
    /// 最近一次加载失败的原因（navigate 用）
    var lastError: String?
    var observers: [NSKeyValueObservation] = []

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
        func on<V>(_ kp: KeyPath<WKWebView, V>, _ f: @escaping @MainActor (BrowserTab, WKWebView) -> Void) -> NSKeyValueObservation {
            webView.observe(kp, options: [.initial, .new]) { [weak self] w, _ in
                let run = { MainActor.assumeIsolated { if let s = self { f(s, w) } } }
                if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
            }
        }
        observers = [
            on(\.title) { $0.title = $1.title ?? "" },
            on(\.url) { $0.url = $1.url },
            on(\.isLoading) { $0.loading = $1.isLoading },
            on(\.estimatedProgress) { $0.progress = $1.estimatedProgress },
            on(\.canGoBack) { $0.canBack = $1.canGoBack },
            on(\.canGoForward) { $0.canForward = $1.canGoForward },
        ]
    }

    public var displayTitle: String {
        if !title.isEmpty { return title }
        if let h = url?.host, !h.isEmpty { return h }
        return "新标签页"
    }

    var urlText: String {
        guard let u = url?.absoluteString, !u.isEmpty else { return "about:blank" }
        return u
    }
}

/// 模型的一步。
@MainActor
final class BrowserCallCtx {
    let id: String
    let sessionId: String
    let tool: String
    let args: [String: Any]
    let timeoutMs: Int
    var cancelled = false
    var cancelReason = "已停止"
    /// 「仅这次」允许的网站
    var once: Set<String> = []
    /// 执行过程中发生的事（被拦下的导航、取消的下载、新开的标签页）
    var notes: [String] = []
    var cancelHandlers: [() -> Void] = []

    init(id: String, sessionId: String, tool: String, args: [String: Any], timeoutMs: Int) {
        self.id = id
        self.sessionId = sessionId
        self.tool = tool
        self.args = args
        self.timeoutMs = timeoutMs
    }

    func onCancel(_ f: @escaping () -> Void) {
        if cancelled { f() } else { cancelHandlers.append(f) }
    }

    func cancel(_ reason: String = "已停止") {
        guard !cancelled else { return }
        cancelled = true
        cancelReason = reason
        let h = cancelHandlers
        cancelHandlers = []
        for f in h { f() }
    }

    func note(_ s: String) {
        if !notes.contains(s) { notes.append(s) }
    }

    func str(_ k: String) -> String? {
        if let s = args[k] as? String { return s }
        if let n = args[k] as? NSNumber { return n.stringValue }
        return nil
    }

    func num(_ k: String) -> Double? {
        if let n = args[k] as? NSNumber { return n.doubleValue }
        if let s = args[k] as? String { return Double(s) }
        return nil
    }

    func bool(_ k: String) -> Bool { (args[k] as? Bool) ?? ((args[k] as? NSNumber)?.boolValue ?? false) }
}

public enum BrowserAuthChoice { case once, session, always, deny }

/// 授权条：「Limon 想访问 example.com」。
@MainActor
public final class BrowserAuthRequest: Identifiable {
    public let id = UUID()
    public let site: String
    let sessionId: String
    var waiters: [Once<BrowserAuthChoice?>] = []
    init(site: String, sessionId: String) {
        self.site = site
        self.sessionId = sessionId
    }
}

/// 挂起的 JS 弹窗。
@MainActor
public final class BrowserPageDialog: Identifiable {
    public enum Kind { case alert, confirm, prompt }
    public let id = UUID()
    public let kind: Kind
    public let message: String
    public let defaultText: String
    weak var tab: BrowserTab?
    var complete: ((Bool, String?) -> Void)?
    var timer: Task<Void, Never>?

    init(kind: Kind, message: String, defaultText: String, tab: BrowserTab?, complete: @escaping (Bool, String?) -> Void) {
        self.kind = kind
        self.message = message
        self.defaultText = defaultText
        self.tab = tab
        self.complete = complete
    }

    public var kindName: String {
        switch kind {
        case .alert: return "提示"
        case .confirm: return "确认"
        case .prompt: return "输入"
        }
    }

    var describe: String {
        let m = message.count > 300 ? String(message.prefix(300)) + "…" : message
        return "页面有一个\(kindName)弹窗：「\(m)」，用 browser_dialog 处理"
    }
}

@MainActor
public final class BrowserController: NSObject, ObservableObject {
    public static let maxTabs = 8
    /// 内置浏览器独立数据存储的固定标识（macOS 14 / iOS 17 起）
    static let storeId = UUID(uuidString: "5B0E3C51-7A4D-4F8E-9C2B-1D6A8E4F7C30")!

    weak var store: AppStore?

    @Published public private(set) var tabs: [BrowserTab] = []
    @Published public private(set) var currentId: UUID?
    /// 桌面 / 平板：右侧面板是否打开
    @Published public var panelOpen = false
    /// 手机：全屏浏览器页是否显示
    @Published public var pageShown = false
    /// 「AI 正在操作：…」（nil = 没在操作）
    @Published public private(set) var aiText: String?
    @Published public private(set) var takeover = false
    @Published public private(set) var authRequests: [BrowserAuthRequest] = []
    @Published public private(set) var dialog: BrowserPageDialog?

    /// 设置：内置浏览器开关（存设备本地，默认打开）
    @Published public var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            ud.set(enabled, forKey: "browser.enabled")
            if !enabled {
                panelOpen = false
                pageShown = false
                for c in queue + [running].compactMap({ $0 }) { c.cancel("这台设备关掉了内置浏览器") }
            }
            report()
        }
    }

    /// 「一直允许」的网站
    @Published public private(set) var alwaysSites: [String]

    let ud = UserDefaults.standard
    /// 「本会话」允许的网站（按会话 ID，只在内存）
    var sessionSites: [String: Set<String>] = [:]
    /// 用户自己在地址栏打开过的网站（只在内存，任何会话都算已授权）
    var userSites: Set<String> = []

    var queue: [BrowserCallCtx] = []
    var running: BrowserCallCtx?
    var lastSessionId: String?
    var aiGen = 0
    var jsWaiters: [Once<[String: Any]>] = []
    /// 最近一次截图：图片像素 → 页面 CSS 像素
    var shotOrigin = CGPoint.zero
    var shotScale: CGFloat = 1
    var shotTab: UUID?
    var downloads: [ObjectIdentifier: URL] = [:]

    weak var host: BrowserHostContainer?
    #if os(iOS)
    var parking: UIView?
    #endif

    lazy var dataStore: WKWebsiteDataStore = {
        if #available(macOS 14.0, iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: Self.storeId)
        }
        // 老系统没有按标识区分的数据存储：用 App 的默认存储（对话区用的是非持久存储，两者不共用）
        return WKWebsiteDataStore.default()
    }()

    static let agentSource: String? = {
        let url = Bundle.module.url(forResource: "limon-agent", withExtension: "js") ?? Bundle.main.url(forResource: "limon-agent", withExtension: "js")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }()

    override init() {
        enabled = UserDefaults.standard.object(forKey: "browser.enabled") as? Bool ?? true
        alwaysSites = UserDefaults.standard.stringArray(forKey: "browser.alwaysSites") ?? []
        super.init()
    }

    public var current: BrowserTab? { tabs.first { $0.id == currentId } }

    // MARK: 设备上报

    /// PUT /api/me/browser：登录后、每次连上事件流、改开关时。
    func report() {
        guard let api = store?.api else { return }
        let on = enabled
        Task { try? await api.send("PUT", "/api/me/browser", ["enabled": on]) }
    }

    // MARK: 标签页

    func makeConfiguration() -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        let ucc = WKUserContentController()
        if let src = Self.agentSource {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        cfg.userContentController = ucc
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        #if os(iOS)
        cfg.allowsInlineMediaPlayback = true
        #endif
        return cfg
    }

    func makeTab(_ cfg: WKWebViewConfiguration? = nil) -> BrowserTab {
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: cfg ?? makeConfiguration())
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        w.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        if #available(iOS 16.4, macOS 13.3, *) {
            w.isInspectable = ProcessInfo.processInfo.environment["LIMON_INSPECT"] == "1"
        }
        return BrowserTab(webView: w)
    }

    @discardableResult
    func ensureTab() -> BrowserTab {
        if let c = current { return c }
        if let t = tabs.first {
            select(t)
            return t
        }
        let t = makeTab()
        tabs.append(t)
        select(t)
        t.webView.loadHTMLString("", baseURL: URL(string: "about:blank"))
        return t
    }

    @discardableResult
    public func newTab(url: URL? = nil) -> BrowserTab? {
        guard tabs.count < Self.maxTabs else {
            store?.showToast("最多 \(Self.maxTabs) 个标签页")
            return nil
        }
        let t = makeTab()
        tabs.append(t)
        select(t)
        if let url { t.webView.load(URLRequest(url: url)) } else { t.webView.loadHTMLString("", baseURL: URL(string: "about:blank")) }
        return t
    }

    public func select(_ t: BrowserTab) {
        currentId = t.id
        layoutHosts()
    }

    public func close(_ t: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        if dialog?.tab === t { resolveDialog(accept: false, text: nil) }
        t.webView.stopLoading()
        t.webView.removeFromSuperview()
        tabs.remove(at: i)
        if currentId == t.id {
            if tabs.isEmpty { currentId = nil } else { currentId = tabs[min(i, tabs.count - 1)].id }
        }
        if tabs.isEmpty { ensureTab() }
        layoutHosts()
    }

    func tab(of w: WKWebView) -> BrowserTab? { tabs.first { $0.webView === w } }

    // MARK: 显示位置

    func hostAppeared(_ h: BrowserHostContainer) {
        host = h
        if tabs.isEmpty {
            // 在视图布局过程中被调用：新建标签（会发布变化）放到下一轮
            DispatchQueue.main.async { [weak self] in
                self?.ensureTab()
                self?.layoutHosts()
            }
        } else {
            layoutHosts()
        }
    }

    func hostGone(_ h: BrowserHostContainer) {
        if host === h { host = nil }
        layoutHosts()
    }

    /// 当前标签放进可见的容器；其他标签（iOS 上也包括没有容器时的当前标签）放到窗口最底层的停放区，
    /// 保证在后台也能加载、执行脚本、截图。
    func layoutHosts() {
        for t in tabs {
            let w = t.webView
            if t.id == currentId, let h = host {
                if w.superview !== h { h.embed(w) }
            } else {
                park(w)
            }
        }
    }

    func park(_ w: WKWebView) {
        #if os(iOS)
        guard let p = parkingView() else {
            if w.superview != nil { w.removeFromSuperview() }
            return
        }
        if w.superview !== p {
            w.removeFromSuperview()
            w.translatesAutoresizingMaskIntoConstraints = true
            w.frame = p.bounds
            w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            p.addSubview(w)
        }
        #else
        if w.superview != nil { w.removeFromSuperview() }
        #endif
    }

    #if os(iOS)
    func parkingView() -> UIView? {
        if let p = parking, p.window != nil { return p }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let win = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first else { return nil }
        let p = parking ?? UIView()
        p.isUserInteractionEnabled = false
        p.frame = win.bounds
        p.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        win.insertSubview(p, at: 0)
        parking = p
        return p
    }
    #endif

    // MARK: 地址栏（用户自己输入）

    public func openUserInput(_ text: String) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        var u = s
        if !u.contains("://") && u != "about:blank" {
            let local = u.hasPrefix("localhost") || u.range(of: #"^\d{1,3}(\.\d{1,3}){3}"#, options: .regularExpression) != nil
            u = (local ? "http://" : "https://") + u
        }
        guard let url = URL(string: u), let scheme = url.scheme?.lowercased(), ["http", "https", "about"].contains(scheme), scheme == "about" || url.host != nil else {
            store?.showToast("内置浏览器只能打开 http / https 网址")
            return
        }
        if scheme != "about" { userSites.insert(Self.site(url)) }
        let t = ensureTab()
        t.webView.load(URLRequest(url: url))
    }

    // MARK: 授权

    static func site(_ url: URL) -> String {
        var h = (url.host ?? "").lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    func authorized(_ site: String, _ c: BrowserCallCtx?) -> Bool {
        if alwaysSites.contains(site) || userSites.contains(site) { return true }
        guard let c else { return false }
        return c.once.contains(site) || (sessionSites[c.sessionId]?.contains(site) ?? false)
    }

    func authPending(_ c: BrowserCallCtx) -> Bool {
        authRequests.contains { $0.sessionId == c.sessionId && $0.waiters.contains { !$0.done } }
    }

    /// 等用户点授权条（最多 5 分钟）。
    func requestAuth(_ site: String, _ c: BrowserCallCtx) async -> Bool {
        if authorized(site, c) { return true }
        revealUI()
        let choice: BrowserAuthChoice? = await wait(300, call: c, onTimeout: nil, onCancel: nil) { o in
            if let r = authRequests.first(where: { $0.site == site && $0.sessionId == c.sessionId }) {
                r.waiters.append(o)
            } else {
                let r = BrowserAuthRequest(site: site, sessionId: c.sessionId)
                r.waiters.append(o)
                authRequests.append(r)
            }
        }
        authRequests.removeAll { $0.waiters.allSatisfy(\.done) }
        switch choice {
        case .once?: c.once.insert(site)
        case .session?, .always?: break
        case .deny?, nil: return false
        }
        return true
    }

    public func answer(_ r: BrowserAuthRequest, _ choice: BrowserAuthChoice) {
        switch choice {
        case .session: sessionSites[r.sessionId, default: []].insert(r.site)
        case .always: addAlways(r.site)
        default: break
        }
        for w in r.waiters { w.resume(choice) }
        authRequests.removeAll { $0 === r }
    }

    func addAlways(_ site: String) {
        guard !alwaysSites.contains(site) else { return }
        alwaysSites.append(site)
        alwaysSites.sort()
        ud.set(alwaysSites, forKey: "browser.alwaysSites")
    }

    public func removeAlways(_ site: String) {
        alwaysSites.removeAll { $0 == site }
        ud.set(alwaysSites, forKey: "browser.alwaysSites")
    }

    // MARK: 清除数据

    public func clearData() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: types, modifiedSince: Date(timeIntervalSince1970: 0))
        #if os(macOS)
        // 老系统用的是默认存储，网址缓存也一起清
        URLCache.shared.removeAllCachedResponses()
        #endif
        for t in tabs where t.url != nil && t.urlText != "about:blank" { t.webView.reload() }
    }

    // MARK: 弹窗

    func showDialog(_ d: BrowserPageDialog) {
        if dialog != nil {
            // 已经有一个挂起：新的直接取消
            d.complete?(false, nil)
            return
        }
        dialog = d
        d.timer = Task { [weak self, weak d] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, let self, let d, self.dialog === d else { return }
            self.resolveDialog(accept: false, text: nil)
        }
        // 正在等页面脚本的调用不会再有结果（页面被弹窗挡住），先放行
        for w in jsWaiters { w.resume(["ok": true, "text": "", "dialog": true]) }
        jsWaiters.removeAll()
        revealUI()
    }

    @discardableResult
    public func resolveDialog(accept: Bool, text: String?) -> BrowserPageDialog? {
        guard let d = dialog else { return nil }
        dialog = nil
        d.timer?.cancel()
        let f = d.complete
        d.complete = nil
        f?(accept, text)
        return d
    }

    // MARK: 「AI 正在操作」条

    /// 收到浏览器操作时让用户看得到：桌面 / 平板打开右侧面板；手机在对话页显示提示条（由界面根据 aiText 显示）。
    func revealUI() {
        guard let store else { return }
        if !store.compact { panelOpen = true }
    }

    public func stopAI() {
        let sid = running?.sessionId ?? lastSessionId
        running?.cancel()
        for c in queue where c.sessionId == sid { c.cancel() }
        if let sid, let api = store?.api {
            Task { try? await api.send("POST", "/api/sessions/\(sid)/cancel") }
        }
    }

    public func setTakeover(_ on: Bool) {
        takeover = on
        if on {
            running?.cancel("用户正在接管浏览器，请等用户交还后再操作")
            for c in queue { c.cancel("用户正在接管浏览器，请等用户交还后再操作") }
        } else if running == nil {
            aiText = nil
        }
    }

    // MARK: 事件流

    func handleCall(_ o: [String: Any]) {
        guard let id = o["call_id"] as? String else { return }
        let c = BrowserCallCtx(
            id: id,
            sessionId: o["session_id"] as? String ?? "",
            tool: o["tool"] as? String ?? "",
            args: o["args"] as? [String: Any] ?? [:],
            timeoutMs: (o["timeout_ms"] as? NSNumber)?.intValue ?? 30000
        )
        if !enabled { return post(c, fail("这台设备关掉了内置浏览器")) }
        if takeover { return post(c, fail("用户正在接管浏览器，请等用户交还后再操作")) }
        if Self.agentSource == nil { return post(c, fail("这台设备的 Limon 缺少浏览器注入脚本，无法操作网页")) }
        queue.append(c)
        pump()
    }

    func handleCancel(_ id: String?) {
        guard let id else { return }
        if running?.id == id { running?.cancel() }
        queue.first { $0.id == id }?.cancel()
    }

    func pump() {
        guard running == nil else { return }
        while let c = queue.first, c.cancelled {
            queue.removeFirst()
            post(c, fail(c.cancelReason))
        }
        guard !queue.isEmpty else { return }
        let c = queue.removeFirst()
        running = c
        lastSessionId = c.sessionId
        aiGen += 1
        let summary = (c.args["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        aiText = (summary?.isEmpty == false ? summary : nil) ?? Self.toolTitle(c.tool)
        revealUI()
        // 总时限（含等授权）：到点按取消处理
        let watchdog = Task { [weak c] in
            try? await Task.sleep(nanoseconds: UInt64(max(c?.timeoutMs ?? 30000, 5000)) * 1_000_000)
            if !Task.isCancelled { c?.cancel("这一步超时了") }
        }
        Task {
            var r = await execute(c)
            watchdog.cancel()
            if c.cancelled { r = fail(c.cancelReason) }
            post(c, r)
            running = nil
            let g = aiGen
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if aiGen == g && running == nil && !takeover { aiText = nil }
            }
            pump()
        }
    }

    func post(_ c: BrowserCallCtx, _ r: [String: Any]) {
        guard let api = store?.api else { return }
        Task { try? await api.send("POST", "/api/browser/calls/\(q(c.id))/result", r) }
    }

    func fail(_ text: String) -> [String: Any] { ["ok": false, "text": text] }

    static func toolTitle(_ t: String) -> String {
        [
            "navigate": "打开网页", "tabs": "管理标签页", "snapshot": "查看网页", "find": "在网页里查找", "get_text": "读取网页文字",
            "screenshot": "网页截图", "click": "点击网页", "type": "在网页输入", "fill_form": "填写表单", "select": "网页下拉选择",
            "press_key": "网页按键", "scroll": "滚动网页", "hover": "鼠标悬停", "wait_for": "等待网页", "evaluate": "在网页执行脚本",
            "console": "读取网页控制台", "dialog": "处理网页弹窗",
        ][t] ?? "操作浏览器"
    }

    // MARK: 等待工具

    func wait<T>(_ timeout: Double?, call: BrowserCallCtx?, onTimeout: T, onCancel: T, _ register: (Once<T>) -> Void) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            let o = Once(c)
            register(o)
            if let timeout {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
                    o.resume(onTimeout)
                }
            }
            call?.onCancel { o.resume(onCancel) }
        }
    }

    func sleep(_ s: Double, _ c: BrowserCallCtx? = nil) async {
        let _: Bool = await wait(s, call: c, onTimeout: true, onCancel: false) { _ in }
    }

    /// 在页面里执行注入脚本的命令，返回解析后的 JSON。
    func js(_ tab: BrowserTab, _ cmd: String, _ args: [String: Any] = [:], timeout: Double = 20) async -> [String: Any] {
        if let d = dialog, d.tab === tab { return ["ok": false, "text": d.describe, "dialog": true] }
        let json = toJSON(["cmd": cmd, "args": args] as [String: Any])
        let r: [String: Any] = await wait(timeout, call: nil, onTimeout: ["ok": false, "text": "页面没有响应（\(Int(timeout)) 秒）", "timeout": true], onCancel: [:]) { o in
            jsWaiters.append(o)
            tab.webView.callAsyncJavaScript("return await window.__limonAgent.exec(j)", arguments: ["j": json], in: nil, in: .page) { res in
                switch res {
                case let .success(v):
                    if let s = v as? String, let d = parseJSON(s) as? [String: Any] {
                        o.resume(d)
                    } else {
                        o.resume(["ok": false, "text": "页面脚本没有返回结果"])
                    }
                case let .failure(e):
                    o.resume(["ok": false, "text": Self.jsError(e), "js_error": true])
                }
            }
        }
        jsWaiters.removeAll { $0.done }
        return r
    }

    static func jsError(_ e: Error) -> String {
        let s = "\(e)"
        if s.contains("__limonAgent") || s.contains("undefined is not an object") {
            return "当前页面还不能操作（空白页或还在加载），先用 browser_navigate 打开网页"
        }
        if s.contains("navigat") { return "页面在执行时跳转了，请重新 browser_snapshot" }
        return "页面脚本出错：\((e as NSError).localizedDescription)"
    }

    /// 等页面加载完（等授权的时间不算），最多 limit 秒。
    func waitIdle(_ tab: BrowserTab, _ c: BrowserCallCtx, limit: Double) async {
        var spent = 0.0
        while !c.cancelled {
            let pending = authPending(c)
            if !pending && !tab.webView.isLoading { return }
            if !pending {
                spent += 0.1
                if spent >= limit { return }
            }
            await sleep(0.1)
        }
    }

    /// 写操作 / 导航之后：等稳定、取快照，前面加跳转提示，后面加执行中发生的事。
    func afterAction(_ tab: BrowserTab, _ c: BrowserCallCtx, action: String, before: String?, loadLimit: Double = 15) async -> [String: Any] {
        await sleep(0.15, c)
        await waitIdle(tab, c, limit: loadLimit)
        if c.cancelled { return fail(c.cancelReason) }
        let t = current ?? tab
        var parts: [String] = []
        if let before, t.urlText != before { parts.append("页面已跳转到 \(t.urlText)") }
        if !action.isEmpty { parts.append(action) }
        if t.webView.isLoading { parts.append("（页面还在加载）") }
        if dialog == nil {
            _ = await js(t, "settle", ["max": 3000], timeout: 8)
            var snap = await js(t, "snapshot", ["max_chars": 8000], timeout: 15)
            if snap["js_error"] as? Bool == true {
                // 刚好赶上跳转：再等一下重试
                await sleep(0.6, c)
                await waitIdle(t, c, limit: 5)
                snap = await js(t, "snapshot", ["max_chars": 8000], timeout: 15)
            }
            if let s = snap["text"] as? String, !s.isEmpty, snap["dialog"] as? Bool != true { parts.append(s) }
        }
        return done(c, t, parts.joined(separator: "\n"))
    }

    /// 成功结果：附上执行中发生的事与挂起的弹窗。
    func done(_ c: BrowserCallCtx, _ tab: BrowserTab?, _ text: String, ok: Bool = true, image: Data? = nil) -> [String: Any] {
        var t = text
        if !c.notes.isEmpty { t += (t.isEmpty ? "" : "\n") + c.notes.joined(separator: "\n") }
        if let d = dialog { t += (t.isEmpty ? "" : "\n") + d.describe }
        var r: [String: Any] = ["ok": ok, "text": t]
        if let tab {
            r["url"] = tab.urlText
            r["title"] = tab.title
        }
        if let image {
            r["image"] = image.base64EncodedString()
            r["image_mime"] = "image/jpeg"
        }
        return r
    }

    // MARK: 执行一步

    func execute(_ c: BrowserCallCtx) async -> [String: Any] {
        if c.cancelled { return fail(c.cancelReason) }
        let tab = ensureTab()
        // 桌面上等面板把网页视图放进窗口（截图需要）
        if !(store?.compact ?? true) {
            for _ in 0..<15 where tab.webView.window == nil { await sleep(0.1) }
        } else {
            layoutHosts()
        }
        switch c.tool {
        case "navigate": return await navigate(c)
        case "tabs": return await tabsTool(c)
        case "snapshot":
            var a: [String: Any] = [:]
            if c.bool("full") { a["full"] = true }
            if let r = c.str("ref"), !r.isEmpty { a["ref"] = r }
            if let m = c.num("max_chars") { a["max_chars"] = m }
            return await plain(c, tab, "snapshot", a)
        case "find": return await plain(c, tab, "find", ["query": c.str("query") ?? ""])
        case "get_text":
            var a: [String: Any] = [:]
            if let r = c.str("ref"), !r.isEmpty { a["ref"] = r }
            if let s = c.num("start") { a["start"] = s }
            return await plain(c, tab, "text", a)
        case "console": return await plain(c, tab, "console", ["only_errors": c.bool("only_errors")])
        case "evaluate": return await plain(c, tab, "evaluate", ["script": c.str("script") ?? ""], timeout: 25)
        case "screenshot": return await screenshot(c, tab)
        case "click", "type", "fill_form", "select", "press_key", "hover", "scroll": return await write(c, tab)
        case "wait_for": return await waitFor(c, tab)
        case "dialog": return await dialogTool(c, tab)
        default: return fail("不支持的浏览器工具 \(c.tool)")
        }
    }

    func plain(_ c: BrowserCallCtx, _ tab: BrowserTab, _ cmd: String, _ a: [String: Any], timeout: Double = 20) async -> [String: Any] {
        let r = await js(tab, cmd, a, timeout: timeout)
        if r["dialog"] as? Bool == true { return done(c, tab, "") }
        let text = r["text"] as? String ?? ""
        return done(c, tab, text, ok: r["ok"] as? Bool ?? false)
    }

    func navigate(_ c: BrowserCallCtx) async -> [String: Any] {
        let u = (c.str("url") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var tab = ensureTab()
        switch u {
        case "back":
            guard tab.webView.canGoBack else { return done(c, tab, "没有可以后退的页面", ok: false) }
            tab.webView.goBack()
        case "forward":
            guard tab.webView.canGoForward else { return done(c, tab, "没有可以前进的页面", ok: false) }
            tab.webView.goForward()
        case "reload":
            tab.webView.reload()
        default:
            guard let url = URL(string: u), let scheme = url.scheme?.lowercased() else { return fail("网址不对：\(u)") }
            if scheme != "about" {
                guard scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return fail("只能打开 http:// 或 https:// 网址") }
                let site = Self.site(url)
                guard await requestAuth(site, c) else { return c.cancelled ? fail(c.cancelReason) : fail("用户没有允许访问 \(site)") }
                // 用户点了授权之后，这一步就当本步允许（重定向回同站不再问）
                c.once.insert(site)
            } else if u != "about:blank" {
                return fail("只能打开 http:// 或 https:// 网址")
            }
            if c.bool("new_tab") {
                guard tabs.count < Self.maxTabs else { return fail("标签页已经有 \(Self.maxTabs) 个，先用 browser_tabs 关掉一些") }
                let t = makeTab()
                tabs.append(t)
                select(t)
                tab = t
            }
            tab.lastError = nil
            tab.webView.load(URLRequest(url: url))
        }
        await sleep(0.15, c)
        await waitIdle(tab, c, limit: 30)
        if c.cancelled { return fail(c.cancelReason) }
        if let e = tab.lastError, !tab.webView.isLoading {
            return done(c, tab, "打开失败：\(e)", ok: false)
        }
        let slow = tab.webView.isLoading ? "页面 30 秒内没有加载完，下面是目前的样子" : ""
        return await afterAction(tab, c, action: slow, before: nil, loadLimit: 0)
    }

    func tabList() -> String {
        tabs.enumerated().map { i, t in
            "[\(i + 1)] \(t.displayTitle) — \(t.urlText)" + (t.id == currentId ? "（当前）" : "")
        }.joined(separator: "\n")
    }

    func tabsTool(_ c: BrowserCallCtx) async -> [String: Any] {
        let action = c.str("action") ?? "list"
        let n = c.num("tab").map { Int($0) }
        switch action {
        case "list":
            return done(c, current, tabList())
        case "new":
            guard tabs.count < Self.maxTabs else { return fail("标签页已经有 \(Self.maxTabs) 个，先关掉一些") }
            if let u = c.str("url")?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty {
                guard let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return fail("只能打开 http:// 或 https:// 网址") }
                let site = Self.site(url)
                guard await requestAuth(site, c) else { return c.cancelled ? fail(c.cancelReason) : fail("用户没有允许访问 \(site)") }
                c.once.insert(site)
                guard let t = newTab(url: url) else { return fail("标签页已经满了") }
                await sleep(0.15, c)
                await waitIdle(t, c, limit: 30)
                if c.cancelled { return fail(c.cancelReason) }
            } else {
                guard newTab() != nil else { return fail("标签页已经满了") }
            }
            return done(c, current, "已新建标签页\n" + tabList())
        case "select":
            guard let n, n >= 1, n <= tabs.count else { return fail("没有编号为 \(n.map(String.init) ?? "?") 的标签页\n" + tabList()) }
            let t = tabs[n - 1]
            select(t)
            let snap = await js(t, "snapshot", ["max_chars": 8000], timeout: 15)
            return done(c, t, "已切换到标签页 [\(n)]\n" + tabList() + "\n" + (snap["text"] as? String ?? ""))
        case "close":
            let idx = n ?? (tabs.firstIndex { $0.id == currentId }.map { $0 + 1 } ?? 0)
            guard idx >= 1, idx <= tabs.count else { return fail("没有编号为 \(idx) 的标签页\n" + tabList()) }
            close(tabs[idx - 1])
            return done(c, current, "已关闭标签页 [\(idx)]\n" + tabList())
        default:
            return fail("action 只能是 list、new、select、close")
        }
    }

    func write(_ c: BrowserCallCtx, _ tab: BrowserTab) async -> [String: Any] {
        let cmd = ["fill_form": "fill", "press_key": "press"][c.tool] ?? c.tool
        var a = c.args
        a["summary"] = nil
        a["confirmed"] = nil
        if (c.tool == "click" || c.tool == "hover"), (a["ref"] as? String ?? "").isEmpty, let x = c.num("x"), let y = c.num("y") {
            // 截图像素 → 页面 CSS 像素
            let k = shotTab == tab.id ? shotScale : 1
            let o = shotTab == tab.id ? shotOrigin : .zero
            a["x"] = Double(o.x) + x * Double(k)
            a["y"] = Double(o.y) + y * Double(k)
            a["ref"] = nil
        }
        let before = tab.urlText
        let r = await js(tab, cmd, a, timeout: 20)
        if c.cancelled { return fail(c.cancelReason) }
        if r["dialog"] as? Bool == true {
            return done(c, tab, "已执行「\(Self.toolTitle(c.tool))」，页面随即弹出了弹窗")
        }
        guard r["ok"] as? Bool == true else {
            if r["timeout"] as? Bool == true, before != tab.urlText || tab.webView.isLoading {
                return await afterAction(tab, c, action: "已执行「\(Self.toolTitle(c.tool))」", before: before)
            }
            return done(c, tab, r["text"] as? String ?? "操作失败", ok: false)
        }
        return await afterAction(tab, c, action: r["text"] as? String ?? "", before: before)
    }

    func waitFor(_ c: BrowserCallCtx, _ tab: BrowserTab) async -> [String: Any] {
        let text = c.str("text").flatMap { $0.isEmpty ? nil : $0 }
        let gone = c.str("text_gone").flatMap { $0.isEmpty ? nil : $0 }
        let secs = min(max(c.num("seconds") ?? (text == nil && gone == nil ? 1 : 10), 0), 30)
        if text == nil && gone == nil {
            await sleep(secs, c)
            if c.cancelled { return fail(c.cancelReason) }
            return done(c, current, "已等待 \(Self.secText(secs)) 秒")
        }
        var a: [String: Any] = [:]
        if let text { a["text"] = text }
        if let gone { a["text_gone"] = gone }
        let start = Date()
        while !c.cancelled {
            let t = current ?? tab
            let r = await js(t, "has_text", a, timeout: 5)
            if r["dialog"] as? Bool == true { return done(c, t, "") }
            let found = text != nil && r["found"] as? Bool == true
            let isGone = gone != nil && r["gone"] as? Bool == true
            if found { return done(c, t, "页面上出现了「\(text!)」") }
            if isGone { return done(c, t, "「\(gone!)」已经从页面上消失") }
            if Date().timeIntervalSince(start) >= secs { break }
            await sleep(0.3, c)
        }
        if c.cancelled { return fail(c.cancelReason) }
        let what = text.map { "页面上还没有出现「\($0)」" } ?? "「\(gone!)」还在页面上"
        return done(c, current, "等了 \(Self.secText(secs)) 秒，\(what)", ok: false)
    }

    func dialogTool(_ c: BrowserCallCtx, _ tab: BrowserTab) async -> [String: Any] {
        guard dialog != nil else { return done(c, tab, "现在没有挂起的弹窗", ok: false) }
        let accept = c.bool("accept")
        let text = c.str("prompt_text")
        guard let d = resolveDialog(accept: accept, text: text) else { return fail("现在没有挂起的弹窗") }
        let t = d.tab ?? tab
        let act = d.kind == .alert ? "已关闭提示弹窗「\(d.message.prefix(100))」" : (accept ? "已在\(d.kindName)弹窗「\(d.message.prefix(100))」点确定" : "已在\(d.kindName)弹窗「\(d.message.prefix(100))」点取消")
        return await afterAction(t, c, action: act, before: t.urlText)
    }

    // MARK: 截图

    func screenshot(_ c: BrowserCallCtx, _ tab: BrowserTab) async -> [String: Any] {
        var crop: CGRect?
        if let ref = c.str("ref"), !ref.isEmpty {
            let r = await js(tab, "rect", ["ref": ref])
            if r["dialog"] as? Bool == true { return done(c, tab, "") }
            guard r["ok"] as? Bool == true, let o = r["rect"] as? [String: Any] else { return done(c, tab, r["text"] as? String ?? "取不到元素位置", ok: false) }
            func n(_ k: String) -> CGFloat { CGFloat((o[k] as? NSNumber)?.doubleValue ?? 0) }
            crop = CGRect(x: n("left"), y: n("top"), width: n("width"), height: n("height"))
            await sleep(0.15, c)
        }
        let w = tab.webView
        guard w.window != nil else { return done(c, tab, "浏览器现在不在屏幕上，截不了图（请打开 Limon 的浏览器面板）", ok: false) }
        let viewW = w.bounds.width
        guard viewW > 0, w.bounds.height > 0 else { return done(c, tab, "浏览器区域太小，截不了图", ok: false) }
        let cfg = WKSnapshotConfiguration()
        cfg.afterScreenUpdates = true
        let cg: CGImage? = await wait(10, call: c, onTimeout: nil, onCancel: nil) { o in
            w.takeSnapshot(with: cfg) { img, _ in
                #if os(macOS)
                o.resume(img?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #else
                o.resume(img?.cgImage)
                #endif
            }
        }
        if c.cancelled { return fail(c.cancelReason) }
        guard var img = cg else { return done(c, tab, "截图失败", ok: false) }
        let s = CGFloat(img.width) / viewW // 图片像素 / CSS 像素
        var origin = CGPoint.zero
        if let crop {
            let px = CGRect(x: crop.minX * s, y: crop.minY * s, width: crop.width * s, height: crop.height * s).integral
                .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
            guard px.width >= 1, px.height >= 1, let part = img.cropping(to: px) else { return done(c, tab, "元素不在可见区域里，先 browser_scroll 滚到它", ok: false) }
            img = part
            origin = CGPoint(x: px.minX / s, y: px.minY / s)
        }
        guard let (data, ow, oh) = Self.jpeg(img, maxSide: 1280) else { return done(c, tab, "截图编码失败", ok: false) }
        shotTab = tab.id
        shotOrigin = origin
        shotScale = CGFloat(img.width) / s / CGFloat(ow)
        let what = crop == nil ? "可见区域" : "元素 \(c.str("ref") ?? "")"
        return done(c, tab, "截图（\(what)）：\(ow)×\(oh) 像素。browser_click / browser_hover 的 x、y 坐标按这张图的像素", image: data)
    }

    /// 缩到长边 ≤ maxSide 并编码为 JPEG。
    static func jpeg(_ img: CGImage, maxSide: CGFloat) -> (Data, Int, Int)? {
        let long = CGFloat(max(img.width, img.height))
        let k = min(1, maxSide / long)
        let ow = max(1, Int((CGFloat(img.width) * k).rounded()))
        let oh = max(1, Int((CGFloat(img.height) * k).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ow, height: oh))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: ow, height: oh))
        guard let scaled = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (data as Data, ow, oh)
    }

    static func secText(_ s: Double) -> String {
        s == s.rounded() ? String(Int(s)) : String(format: "%.1f", s)
    }

    /// AI 正在操作且没被接管。
    var aiDriving: BrowserCallCtx? { takeover ? nil : running }
}

// MARK: - 导航、新窗口、弹窗、下载

extension BrowserController: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let scheme = (url.scheme ?? "").lowercased()
        let main = action.targetFrame?.isMainFrame ?? true
        if ["about", "blob", "data"].contains(scheme) { return decisionHandler(.allow) }
        guard scheme == "http" || scheme == "https" else {
            if main {
                if let c = aiDriving { c.note("页面想打开 \(scheme): 链接，内置浏览器只允许 http / https，已拦下") } else { store?.showToast("内置浏览器只能打开 http / https 网址") }
            }
            return decisionHandler(.cancel)
        }
        if action.shouldPerformDownload {
            if let c = aiDriving {
                c.note("页面触发了文件下载（\(url.lastPathComponent)），模型不能下载文件，已取消；需要的话请用户自己在浏览器里下载")
                return decisionHandler(.cancel)
            }
            return decisionHandler(.download)
        }
        guard main, let c = aiDriving else { return decisionHandler(.allow) }
        let site = Self.site(url)
        if let cur = webView.url, ["http", "https"].contains(cur.scheme?.lowercased() ?? ""), Self.site(cur) == site { return decisionHandler(.allow) }
        if authorized(site, c) { return decisionHandler(.allow) }
        Task {
            let ok = await requestAuth(site, c)
            if !ok { c.note("用户没有允许访问 \(site)，已停在原页面") }
            decisionHandler(ok ? .allow : .cancel)
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disp = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        if response.canShowMIMEType && !disp.hasPrefix("attachment") { return decisionHandler(.allow) }
        guard response.isForMainFrame else { return decisionHandler(.cancel) }
        if let c = aiDriving {
            let name = response.response.suggestedFilename ?? "文件"
            c.note("页面触发了文件下载（\(name)），模型不能下载文件，已取消；需要的话请用户自己在浏览器里下载")
            return decisionHandler(.cancel)
        }
        decisionHandler(.download)
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("limon-browser-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = suggestedFilename.isEmpty ? "下载" : suggestedFilename
        let dest = dir.appendingPathComponent(name)
        downloads[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        #if os(macOS)
        let fm = FileManager.default
        guard let dl = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        var target = dl.appendingPathComponent(url.lastPathComponent)
        let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
        var i = 2
        while fm.fileExists(atPath: target.path) {
            target = dl.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            i += 1
        }
        do {
            try fm.moveItem(at: url, to: target)
            store?.showToast("已下载到「下载」文件夹：\(target.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch {
            store?.showToast("下载保存失败：\(error.localizedDescription)")
        }
        #else
        Platform.share([url])
        #endif
    }

    public func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
        store?.showToast("下载失败：\(error.localizedDescription)")
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        tab(of: webView)?.lastError = nil
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(webView, error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(webView, error)
    }

    func noteFailure(_ webView: WKWebView, _ error: Error) {
        let e = error as NSError
        // 取消（-999）与被策略拦下（WebKit 102）不算失败
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        tab(of: webView)?.lastError = e.localizedDescription
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased() ?? "about"
        guard ["http", "https", "about", "blob"].contains(scheme) else { return nil }
        guard tabs.count < Self.maxTabs else {
            // 标签页满了：在当前标签打开
            if let url, scheme == "http" || scheme == "https" { webView.load(URLRequest(url: url)) }
            aiDriving?.note("标签页已满（\(Self.maxTabs) 个），新窗口在当前标签页打开")
            return nil
        }
        let t = makeTab(configuration)
        tabs.append(t)
        select(t)
        if let c = aiDriving { c.note("页面在新标签页打开了 \(url?.absoluteString ?? "")（现在是当前标签页）") }
        return t.webView
    }

    public func webViewDidClose(_ webView: WKWebView) {
        if let t = tab(of: webView) { close(t) }
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        showDialog(BrowserPageDialog(kind: .alert, message: message, defaultText: "", tab: tab(of: webView)) { _, _ in completionHandler() })
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        showDialog(BrowserPageDialog(kind: .confirm, message: message, defaultText: "", tab: tab(of: webView)) { ok, _ in completionHandler(ok) })
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        showDialog(BrowserPageDialog(kind: .prompt, message: prompt, defaultText: defaultText ?? "", tab: tab(of: webView)) { ok, text in completionHandler(ok ? (text ?? defaultText ?? "") : nil) })
    }

    #if os(macOS)
    /// 文件选择只允许用户自己操作。
    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        if let c = aiDriving {
            c.note("页面要选择文件：模型不能上传文件，请用户自己在浏览器里选择")
            return completionHandler(nil)
        }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        p.begin { r in
            MainActor.assumeIsolated { completionHandler(r == .OK ? p.urls : nil) }
        }
    }
    #endif
}

// MARK: - 网页视图容器

#if os(macOS)
final class BrowserHostContainer: NSView {
    weak var controller: BrowserController?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil { controller?.hostAppeared(self) } else { controller?.hostGone(self) }
        }
    }
    func embed(_ w: WKWebView) {
        w.removeFromSuperview()
        w.translatesAutoresizingMaskIntoConstraints = false
        addSubview(w)
        NSLayoutConstraint.activate([w.leadingAnchor.constraint(equalTo: leadingAnchor), w.trailingAnchor.constraint(equalTo: trailingAnchor), w.topAnchor.constraint(equalTo: topAnchor), w.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
}

struct BrowserHost: NSViewRepresentable {
    let controller: BrowserController
    func makeNSView(context: Context) -> BrowserHostContainer {
        let v = BrowserHostContainer()
        v.controller = controller
        return v
    }
    func updateNSView(_ v: BrowserHostContainer, context: Context) {}
}
#else
final class BrowserHostContainer: UIView {
    weak var controller: BrowserController?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil { controller?.hostAppeared(self) } else { controller?.hostGone(self) }
        }
    }
    func embed(_ w: WKWebView) {
        w.removeFromSuperview()
        w.translatesAutoresizingMaskIntoConstraints = false
        w.autoresizingMask = []
        addSubview(w)
        NSLayoutConstraint.activate([w.leadingAnchor.constraint(equalTo: leadingAnchor), w.trailingAnchor.constraint(equalTo: trailingAnchor), w.topAnchor.constraint(equalTo: topAnchor), w.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
}

struct BrowserHost: UIViewRepresentable {
    let controller: BrowserController
    func makeUIView(context: Context) -> BrowserHostContainer {
        let v = BrowserHostContainer()
        v.controller = controller
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: BrowserHostContainer, context: Context) {}
}
#endif
