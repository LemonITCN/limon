import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 内置浏览器面板（docs/browser.md 2）：工具栏、标签条、AI 操作条、授权条、弹窗条、网页。
/// 桌面与平板放在会话右侧，手机是全屏页。
struct BrowserPanel: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var browser: BrowserController
    /// 关闭面板 / 退出全屏页
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let t = browser.current {
                BrowserToolbar(browser: browser, tab: t, onClose: onClose)
            } else {
                BrowserToolbarEmpty(browser: browser, onClose: onClose)
            }
            if browser.tabs.count > 1 { BrowserTabStrip(browser: browser) }
            Rectangle().fill(LC.separator).frame(height: 1)
            BrowserBars(browser: browser)
            ZStack(alignment: .top) {
                BrowserHost(controller: browser)
                if let t = browser.current { BrowserProgress(tab: t) }
            }
        }
        .background(LC.bg)
        .onAppear { browser.ensureTab() }
    }
}

/// 工具栏：后退、前进、刷新、地址栏、新建标签页、关闭。
struct BrowserToolbar: View {
    @ObservedObject var browser: BrowserController
    @ObservedObject var tab: BrowserTab
    var onClose: () -> Void
    @State var address = ""
    @FocusState var editing: Bool

    var body: some View {
        HStack(spacing: 4) {
            toolButton(.chevronLeft, "后退", enabled: tab.canBack) { tab.webView.goBack() }
            toolButton(.chevronRight, "前进", enabled: tab.canForward) { tab.webView.goForward() }
            if tab.loading {
                toolButton(.x, "停止加载") { tab.webView.stopLoading() }
            } else {
                toolButton(.refresh, "刷新") { tab.webView.reload() }
            }
            HStack(spacing: 6) {
                Icon(tab.url?.scheme == "https" ? .lock : .globe, size: 13).foregroundColor(LC.text2)
                TextField("输入网址", text: $address)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($editing)
                    .lcNoAutocap()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    #endif
                    .onSubmit {
                        browser.openUserInput(address)
                        editing = false
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(LC.bg2))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(editing ? LC.accent : LC.separator, lineWidth: 1))
            toolButton(.plus, "新建标签页", enabled: browser.tabs.count < BrowserController.maxTabs) { browser.newTab() }
            toolButton(.x, "关闭浏览器") { onClose() }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { address = shown }
        .onChange(of: tab.url) { _ in if !editing { address = shown } }
        .onChange(of: editing) { e in if !e { address = shown } }
    }

    var shown: String {
        let s = tab.urlText
        return s == "about:blank" ? "" : s
    }

    func toolButton(_ icon: IconName, _ help: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 17)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(enabled ? LC.text : LC.text2.opacity(0.5))
        .disabled(!enabled)
        .help(help)
    }
}

struct BrowserToolbarEmpty: View {
    @ObservedObject var browser: BrowserController
    var onClose: () -> Void
    var body: some View {
        HStack {
            Spacer()
            Button(action: onClose) { Icon(.x, size: 17).frame(width: 30, height: 30) }.buttonStyle(.plain).help("关闭浏览器")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

/// 标签条（多于一个标签时显示）。
struct BrowserTabStrip: View {
    @ObservedObject var browser: BrowserController
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(browser.tabs.enumerated()), id: \.element.id) { i, t in
                    BrowserTabChip(browser: browser, tab: t, index: i + 1, selected: t.id == browser.currentId)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
    }
}

struct BrowserTabChip: View {
    @ObservedObject var browser: BrowserController
    @ObservedObject var tab: BrowserTab
    var index: Int
    var selected: Bool
    var body: some View {
        HStack(spacing: 4) {
            Text(tab.displayTitle)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? LC.text : LC.text2)
                .lineLimit(1)
                .frame(maxWidth: 140, alignment: .leading)
            Button { browser.close(tab) } label: { Icon(.x, size: 11).frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .foregroundColor(LC.text2)
                .help("关闭标签页")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? LC.bg2 : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? LC.separator : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { browser.select(tab) }
        .help("[\(index)] \(tab.urlText)")
    }
}

struct BrowserProgress: View {
    @ObservedObject var tab: BrowserTab
    var body: some View {
        if tab.loading {
            GeometryReader { g in
                Rectangle().fill(LC.accent).frame(width: g.size.width * max(0.05, tab.progress), height: 2)
            }
            .frame(height: 2)
            .allowsHitTesting(false)
        }
    }
}

/// AI 操作条、授权条、弹窗条。
struct BrowserBars: View {
    @ObservedObject var browser: BrowserController
    @State var promptText = ""

    var body: some View {
        VStack(spacing: 0) {
            if browser.takeover {
                bar(icon: .user, text: "你正在操作浏览器，AI 已暂停", tint: LC.text2) {
                    barButton("交还", primary: true) { browser.setTakeover(false) }
                }
            } else if let t = browser.aiText {
                bar(icon: .bot, text: "AI 正在操作：\(t)", tint: LC.accent) {
                    barButton("停止") { browser.stopAI() }
                    barButton("接管") { browser.setTakeover(true) }
                }
            }
            if let r = browser.authRequests.first {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Icon(.shield, size: 16).foregroundColor(LC.warning)
                        Text("Limon 想访问 ").font(.lcBody) + Text(r.site).font(.system(size: LC.bodySize, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    flow {
                        barButton("仅这次") { browser.answer(r, .once) }
                        barButton("本会话") { browser.answer(r, .session) }
                        barButton("一直允许", primary: true) { browser.answer(r, .always) }
                        barButton("拒绝", danger: true) { browser.answer(r, .deny) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(LC.warning.opacity(0.12))
                .overlay(Rectangle().fill(LC.separator).frame(height: 1), alignment: .bottom)
            }
            if let d = browser.dialog {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Icon(.alertCircle, size: 16).foregroundColor(LC.text2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("网页\(d.kindName)").font(.lcSmall).foregroundColor(LC.text2)
                            Text(d.message.isEmpty ? " " : d.message).font(.lcBody).foregroundColor(LC.text).lineLimit(6).textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                    }
                    if d.kind == .prompt {
                        TextField("", text: $promptText).fieldBox()
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        if d.kind != .alert { barButton("取消") { browser.resolveDialog(accept: false, text: nil) } }
                        barButton("确定", primary: true) { browser.resolveDialog(accept: true, text: promptText) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(LC.bg2)
                .overlay(Rectangle().fill(LC.separator).frame(height: 1), alignment: .bottom)
                .onAppear { promptText = d.defaultText }
                .id(d.id)
            }
        }
    }

    @ViewBuilder func flow<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { c() }
                VStack(alignment: .leading, spacing: 6) { c() }
            }
        }
    }

    func bar<B: View>(icon: IconName, text: String, tint: Color, @ViewBuilder buttons: () -> B) -> some View {
        HStack(spacing: 8) {
            Icon(icon, size: 15).foregroundColor(tint)
            Text(text).font(.system(size: 13, weight: .medium)).foregroundColor(LC.text).lineLimit(2)
            Spacer(minLength: 4)
            buttons()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(LC.lemon.opacity(0.16))
        .overlay(Rectangle().fill(LC.separator).frame(height: 1), alignment: .bottom)
    }

    func barButton(_ title: String, primary: Bool = false, danger: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: primary ? .semibold : .medium))
                .foregroundColor(primary ? LC.onLemon : (danger ? LC.danger : LC.text))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(primary ? LC.lemon : LC.bg))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(primary ? Color.clear : LC.separator, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// 宽屏（Mac、iPad）会话右侧的浏览器面板，左边缘可拖动调宽度。
struct BrowserSideSlot: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var browser: BrowserController
    var total: CGFloat
    @AppStorage("browser.panelWidth") var width: Double = 520
    @State var dragStart: Double?

    var body: some View {
        if browser.panelOpen && browser.enabled && !store.compact {
            let w = clamp(width)
            HStack(spacing: 0) {
                handle
                BrowserPanel(browser: browser) { browser.panelOpen = false }
                    .frame(width: w)
            }
            .transition(.move(edge: .trailing))
        }
    }

    func clamp(_ v: Double) -> CGFloat {
        let maxW = max(360, Double(total) - 420)
        return CGFloat(min(max(v, 360), maxW))
    }

    var handle: some View {
        Rectangle()
            .fill(LC.separator)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    #if os(macOS)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    #endif
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { g in
                                if dragStart == nil { dragStart = Double(clamp(width)) }
                                width = Double(clamp((dragStart ?? width) - Double(g.translation.width)))
                            }
                            .onEnded { _ in dragStart = nil }
                    )
            )
    }
}

/// 手机：全屏浏览器页。
struct BrowserFullPage: View {
    @ObservedObject var browser: BrowserController
    var body: some View {
        BrowserPanel(browser: browser) { browser.pageShown = false }
            .background(LC.bg.ignoresSafeArea())
    }
}

/// 手机对话页顶部：「AI 正在使用浏览器」，点开浏览器页。
struct BrowserAITip: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var browser: BrowserController
    var body: some View {
        if store.compact && browser.enabled && !browser.pageShown && (browser.aiText != nil || !browser.authRequests.isEmpty || browser.dialog != nil) {
            Button { browser.pageShown = true } label: {
                HStack(spacing: 8) {
                    Icon(.globe, size: 15).foregroundColor(LC.accent)
                    Text(browser.authRequests.isEmpty ? "AI 正在使用浏览器" : "AI 想访问 \(browser.authRequests[0].site)，需要你允许")
                        .font(.system(size: 13, weight: .medium)).foregroundColor(LC.text).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("查看").font(.system(size: 13)).foregroundColor(LC.text2)
                    Chevron()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(LC.lemon.opacity(0.16))
                .overlay(Rectangle().fill(LC.separator).frame(height: 1), alignment: .bottom)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// 会话页顶栏的「浏览器」按钮。
struct BrowserToolbarButton: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var browser: BrowserController
    var body: some View {
        if browser.enabled {
            Button {
                if store.compact { browser.pageShown = true } else { withAnimation(.easeOut(duration: 0.2)) { browser.panelOpen.toggle() } }
            } label: { Icon(.globe, size: 18) }
                .help("浏览器")
        }
    }
}

// MARK: 设置

/// 设置里的「内置浏览器」分组。
struct BrowserSettingsCard: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var browser: BrowserController
    @State var confirmClear = false

    var body: some View {
        Card("内置浏览器") {
            CardRow(icon: .globe, title: "内置浏览器") {
                InfoButton(text: "打开后，AI 可以在这台设备的内置浏览器里打开网页、查看和操作，你能看着它操作并随时接管或停止。每台设备单独设置。")
                Toggle("", isOn: $browser.enabled).labelsHidden().toggleStyle(.switch).tint(LC.accent)
            }
            RowDivider()
            NavigationLink { BrowserSitesView(browser: browser) } label: {
                CardRow(icon: .shieldCheck, title: "已允许的网站", subtitle: browser.alwaysSites.isEmpty ? nil : "\(browser.alwaysSites.count) 个") { Chevron() }
            }
            .buttonStyle(.plain)
            RowDivider()
            Button { confirmClear = true } label: { CardRow(icon: .trash, title: "清除内置浏览器数据", danger: true) }
                .buttonStyle(.plain)
        }
        .alert("清除内置浏览器数据", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task {
                    await browser.clearData()
                    store.showToast("已清除内置浏览器数据")
                }
            }
        } message: { Text("Cookie、缓存和网站登录状态都会被清除。") }
    }
}

/// 定位开关（docs/location.md），放在内置浏览器旁边。
struct LocationSettingsCard: View {
    @ObservedObject var location: LocationController

    var body: some View {
        Card("位置") {
            CardRow(icon: .mapPin, title: "允许 AI 获取位置") {
                Toggle("", isOn: $location.enabled).labelsHidden().toggleStyle(.switch).tint(LC.accent)
            }
        }
    }
}

/// 「一直允许」的网站。
struct BrowserSitesView: View {
    @ObservedObject var browser: BrowserController
    var body: some View {
        Group {
            if browser.alwaysSites.isEmpty {
                EmptyHint(icon: .shieldCheck, text: "没有一直允许的网站")
            } else {
                PageScroll {
                    Card {
                        ForEach(Array(browser.alwaysSites.enumerated()), id: \.element) { i, s in
                            if i > 0 { RowDivider() }
                            CardRow(icon: .globe, title: s) {
                                Button { browser.removeAlways(s) } label: { Icon(.trash, size: 16) }
                                    .iconButton()
                                    .help("删除")
                            }
                        }
                    }
                }
            }
        }
        .lcPage()
        .navigationTitle("已允许的网站")
    }
}
