import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 标题栏与侧边栏一体：透明标题栏、内容铺满整个窗口（顶栏由 Flutter 画，红绿灯盖在侧边栏上）
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.styleMask.insert(.fullSizeContentView)
    self.isMovableByWindowBackground = false
    self.minSize = NSSize(width: 420, height: 520)
    self.setFrameAutosaveName("LimonMainWindow")

    // 顶栏空白处拖动窗口、双击缩放（lib/platform/window.dart）
    let channel = FlutterMethodChannel(name: "limon/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "startDrag":
        if let e = NSApp.currentEvent { self.performDrag(with: e) }
        result(nil)
      case "zoom":
        self.performZoom(nil)
        result(nil)
      case "badge":
        // 程序坞角标：未读通知数（lib/platform/badge.dart）
        let n = (call.arguments as? Int) ?? 0
        NSApp.dockTile.badgeLabel = n > 0 ? (n > 99 ? "99+" : "\(n)") : nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
