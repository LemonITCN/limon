import SwiftUI
import AppKit
import LimonUI

@main
struct LimonServerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            ServerPanel(m: delegate.model)
        } label: {
            Image(nsImage: AppDelegate.trayIcon)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = ServerModel()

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
            NSBezierPath(roundedRect: NSRect(x: 3, y: 3, width: 12, height: 12), xRadius: 3, yRadius: 3).fill()
            img.unlockFocus()
        }
        img.isTemplate = true
        return img
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        MainActor.assumeIsolated {
            _ = model
            if ServerSelfTest.enabled { ServerSelfTest.run(model) }
            if let dir = ServerSelfTest.snapshotDir { ServerSelfTest.snapshot(model, dir: dir) }
        }
    }

    /// 退出 App 时停掉前台运行的服务器（系统服务不受影响）。
    func applicationWillTerminate(_ n: Notification) {
        MainActor.assumeIsolated { model.stopSync() }
    }
}

struct ServerPanel: View {
    @ObservedObject var m: ServerModel
    enum Page { case main, logs, settings }
    @State var page: Page = .main
    @State var confirmUninstall = false

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .main: main
            case .logs: logs
            case .settings: settings
            }
        }
        .frame(width: 400)
    }

    var stateText: String {
        switch m.mode {
        case .stopped: return "已停止"
        case .starting: return "正在启动"
        case .foreground: return "运行中（前台）"
        case let .service(s): return "系统服务 · " + (s.isEmpty ? "未知" : s)
        }
    }

    var stateColor: Color {
        switch m.mode {
        case .foreground: return LC.green
        case .starting: return LC.warning
        case .service: return m.running ? LC.green : LC.warning
        case .stopped: return LC.text2.opacity(0.5)
        }
    }

    var main: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AppLogo(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Limon Server").font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle().fill(stateColor).frame(width: 7, height: 7)
                        Text(stateText).font(.lcSmall).foregroundColor(LC.text2)
                    }
                }
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                if !m.serviceInstalled {
                    if m.child != nil {
                        Button("停止") { m.stop() }
                    } else {
                        Button("启动") { m.start() }.keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(14)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if let msg = m.message {
                    MessageBar(text: msg, error: m.messageIsError).onTapGesture { m.message = nil }
                }
                if !m.address.isEmpty {
                    block("客户端填写的服务器地址") {
                        HStack(alignment: .top) {
                            Text(m.address).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button { copy(m.address) } label: { Icon(.copy, size: 14) }.buttonStyle(.plain).help("复制")
                        }
                    }
                }
                if let u = m.setupURL {
                    block("尚未创建管理员") {
                        HStack {
                            Text("打开初始化网址创建管理员（浏览器会提示自签证书，核对地址里的指纹后继续）").font(.lcSmall).foregroundColor(LC.text2).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("打开") { if let url = URL(string: u) { NSWorkspace.shared.open(url) } }
                        }
                    }
                }
                block("系统服务") {
                    VStack(alignment: .leading, spacing: 6) {
                        if m.serviceInstalled {
                            HStack(spacing: 8) {
                                Button("启动") { m.serviceControl("start-service") }
                                Button("停止") { m.serviceControl("stop-service") }
                                Button("重启") { m.serviceControl("restart-service") }
                                Spacer()
                                Button("卸载") { confirmUninstall = true }.foregroundColor(LC.danger)
                            }
                            .controlSize(.small)
                        } else {
                            HStack {
                                Text("装成系统服务后开机自启、不用登录，需要管理员密码。").font(.lcSmall).foregroundColor(LC.text2).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("安装") { m.installService() }.controlSize(.small)
                            }
                        }
                    }
                    .disabled(m.busy)
                }
                if !m.serviceInstalled {
                    Toggle(isOn: Binding(get: { m.loginItem }, set: { m.setLoginItem($0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("登录时启动").font(.lcBody)
                            Text("登录后自动打开 Limon Server 并在前台运行服务器").font(.lcSmall).foregroundColor(LC.text2)
                        }
                    }
                    .toggleStyle(.switch)
                }
            }
            .padding(14)
            Divider()
            HStack(spacing: 14) {
                Button("管理网页") { if let u = m.adminURL { NSWorkspace.shared.open(u) } }.disabled(!m.running)
                Button("日志") { page = .logs; if m.serviceInstalled && m.child == nil { m.serviceLogs() } }
                Button("端口与地址") { page = .settings }
                Spacer()
                Text(m.appVersion).foregroundColor(LC.text2)
                Button { NSApp.terminate(nil) } label: { Icon(.power, size: 14) }.help("退出 Limon Server（前台运行的服务器会停止）")
            }
            .buttonStyle(.plain)
            .font(.lcSmall)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .alert("卸载系统服务", isPresented: $confirmUninstall) {
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) { m.uninstallService() }
        } message: { Text("数据目录会保留。") }
    }

    var logs: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { page = .main } label: { Icon(.chevronLeft, size: 16) }.buttonStyle(.plain)
                Text("日志").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("复制") { copy(m.logs.joined(separator: "\n")) }.buttonStyle(.plain).font(.lcSmall)
            }
            .padding(14)
            Divider()
            ScrollViewReader { p in
                ScrollView {
                    Text(m.logs.isEmpty ? "（还没有日志）" : m.logs.suffix(400).joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .id("end")
                }
                .frame(height: 420)
                .onAppear { p.scrollTo("end", anchor: .bottom) }
                .onChange(of: m.logs.count) { _ in p.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { page = .main } label: { Icon(.chevronLeft, size: 16) }.buttonStyle(.plain)
                Text("端口与对外地址").font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(14)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("端口").font(.lcSmall).foregroundColor(LC.text2)
                TextField("8443", text: $m.port).textFieldStyle(.roundedBorder).frame(width: 120)
                Text("对外地址（客户端和 Worker 用它连这台电脑）").font(.lcSmall).foregroundColor(LC.text2)
                HStack {
                    TextField("域名或 IP，不填只能本机访问", text: $m.publicHost).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(ServerModel.localAddresses(), id: \.self) { a in Button(a) { m.publicHost = a } }
                    } label: { IconImage.image(.chevronDown, size: 14) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                Text(m.serviceInstalled ? "修改后点「应用」，会用管理员权限重新安装服务（其他参数沿用）。" : "修改后点「应用」，正在运行的服务器会重启。")
                    .font(.lcSmall).foregroundColor(LC.text2).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("应用") {
                        if m.serviceInstalled { m.installService() } else if m.child != nil { m.restart() }
                        page = .main
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
    }

    func block<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(LC.text2)
            c()
        }
    }

    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        m.show("已复制")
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
