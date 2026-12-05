import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 系统通知与角标（docs/ui.md 4）。不接苹果推送：只在 App 连着事件流时弹本地通知。
@MainActor
public final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    var requested = false
    /// 没有正式打包成 .app（swift run）时系统通知中心不可用
    let usable = Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app")

    override init() {
        super.init()
        if usable { UNUserNotificationCenter.current().delegate = self }
    }

    func requestIfNeeded(enabled: Bool) {
        guard usable, enabled, !requested else { return }
        requested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(_ n: LimonNotification) {
        guard usable else { return }
        let c = UNMutableNotificationContent()
        c.title = n.title
        c.body = n.body
        c.sound = .default
        if let sid = n.sessionId { c.userInfo = ["session_id": sid] }
        c.threadIdentifier = n.sessionId ?? "limon"
        let r = UNNotificationRequest(identifier: n.id, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r) { _ in }
    }

    func setBadge(_ n: Int) {
        #if os(macOS)
        NSApp?.dockTile.badgeLabel = n > 0 ? (n > 99 ? "99+" : "\(n)") : nil
        #else
        guard usable else { return }
        UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
        #endif
    }

    func clearDelivered() {
        guard usable else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let sid = response.notification.request.content.userInfo["session_id"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let sid { self.onOpen?(sid) }
                #if os(macOS)
                NSApp.activate(ignoringOtherApps: true)
                #endif
            }
        }
        completionHandler()
    }
}
