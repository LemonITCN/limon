import SwiftUI
import UniformTypeIdentifiers

/// 会话页（docs/ui.md 3.6）：顶栏、对话区（渲染器）、输入区；宽屏 ≥ 1200 可开右侧「会话设置」面板。
struct SessionPage: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    @Environment(\.colorScheme) var scheme
    @State var showSettingsSheet = false
    @State var showPanel = false
    @State var renaming: Session?
    @State var deleting: Session?
    @State var dropping = false
    @State var width: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                BrowserAITip(browser: store.browser)
                ZStack {
                    RendererView(bridge: m.bridge)
                    if m.isNew && m.isEmpty { examples }
                }
                Composer(m: m)
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: LC.cardRadius)
                        .stroke(LC.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(LC.accent.opacity(0.06))
                        .overlay(Text("松开添加附件").font(.lcBody).foregroundColor(LC.text))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            if showPanel && width >= 1200 {
                Rectangle().fill(LC.separator).frame(width: 1)
                SessionSettingsPanel(m: m)
                    .frame(width: 320)
                    .background(LC.bg)
            }
        }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 } })
        .lcPage()
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            handleDrop(providers)
            return true
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(m.title)
        .toolbar { toolbar }
        .onAppear {
            m.bridge.setTheme(dark: scheme == .dark, compact: store.compact)
            m.activate()
        }
        .onDisappear { m.deactivate() }
        .onChange(of: scheme) { s in m.bridge.setTheme(dark: s == .dark, compact: store.compact) }
        .onChange(of: store.compact) { c in m.bridge.setTheme(dark: scheme == .dark, compact: c) }
        // 智能体列表晚到时补发回复者的名字与颜色
        .onReceive(store.$agents) { _ in m.pushAssistant() }
        .sheet(isPresented: $showSettingsSheet) {
            NavigationStack {
                SessionSettingsPanel(m: m)
                    .navigationTitle("会话设置")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { showSettingsSheet = false } }
                    }
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #else
            .frame(minWidth: 420, minHeight: 520)
            #endif
        }
        .sessionActions(renaming: $renaming, deleting: $deleting)
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .principal) {
            Button { if let s = m.session { renaming = s } } label: {
                HStack(spacing: 6) {
                    if let a = m.agent { AgentBadge(icon: a.input.icon, color: a.input.color, size: 20) } else if m.isDefaultAgent && !m.isNew { Mascot(size: 20) }
                    Text(m.title).font(.system(size: 16, weight: .semibold)).foregroundColor(LC.text).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .disabled(m.session == nil)
        }
        #else
        ToolbarItem(placement: .navigation) {
            if let a = m.agent {
                AgentBadge(icon: a.input.icon, color: a.input.color, size: 22).help(a.input.name)
            } else if m.isDefaultAgent && !m.isNew {
                Mascot(size: 22).help("Limon")
            }
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            BrowserToolbarButton(browser: store.browser)
            Button {
                if width >= 1200 { showPanel.toggle() } else { showSettingsSheet = true }
            } label: { Icon(.sliders, size: 18) }
                .help("会话设置")
            if let s = m.session {
                Menu {
                    Button("重命名") { renaming = s }
                    Button(s.pinned ? "取消置顶" : "置顶") { store.togglePin(s) }
                    Divider()
                    Button("删除会话", role: .destructive) { deleting = s }
                } label: { IconImage.image(.more, size: 18) }
                    .help("更多")
            }
        }
    }

    /// 新会话空白页：智能体选择、开场白与示例问题、无痕开关（docs/ui.md 6.1）。
    var examples: some View {
        let a = m.agent
        let list: [String] = {
            if let a, !a.input.examples.isEmpty { return Array(a.input.examples.prefix(6)) }
            return m.workers.isEmpty
                ? ["用通俗的话解释一下什么是 TLS 证书指纹", "帮我写一封简短的请假邮件", "用 Python 写一个批量重命名文件的脚本"]
                : ["看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹"]
        }()
        let greeting = a.map { $0.input.greeting.isEmpty ? $0.input.name : $0.input.greeting } ?? (m.workers.isEmpty ? "有什么可以帮你？" : "让 Worker 帮你做点什么")
        return ScrollView {
            VStack(spacing: 16) {
                AgentPicker(m: m)
                Spacer(minLength: 12)
                if let a { AgentBadge(icon: a.input.icon, color: a.input.color, size: 48) } else { Mascot(size: 96) }
                Text(greeting).font(.lcTitle).foregroundColor(LC.text).multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    ForEach(list, id: \.self) { e in
                        Button { m.text = e } label: {
                            HStack {
                                Text(e).font(.lcBody).foregroundColor(LC.text).multilineTextAlignment(.leading)
                                Spacer()
                                Icon(.arrowUp, size: 14).rotationEffect(.degrees(45)).foregroundColor(LC.text2)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: LC.cardRadius).fill(LC.bg2))
                            .overlay(RoundedRectangle(cornerRadius: LC.cardRadius).stroke(LC.separator, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 420)
                if a?.input.capabilities.memory ?? true {
                    Toggle(isOn: Binding(get: { m.incognito }, set: { m.incognito = $0 })) {
                        HStack(spacing: 6) {
                            Icon(.eye, size: 14)
                            Text("无痕").font(.lcBody)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(LC.accent)
                    .fixedSize()
                    .help("不使用、也不写入记忆")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(LC.bg)
    }

    func handleDrop(_ providers: [NSItemProvider]) {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { m.addFile(url: url) } }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { m.addFile(data: data, name: "图片", mime: ImageUtil.mime(data) ?? "image/png") } }
                }
            }
        }
    }
}

/// 会话设置：引用的 worker、MCP 开关、模型、档位（手机为底部弹出页，宽屏为右侧面板）。
struct SessionSettingsPanel: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if m.computerAllowed { Card("引用的 Worker") { WorkerPickerList(m: m) } }
                Card("模型") { ModelPickerList(m: m, onPick: {}) }
                Card("权限档位") {
                    ForEach(Array(Permission.allCases.enumerated()), id: \.element) { i, p in
                        if i > 0 { RowDivider() }
                        Button { m.setPermission(p) } label: {
                            CardRow(icon: p.icon, title: p.label) {
                                if m.permission == p { Icon(.check, size: 16).foregroundColor(LC.accent) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Card("MCP") { McpPanelList(m: m) }
                if store.me?.webSearchAvailable == true && (m.agent?.input.capabilities.web ?? true) {
                    Card("联网") {
                        memToggle("联网搜索", "需要时上网搜索最新信息，回答会注明来源；关闭后你发来的网址仍可打开", m.webSearch) { m.session == nil ? (m.webSearch = $0) : m.setWebSearch($0) }
                    }
                }
                if m.agent?.input.capabilities.memory ?? true {
                    Card("记忆") {
                        memToggle("使用记忆", "对话里带上记忆、可以查记忆", m.useMemory) { m.session == nil ? (m.useMemory = $0) : m.setUseMemory($0) }
                        RowDivider()
                        memToggle("贡献记忆", "这个会话可以写入记忆、参与后台整理", m.contributeMemory) { m.session == nil ? (m.contributeMemory = $0) : m.setContributeMemory($0) }
                    }
                }
            }
            .padding(16)
        }
        .lcPage()
        .task { await m.loadMcp() }
    }

    func memToggle(_ t: String, _ sub: String, _ v: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { v }, set: set)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(.lcBody)
                Text(sub).font(.lcSmall).foregroundColor(LC.text2)
            }
        }
        .toggleStyle(.switch).tint(LC.accent)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

/// 新会话顶部的智能体选择（默认「Limon」+ 我能用的智能体）。
struct AgentPicker: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                item(nil)
                ForEach(store.agents) { a in item(a) }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
        .frame(maxWidth: 720)
        .task { if store.agents.isEmpty { await store.loadAgents() } }
    }

    func item(_ a: AgentDef?) -> some View {
        let on = m.agentId == a?.id
        return Button { m.selectAgent(a) } label: {
            HStack(spacing: 8) {
                if let a { AgentBadge(icon: a.input.icon, color: a.input.color, size: 30) } else { Mascot(size: 30) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(a?.input.name ?? "Limon").font(.system(size: 13, weight: .semibold)).foregroundColor(LC.text).lineLimit(1)
                        if a?.isSystem == true { Tag(text: "系统") }
                    }
                    Text(a.map { $0.input.description.isEmpty ? " " : $0.input.description } ?? "默认智能体")
                        .font(.lcSmall).foregroundColor(LC.text2).lineLimit(1)
                }
                .frame(maxWidth: 150, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: LC.cardRadius).fill(on ? LC.lemon.opacity(0.18) : LC.bg2))
            .overlay(RoundedRectangle(cornerRadius: LC.cardRadius).stroke(on ? LC.accent : LC.separator, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
