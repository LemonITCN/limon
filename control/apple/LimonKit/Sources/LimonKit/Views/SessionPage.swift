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
                Text(m.title).font(.system(size: 16, weight: .semibold)).foregroundColor(LC.text).lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(m.session == nil)
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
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

    var examples: some View {
        let list = m.workers.isEmpty
            ? ["用通俗的话解释一下什么是 TLS 证书指纹", "帮我写一封简短的请假邮件", "用 Python 写一个批量重命名文件的脚本"]
            : ["看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹"]
        return VStack(spacing: 14) {
            Logo(size: 48).opacity(0.9)
            Text(m.workers.isEmpty ? "有什么可以帮你？" : "让 Worker 帮你做点什么").font(.lcTitle).foregroundColor(LC.text)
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
        }
        .padding(24)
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
                Card("引用的 Worker") { WorkerPickerList(m: m) }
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
            }
            .padding(16)
        }
        .lcPage()
        .task { await m.loadMcp() }
    }
}
