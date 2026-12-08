import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 输入区（docs/ui.md 3.6）。
struct Composer: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    @ObservedObject var prefs = Prefs.shared
    @State var showWorkers = false
    @State var showModels = false
    @State var showMcp = false
    @State var showPlus = false
    @State var showPermission = false
    @State var showBrowser = false
    @State var showPhotos = false
    @State var photoItems: [PhotosPickerItem] = []
    @State var showFiles = false
    @State var showCamera = false
    @State var prevText = ""
    @State var inputHeight: CGFloat = 22
    @State var focusToken = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if m.computerAllowed { workerRow }
            if !m.refs.isEmpty { refRow }
            if !m.attachments.isEmpty { attachmentStrip }
            VStack(spacing: 6) {
                input
                HStack(spacing: 6) {
                    plusMenu
                    modelButton
                    mcpButton
                    permissionMenu
                    Spacer(minLength: 4)
                    if m.queued > 0 {
                        Text(m.queued > 1 ? "排队中 \(m.queued)" : "排队中").font(.lcSmall).foregroundColor(LC.text2)
                    }
                    sendButton
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(RoundedRectangle(cornerRadius: LC.cardRadius + 4).fill(LC.bg2))
            .overlay(RoundedRectangle(cornerRadius: LC.cardRadius + 4).stroke(LC.separator, lineWidth: 1))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 9, matching: .images)
        .onChange(of: photoItems) { items in
            guard !items.isEmpty else { return }
            photoItems = []
            for it in items {
                Task {
                    if let d = try? await it.loadTransferable(type: Data.self) {
                        m.addFile(data: d, name: "", mime: ImageUtil.mime(d) ?? "image/jpeg")
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case let .success(urls) = r { for u in urls { m.addFile(url: u) } }
        }
        .sheet(isPresented: $showBrowser) {
            WorkerFileBrowser(preferred: m.workers) { refs in m.addRefs(refs) }
                .environmentObject(store)
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { d in
                showCamera = false
                if let d { m.addFile(data: d, name: "拍照.jpg", mime: "image/jpeg") }
            }
            .ignoresSafeArea()
        }
        #endif
    }

    // MARK: worker 标签行

    var workerRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(m.workers, id: \.self) { id in
                    let w = store.worker(id)
                    let online = w?.online ?? false
                    HStack(spacing: 5) {
                        Icon(OSIcon.of(w?.os ?? ""), size: 13)
                        Text(w?.name ?? "Worker").font(.system(size: 13))
                        if online { StatusDot(color: LC.green, size: 6) } else { Text("离线").font(.system(size: 11)) }
                        Button { m.toggleWorker(id) } label: { Icon(.x, size: 12) }.buttonStyle(.plain)
                    }
                    .foregroundColor(online ? LC.text : LC.text2)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Capsule().fill(LC.bg2))
                    .overlay(Capsule().stroke(LC.separator, lineWidth: 1))
                    .opacity(online ? 1 : 0.7)
                }
                Button { showWorkers = true } label: {
                    HStack(spacing: 4) {
                        Icon(.plus, size: 12)
                        Text("Worker").font(.system(size: 13))
                    }
                    .foregroundColor(LC.text2)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .overlay(Capsule().stroke(LC.separator, style: StrokeStyle(lineWidth: 1, dash: [3])))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showWorkers) {
                    PopoverPage(title: "引用 Worker") { WorkerPickerList(m: m) }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: 附件

    var attachmentStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            attachmentThumbs
            if m.computerAllowed && !m.workers.isEmpty { deliverRow }
        }
    }

    /// 「同时存到 [电脑]」：附件原文件先存到那台电脑的「下载/Limon」。
    var deliverRow: some View {
        let target = m.deliverWorker.flatMap { w in m.workers.contains(w) ? w : nil }
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { target != nil }, set: { on in m.deliverWorker = on ? (m.workers.first { store.worker($0)?.online == true } ?? m.workers.first) : nil })) {
                Text("同时存到").font(.system(size: 13)).foregroundColor(LC.text2)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(LC.accent)
            .fixedSize()
            if m.workers.count > 1 {
                Picker("", selection: Binding(get: { target ?? m.workers[0] }, set: { m.deliverWorker = $0 })) {
                    ForEach(m.workers, id: \.self) { w in Text(store.worker(w)?.name ?? "Worker").tag(w) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(target == nil)
            } else {
                Text(store.worker(m.workers[0])?.name ?? "Worker").font(.system(size: 13, weight: .medium)).foregroundColor(target != nil ? LC.text : LC.text2)
            }
            InfoButton(text: "发送时先把这条消息的全部附件（原文件）存到那台电脑的「下载/Limon」文件夹。")
        }
        .padding(.horizontal, 2)
    }

    /// 引用的电脑文件 / 文件夹。
    var refRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(m.refs) { r in
                    HStack(spacing: 5) {
                        Icon(r.isDir ? .folder : .file, size: 13)
                        Text(store.worker(r.workerId)?.name ?? "Worker").font(.system(size: 12, weight: .medium))
                        Text(r.path).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                        Button { m.refs.removeAll { $0 == r } } label: { Icon(.x, size: 12) }.buttonStyle(.plain)
                    }
                    .foregroundColor(LC.text)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Capsule().fill(LC.bg2))
                    .overlay(Capsule().stroke(LC.separator, lineWidth: 1))
                    .help(r.path)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    var attachmentThumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(m.attachments) { a in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if a.isImage, let d = a.preview, let i = ImageUtil.image(d) {
                                ImageUtil.swiftUI(i).resizable().scaledToFill()
                            } else {
                                VStack(spacing: 2) {
                                    Icon(.file, size: 18)
                                    Text(a.name).font(.system(size: 9)).lineLimit(2).multilineTextAlignment(.center)
                                }
                                .foregroundColor(LC.text2)
                                .padding(4)
                            }
                        }
                        .frame(width: 56, height: 56)
                        .background(LC.bg2)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            switch a.state {
                            case .uploading:
                                ZStack {
                                    Color.black.opacity(0.4)
                                    if a.progress > 0 {
                                        Text("\(Int(a.progress * 100))%").font(.system(size: 11, weight: .semibold)).foregroundColor(.white)
                                    } else {
                                        Spinner(size: 16).foregroundColor(.white)
                                    }
                                    VStack {
                                        Spacer()
                                        GeometryReader { g in
                                            Rectangle().fill(LC.lemon).frame(width: g.size.width * a.progress, height: 3)
                                        }
                                        .frame(height: 3)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            case .failed: RoundedRectangle(cornerRadius: 8).stroke(LC.danger, lineWidth: 2)
                            case .done: RoundedRectangle(cornerRadius: 8).stroke(LC.separator, lineWidth: 1)
                            }
                        }
                        Button { m.removeAttachment(a) } label: {
                            Icon(.x, size: 10, weight: 3)
                                .foregroundColor(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                    }
                    .help(a.name)
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 2)
        }
    }

    // MARK: 输入框

    /// 输入框提示跟着回复者：默认智能体是 Limon，自定义智能体用它的名字。
    var placeholder: String {
        let name = m.agent.map { $0.input.name.isEmpty ? "智能体" : $0.input.name } ?? "Limon"
        return "给 \(name) 发消息"
    }

    @ViewBuilder var input: some View {
        #if os(macOS)
        MacTextInput(text: $m.text, height: $inputHeight, placeholder: placeholder, sendOnEnter: prefs.sendKey != "cmdEnter",
                     onSend: { m.send() }, onPasteImage: { m.pasteImage() }, focusToken: focusToken)
            .frame(height: inputHeight)
            .onChange(of: m.text) { atCheck($0) }
            .onAppear { focusToken += 1 }
        #else
        TextField(placeholder, text: $m.text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.lcBody)
            .lineLimit(1...8)
            .onChange(of: m.text) { atCheck($0) }
            .onSubmit { m.send() }
        #endif
    }

    /// 打 @ 弹出 worker 选择。
    func atCheck(_ t: String) {
        defer { prevText = m.text }
        guard t.count == prevText.count + 1, t.hasSuffix("@"), t.hasPrefix(prevText) else { return }
        m.text = String(t.dropLast())
        showWorkers = true
    }

    // MARK: 下方一行

    /// 「+」：相册 / 拍照 / 文件 / 粘贴图片（用弹出层而不是系统菜单：菜单里画不了线条图标）。
    var plusMenu: some View {
        Button { showPlus = true } label: {
            Icon(.plus, size: 18).foregroundColor(LC.text2).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("添加图片或文件")
        .popover(isPresented: $showPlus) {
            VStack(alignment: .leading, spacing: 0) {
                plusItem(.upload, "上传文件") { showFiles = true }
                if m.computerAllowed && store.workers.contains(where: \.online) { plusItem(.folder, "从电脑选择") { showBrowser = true } }
                plusItem(.image, "相册") { showPhotos = true }
                #if os(iOS)
                if UIImagePickerController.isSourceTypeAvailable(.camera) { plusItem(.camera, "拍照") { showCamera = true } }
                #endif
                if Platform.pasteboardHasImage { plusItem(.clipboard, "粘贴图片") { _ = m.pasteImage() } }
            }
            .padding(.vertical, 6)
            .frame(width: 200)
            .lcPopoverCompact()
        }
    }

    func plusItem(_ icon: IconName, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button {
            showPlus = false
            // 等弹出层收起再弹系统选择器
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
        } label: {
            HStack(spacing: 10) {
                Icon(icon, size: 16).foregroundColor(LC.text2)
                Text(title).font(.lcBody).foregroundColor(LC.text)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var modelButton: some View {
        let mi = store.model(m.model)
        return Button { showModels = true } label: {
            HStack(spacing: 4) {
                Text(mi?.name ?? (store.models.first { !$0.isImage }?.name ?? "选择模型")).font(.system(size: 13)).lineLimit(1)
                if mi?.vision == true { Icon(.eye, size: 12) }
                if mi?.isImage == true { Icon(.image, size: 12) }
                Icon(.chevronDown, size: 12)
            }
            .foregroundColor(LC.text2)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(LC.separator.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("模型")
        .popover(isPresented: $showModels) {
            PopoverPage(title: "模型") { ModelPickerList(m: m) { showModels = false } }
        }
    }

    var mcpButton: some View {
        Button { showMcp = true } label: {
            HStack(spacing: 4) {
                Icon(.puzzle, size: 14)
                Text(m.mcpGroups.isEmpty ? "MCP" : "MCP \(m.enabledMcpCount)").font(.system(size: 13))
            }
            .foregroundColor(LC.text2)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(LC.separator.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("MCP 开关")
        .popover(isPresented: $showMcp) {
            PopoverPage(title: "MCP") { McpPanelList(m: m) }
                .task { await m.loadMcp() }
        }
        .task(id: m.workers) { await m.loadMcp() }
    }

    var permissionMenu: some View {
        Button { showPermission = true } label: {
            HStack(spacing: 4) {
                Icon(m.permission.icon, size: 14)
                Text(m.permission.short).font(.system(size: 13))
            }
            .foregroundColor(LC.text2)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(LC.separator.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("权限档位")
        .popover(isPresented: $showPermission) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Permission.allCases) { p in
                    Button {
                        m.setPermission(p)
                        showPermission = false
                    } label: {
                        HStack(spacing: 10) {
                            Icon(p.icon, size: 16).foregroundColor(LC.text2)
                            Text(p.label).font(.lcBody).foregroundColor(LC.text)
                            Spacer()
                            if m.permission == p { Icon(.check, size: 15).foregroundColor(LC.accent) }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            .frame(width: 230)
            .lcPopoverCompact()
        }
    }

    @ViewBuilder var sendButton: some View {
        if m.busy && !m.canSend {
            Button { m.stop() } label: {
                RoundedRectangle(cornerRadius: 3).fill(LC.bg).frame(width: 11, height: 11)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(LC.text))
            }
            .buttonStyle(.plain)
            .help("停止")
        } else {
            Button { m.send() } label: {
                Icon(.arrowUp, size: 18, weight: 2.5)
                    .foregroundColor(m.canSend ? LC.onLemon : LC.text2)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(m.canSend ? LC.lemon : LC.separator))
            }
            .buttonStyle(.plain)
            .disabled(!m.canSend)
            .help("发送")
        }
    }
}

/// 弹出层容器（手机上自动变成底部弹出页）。
struct PopoverPage<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(LC.text2)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            ScrollView { content.padding(.bottom, 8) }
        }
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 420, minHeight: 120, idealHeight: 360, maxHeight: 520)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

/// worker 多选列表（显示在线状态）。
struct WorkerPickerList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    var body: some View {
        VStack(spacing: 0) {
            if store.workers.isEmpty {
                Text("没有分配给你的 Worker").font(.lcBody).foregroundColor(LC.text2).padding(16)
            }
            ForEach(Array(store.workers.enumerated()), id: \.element.id) { i, w in
                if i > 0 { RowDivider() }
                Button { m.toggleWorker(w.id) } label: {
                    HStack(spacing: 10) {
                        Icon(OSIcon.of(w.os), size: 18).foregroundColor(LC.text2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.name).font(.lcBody).foregroundColor(LC.text)
                            HStack(spacing: 4) {
                                StatusDot(color: w.online ? LC.green : LC.text2.opacity(0.5), size: 6)
                                Text(w.online ? "在线" : "离线").font(.lcSmall).foregroundColor(LC.text2)
                            }
                        }
                        Spacer()
                        if m.workers.contains(w.id) { Icon(.check, size: 16).foregroundColor(LC.accent) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 模型选择：按供应商分组，带「看图」「画图」标记。
struct ModelPickerList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    var onPick: () -> Void
    var groups: [(String, [ModelInfo])] {
        var out: [(String, [ModelInfo])] = []
        for mi in store.models {
            if let i = out.firstIndex(where: { $0.0 == mi.providerName }) { out[i].1.append(mi) } else { out.append((mi.providerName, [mi])) }
        }
        return out
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.models.isEmpty {
                Text("没有可用的模型，请联系管理员").font(.lcBody).foregroundColor(LC.text2).padding(16)
            }
            ForEach(groups, id: \.0) { g in
                Text(g.0).font(.system(size: 12, weight: .semibold)).foregroundColor(LC.text2)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                ForEach(g.1) { mi in
                    Button {
                        m.setModel(mi.ref)
                        onPick()
                    } label: {
                        HStack(spacing: 8) {
                            Text(mi.name).font(.lcBody).foregroundColor(LC.text).lineLimit(1)
                            if mi.vision { Tag(text: "看图") }
                            if mi.isImage { Tag(text: "画图", color: LC.accent) }
                            Spacer()
                            if m.model == mi.ref { Icon(.check, size: 16).foregroundColor(LC.accent) }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !m.efforts.isEmpty {
                RowDivider().padding(.top, 6)
                Text("思考等级").font(.system(size: 12, weight: .semibold)).foregroundColor(LC.text2)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                ForEach([""] + m.efforts, id: \.self) { e in
                    Button { m.setReasoningEffort(e) } label: {
                        HStack(spacing: 8) {
                            Text(Effort.label(e)).font(.lcBody).foregroundColor(LC.text).lineLimit(1)
                            Spacer()
                            if m.reasoningEffort == e { Icon(.check, size: 16).foregroundColor(LC.accent) }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// MCP 开关：按「服务器」与每台引用的 worker 分组。
struct McpPanelList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var m: SessionModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if m.mcpGroups.isEmpty {
                Text(m.mcpLoading ? "正在加载…" : "没有可用的 MCP").font(.lcBody).foregroundColor(LC.text2).padding(16)
            }
            ForEach(m.mcpGroups) { g in
                Text(g.title).font(.system(size: 12, weight: .semibold)).foregroundColor(LC.text2)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                if g.items.isEmpty {
                    Text("这台 Worker 没有 MCP").font(.lcSmall).foregroundColor(LC.text2).padding(.horizontal, 14).padding(.bottom, 6)
                }
                ForEach(g.items) { it in
                    Toggle(isOn: Binding(get: { !m.disabledMcp.contains(it.id) }, set: { m.setMcp(it.id, on: $0) })) {
                        HStack(spacing: 8) {
                            StatusDot(color: McpState.color(it.status.state), size: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(it.name).font(.lcBody).foregroundColor(LC.text)
                                Text(McpState.text(it.status, enabled: it.enabled)).font(.lcSmall).foregroundColor(LC.text2).lineLimit(1)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(LC.accent)
                    .disabled(!it.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
            }
        }
    }
}

enum McpState {
    static func color(_ s: String) -> Color {
        switch s {
        case "connected": return LC.green
        case "connecting": return LC.warning
        case "error": return LC.danger
        default: return LC.text2.opacity(0.5)
        }
    }

    static func text(_ st: McpStatus, enabled: Bool) -> String {
        if !enabled { return "已停用" }
        switch st.state {
        case "connected": return "已连接 · \(st.tools?.count ?? 0) 个工具"
        case "connecting": return "正在连接"
        case "error": return "出错" + ((st.error?.isEmpty == false) ? "：" + st.error! : "")
        case "disabled": return "已停用"
        case "offline": return "Worker 离线"
        default: return st.state
        }
    }
}

#if os(macOS)
/// Mac 输入框：Enter 发送、Shift+Enter 换行（可在设置里改成 ⌘Enter 发送），粘贴图片变成附件，最多 8 行后滚动。
struct MacTextInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var sendOnEnter: Bool
    var onSend: () -> Void
    var onPasteImage: () -> Bool
    var focusToken: Int

    func makeCoordinator() -> Coord { Coord(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = ComposerTextView(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = NSFont.systemFont(ofSize: LC.bodySize)
        tv.textColor = NSColor.labelColor
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.delegate = context.coordinator
        tv.placeholder = placeholder
        tv.coord = context.coordinator
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        sv.borderType = .noBorder
        context.coordinator.tv = tv
        tv.string = text
        DispatchQueue.main.async { context.coordinator.recalc() }
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.tv else { return }
        if tv.string != text {
            tv.string = text
            context.coordinator.recalc()
            tv.needsDisplay = true
        }
        if tv.placeholder != placeholder {
            tv.placeholder = placeholder
            tv.needsDisplay = true
        }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    final class Coord: NSObject, NSTextViewDelegate {
        var parent: MacTextInput
        weak var tv: ComposerTextView?
        var focusToken = -1
        init(_ p: MacTextInput) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv else { return }
            parent.text = tv.string
            recalc()
        }

        func recalc() {
            guard let tv, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let line = (tv.font?.boundingRectForFont.height ?? 18).rounded(.up)
            let used = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            let h = min(max(used, line + 4), line * 8 + 4)
            if abs(h - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = h }
            }
        }

        /// 返回 true 表示已处理。
        func key(_ e: NSEvent) -> Bool {
            guard e.keyCode == 36 || e.keyCode == 76, let tv, !tv.hasMarkedText() else { return false }
            let f = e.modifierFlags.intersection([.shift, .command, .option, .control])
            if parent.sendOnEnter {
                if f.isEmpty { parent.onSend(); return true }
                if f == .command { parent.onSend(); return true }
                if f.contains(.shift) || f.contains(.option) { tv.insertNewlineIgnoringFieldEditor(nil); return true }
            } else if f == .command {
                parent.onSend()
                return true
            }
            return false
        }

        func paste() -> Bool {
            let pb = NSPasteboard.general
            let hasFile = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            if pb.string(forType: .string) != nil && !hasFile { return false }
            return parent.onPasteImage()
        }
    }
}

final class ComposerTextView: NSTextView {
    weak var coord: MacTextInput.Coord?
    var placeholder = ""

    override func keyDown(with e: NSEvent) {
        if coord?.key(e) == true { return }
        super.keyDown(with: e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if window?.firstResponder === self, e.keyCode == 36 || e.keyCode == 76, coord?.key(e) == true { return true }
        return super.performKeyEquivalent(with: e)
    }

    override func paste(_ sender: Any?) {
        if coord?.paste() == true { return }
        pasteAsPlainText(sender)
    }

    override func draw(_ r: NSRect) {
        super.draw(r)
        if string.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: LC.bodySize), .foregroundColor: NSColor.placeholderTextColor]
            (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: attrs)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}
#else
/// 拍照。
struct CameraPicker: UIViewControllerRepresentable {
    var done: (Data?) -> Void
    func makeCoordinator() -> Coord { Coord(done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (Data?) -> Void
        init(_ d: @escaping (Data?) -> Void) { done = d }
        func imagePickerController(_ p: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = info[.originalImage] as? UIImage
            done(img.flatMap { ImageUtil.jpeg($0, maxSide: 4096) })
        }
        func imagePickerControllerDidCancel(_ p: UIImagePickerController) { done(nil) }
    }
}
#endif
