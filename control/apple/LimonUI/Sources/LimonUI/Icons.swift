import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 线条图标（Lucide 形状，24×24，描边）。与 control/shared/renderer/src/icons.ts 同一套画法，
/// 这里用一个小的 SVG 解析器把元素转成 SwiftUI Path。
public enum IconName: String, CaseIterable, Sendable {
    case messageSquare, squarePen, laptop, monitor, terminalSquare, server, clock, bell, settings, plus, arrowUp, square
    case paperclip, x, check, checkCheck, pin, pinOff, pencil, trash, chevronRight, chevronDown, chevronLeft, more
    case sliders, panelLeft, puzzle, shield, shieldCheck, eye, zap, image, camera, file, folder, refresh, logOut
    case lock, scanFace, fingerprint, key, user, smartphone, info, sun, mail, alertCircle, alert, play, skip
    case arrowDown, copy, download, sparkle, loader, globe, link, history, scan, terminal, atSign, clipboard, power, list, keyboard

    var svg: String {
        switch self {
        case .messageSquare: return #"<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>"#
        case .squarePen: return #"<path d="M12 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/><path d="M18.375 2.625a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-.853.505l-2.873.84a.5.5 0 0 1-.62-.62l.84-2.873a2 2 0 0 1 .506-.852z"/>"#
        case .laptop: return #"<path d="M20 16V7a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v9m16 0H4m16 0 1.28 2.55a1 1 0 0 1-.9 1.45H3.62a1 1 0 0 1-.9-1.45L4 16"/>"#
        case .monitor: return #"<rect width="20" height="14" x="2" y="3" rx="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/>"#
        case .terminalSquare: return #"<path d="m7 11 2-2-2-2"/><path d="M11 13h4"/><rect width="18" height="18" x="3" y="3" rx="2"/>"#
        case .server: return #"<rect width="20" height="8" x="2" y="2" rx="2"/><rect width="20" height="8" x="2" y="14" rx="2"/><line x1="6" x2="6.01" y1="6" y2="6"/><line x1="6" x2="6.01" y1="18" y2="18"/>"#
        case .clock: return #"<circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/>"#
        case .bell: return #"<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.94 1.94 0 0 0 3.4 0"/>"#
        case .settings: return #"<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>"#
        case .plus: return #"<path d="M5 12h14"/><path d="M12 5v14"/>"#
        case .arrowUp: return #"<path d="m5 12 7-7 7 7"/><path d="M12 19V5"/>"#
        case .square: return #"<rect width="12" height="12" x="6" y="6" rx="2"/>"#
        case .paperclip: return #"<path d="m21.44 11.05-9.19 9.19a6 6 0 0 1-8.49-8.49l8.57-8.57A4 4 0 1 1 18 8.84l-8.59 8.57a2 2 0 0 1-2.83-2.83l8.49-8.48"/>"#
        case .x: return #"<path d="M18 6 6 18"/><path d="m6 6 12 12"/>"#
        case .check: return #"<path d="M20 6 9 17l-5-5"/>"#
        case .checkCheck: return #"<path d="M18 6 7 17l-5-5"/><path d="m22 10-7.5 7.5L13 16"/>"#
        case .pin: return #"<line x1="12" x2="12" y1="17" y2="22"/><path d="M5 17h14v-1.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V6h1a2 2 0 0 0 0-4H8a2 2 0 0 0 0 4h1v4.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24Z"/>"#
        case .pinOff: return #"<line x1="2" x2="22" y1="2" y2="22"/><line x1="12" x2="12" y1="17" y2="22"/><path d="M9 9v1.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V17h12"/><path d="M15 9.34V6h1a2 2 0 0 0 0-4H7.89"/>"#
        case .pencil: return #"<path d="M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z"/><path d="m15 5 4 4"/>"#
        case .trash: return #"<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>"#
        case .chevronRight: return #"<path d="m9 18 6-6-6-6"/>"#
        case .chevronDown: return #"<path d="m6 9 6 6 6-6"/>"#
        case .chevronLeft: return #"<path d="m15 18-6-6 6-6"/>"#
        case .more: return #"<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>"#
        case .sliders: return #"<line x1="21" x2="14" y1="4" y2="4"/><line x1="10" x2="3" y1="4" y2="4"/><line x1="21" x2="12" y1="12" y2="12"/><line x1="8" x2="3" y1="12" y2="12"/><line x1="21" x2="16" y1="20" y2="20"/><line x1="12" x2="3" y1="20" y2="20"/><line x1="14" x2="14" y1="2" y2="6"/><line x1="8" x2="8" y1="10" y2="14"/><line x1="16" x2="16" y1="18" y2="22"/>"#
        case .panelLeft: return #"<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M9 3v18"/>"#
        case .puzzle: return #"<path d="M19.439 7.85c-.049.322.059.648.289.878l1.568 1.568c.47.47.706 1.087.706 1.704s-.235 1.233-.706 1.704l-1.611 1.611a.98.98 0 0 1-.837.276c-.47-.07-.802-.48-.968-.925a2.501 2.501 0 1 0-3.214 3.214c.446.166.855.497.925.968a.979.979 0 0 1-.276.837l-1.61 1.61a2.404 2.404 0 0 1-1.705.707 2.402 2.402 0 0 1-1.704-.706l-1.568-1.568a1.026 1.026 0 0 0-.877-.29c-.493.074-.84.504-1.02.968a2.5 2.5 0 1 1-3.237-3.237c.464-.18.894-.527.967-1.02a1.026 1.026 0 0 0-.289-.877l-1.568-1.568A2.402 2.402 0 0 1 1.998 12c0-.617.236-1.234.706-1.704L4.23 8.77c.24-.24.581-.353.917-.303.515.077.877.528 1.073 1.01a2.5 2.5 0 1 0 3.259-3.259c-.482-.196-.933-.558-1.01-1.073-.05-.336.062-.676.303-.917l1.525-1.525A2.402 2.402 0 0 1 12 1.998c.617 0 1.234.236 1.704.706l1.568 1.568c.23.23.556.338.877.29.493-.074.84-.504 1.02-.968a2.5 2.5 0 1 1 3.237 3.237c-.464.18-.894.527-.967 1.02Z"/>"#
        case .shield: return #"<path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/>"#
        case .shieldCheck: return #"<path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/><path d="m9 12 2 2 4-4"/>"#
        case .eye: return #"<path d="M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"/><circle cx="12" cy="12" r="3"/>"#
        case .zap: return #"<path d="M4 14a1 1 0 0 1-.78-1.63l9.9-10.2a.5.5 0 0 1 .86.46l-1.92 6.02A1 1 0 0 0 13 10h7a1 1 0 0 1 .78 1.63l-9.9 10.2a.5.5 0 0 1-.86-.46l1.92-6.02A1 1 0 0 0 11 14z"/>"#
        case .image: return #"<rect width="18" height="18" x="3" y="3" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"/>"#
        case .camera: return #"<path d="M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z"/><circle cx="12" cy="13" r="3"/>"#
        case .file: return #"<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/>"#
        case .folder: return #"<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>"#
        case .refresh: return #"<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>"#
        case .logOut: return #"<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><polyline points="16 17 21 12 16 7"/><line x1="21" x2="9" y1="12" y2="12"/>"#
        case .lock: return #"<rect width="18" height="11" x="3" y="11" rx="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>"#
        case .scanFace: return #"<path d="M3 7V5a2 2 0 0 1 2-2h2"/><path d="M17 3h2a2 2 0 0 1 2 2v2"/><path d="M21 17v2a2 2 0 0 1-2 2h-2"/><path d="M7 21H5a2 2 0 0 1-2-2v-2"/><path d="M8 14s1.5 2 4 2 4-2 4-2"/><path d="M9 9h.01"/><path d="M15 9h.01"/>"#
        case .fingerprint: return #"<path d="M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4"/><path d="M14 13.12c0 2.38 0 6.38-1 8.88"/><path d="M17.29 21.02c.12-.6.43-2.3.5-3.02"/><path d="M2 12a10 10 0 0 1 18-6"/><path d="M2 16h.01"/><path d="M21.8 16c.2-2 .131-5.354 0-6"/><path d="M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2"/><path d="M8.65 22c.21-.66.45-1.32.57-2"/><path d="M9 6.8a6 6 0 0 1 9 5.2v2"/>"#
        case .key: return #"<path d="m15.5 7.5 2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 0-1.4L19 4"/><path d="m21 2-9.6 9.6"/><circle cx="7.5" cy="15.5" r="5.5"/>"#
        case .user: return #"<path d="M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/>"#
        case .smartphone: return #"<rect width="14" height="20" x="5" y="2" rx="2"/><path d="M12 18h.01"/>"#
        case .info: return #"<circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/>"#
        case .sun: return #"<circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/>"#
        case .mail: return #"<rect width="20" height="16" x="2" y="4" rx="2"/><path d="m22 7-8.97 5.7a1.94 1.94 0 0 1-2.06 0L2 7"/>"#
        case .alertCircle: return #"<circle cx="12" cy="12" r="10"/><line x1="12" x2="12" y1="8" y2="12"/><line x1="12" x2="12.01" y1="16" y2="16"/>"#
        case .alert: return #"<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>"#
        case .play: return #"<polygon points="6 3 20 12 6 21 6 3"/>"#
        case .skip: return #"<polygon points="5 4 15 12 5 20 5 4"/><line x1="19" x2="19" y1="5" y2="19"/>"#
        case .arrowDown: return #"<path d="M12 5v14"/><path d="m19 12-7 7-7-7"/>"#
        case .copy: return #"<rect width="14" height="14" x="8" y="8" rx="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>"#
        case .download: return #"<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" x2="12" y1="15" y2="3"/>"#
        case .sparkle: return #"<path d="M12 3l1.9 5.8L20 11l-6.1 2.2L12 19l-1.9-5.8L4 11l6.1-2.2z"/>"#
        case .loader: return #"<path d="M21 12a9 9 0 1 1-6.219-8.56"/>"#
        case .globe: return #"<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/>"#
        case .link: return #"<path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7"/><path d="M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7"/>"#
        case .history: return #"<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/>"#
        case .scan: return #"<path d="M3 7V5a2 2 0 0 1 2-2h2"/><path d="M17 3h2a2 2 0 0 1 2 2v2"/><path d="M21 17v2a2 2 0 0 1-2 2h-2"/><path d="M7 21H5a2 2 0 0 1-2-2v-2"/><path d="M7 12h10"/>"#
        case .terminal: return #"<polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/>"#
        case .atSign: return #"<circle cx="12" cy="12" r="4"/><path d="M16 8v5a3 3 0 0 0 6 0v-1a10 10 0 1 0-4 8"/>"#
        case .clipboard: return #"<rect width="8" height="4" x="8" y="2" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>"#
        case .power: return #"<path d="M12 2v10"/><path d="M18.4 6.6a9 9 0 1 1-12.77.04"/>"#
        case .keyboard: return #"<rect width="20" height="16" x="2" y="4" rx="2"/><path d="M6 8h.01M10 8h.01M14 8h.01M18 8h.01M8 12h.01M12 12h.01M16 12h.01M7 16h10"/>"#
        case .list: return #"<path d="M3 12h.01"/><path d="M3 18h.01"/><path d="M3 6h.01"/><path d="M8 12h13"/><path d="M8 18h13"/><path d="M8 6h13"/>"#
        }
    }
}

/// 图标视图：`Icon(.bell)`，颜色随 foregroundColor。
public struct Icon: View {
    let name: IconName
    var size: CGFloat
    var weight: CGFloat

    public init(_ name: IconName, size: CGFloat = 18, weight: CGFloat = 2) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    public var body: some View {
        SVGIconShape(name: name)
            .stroke(style: StrokeStyle(lineWidth: max(1, size / 24 * weight), lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SVGIconShape: Shape {
    let name: IconName

    func path(in rect: CGRect) -> Path {
        let p = SVGIconCache.path(for: name)
        let s = min(rect.width, rect.height) / 24
        let t = CGAffineTransform(translationX: rect.minX + (rect.width - 24 * s) / 2, y: rect.minY + (rect.height - 24 * s) / 2).scaledBy(x: s, y: s)
        return p.applying(t)
    }
}

enum SVGIconCache {
    private static var cache: [IconName: Path] = [:]
    private static let lock = NSLock()

    static func path(for name: IconName) -> Path {
        lock.lock()
        defer { lock.unlock() }
        if let p = cache[name] { return p }
        let p = SVGMini.parse(name.svg)
        cache[name] = p
        return p
    }
}

/// 只认 Lucide 用到的元素：path、circle、rect、line、polyline、polygon、ellipse。
enum SVGMini {
    static func parse(_ svg: String) -> Path {
        var path = Path()
        let scanner = svg as NSString
        let tagRe = try! NSRegularExpression(pattern: "<(\\w+)([^>]*?)/?>")
        let attrRe = try! NSRegularExpression(pattern: "([\\w-]+)=\"([^\"]*)\"")
        for m in tagRe.matches(in: svg, range: NSRange(location: 0, length: scanner.length)) {
            let tag = scanner.substring(with: m.range(at: 1))
            let attrStr = scanner.substring(with: m.range(at: 2)) as NSString
            var a: [String: String] = [:]
            for am in attrRe.matches(in: attrStr as String, range: NSRange(location: 0, length: attrStr.length)) {
                a[attrStr.substring(with: am.range(at: 1))] = attrStr.substring(with: am.range(at: 2))
            }
            func n(_ k: String) -> CGFloat { CGFloat(Double(a[k] ?? "") ?? 0) }
            switch tag {
            case "path":
                addPathData(a["d"] ?? "", to: &path)
            case "circle":
                let r = n("r")
                path.addEllipse(in: CGRect(x: n("cx") - r, y: n("cy") - r, width: 2 * r, height: 2 * r))
            case "ellipse":
                path.addEllipse(in: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: 2 * n("rx"), height: 2 * n("ry")))
            case "rect":
                let r = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
                let rx = a["rx"] != nil ? n("rx") : n("ry")
                if rx > 0 {
                    path.addRoundedRect(in: r, cornerSize: CGSize(width: rx, height: rx))
                } else {
                    path.addRect(r)
                }
            case "line":
                path.move(to: CGPoint(x: n("x1"), y: n("y1")))
                path.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
            case "polyline", "polygon":
                let nums = numbers(a["points"] ?? "")
                var i = 0
                while i + 1 < nums.count {
                    let p = CGPoint(x: nums[i], y: nums[i + 1])
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    i += 2
                }
                if tag == "polygon" { path.closeSubpath() }
            default:
                break
            }
        }
        return path
    }

    static func numbers(_ s: String) -> [CGFloat] {
        var t = Tokenizer(Array(s.utf8))
        var out: [CGFloat] = []
        while let v = t.number() { out.append(v) }
        return out
    }

    struct Tokenizer {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        mutating func skipSep() {
            while i < b.count, b[i] == 32 || b[i] == 44 || b[i] == 9 || b[i] == 10 || b[i] == 13 { i += 1 }
        }

        mutating func command() -> UInt8? {
            skipSep()
            guard i < b.count else { return nil }
            let c = b[i]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122), c != 101, c != 69 {
                i += 1
                return c
            }
            return nil
        }

        mutating func hasNumber() -> Bool {
            skipSep()
            guard i < b.count else { return false }
            let c = b[i]
            return (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46
        }

        mutating func flag() -> Bool? {
            skipSep()
            guard i < b.count else { return nil }
            let c = b[i]
            if c == 48 || c == 49 {
                i += 1
                return c == 49
            }
            return nil
        }

        mutating func number() -> CGFloat? {
            skipSep()
            guard i < b.count else { return nil }
            let start = i
            if b[i] == 45 || b[i] == 43 { i += 1 }
            var dot = false
            var digits = false
            while i < b.count {
                let c = b[i]
                if c >= 48 && c <= 57 {
                    digits = true
                    i += 1
                } else if c == 46 && !dot {
                    dot = true
                    i += 1
                } else if (c == 101 || c == 69) && digits {
                    i += 1
                    if i < b.count, b[i] == 45 || b[i] == 43 { i += 1 }
                } else {
                    break
                }
            }
            guard digits, let s = String(bytes: b[start..<i], encoding: .ascii), let v = Double(s) else {
                i = start
                return nil
            }
            return CGFloat(v)
        }
    }

    static func addPathData(_ d: String, to path: inout Path) {
        var t = Tokenizer(Array(d.utf8))
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var lastCtrl: CGPoint?
        var lastQuad: CGPoint?
        var cmd: UInt8 = 0
        while true {
            if let c = t.command() {
                cmd = c
            } else if !t.hasNumber() {
                break
            }
            let rel = cmd >= 97
            let up = rel ? cmd - 32 : cmd
            func pt() -> CGPoint? {
                guard let x = t.number(), let y = t.number() else { return nil }
                return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
            }
            switch up {
            case 77: // M
                guard let p = pt() else { return }
                path.move(to: p)
                cur = p
                start = p
                cmd = rel ? 108 : 76 // 之后的坐标对当作 L
                lastCtrl = nil; lastQuad = nil
            case 76: // L
                guard let p = pt() else { return }
                path.addLine(to: p)
                cur = p
                lastCtrl = nil; lastQuad = nil
            case 72: // H
                guard let x = t.number() else { return }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                path.addLine(to: cur)
                lastCtrl = nil; lastQuad = nil
            case 86: // V
                guard let y = t.number() else { return }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y)
                path.addLine(to: cur)
                lastCtrl = nil; lastQuad = nil
            case 67: // C
                guard let c1 = pt(), let c2 = pt(), let p = pt() else { return }
                path.addCurve(to: p, control1: c1, control2: c2)
                lastCtrl = c2
                cur = p
                lastQuad = nil
            case 83: // S
                guard let c2 = pt(), let p = pt() else { return }
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                path.addCurve(to: p, control1: c1, control2: c2)
                lastCtrl = c2
                cur = p
                lastQuad = nil
            case 81: // Q
                guard let c = pt(), let p = pt() else { return }
                path.addQuadCurve(to: p, control: c)
                lastQuad = c
                cur = p
                lastCtrl = nil
            case 84: // T
                guard let p = pt() else { return }
                let c = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                path.addQuadCurve(to: p, control: c)
                lastQuad = c
                cur = p
                lastCtrl = nil
            case 65: // A
                guard let rx = t.number(), let ry = t.number(), let rot = t.number(), let large = t.flag(), let sweep = t.flag(), let p = pt() else { return }
                arc(&path, from: cur, to: p, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
                cur = p
                lastCtrl = nil; lastQuad = nil
            case 90: // Z
                path.closeSubpath()
                cur = start
                lastCtrl = nil; lastQuad = nil
                // Z 后面如果直接跟数字，按规范是错误；这里跳出
                if t.hasNumber() { cmd = rel ? 108 : 76 }
            default:
                return
            }
        }
    }

    /// SVG 椭圆弧转三次贝塞尔（SVG 1.1 附录 F.6）。
    static func arc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx == 0 || ry == 0 || p0 == p1 {
            path.addLine(to: p1)
            return
        }
        let phi = rotation * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosP * dx + sinP * dy
        let y1p = -sinP * dx + cosP * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)
        let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dtheta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dtheta > 0 { dtheta -= 2 * .pi }
        if sweep && dtheta < 0 { dtheta += 2 * .pi }
        let segs = max(1, Int(ceil(abs(dtheta) / (.pi / 2))))
        let delta = dtheta / CGFloat(segs)
        let k = 4 / 3 * tan(delta / 4)
        var th = theta1
        for _ in 0..<segs {
            let c1 = cos(th), s1 = sin(th)
            let c2 = cos(th + delta), s2 = sin(th + delta)
            func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + rx * x * cosP - ry * y * sinP, y: cy + rx * x * sinP + ry * y * cosP)
            }
            let e1 = map(c1 - k * s1, s1 + k * c1)
            let e2 = map(c2 + k * s2, s2 - k * c2)
            let e = map(c2, s2)
            path.addCurve(to: e, control1: e1, control2: e2)
            th += delta
        }
    }
}

@MainActor
public enum IconImage {
    static var cache: [String: Image] = [:]
    /// 线条图标渲染成模板图（系统菜单、标签栏只认图片）。
    public static func image(_ name: IconName, size: CGFloat) -> Image {
        let k = "\(name.rawValue)@\(size)"
        if let i = cache[k] { return i }
        let r = ImageRenderer(content: Icon(name, size: size, weight: 1.8).foregroundColor(.black).frame(width: size, height: size))
        #if os(macOS)
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        let img = r.nsImage.map { i -> Image in
            i.isTemplate = true
            return Image(nsImage: i)
        } ?? Image(systemName: "circle")
        #else
        r.scale = 3
        let img = r.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysTemplate)) } ?? Image(systemName: "circle")
        #endif
        cache[k] = img
        return img
    }
}

