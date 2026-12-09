import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // 应用图标角标：未读通知数（lib/platform/badge.dart）
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LimonBadge") {
      let channel = FlutterMethodChannel(name: "limon/window", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        if call.method == "badge" {
          let n = (call.arguments as? Int) ?? 0
          if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
          } else {
            UIApplication.shared.applicationIconBadgeNumber = n
          }
          result(nil)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}
