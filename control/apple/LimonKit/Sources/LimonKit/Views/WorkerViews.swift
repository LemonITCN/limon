import SwiftUI

// MARK: Worker 列表（docs/ui.md 3.3）

struct WorkerListView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        List {
            ForEach(store.workers) { w in
                NavigationLink(value: w.id) { WorkerRow(w: w) }
                    .listRowBackground(LC.bg)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .lcPage()
        .overlay { if store.workers.isEmpty { EmptyHint(icon: .server, text: "管理员还没有给你分配 Worker") } }
        .refreshable { await store.loadWorkers() }
        .task { await store.loadWorkers() }
        .navigationTitle("Worker")
        .navigationDestination(for: String.self) { id in WorkerDetailView(id: id) }
    }
}

struct WorkerRow: View {
    var w: WorkerInfo
    var body: some View {
        HStack(spacing: 12) {
            Icon(OSIcon.of(w.os), size: 24, weight: 1.6).foregroundColor(LC.text2).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(w.name).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text)
                HStack(spacing: 5) {
                    StatusDot(color: w.online ? LC.green : LC.text2.opacity(0.5), size: 7)
                    Text(w.online ? "在线" : "离线 · " + Fmt.lastSeen(w.lastSeen)).font(.lcSmall).foregroundColor(LC.text2)
                }
                Text("\(OSIcon.label(w.os)) · \(w.hostname)").font(.lcSmall).foregroundColor(LC.text2).lineLimit(1)
            }
            Spacer()
            if w.mcpCount > 0 {
                HStack(spacing: 3) {
                    Icon(.puzzle, size: 12)
                    Text("\(w.mcpCount)").font(.lcSmall)
                }
                .foregroundColor(LC.text2)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: Worker 详情（docs/ui.md 3.4）

struct WorkerDetailView: View {
    @EnvironmentObject var store: AppStore
    var id: String
    @State var mcp: [McpServer] = []
    @State var loading = true
    @State var editing: McpEditTarget?
    @State var deleting: McpServer?

    var w: WorkerInfo? { store.worker(id) }

    var body: some View {
        PageScroll {
            if let w {
                HStack(spacing: 14) {
                    Icon(OSIcon.of(w.os), size: 36, weight: 1.4).foregroundColor(LC.text2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(w.name).font(.system(size: 20, weight: .semibold)).foregroundColor(LC.text)
                        HStack(spacing: 5) {
                            StatusDot(color: w.online ? LC.green : LC.text2.opacity(0.5))
                            Text(w.online ? "在线" : "离线 · " + Fmt.lastSeen(w.lastSeen)).font(.lcBody).foregroundColor(LC.text2)
                        }
                    }
                }
                Button { store.newSession(workers: [w.id]) } label: {
                    HStack(spacing: 8) { Icon(.squarePen, size: 16); Text("用它开新会话") }
                }
                .buttonStyle(PrimaryButtonStyle())
                Card("信息") {
                    info("主机名", w.hostname)
                    RowDivider()
                    info("系统 / 架构", "\(OSIcon.label(w.os)) / \(w.arch)")
                    RowDivider()
                    info("版本", w.version + (w.updateVersion.map { "（可升级到 \($0)）" } ?? ""))
                    RowDivider()
                    info("图形界面", w.hasGui ? "有" : "没有（不能截屏和操作鼠标键盘）")
                    RowDivider()
                    info("权限上限", w.maxPermission.label)
                }
                Card("MCP 服务器", trailing: AnyView(
                    Button { editing = McpEditTarget(server: nil) } label: {
                        HStack(spacing: 4) { Icon(.plus, size: 13); Text("添加") }.font(.lcBody).foregroundColor(LC.accent)
                    }.buttonStyle(.plain)
                )) {
                    if mcp.isEmpty {
                        Text(loading ? "正在加载…" : "还没有 MCP").font(.lcBody).foregroundColor(LC.text2).padding(14)
                    }
                    ForEach(Array(mcp.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { RowDivider() }
                        McpRow(s: s, editable: true, onToggle: { on in toggle(s, on) }, onEdit: { editing = McpEditTarget(server: s) }, onDelete: { deleting = s })
                    }
                }
            } else {
                EmptyHint(icon: .server, text: "找不到这台 Worker")
            }
        }
        .navigationTitle(w?.name ?? "Worker")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { t in
            McpFormSheet(title: t.server == nil ? "添加 MCP" : "编辑 MCP", httpOnly: false, initial: t.server.map(McpServerInput.init) ?? McpServerInput()) { input in
                try await save(t.server, input)
            }
        }
        .alert("删除 MCP", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let s = deleting { remove(s) }
                deleting = nil
            }
        } message: { Text("删除「\(deleting?.name ?? "")」？") }
    }

    func info(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.lcBody).foregroundColor(LC.text2)
            Spacer(minLength: 12)
            Text(v).font(.lcBody).foregroundColor(LC.text).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    func load() async {
        guard let api = store.api else { return }
        loading = true
        if let w: WorkerInfo = try? await api.get("/api/workers/\(id)"), let i = store.workers.firstIndex(where: { $0.id == id }) { store.workers[i] = w }
        do { mcp = try await api.get("/api/workers/\(id)/mcp") } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func save(_ s: McpServer?, _ input: McpServerInput) async throws {
        guard let api = store.api else { return }
        if let s {
            let _: McpServer = try await api.call("PUT", "/api/workers/\(id)/mcp/\(s.id)", input)
        } else {
            let _: McpServer = try await api.call("POST", "/api/workers/\(id)/mcp", input)
        }
        await load()
    }

    func toggle(_ s: McpServer, _ on: Bool) {
        var input = McpServerInput(s)
        input.enabled = on
        Task {
            do { try await save(s, input) } catch { store.showToast(APIError.from(error).message) }
        }
    }

    func remove(_ s: McpServer) {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/workers/\(id)/mcp/\(s.id)")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

struct McpEditTarget: Identifiable {
    let id = UUID()
    var server: McpServer?
}

/// MCP 列表行：名字、传输方式、状态点、工具数；出错时显示错误原文。
struct McpRow: View {
    var s: McpServer
    var editable: Bool
    var onToggle: ((Bool) -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusDot(color: s.enabled ? McpState.color(s.status.state) : LC.text2.opacity(0.4)).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.name).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text)
                    Tag(text: (s.transport ?? "stdio") == "http" ? "HTTP" : "stdio")
                    if s.trusted == true { Tag(text: "信任") }
                }
                Text(McpState.text(s.status, enabled: s.enabled)).font(.lcSmall)
                    .foregroundColor(s.status.state == "error" && s.enabled ? LC.danger : LC.text2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if editable {
                Toggle("", isOn: Binding(get: { s.enabled }, set: { onToggle?($0) })).labelsHidden().toggleStyle(.switch).tint(LC.accent)
                Menu {
                    Button("编辑") { onEdit?() }
                    Button("删除", role: .destructive) { onDelete?() }
                } label: { IconImage.image(.more, size: 18).frame(width: 28, height: 28) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
            } else {
                Text("\(s.status.tools?.count ?? 0) 个工具").font(.lcSmall).foregroundColor(LC.text2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { if editable { onEdit?() } }
    }
}

/// MCP 编辑表单（docs/ui.md 3.4）：名字、传输；stdio：命令、参数（每行一个）、环境变量、工作目录；HTTP：URL、请求头；信任开关。
struct McpFormSheet: View {
    var title: String
    var httpOnly: Bool
    @State var input: McpServerInput
    @State var argsText: String
    @State var busy = false
    @State var error: String?
    var save: (McpServerInput) async throws -> Void
    @Environment(\.dismiss) var dismiss

    init(title: String, httpOnly: Bool, initial: McpServerInput, save: @escaping (McpServerInput) async throws -> Void) {
        self.title = title
        self.httpOnly = httpOnly
        var i = initial
        if httpOnly { i.transport = "http" }
        _input = State(initialValue: i)
        _argsText = State(initialValue: i.args.joined(separator: "\n"))
        self.save = save
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    field("名字") { TextField("例如 files", text: $input.name).fieldBox().lcNoAutocap() }
                    if !httpOnly {
                        field("传输方式") {
                            Picker("", selection: $input.transport) {
                                Text("stdio").tag("stdio")
                                Text("HTTP").tag("http")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }
                    if input.transport == "http" {
                        field("URL") { TextField("https://…", text: $input.url).fieldBox().lcNoAutocap() }
                        field("请求头") { KVEditor(items: $input.headers, keyPlaceholder: "名称", valuePlaceholder: "值") }
                    } else {
                        field("命令") { TextField("例如 npx", text: $input.command).fieldBox().lcNoAutocap() }
                        field("参数（每行一个）") {
                            TextEditor(text: $argsText)
                                .font(.system(size: LC.bodySize, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 80)
                                .padding(6)
                                .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2))
                                .overlay(RoundedRectangle(cornerRadius: LC.controlRadius).stroke(LC.separator, lineWidth: 1))
                                .lcNoAutocap()
                        }
                        field("环境变量") { KVEditor(items: $input.env, keyPlaceholder: "名称", valuePlaceholder: "值") }
                        field("工作目录") { TextField("可不填", text: $input.cwd).fieldBox().lcNoAutocap() }
                    }
                    HStack {
                        Toggle("信任，不用确认", isOn: $input.trusted).toggleStyle(.switch).tint(LC.accent).font(.lcBody)
                        InfoButton(text: "权限档位为「危险操作需确认」时，调用 MCP 工具默认每次都要确认；打开后这个 MCP 的工具直接执行。")
                    }
                    if let error { ErrorBar(text: error) }
                }
                .padding(16)
            }
            .lcPage()
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "保存中…" : "保存") { submit() }.disabled(busy)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }

    func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundColor(LC.text2)
            c()
        }
    }

    func submit() {
        error = nil
        var i = input
        i.name = i.name.trimmingCharacters(in: .whitespaces)
        i.args = argsText.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        i.env = i.env.filter { !$0.key.isEmpty }
        i.headers = i.headers.filter { !$0.key.isEmpty }
        guard !i.name.isEmpty else { error = "请填写名字"; return }
        if i.transport == "http" { guard !i.url.isEmpty else { error = "请填写 URL"; return } } else { guard !i.command.isEmpty else { error = "请填写命令"; return } }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await save(i)
                dismiss()
            } catch {
                self.error = APIError.from(error).message
            }
        }
    }
}

// MARK: 我的 MCP（设置 → MCP 插件）

struct MyMcpView: View {
    @EnvironmentObject var store: AppStore
    @State var list: [McpServer] = []
    @State var loading = true
    @State var editing: McpEditTarget?
    @State var deleting: McpServer?

    var body: some View {
        PageScroll {
            let global = list.filter { $0.scope != "user" }
            let mine = list.filter { $0.scope == "user" }
            Card("服务器提供") {
                if global.isEmpty { Text(loading ? "正在加载…" : "管理员没有配置").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                ForEach(Array(global.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { RowDivider() }
                    McpRow(s: s, editable: false)
                }
            }
            Card("我的", trailing: AnyView(
                Button { editing = McpEditTarget(server: nil) } label: {
                    HStack(spacing: 4) { Icon(.plus, size: 13); Text("添加") }.font(.lcBody).foregroundColor(LC.accent)
                }.buttonStyle(.plain)
            )) {
                if mine.isEmpty { Text("还没有私有 MCP").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                ForEach(Array(mine.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { RowDivider() }
                    McpRow(s: s, editable: true, onToggle: { on in toggle(s, on) }, onEdit: { editing = McpEditTarget(server: s) }, onDelete: { deleting = s })
                }
            }
            HStack(spacing: 6) {
                Text("私有 MCP 由服务器发起连接，只支持 HTTP。").font(.lcSmall).foregroundColor(LC.text2)
                InfoButton(text: "为了安全，服务器不会替你连接本机回环、内网或链路本地地址。要用内网的 MCP，请加在能访问它的 Worker 上。")
            }
        }
        .navigationTitle("MCP 插件")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { t in
            McpFormSheet(title: t.server == nil ? "添加 MCP" : "编辑 MCP", httpOnly: true, initial: t.server.map(McpServerInput.init) ?? McpServerInput()) { input in
                try await save(t.server, input)
            }
        }
        .alert("删除 MCP", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let s = deleting { remove(s) }
                deleting = nil
            }
        } message: { Text("删除「\(deleting?.name ?? "")」？") }
    }

    func load() async {
        guard let api = store.api else { return }
        loading = true
        do { list = try await api.get("/api/mcp") } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func save(_ s: McpServer?, _ input: McpServerInput) async throws {
        guard let api = store.api else { return }
        if let s {
            let _: McpServer = try await api.call("PUT", "/api/mcp/\(s.id)", input)
        } else {
            let _: McpServer = try await api.call("POST", "/api/mcp", input)
        }
        await load()
    }

    func toggle(_ s: McpServer, _ on: Bool) {
        var i = McpServerInput(s)
        i.enabled = on
        Task {
            do { try await save(s, i) } catch { store.showToast(APIError.from(error).message) }
        }
    }

    func remove(_ s: McpServer) {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/mcp/\(s.id)")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}
