import SwiftUI
import AppKit
import LimonUI

@main
struct LimonWorkerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            WorkerPanel(m: delegate.model)
        } label: {
            Image(nsImage: AppDelegate.trayIcon)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = WorkerModel()
    var onboarding: NSWindow?

    /// 菜单栏模板图（assets/brand/tray-template-*.png）
    static let trayIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18))
        for n in ["tray-template-16", "tray-template-32", "tray-template-44"] {
            if let u = Bundle.main.url(forResource: n, withExtension: "png"), let rep = NSImageRep(contentsOf: u) {
                rep.size = NSSize(width: 18, height: 18)
                img.addRepresentation(rep)
            }
        }
        if img.representations.isEmpty {
            img.lockFocus()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 12, height: 12)).fill()
            img.unlockFocus()
        }
        img.isTemplate = true
        return img
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        MainActor.assumeIsolated {
            _ = model
            if WorkerSelfTest.enabled {
                WorkerSelfTest.run(model)
                return
            }
            if let dir = WorkerSelfTest.snapshotDir {
                WorkerSelfTest.snapshot(model, dir: dir)
                return
            }
            // --hidden（升级后由 worker 重新打开）：只在菜单栏运行，不弹窗口
            if CommandLine.arguments.contains("--hidden") { return }
            // 首次启动（或缺授权、没加入服务器）时弹引导窗口
            let first = !UserDefaults.standard.bool(forKey: "onboarded")
            if first || !CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted() {
                showOnboarding()
            }
        }
    }

    @MainActor func showOnboarding() {
        if let w = onboarding {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let v = OnboardingView(m: model) { [weak self] in
            UserDefaults.standard.set(true, forKey: "onboarded")
            self?.onboarding?.close()
            self?.onboarding = nil
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Limon Worker"
        w.contentViewController = NSHostingController(rootView: v)
        w.isReleasedWhenClosed = false
        w.center()
        onboarding = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: 首次启动引导：授权与加入服务器

struct OnboardingView: View {
    @ObservedObject var m: WorkerModel
    var done: () -> Void
    @State var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                AppLogo(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("欢迎使用 Limon Worker").font(.system(size: 17, weight: .semibold))
                    Text("让 Limon 服务器指挥这台电脑干活").font(.lcSmall).foregroundColor(LC.text2)
                }
            }
            Text("截屏与操作鼠标键盘需要两项系统授权：").font(.lcBody)
            PermissionRows(m: m)
            if !m.joined {
                Divider()
                Text("加入服务器").font(.system(size: 13, weight: .semibold)).foregroundColor(LC.text2)
                JoinForm(m: m)
            }
            if let msg = m.message { MessageBar(text: msg, error: m.messageIsError) }
            Spacer(minLength: 0)
            HStack {
                Text("之后可以在菜单栏的 Limon Worker 图标里修改。").font(.lcSmall).foregroundColor(LC.text2)
                Spacer()
                Button("完成", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440, height: 480)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in Task { await m.refresh() } }
    }
}

/// 窗口头部标志：柠檬宝宝（打包时从 assets/brand 拷进 Resources），缺图时退回应用图标。菜单栏图标另用模板图。
struct AppLogo: View {
    var size: CGFloat
    static let mascot: NSImage? = Bundle.main.url(forResource: "limon-mascot-256", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    var body: some View {
        Image(nsImage: Self.mascot ?? NSApp.applicationIconImage ?? NSImage())
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: size, height: size)
    }
}

struct MessageBar: View {
    var text: String
    var error: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Icon(error ? .alertCircle : .check, size: 14).foregroundColor(error ? LC.danger : LC.green).padding(.top, 1)
            Text(text).font(.lcSmall).foregroundColor(error ? LC.danger : LC.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill((error ? LC.danger : LC.green).opacity(0.08)))
    }
}

struct PermissionRows: View {
    @ObservedObject var m: WorkerModel
    var body: some View {
        VStack(spacing: 6) {
            row("屏幕录制", "截屏、看屏幕上有什么", ok: m.screenOK) { m.requestScreen() }
            row("辅助功能", "操作鼠标和键盘", ok: m.axOK) { m.requestAX() }
        }
    }

    func row(_ t: String, _ sub: String, ok: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Icon(ok ? .check : .alert, size: 15).foregroundColor(ok ? LC.green : LC.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(t).font(.lcBody)
                Text(sub).font(.lcSmall).foregroundColor(LC.text2)
            }
            Spacer()
            if ok { Text("已授权").font(.lcSmall).foregroundColor(LC.text2) } else { Button("打开系统设置", action: action).controlSize(.small) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(LC.bg2))
    }
}

struct JoinForm: View {
    @ObservedObject var m: WorkerModel
    @State var code = ""
    @State var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("粘贴注册码（limon-join:…）", text: $code).textFieldStyle(.roundedBorder)
            HStack {
                TextField("这台电脑的名字（可不填）", text: $name).textFieldStyle(.roundedBorder)
                Button("加入") { Task { await m.join(code: code, name: name); if m.joined { code = "" } } }
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || m.busy)
            }
        }
    }
}
