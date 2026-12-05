import SwiftUI
import AppKit
import LimonKit

@main
struct LimonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var store = AppStore()

    var body: some Scene {
        Window("Limon", id: "main") {
            LimonRootView(store: store)
                .frame(minWidth: 820, minHeight: 560)
                .onAppear {
                    if SelfTest.enabled {
                        SelfTest.windowSnapshot = { AppDelegate.snapshotMainWindow() }
                        SelfTest.run(store)
                    } else {
                        store.start()
                    }
                }
        }
        .defaultSize(width: 1180, height: 780)
        .windowResizability(.contentMinSize)
        .commands { LimonCommands(store: store) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// 自测用：把主窗口内容画成 PNG（应用自己画自己，不截屏）。
    @MainActor static func snapshotMainWindow() -> Data? {
        guard let v = NSApp.windows.first(where: { $0.isVisible })?.contentView else { return nil }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
