#if os(macOS)
import SwiftUI
import AppKit

/// 开发用：把一个 SwiftUI 视图放进自己的窗口，按浅色 / 深色各画一张 PNG（应用自己画自己，不截屏）。
/// Limon Worker / Limon Server 的菜单栏面板平时只有点菜单栏图标才出现，用它核对界面。
@MainActor
public enum WindowSnapshot {
    /// 依次画浅色、深色两张：<dir>/<name>-light.png、<dir>/<name>-dark.png。size 的高为 0 时按内容自适应。
    public static func write<V: View>(_ view: V, size: NSSize, name: String, dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (suffix, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: view.background(LC.bg))
            var sz = size
            if sz.height <= 0 { sz.height = max(120, host.fittingSize.height) }
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: sz), styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: ap)
            w.contentView = host
            w.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            w.orderFrontRegardless()
            try? await Task.sleep(nanoseconds: 800_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-\(suffix).png"))
            }
            w.orderOut(nil)
        }
    }
}
#endif
