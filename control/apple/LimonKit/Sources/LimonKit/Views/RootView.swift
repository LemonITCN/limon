import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// App 的根视图：按阶段显示登录 / 解锁 / 主界面；主界面按宽度在手机布局与侧边栏布局之间实时切换（docs/ui.md 2）。
public struct LimonRootView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var prefs = Prefs.shared
    @Environment(\.scenePhase) var scenePhase

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        ZStack(alignment: .top) {
            switch store.phase {
            case .launching: LaunchView(message: nil)
            case let .offline(m): LaunchView(message: m)
            case .login: LoginView()
            case .changePassword: ForcedPasswordView()
            case .locked: UnlockView()
            case .main: MainView()
            }
            if let t = store.toast {
                ToastView(text: t).zIndex(10).allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.toast)
        .environmentObject(store)
        .tint(LC.accent)
        .foregroundColor(LC.text)
        .lcColorScheme(prefs.appearance)
        .sheet(item: $store.imageViewer) { r in ImageViewer(ref: r).environmentObject(store) }
        .onChange(of: scenePhase) { p in
            switch p {
            case .background: store.enteredBackground()
            case .active: store.enteredForeground()
            default: break
            }
        }
    }
}

extension View {
    @ViewBuilder func lcColorScheme(_ a: String) -> some View {
        #if os(macOS)
        self.onAppear { MacAppearance.apply(a) }.onChange(of: a) { MacAppearance.apply($0) }
        #else
        self.preferredColorScheme(a == "light" ? .light : (a == "dark" ? .dark : nil))
        #endif
    }
}

#if os(macOS)
enum MacAppearance {
    @MainActor static func apply(_ a: String) {
        NSApp.appearance = a == "light" ? NSAppearance(named: .aqua) : (a == "dark" ? NSAppearance(named: .darkAqua) : nil)
    }
}
#endif

struct MainView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        GeometryReader { g in
            let compact = g.size.width < 600
            Group {
                if compact { PhoneLayout() } else { WideLayout(width: g.size.width) }
            }
            .onAppear { setCompact(compact) }
            .onChange(of: compact) { setCompact($0) }
        }
    }

    func setCompact(_ c: Bool) {
        guard store.compact != c || store.route == nil else { return }
        store.compact = c
        if c {
            // 宽屏切到手机布局：主区正在看的页面放进对应标签
            switch store.route {
            case let .session(id)?: store.phoneTab = .chat; store.chatPath = id.hasPrefix("new:") ? [] : [.session(id)]
            case .workers?: store.phoneTab = .workers
            case .tasks?: store.phoneTab = .tasks
            case .notifications?: store.phoneTab = .notifications
            case .settings?: store.phoneTab = .settings
            case nil: break
            }
        } else {
            if case let .session(id)? = store.chatPath.last, store.phoneTab == .chat {
                store.route = .session(id)
            } else {
                switch store.phoneTab {
                case .workers: store.route = .workers
                case .tasks: store.route = .tasks
                case .notifications: store.route = .notifications
                case .settings: store.route = .settings
                case .chat: if store.route == nil { store.route = .session(store.newKey()) }
                }
            }
        }
    }
}

// MARK: 手机布局：底部五个标签

struct PhoneLayout: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        TabView(selection: $store.phoneTab) {
            NavigationStack(path: $store.chatPath) {
                SessionListView()
                    .navigationDestination(for: Route.self) { r in RouteView(route: r) }
            }
            .tabItem { TabLabel(title: "对话", icon: .messageSquare) }
            .tag(PhoneTab.chat)

            NavigationStack(path: $store.workersPath) { WorkerListView() }
                .tabItem { TabLabel(title: "Worker", icon: .server) }
                .tag(PhoneTab.workers)

            NavigationStack { TaskListView() }
                .tabItem { TabLabel(title: "任务", icon: .clock) }
                .tag(PhoneTab.tasks)

            NavigationStack { NotificationsView() }
                .tabItem { TabLabel(title: "通知", icon: .bell) }
                .badge(store.unread)
                .tag(PhoneTab.notifications)

            NavigationStack { SettingsView() }
                .tabItem { TabLabel(title: "设置", icon: .settings) }
                .tag(PhoneTab.settings)
        }
        .browserFullPage(store.browser)
    }
}

/// 标签栏图标：线条图标渲染成模板图。
struct TabLabel: View {
    var title: String
    var icon: IconName
    var body: some View {
        Label { Text(title) } icon: { IconImage.image(icon, size: 24) }
    }
}

/// 导航栈 / 主区里的页面。
struct RouteView: View {
    @EnvironmentObject var store: AppStore
    var route: Route
    var body: some View {
        switch route {
        case let .session(key): SessionPage(m: store.sessionModel(key)).id(key)
        case .workers: WorkerListView()
        case .tasks: TaskListView()
        case .notifications: NotificationsView()
        case .settings: SettingsView()
        }
    }
}

extension View {
    /// 手机：全屏浏览器页（会话页右上角「浏览器」按钮，或对话页顶部的「AI 正在使用浏览器」）。
    @ViewBuilder func browserFullPage(_ b: BrowserController) -> some View {
        #if os(iOS)
        modifier(BrowserFullPageModifier(browser: b))
        #else
        self
        #endif
    }
}

#if os(iOS)
struct BrowserFullPageModifier: ViewModifier {
    @ObservedObject var browser: BrowserController
    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $browser.pageShown) { BrowserFullPage(browser: browser) }
    }
}
#endif

// MARK: 平板 / 宽屏布局：左侧边栏 + 主区

struct WideLayout: View {
    @EnvironmentObject var store: AppStore
    var width: CGFloat
    @State var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            HStack(spacing: 0) {
                detail.frame(maxWidth: .infinity)
                BrowserSideSlot(browser: store.browser, total: width)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear { visibility = width < 1000 ? .detailOnly : .all }
        .onChange(of: width >= 1000) { wide in visibility = wide ? .all : .detailOnly }
        .onChange(of: store.route) { _ in
            // 600–1000 宽度时侧边栏是浮层：选了页面就收起
            if width < 1000 { visibility = .detailOnly }
        }
    }

    @ViewBuilder var detail: some View {
        switch store.route {
        case let .session(key)?:
            NavigationStack { SessionPage(m: store.sessionModel(key)).id(key) }.id(key)
        case .workers?:
            NavigationStack(path: $store.workersPath) { WorkerListView() }
        case .tasks?:
            NavigationStack { TaskListView() }
        case .notifications?:
            NavigationStack { NotificationsView() }
        case .settings?:
            NavigationStack { SettingsView() }
        case nil:
            EmptyHint(mascot: "选择一个会话")
        }
    }
}

// MARK: Mac 菜单命令

public struct LimonCommands: Commands {
    @ObservedObject var store: AppStore
    public init(store: AppStore) { self.store = store }
    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新会话") { store.newSession() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.phase != .main)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { store.open(.settings) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(store.phase != .main)
        }
        CommandGroup(after: .sidebar) {
            Button("Worker") { store.open(.workers) }.keyboardShortcut("1", modifiers: [.command, .option]).disabled(store.phase != .main)
            Button("定时任务") { store.open(.tasks) }.keyboardShortcut("2", modifiers: [.command, .option]).disabled(store.phase != .main)
            Button("通知") { store.open(.notifications) }.keyboardShortcut("3", modifiers: [.command, .option]).disabled(store.phase != .main)
        }
    }
}
