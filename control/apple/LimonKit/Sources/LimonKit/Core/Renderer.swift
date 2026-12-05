import Foundation
import SwiftUI
import WebKit

/// 对话区：WKWebView 加载打进 App 资源的 renderer.html，按 docs/renderer.md 的协议收发。
@MainActor
public final class RendererBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    public let webView: WKWebView
    var ready = false
    var queue: [String] = []
    var onMessage: (([String: Any]) -> Void)?
    var onReady: (() -> Void)?
    var pageURL: URL?
    var lastTheme = ""

    public override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let ucc = WKUserContentController()
        cfg.userContentController = ucc
        #if os(iOS)
        cfg.allowsInlineMediaPlayback = true
        cfg.dataDetectorTypes = []
        #endif
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(WeakHandler(self), name: "limon")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        // 拖进来的文件交给外层当附件，不让网页视图自己打开
        webView.unregisterDraggedTypes()
        // 自测时窗口可能被别的窗口挡住：关掉遮挡检测，否则网页的 requestAnimationFrame 会暂停、不渲染
        let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if Self.debug, webView.responds(to: sel) {
            webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
        #else
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        #endif
        if #available(iOS 16.4, macOS 13.3, *) {
            webView.isInspectable = ProcessInfo.processInfo.environment["LIMON_INSPECT"] == "1"
        }
        load()
    }

    static let debug = ProcessInfo.processInfo.environment["LIMON_SELFTEST"] == "1" || ProcessInfo.processInfo.environment["LIMON_INSPECT"] == "1"

    static var rendererURL: URL? {
        Bundle.main.url(forResource: "renderer", withExtension: "html")
    }

    func load() {
        ready = false
        guard let url = Self.rendererURL else {
            webView.loadHTMLString("<html><body style='font:14px -apple-system;color:#888;padding:24px'>缺少对话渲染器（renderer.html），请用 scripts/build-apple.sh 构建。</body></html>", baseURL: nil)
            return
        }
        pageURL = url
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    /// 调 `window.limon.<method>(args...)`，参数是已经序列化好的 JSON 文本。
    func call(_ method: String, _ args: String...) {
        let js = "window.limon&&window.limon.\(method)(\(args.joined(separator: ",")));void 0"
        if ready {
            webView.evaluateJavaScript(js) { _, e in
                if let e, Self.debug { print("[renderer] \(method) 出错：\(e)") }
            }
        } else {
            queue.append(js)
        }
    }

    func setTheme(dark: Bool, compact: Bool) {
        #if os(macOS)
        let platform = "macos"
        #else
        let platform = "ios"
        #endif
        let t = toJSON(["dark": dark, "platform": platform, "fontSize": LC.bodySize, "compact": compact] as [String: Any])
        let changed = t != lastTheme
        lastTheme = t
        // 还没就绪时不排队：就绪后先补发最新的主题
        if ready && changed { webView.evaluateJavaScript("window.limon&&window.limon.setTheme(\(t));void 0", completionHandler: nil) }
    }

    /// 自测：在网页里执行一段脚本，返回结果文字（出错时返回错误）。
    func eval(_ js: String) async -> String {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript(js) { r, e in
                if let e { return c.resume(returning: "错误：\(e)") }
                c.resume(returning: r.map { "\($0)" } ?? "")
            }
        }
    }

    func pageText() async -> String { await eval("document.body.innerText") }

    // MARK: 网页 → 宿主

    public func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let s = message.body as? String, let o = parseJSON(s) as? [String: Any], let type = o["type"] as? String else { return }
        if type == "ready" {
            ready = true
            if !lastTheme.isEmpty {
                webView.evaluateJavaScript("window.limon&&window.limon.setTheme(\(lastTheme));void 0", completionHandler: nil)
            }
            let q = queue
            queue = []
            for js in q {
                webView.evaluateJavaScript(js) { _, e in
                    if let e, Self.debug { print("[renderer] 排队的调用出错：\(e)") }
                }
            }
            onReady?()
            return
        }
        onMessage?(o)
    }

    // MARK: 导航只允许 renderer 自己

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" || scheme == "data" {
            return decisionHandler(.allow)
        }
        if scheme == "file", let p = pageURL, url.path == p.path {
            return decisionHandler(.allow)
        }
        if (scheme == "http" || scheme == "https"), action.navigationType == .linkActivated {
            Platform.open(url)
        }
        decisionHandler(.cancel)
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            Platform.open(url)
        }
        return nil
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()
    }
}

/// 避免 WKUserContentController 强引用宿主。
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}

#if os(macOS)
struct RendererView: NSViewRepresentable {
    let bridge: RendererBridge
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        attach(v)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { attach(v) }
    func attach(_ v: NSView) {
        let w = bridge.webView
        guard w.superview !== v else { return }
        w.removeFromSuperview()
        w.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(w)
        NSLayoutConstraint.activate([w.leadingAnchor.constraint(equalTo: v.leadingAnchor), w.trailingAnchor.constraint(equalTo: v.trailingAnchor), w.topAnchor.constraint(equalTo: v.topAnchor), w.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
    }
}
#else
struct RendererView: UIViewRepresentable {
    let bridge: RendererBridge
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        attach(v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { attach(v) }
    func attach(_ v: UIView) {
        let w = bridge.webView
        guard w.superview !== v else { return }
        w.removeFromSuperview()
        w.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(w)
        NSLayoutConstraint.activate([w.leadingAnchor.constraint(equalTo: v.leadingAnchor), w.trailingAnchor.constraint(equalTo: v.trailingAnchor), w.topAnchor.constraint(equalTo: v.topAnchor), w.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
    }
}
#endif
