import SwiftUI
import UniformTypeIdentifiers

// 设置里的「智能体」「Skills」「记忆」「指令」（docs/ui.md 6.3）。

private func fieldLabel(_ s: String) -> some View {
    Text(s).font(.system(size: 13, weight: .medium)).foregroundColor(LC.text2)
}

private struct BigEditor: View {
    @Binding var text: String
    var mono = false
    var minHeight: CGFloat = 140
    var body: some View {
        TextEditor(text: $text)
            .font(mono ? .system(size: LC.bodySize, design: .monospaced) : .lcBody)
            .scrollContentBackground(.hidden)
            .frame(minHeight: minHeight)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2))
            .overlay(RoundedRectangle(cornerRadius: LC.controlRadius).stroke(LC.separator, lineWidth: 1))
    }
}

// MARK: 智能体

struct AgentsView: View {
    @EnvironmentObject var store: AppStore
    @State var editing: AgentEditTarget?

    var body: some View {
        PageScroll {
            let sys = store.agents.filter(\.isSystem)
            let mine = store.agents.filter { !$0.isSystem }
            if !sys.isEmpty {
                Card("系统") { rows(sys) }
            }
            Card("我的", trailing: AnyView(
                Button { editing = AgentEditTarget(agent: nil) } label: {
                    HStack(spacing: 4) { Icon(.plus, size: 13); Text("新建") }.font(.lcBody).foregroundColor(LC.accent)
                }.buttonStyle(.plain)
            )) {
                if mine.isEmpty { Text("还没有自己的智能体").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                rows(mine)
            }
        }
        .navigationTitle("智能体")
        .task { await store.loadAgents() }
        .refreshable { await store.loadAgents() }
        .sheet(item: $editing) { t in AgentEditView(agent: t.agent).environmentObject(store) }
    }

    @ViewBuilder func rows(_ list: [AgentDef]) -> some View {
        ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
            if i > 0 { RowDivider() }
            HStack(spacing: 12) {
                AgentBadge(icon: a.input.icon, color: a.input.color, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(a.input.name).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text)
                        if a.isSystem { Tag(text: "系统") }
                    }
                    if !a.input.description.isEmpty { Text(a.input.description).font(.lcSmall).foregroundColor(LC.text2).lineLimit(1) }
                }
                Spacer()
                Button("开新会话") { store.newSession(agentId: a.id) }
                    .buttonStyle(.plain).foregroundColor(LC.accent).font(.system(size: 13, weight: .medium))
                if a.editable {
                    Button { editing = AgentEditTarget(agent: a) } label: { Icon(.pencil, size: 15) }.iconButton().help("编辑")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

struct AgentEditTarget: Identifiable {
    let id = UUID()
    var agent: AgentDef?
}

struct AgentEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var agent: AgentDef?
    @State var a = AgentInput()
    @State var mono = false
    @State var mcpList: [McpServer] = []
    @State var skillList: [Skill] = []
    @State var busy = false
    @State var error: String?
    @State var confirmDelete = false
    @State var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        AgentBadge(icon: a.icon, color: a.color, size: 44)
                        TextField("名字", text: $a.name).fieldBox()
                    }
                    fieldLabel("图标")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 6)], spacing: 6) {
                        ForEach(AgentIcons.all, id: \.0) { n in
                            Button { a.icon = n.0 } label: {
                                AgentBadge(icon: n.0, color: a.icon == n.0 ? a.color : "gray", size: 34)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(a.icon == n.0 ? LC.accent : Color.clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .help(n.0)
                        }
                    }
                    fieldLabel("颜色")
                    HStack(spacing: 8) {
                        ForEach(AgentIcons.colors, id: \.0) { c in
                            Button { a.color = c.0 } label: {
                                Circle().fill(LC.fixed(c.1)).frame(width: 24, height: 24)
                                    .overlay(Circle().stroke(LC.text, lineWidth: a.color == c.0 ? 2 : 0).padding(-3))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    fieldLabel("简介")
                    TextField("一行话说明它做什么", text: $a.description).fieldBox()
                    HStack {
                        fieldLabel("提示词")
                        Spacer()
                        Toggle("等宽", isOn: $mono).toggleStyle(.switch).controlSize(.mini).font(.lcSmall).fixedSize()
                    }
                    BigEditor(text: $a.prompt, mono: mono, minHeight: 180)
                    fieldLabel("默认模型")
                    Picker("", selection: Binding(get: { a.model.map { $0.providerId + "/" + $0.modelId } ?? "" }, set: { v in a.model = store.models.first { $0.id == v }?.ref })) {
                        Text("沿用上次").tag("")
                        ForEach(store.models) { m in Text(m.providerName + " · " + m.name).tag(m.id) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                    fieldLabel("默认档位")
                    Picker("", selection: Binding(get: { a.permission?.rawValue ?? "" }, set: { a.permission = Permission(rawValue: $0) })) {
                        Text("沿用上次").tag("")
                        ForEach(Permission.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    Card("能力") {
                        tg("操作电脑", "Worker 工具与 Worker 上的 MCP", $a.capabilities.computer)
                        RowDivider()
                        tg("联网", "抓取网页", $a.capabilities.web)
                        RowDivider()
                        tg("画图", "生成图片", $a.capabilities.draw)
                        RowDivider()
                        tg("记忆", "读写记忆", $a.capabilities.memory)
                    }
                    pickAll("MCP", all: "我能用的全部", sel: $a.mcp, items: mcpList.map { ($0.id, $0.name) })
                    pickAll("Skills", all: "我启用的全部", sel: $a.skills, items: skillList.filter(\.enabled).map { ($0.id, $0.title?.isEmpty == false ? $0.title! : $0.name) })
                    if agent?.isSystem != true && a.capabilities.computer {
                        fieldLabel("默认引用的 Worker")
                        FlowRow(spacing: 6) {
                            ForEach(store.workers) { w in
                                chip(w.name, on: a.workers.contains(w.id)) {
                                    if let i = a.workers.firstIndex(of: w.id) { a.workers.remove(at: i) } else { a.workers.append(w.id) }
                                }
                            }
                            if store.workers.isEmpty { Text("没有分配给你的 Worker").font(.lcSmall).foregroundColor(LC.text2) }
                        }
                    }
                    fieldLabel("开场白")
                    TextField("新会话空白页显示", text: $a.greeting).fieldBox()
                    HStack {
                        fieldLabel("示例问题（最多 6 条）")
                        Spacer()
                        if a.examples.count < 6 {
                            Button { a.examples.append("") } label: { HStack(spacing: 4) { Icon(.plus, size: 12); Text("添加") } }
                                .buttonStyle(.plain).foregroundColor(LC.accent).font(.lcSmall)
                        }
                    }
                    ForEach(a.examples.indices, id: \.self) { i in
                        HStack {
                            TextField("示例问题", text: Binding(get: { i < a.examples.count ? a.examples[i] : "" }, set: { if i < a.examples.count { a.examples[i] = $0 } })).fieldBox()
                            Button { a.examples.remove(at: i) } label: { Icon(.x, size: 14) }.iconButton()
                        }
                    }
                    if let error { ErrorBar(text: error) }
                    if agent != nil {
                        Button { confirmDelete = true } label: { HStack(spacing: 6) { Icon(.trash, size: 14); Text("删除智能体") } }
                            .buttonStyle(SecondaryButtonStyle(danger: true))
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .lcPage()
            .navigationTitle(agent == nil ? "新建智能体" : "编辑智能体")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(busy ? "保存中…" : "保存") { save() }.disabled(busy) }
            }
            .alert("删除智能体", isPresented: $confirmDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { remove() }
            } message: { Text("已有的会话照常可用，按默认智能体处理。") }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 680)
        #endif
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let agent { a = agent.input }
        }
        .task {
            guard let api = store.api else { return }
            if let l: [McpServer] = try? await api.get("/api/mcp") { mcpList = l }
            if let l: [Skill] = try? await api.get("/api/skills") { skillList = l }
        }
    }

    func tg(_ t: String, _ sub: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(.lcBody)
                Text(sub).font(.lcSmall).foregroundColor(LC.text2)
            }
        }
        .toggleStyle(.switch).tint(LC.accent)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 13))
                .foregroundColor(on ? LC.onLemon : LC.text)
                .padding(.horizontal, 10).frame(height: 28)
                .background(Capsule().fill(on ? LC.lemon : LC.bg2))
                .overlay(Capsule().stroke(on ? Color.clear : LC.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// 「全部」或指定多选（nil = 全部）。
    @ViewBuilder func pickAll(_ title: String, all: String, sel: Binding<[String]?>, items: [(String, String)]) -> some View {
        fieldLabel(title)
        Picker("", selection: Binding(get: { sel.wrappedValue == nil }, set: { sel.wrappedValue = $0 ? nil : [] })) {
            Text(all).tag(true)
            Text("指定").tag(false)
        }
        .labelsHidden().pickerStyle(.segmented)
        if let cur = sel.wrappedValue {
            FlowRow(spacing: 6) {
                ForEach(items, id: \.0) { it in
                    chip(it.1, on: cur.contains(it.0)) {
                        var v = cur
                        if let i = v.firstIndex(of: it.0) { v.remove(at: i) } else { v.append(it.0) }
                        sel.wrappedValue = v
                    }
                }
                if items.isEmpty { Text("没有可选的").font(.lcSmall).foregroundColor(LC.text2) }
            }
        }
    }

    func save() {
        error = nil
        a.name = a.name.trimmingCharacters(in: .whitespaces)
        a.examples = a.examples.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !a.name.isEmpty else { error = "请填写名字"; return }
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let agent {
                    try await api.send("PUT", "/api/agents/\(agent.id)", a)
                } else {
                    try await api.send("POST", "/api/agents", a)
                }
                await store.loadAgents()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }

    func remove() {
        guard let api = store.api, let agent else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/agents/\(agent.id)")
                await store.loadAgents()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

// MARK: Skills

struct SkillsView: View {
    @EnvironmentObject var store: AppStore
    @State var list: [Skill] = []
    @State var loading = true
    @State var editing: SkillEditTarget?
    @State var importing = false

    var body: some View {
        PageScroll {
            let sys = list.filter(\.isSystem)
            let mine = list.filter { !$0.isSystem }
            if !sys.isEmpty { Card("系统") { rows(sys) } }
            Card("我的", trailing: AnyView(HStack(spacing: 14) {
                Button { importing = true } label: { HStack(spacing: 4) { Icon(.upload, size: 13); Text("导入") }.font(.lcBody).foregroundColor(LC.accent) }.buttonStyle(.plain)
                Button { editing = SkillEditTarget(skill: nil) } label: { HStack(spacing: 4) { Icon(.plus, size: 13); Text("新建") }.font(.lcBody).foregroundColor(LC.accent) }.buttonStyle(.plain)
            })) {
                if mine.isEmpty { Text(loading ? "正在加载…" : "还没有自己的 Skill").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                rows(mine)
            }
            HStack(spacing: 6) {
                Text("在消息开头写 /名字 直接调用").font(.lcSmall).foregroundColor(LC.text2)
                InfoButton(text: "模型会按描述自己判断要不要用某个 Skill；在消息开头写 /名字 则直接把它的说明交给模型。导入支持 Claude Code 格式的 zip（含 SKILL.md）。")
            }
        }
        .navigationTitle("Skills")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { t in SkillEditView(skill: t.skill) { await load() }.environmentObject(store) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { r in
            if case let .success(u) = r { importZip(u) }
        }
    }

    @ViewBuilder func rows(_ l: [Skill]) -> some View {
        ForEach(Array(l.enumerated()), id: \.element.id) { i, s in
            if i > 0 { RowDivider() }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(s.title?.isEmpty == false ? s.title! : s.name).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text)
                        Text("/" + s.name).font(.system(size: 12, design: .monospaced)).foregroundColor(LC.text2)
                        if !s.files.isEmpty { HStack(spacing: 2) { Icon(.paperclip, size: 11); Text("\(s.files.count)") }.font(.lcSmall).foregroundColor(LC.text2) }
                    }
                    if let d = s.description, !d.isEmpty { Text(d).font(.lcSmall).foregroundColor(LC.text2).lineLimit(2) }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { s.enabled }, set: { on in setEnabled(s, on) })).labelsHidden().toggleStyle(.switch).tint(LC.accent)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { editing = SkillEditTarget(skill: s) }
        }
    }

    func load() async {
        guard let api = store.api else { return }
        loading = true
        do { list = try await api.get("/api/skills") } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func setEnabled(_ s: Skill, _ on: Bool) {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("PUT", "/api/skills/\(s.id)/enabled", ["enabled": on])
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }

    func importZip(_ u: URL) {
        guard let api = store.api else { return }
        let access = u.startAccessingSecurityScopedResource()
        defer { if access { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u) else { store.showToast("读不了这个文件"); return }
        Task {
            do {
                _ = try await api.bytes("POST", "/api/skills/import", body: d, contentType: "application/zip")
                store.showToast("已导入")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

struct SkillEditTarget: Identifiable {
    let id = UUID()
    var skill: Skill?
}

struct SkillEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var skill: Skill?
    var onChange: () async -> Void
    @State var id: String?
    @State var name = ""
    @State var title = ""
    @State var desc = ""
    @State var body_ = ""
    @State var files: [SkillFileInfo] = []
    @State var preview = false
    @State var busy = false
    @State var error: String?
    @State var addingFile = false
    @State var confirmDelete = false
    @State var loaded = false

    var editable: Bool { skill?.editable ?? true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    fieldLabel("名字（小写字母、数字、-）")
                    TextField("例如 weekly-report", text: $name).fieldBox().lcNoAutocap().disabled(!editable)
                    fieldLabel("显示名")
                    TextField("显示名", text: $title).fieldBox().disabled(!editable)
                    fieldLabel("描述")
                    TextField("写清做什么、什么时候用", text: $desc, axis: .vertical).lineLimit(2...4).fieldBox().disabled(!editable)
                    HStack {
                        fieldLabel("正文（Markdown）")
                        Spacer()
                        Picker("", selection: $preview) {
                            Text("编辑").tag(false)
                            Text("预览").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    if preview {
                        Text((try? AttributedString(markdown: body_, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body_))
                            .font(.lcBody)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2))
                    } else {
                        BigEditor(text: $body_, mono: true, minHeight: 220).disabled(!editable)
                    }
                    Card("附件", trailing: id != nil && editable ? AnyView(
                        Button { addingFile = true } label: { HStack(spacing: 4) { Icon(.upload, size: 13); Text("上传") }.font(.lcBody).foregroundColor(LC.accent) }.buttonStyle(.plain)
                    ) : nil) {
                        if id == nil { Text("保存后可以上传附件").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                        else if files.isEmpty { Text("没有附件").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                        ForEach(Array(files.enumerated()), id: \.element.id) { i, f in
                            if i > 0 { RowDivider() }
                            CardRow(icon: .file, title: f.path, subtitle: Fmt.size(f.size)) {
                                HStack(spacing: 14) {
                                    Button { download(f) } label: { Icon(.download, size: 15) }.iconButton().help("下载")
                                    if editable { Button { deleteFile(f) } label: { Icon(.trash, size: 15) }.iconButton().help("删除") }
                                }
                            }
                        }
                    }
                    if let error { ErrorBar(text: error) }
                    if let id {
                        HStack(spacing: 10) {
                            Button { export(id) } label: { HStack(spacing: 6) { Icon(.download, size: 14); Text("导出 zip") } }
                                .buttonStyle(SecondaryButtonStyle())
                            if editable {
                                Button { confirmDelete = true } label: { HStack(spacing: 6) { Icon(.trash, size: 14); Text("删除") } }
                                    .buttonStyle(SecondaryButtonStyle(danger: true))
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .lcPage()
            .navigationTitle(skill == nil ? "新建 Skill" : (editable ? "编辑 Skill" : "Skill"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(editable ? "取消" : "关闭") { dismiss() } }
                if editable { ToolbarItem(placement: .confirmationAction) { Button(busy ? "保存中…" : "保存") { save() }.disabled(busy) } }
            }
            .alert("删除 Skill", isPresented: $confirmDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { remove() }
            }
            .fileImporter(isPresented: $addingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
                if case let .success(us) = r { for u in us { upload(u) } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 640)
        #endif
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let s = skill {
                id = s.id
                name = s.name
                title = s.title ?? ""
                desc = s.description ?? ""
                body_ = s.body ?? ""
                files = s.files
                Task { await reload() }
            }
        }
    }

    func reload() async {
        guard let api = store.api, let id else { return }
        if let s: Skill = try? await api.get("/api/skills/\(id)") {
            body_ = s.body ?? body_
            files = s.files
        }
    }

    func save() {
        error = nil
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" }), n.allSatisfy(\.isASCII) else {
            error = "名字只能用小写字母、数字和 -"
            return
        }
        guard let api = store.api else { return }
        let input = SkillInput(name: n, title: title, description: desc, body: body_)
        busy = true
        Task {
            defer { busy = false }
            do {
                if let id {
                    try await api.send("PUT", "/api/skills/\(id)", input)
                    await onChange()
                    dismiss()
                } else {
                    let s: Skill = try await api.call("POST", "/api/skills", input)
                    id = s.id
                    await onChange()
                    store.showToast("已保存，可以上传附件")
                }
            } catch { self.error = APIError.from(error).message }
        }
    }

    func filePath(_ p: String) -> String {
        p.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? String($0) }.joined(separator: "/")
    }

    func upload(_ u: URL) {
        guard let api = store.api, let id else { return }
        let access = u.startAccessingSecurityScopedResource()
        defer { if access { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u) else { error = "读不了 \(u.lastPathComponent)"; return }
        Task {
            do {
                _ = try await api.bytes("PUT", "/api/skills/\(id)/files/\(filePath(u.lastPathComponent))", body: d, contentType: "application/octet-stream")
                await reload()
            } catch { self.error = APIError.from(error).message }
        }
    }

    func download(_ f: SkillFileInfo) {
        guard let api = store.api, let id else { return }
        Task {
            do { Platform.save(data: try await api.download("/api/skills/\(id)/files/\(filePath(f.path))"), name: (f.path as NSString).lastPathComponent) } catch { self.error = APIError.from(error).message }
        }
    }

    func deleteFile(_ f: SkillFileInfo) {
        guard let api = store.api, let id else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/skills/\(id)/files/\(filePath(f.path))")
                await reload()
            } catch { self.error = APIError.from(error).message }
        }
    }

    func export(_ id: String) {
        guard let api = store.api else { return }
        Task {
            do { Platform.save(data: try await api.download("/api/skills/\(id)/export"), name: name + ".zip") } catch { self.error = APIError.from(error).message }
        }
    }

    func remove() {
        guard let api = store.api, let id else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/skills/\(id)")
                await onChange()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

// MARK: 记忆

enum MemoryKind {
    static let all: [(String, String)] = [("user", "关于我"), ("feedback", "做法与纠正"), ("project", "进行中的事"), ("reference", "资料位置")]
    static func label(_ t: String) -> String { all.first { $0.0 == t }?.1 ?? t }
    static func source(_ s: String) -> String {
        switch s {
        case "user": return "你让它记的"
        case "model": return "模型记的"
        case "background": return "后台整理"
        default: return "手动添加"
        }
    }
}

struct MemoriesView: View {
    @EnvironmentObject var store: AppStore
    @State var settings: MemorySettingsInfo?
    @State var list: [MemoryItem] = []
    @State var kind = ""
    @State var owner = ""
    @State var q = ""
    @State var loading = true
    @State var editing: MemoryEditTarget?
    @State var confirmClear = false

    var body: some View {
        PageScroll {
            if let s = settings {
                Card {
                    Toggle(isOn: Binding(get: { s.auto }, set: { v in put(auto: v) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("对话中自动记忆").font(.lcBody)
                            Text("模型发现值得长期记住的事时自己记下").font(.lcSmall).foregroundColor(LC.text2)
                        }
                    }
                    .toggleStyle(.switch).tint(LC.accent).padding(.horizontal, 14).padding(.vertical, 8)
                    .disabled(s.serverEnabled == false)
                    RowDivider()
                    Toggle(isOn: Binding(get: { s.background }, set: { v in put(background: v) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("后台整理").font(.lcBody)
                            Text("会话闲置后整理出值得记住的内容").font(.lcSmall).foregroundColor(LC.text2)
                        }
                    }
                    .toggleStyle(.switch).tint(LC.accent).padding(.horizontal, 14).padding(.vertical, 8)
                    .disabled(s.serverEnabled == false || s.serverBackground == false)
                }
                if s.serverEnabled == false {
                    Text("管理员已关闭记忆功能").font(.lcSmall).foregroundColor(LC.warning)
                } else if s.serverBackground == false {
                    Text("管理员已关闭后台整理").font(.lcSmall).foregroundColor(LC.text2)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("搜索记忆", text: $q).fieldBox().onSubmit { Task { await load() } }
                    Picker("", selection: $owner) {
                        Text("全部归属").tag("")
                        Text("共享").tag("shared")
                        ForEach(store.agents) { a in Text(a.input.name).tag(a.id) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                Picker("", selection: $kind) {
                    Text("全部").tag("")
                    ForEach(MemoryKind.all, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Card(trailing: AnyView(
                Button { editing = MemoryEditTarget(item: nil) } label: { HStack(spacing: 4) { Icon(.plus, size: 13); Text("新增") }.font(.lcBody).foregroundColor(LC.accent) }.buttonStyle(.plain)
            )) {
                if list.isEmpty { Text(loading ? "正在加载…" : "没有记忆").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { RowDivider() }
                    Button { editing = MemoryEditTarget(item: m) } label: { row(m) }.buttonStyle(.plain)
                }
            }
            if !list.isEmpty || !q.isEmpty || !kind.isEmpty {
                Button { confirmClear = true } label: { HStack(spacing: 6) { Icon(.trash, size: 14); Text("清空全部记忆") } }
                    .buttonStyle(SecondaryButtonStyle(danger: true))
            }
        }
        .navigationTitle("记忆")
        .task {
            if let s: MemorySettingsInfo = try? await store.api?.get("/api/me/memory-settings") { settings = s }
            await load()
        }
        .refreshable { await load() }
        .onChange(of: kind) { _ in Task { await load() } }
        .onChange(of: owner) { _ in Task { await load() } }
        .sheet(item: $editing) { t in MemoryEditView(item: t.item) { await load() }.environmentObject(store) }
        .alert("清空全部记忆", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { clear() }
        } message: { Text("所有记忆都会删除，不能恢复。") }
    }

    func row(_ m: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Tag(text: MemoryKind.label(m.type), color: LC.accent)
                if m.pinned == true { Icon(.pin, size: 12).foregroundColor(LC.text2) }
                Text(m.title).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text).lineLimit(1)
                Spacer()
            }
            if let c = m.content, !c.isEmpty { Text(c).font(.system(size: 13)).foregroundColor(LC.text2).lineLimit(2) }
            Text([MemoryKind.source(m.source), store.agent(m.agentId)?.input.name ?? "共享", Fmt.dateTime(m.updatedAt)].joined(separator: " · "))
                .font(.lcSmall).foregroundColor(LC.text2)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    func load() async {
        guard let api = store.api else { return }
        loading = true
        var items: [URLQueryItem] = []
        if !q.isEmpty { items.append(URLQueryItem(name: "q", value: q)) }
        if !kind.isEmpty { items.append(URLQueryItem(name: "type", value: kind)) }
        if !owner.isEmpty { items.append(URLQueryItem(name: "agent_id", value: owner)) }
        var c = URLComponents()
        c.queryItems = items
        let qs = items.isEmpty ? "" : (c.percentEncodedQuery.map { "?" + $0 } ?? "")
        do { list = try await api.get("/api/memories" + qs) } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func put(auto: Bool? = nil, background: Bool? = nil) {
        guard let api = store.api, var s = settings else { return }
        if let auto { s.auto = auto }
        if let background { s.background = background }
        settings = s
        Task {
            do { try await api.send("PUT", "/api/me/memory-settings", ["auto": s.auto, "background": s.background]) } catch { store.showToast(APIError.from(error).message) }
        }
    }

    func clear() {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("POST", "/api/memories/clear")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

struct MemoryEditTarget: Identifiable {
    let id = UUID()
    var item: MemoryItem?
}

struct MemoryEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var item: MemoryItem?
    var onChange: () async -> Void
    @State var type = "user"
    @State var title = ""
    @State var content = ""
    @State var pinned = false
    @State var agentId = ""
    @State var busy = false
    @State var error: String?
    @State var confirmDelete = false
    @State var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    fieldLabel("类型")
                    Picker("", selection: $type) { ForEach(MemoryKind.all, id: \.0) { Text($0.1).tag($0.0) } }
                        .pickerStyle(.segmented).labelsHidden()
                    fieldLabel("标题")
                    TextField("一行摘要", text: $title).fieldBox()
                    fieldLabel("正文")
                    BigEditor(text: $content, minHeight: 160)
                    fieldLabel("归属")
                    Picker("", selection: $agentId) {
                        Text("共享（所有智能体）").tag("")
                        ForEach(store.agents) { a in Text(a.input.name).tag(a.id) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                    Toggle("置顶", isOn: $pinned).toggleStyle(.switch).tint(LC.accent).font(.lcBody)
                    if let m = item {
                        Text("来源：\(MemoryKind.source(m.source)) · 创建于 \(Fmt.dateTime(m.createdAt)) · 更新于 \(Fmt.dateTime(m.updatedAt))")
                            .font(.lcSmall).foregroundColor(LC.text2)
                    }
                    if let error { ErrorBar(text: error) }
                    if item != nil {
                        Button { confirmDelete = true } label: { HStack(spacing: 6) { Icon(.trash, size: 14); Text("删除这条记忆") } }
                            .buttonStyle(SecondaryButtonStyle(danger: true))
                    }
                }
                .padding(16)
            }
            .lcPage()
            .navigationTitle(item == nil ? "新增记忆" : "编辑记忆")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(busy ? "保存中…" : "保存") { save() }.disabled(busy) }
            }
            .alert("删除记忆", isPresented: $confirmDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { remove() }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
        .onAppear {
            guard !loaded, let m = item else { loaded = true; return }
            loaded = true
            type = m.type
            title = m.title
            content = m.content ?? ""
            pinned = m.pinned ?? false
            agentId = m.agentId ?? ""
        }
    }

    func save() {
        error = nil
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { error = "请填写标题"; return }
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let m = item {
                    try await api.send("PUT", "/api/memories/\(m.id)", ["type": type, "title": title, "content": content, "pinned": pinned, "agent_id": agentId] as [String: Any])
                } else {
                    var b: [String: Any] = ["type": type, "title": title, "content": content, "pinned": pinned]
                    if !agentId.isEmpty { b["agent_id"] = agentId }
                    try await api.send("POST", "/api/memories", b)
                }
                await onChange()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }

    func remove() {
        guard let api = store.api, let m = item else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/memories/\(m.id)")
                await onChange()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

// MARK: 指令

struct InstructionsView: View {
    @EnvironmentObject var store: AppStore
    @State var text = ""
    @State var saved = ""
    @State var busy = false
    static let limit = 20 * 1024

    var body: some View {
        PageScroll {
            HStack(spacing: 6) {
                Text("每次对话都会带上，模型不会改它").font(.lcBody).foregroundColor(LC.text2)
                InfoButton(text: "比如「回答尽量简短」「我在北京，用公制单位」。和记忆不同，指令由你自己写，模型只读不改。")
            }
            BigEditor(text: $text, minHeight: 320)
            HStack {
                let n = text.utf8.count
                Text("\(n) / \(Self.limit) 字节").font(.lcSmall).foregroundColor(n > Self.limit ? LC.danger : LC.text2)
                Spacer()
                Button { save() } label: { Text(busy ? "保存中…" : "保存").frame(width: 100) }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(width: 120)
                    .disabled(busy || text == saved || text.utf8.count > Self.limit)
            }
        }
        .navigationTitle("指令")
        .task {
            struct I: Decodable { var instructions: String? }
            if let i: I = try? await store.api?.get("/api/me/instructions") {
                text = i.instructions ?? ""
                saved = text
            }
        }
    }

    func save() {
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.send("PUT", "/api/me/instructions", ["instructions": text])
                saved = text
                store.showToast("已保存")
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}
