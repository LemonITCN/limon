import SwiftUI

// MARK: 定时任务列表（docs/ui.md 3.7）

struct TaskListView: View {
    @EnvironmentObject var store: AppStore
    @State var tasks: [LimonTask] = []
    @State var loading = true
    @State var editing: TaskEditTarget?

    var body: some View {
        List {
            ForEach(tasks) { t in
                Button { editing = TaskEditTarget(task: t) } label: { TaskRow(t: t) { on in toggle(t, on) } }
                    .buttonStyle(.plain)
                    .listRowBackground(LC.bg)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .lcPage()
        .overlay { if tasks.isEmpty && !loading { EmptyHint(icon: .clock, text: "还没有定时任务") } }
        .navigationTitle("定时任务")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = TaskEditTarget(task: nil) } label: { Icon(.plus, size: 20) }.help("新建")
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { t in
            TaskEditView(task: t.task) { await load() }
                .environmentObject(store)
        }
    }

    func load() async {
        guard let api = store.api else { return }
        loading = true
        do { tasks = try await api.get("/api/tasks") } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func toggle(_ t: LimonTask, _ on: Bool) {
        guard let api = store.api else { return }
        var input = t.input
        input.enabled = on
        Task {
            do {
                let n: LimonTask = try await api.call("PUT", "/api/tasks/\(t.id)", input)
                if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i] = n }
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

struct TaskEditTarget: Identifiable {
    let id = UUID()
    var task: LimonTask?
}

struct TaskRow: View {
    @EnvironmentObject var store: AppStore
    var t: LimonTask
    var onToggle: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(t.name).font(.system(size: LC.bodySize, weight: .medium)).foregroundColor(LC.text).lineLimit(1)
                    lastResult
                }
                Text(Fmt.schedule(t.schedule) + (t.nextRunAt.map { " · 下次 " + Fmt.dateTime($0) } ?? ""))
                    .font(.lcSmall).foregroundColor(LC.text2).lineLimit(1)
                let ws = t.workers.compactMap { store.worker($0)?.name }
                if !ws.isEmpty {
                    HStack(spacing: 4) {
                        Icon(.server, size: 11)
                        Text(ws.joined(separator: "、")).lineLimit(1)
                    }
                    .font(.lcSmall).foregroundColor(LC.text2)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(get: { t.enabled }, set: onToggle)).labelsHidden().toggleStyle(.switch).tint(LC.accent)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder var lastResult: some View {
        if let r = t.lastRun { RunStatusIcon(status: r.status) }
    }
}

struct RunStatusIcon: View {
    var status: String
    var body: some View {
        switch status {
        case "success": Icon(.check, size: 13, weight: 2.5).foregroundColor(LC.green).help("成功")
        case "failed": Icon(.x, size: 13, weight: 2.5).foregroundColor(LC.danger).help("失败")
        case "skipped": Icon(.skip, size: 12).foregroundColor(LC.text2).help("跳过")
        case "cancelled": Icon(.square, size: 12).foregroundColor(LC.text2).help("已取消")
        case "running": Spinner(size: 12).foregroundColor(LC.text2).help("运行中")
        default: EmptyView()
        }
    }
}

// MARK: 编辑页

enum ScheduleKind: String, CaseIterable, Identifiable {
    case daily, weekly, hourly, interval, cron, once
    var id: String { rawValue }
    var label: String {
        switch self {
        case .daily: return "每天"
        case .weekly: return "每周"
        case .hourly: return "每小时"
        case .interval: return "间隔"
        case .cron: return "Cron"
        case .once: return "一次"
        }
    }
}

struct TaskEditView: View {
    @EnvironmentObject var store: AppStore
    var task: LimonTask?
    var onChange: () async -> Void
    @Environment(\.dismiss) var dismiss

    @State var name = ""
    @State var workers: [String] = []
    @State var model: ModelRef?
    @State var prompt = ""
    @State var permission: Permission = .full
    @State var disabledMcp: [String] = []
    @State var kind: ScheduleKind = .daily
    @State var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State var weekdays: Set<Int> = [1]
    @State var minuteOfHour = 0
    @State var intervalMin = "30"
    @State var cron = "0 9 * * *"
    @State var onceAt = Date().addingTimeInterval(3600)
    @State var missed = "catch_up"
    @State var reuse = false
    @State var notifySuccess = false
    @State var notifyFailure = true
    @State var enabled = true
    @State var runs: [TaskRun] = []
    @State var mcp: [SessionMcp] = []
    @State var busy = false
    @State var error: String?
    @State var confirmDelete = false
    @State var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("名字") { TextField("例如 每日巡检", text: $name).fieldBox() }
                    field("引用的 Worker") { workerPicker }
                    field("模型") { modelPicker }
                    field("MCP") { mcpToggles }
                    field("提示词") {
                        TextEditor(text: $prompt)
                            .font(.lcBody)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 110)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2))
                            .overlay(RoundedRectangle(cornerRadius: LC.controlRadius).stroke(LC.separator, lineWidth: 1))
                    }
                    field("权限档位") {
                        Picker("", selection: $permission) { ForEach(Permission.allCases) { Text($0.label).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden()
                    }
                    field("计划") { scheduleEditor }
                    field("错过时") {
                        Picker("", selection: $missed) {
                            Text("上线后补跑").tag("catch_up")
                            Text("跳过").tag("skip")
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    Card {
                        toggleRow("每次沿用同一个会话", $reuse)
                        RowDivider()
                        toggleRow("成功时通知", $notifySuccess)
                        RowDivider()
                        toggleRow("失败时通知", $notifyFailure)
                        RowDivider()
                        toggleRow("启用", $enabled)
                    }
                    if let error { ErrorBar(text: error) }
                    if let task {
                        HStack(spacing: 10) {
                            Button { runNow(task) } label: { HStack(spacing: 6) { Icon(.play, size: 14); Text("立即执行一次") } }
                                .buttonStyle(SecondaryButtonStyle())
                            Button { confirmDelete = true } label: { HStack(spacing: 6) { Icon(.trash, size: 14); Text("删除") } }
                                .buttonStyle(SecondaryButtonStyle(danger: true))
                        }
                        if !runs.isEmpty {
                            Card("执行记录") {
                                ForEach(Array(runs.enumerated()), id: \.element.id) { i, r in
                                    if i > 0 { RowDivider() }
                                    Button {
                                        if let sid = r.sessionId {
                                            dismiss()
                                            store.openSession(sid)
                                        }
                                    } label: {
                                        HStack(alignment: .top, spacing: 10) {
                                            RunStatusIcon(status: r.status).frame(width: 16).padding(.top, 2)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(Fmt.dateTime(r.startedAt)).font(.lcBody).foregroundColor(LC.text)
                                                let sum = (r.error?.isEmpty == false ? r.error : r.summary) ?? ""
                                                if !sum.isEmpty { Text(sum).font(.lcSmall).foregroundColor(LC.text2).lineLimit(2) }
                                                if r.sessionId == nil { Text("会话已删除").font(.lcSmall).foregroundColor(LC.text2) }
                                            }
                                            Spacer()
                                            if r.sessionId != nil { Chevron() }
                                        }
                                        .padding(.horizontal, 14).padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .lcPage()
            .navigationTitle(task == nil ? "新建任务" : "编辑任务")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(busy ? "保存中…" : "保存") { save() }.disabled(busy) }
            }
            .alert("删除任务", isPresented: $confirmDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { if let task { remove(task) } }
            } message: { Text("执行记录会保留，任务不再执行。") }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 640)
        #endif
        .onAppear(perform: fill)
        .task(id: workers) { await loadMcp() }
    }

    func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundColor(LC.text2)
            c()
        }
    }

    func toggleRow(_ t: String, _ b: Binding<Bool>) -> some View {
        Toggle(t, isOn: b).toggleStyle(.switch).tint(LC.accent).font(.lcBody).padding(.horizontal, 14).padding(.vertical, 8)
    }

    var workerPicker: some View {
        FlowRow(spacing: 6) {
            ForEach(store.workers) { w in
                let on = workers.contains(w.id)
                Button {
                    if on { workers.removeAll { $0 == w.id } } else { workers.append(w.id) }
                } label: {
                    HStack(spacing: 5) {
                        Icon(OSIcon.of(w.os), size: 13)
                        Text(w.name).font(.system(size: 13))
                        StatusDot(color: w.online ? LC.green : LC.text2.opacity(0.4), size: 6)
                    }
                    .foregroundColor(on ? LC.onLemon : LC.text)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(on ? LC.lemon : LC.bg2))
                    .overlay(Capsule().stroke(on ? Color.clear : LC.separator, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            if store.workers.isEmpty { Text("不引用 Worker（纯聊天）").font(.lcBody).foregroundColor(LC.text2) }
        }
    }

    var modelPicker: some View {
        Picker("", selection: Binding(get: { model.map { $0.providerId + "/" + $0.modelId } ?? "" }, set: { v in model = store.models.first { $0.id == v }?.ref })) {
            if model == nil { Text("选择模型").tag("") }
            ForEach(store.models) { m in
                Text(m.providerName + " · " + m.name + (m.vision ? "（看图）" : "") + (m.isImage ? "（画图）" : "")).tag(m.id)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }

    var mcpToggles: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mcp.isEmpty { Text("没有可用的 MCP").font(.lcBody).foregroundColor(LC.text2).padding(.vertical, 6) }
            ForEach(mcp) { it in
                Toggle(isOn: Binding(get: { !disabledMcp.contains(it.id) }, set: { on in
                    if on { disabledMcp.removeAll { $0 == it.id } } else if !disabledMcp.contains(it.id) { disabledMcp.append(it.id) }
                })) {
                    HStack(spacing: 6) {
                        Text(it.name).font(.lcBody)
                        if let w = it.workerId { Text(store.worker(w)?.name ?? "").font(.lcSmall).foregroundColor(LC.text2) } else { Text("服务器").font(.lcSmall).foregroundColor(LC.text2) }
                    }
                }
                .toggleStyle(.switch).tint(LC.accent)
                .padding(.vertical, 3)
            }
        }
    }

    @ViewBuilder var scheduleEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $kind) { ForEach(ScheduleKind.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            switch kind {
            case .daily:
                DatePicker("时间", selection: $time, displayedComponents: .hourAndMinute).font(.lcBody)
            case .weekly:
                HStack(spacing: 6) {
                    ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { d in
                        let on = weekdays.contains(d)
                        Button {
                            if on { weekdays.remove(d) } else { weekdays.insert(d) }
                        } label: {
                            Text(Fmt.weekNames[d]).font(.system(size: 13, weight: .medium))
                                .frame(width: 34, height: 30)
                                .foregroundColor(on ? LC.onLemon : LC.text)
                                .background(RoundedRectangle(cornerRadius: 8).fill(on ? LC.lemon : LC.bg2))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.clear : LC.separator, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                DatePicker("时间", selection: $time, displayedComponents: .hourAndMinute).font(.lcBody)
            case .hourly:
                Stepper("每小时第 \(minuteOfHour) 分", value: $minuteOfHour, in: 0...59).font(.lcBody)
            case .interval:
                HStack {
                    Text("每").font(.lcBody)
                    TextField("30", text: $intervalMin).fieldBox().frame(width: 90)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Text("分钟（最少 5）").font(.lcBody).foregroundColor(LC.text2)
                }
            case .cron:
                HStack {
                    TextField("分 时 日 月 周", text: $cron).fieldBox().font(.system(size: LC.bodySize, design: .monospaced)).lcNoAutocap()
                    InfoButton(text: "5 段：分 时 日 月 周，例如 0 9 * * 1-5 表示工作日 9 点。按本机时区执行。")
                }
                if let c = Cron(cron) {
                    let next = c.next(3)
                    if !next.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("接下来：").font(.lcSmall).foregroundColor(LC.text2)
                            ForEach(next, id: \.self) { d in
                                Text(Fmt.dateTime(Int64(d.timeIntervalSince1970 * 1000))).font(.lcSmall).foregroundColor(LC.text2)
                            }
                        }
                    }
                } else if !cron.isEmpty {
                    Text("表达式不对").font(.lcSmall).foregroundColor(LC.danger)
                }
            case .once:
                DatePicker("执行时间", selection: $onceAt, in: Date()..., displayedComponents: [.date, .hourAndMinute]).font(.lcBody)
            }
        }
    }

    func fill() {
        guard !loaded else { return }
        loaded = true
        guard let t = task else {
            model = store.prefs.lastModel ?? store.models.first { !$0.isImage }?.ref
            return
        }
        name = t.name
        workers = t.workers
        model = t.model
        prompt = t.prompt
        permission = t.permission
        disabledMcp = t.disabledMcp
        missed = t.missed
        reuse = t.reuseSession
        notifySuccess = t.notify.onSuccess
        notifyFailure = t.notify.onFailure
        enabled = t.enabled
        let cal = Calendar.current
        switch t.schedule {
        case let .interval(m):
            kind = .interval
            intervalMin = "\(m)"
        case let .once(at):
            kind = .once
            onceAt = Date(timeIntervalSince1970: Double(at) / 1000)
        case let .cron(expr, _):
            cron = expr
            switch SchedulePreset.parse(expr) {
            case let .daily(h, m):
                kind = .daily
                time = cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? time
            case let .weekly(d, h, m):
                kind = .weekly
                weekdays = d
                time = cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? time
            case let .hourly(m):
                kind = .hourly
                minuteOfHour = m
            case .none:
                kind = .cron
            }
        }
        Task {
            if let api = store.api, let r: [TaskRun] = try? await api.get("/api/tasks/\(t.id)/runs?limit=50") { runs = r }
        }
    }

    func loadMcp() async {
        guard let api = store.api else { return }
        var items: [SessionMcp] = []
        if let l: [McpServer] = try? await api.get("/api/mcp") {
            items += l.map { SessionMcp(id: $0.id, scope: $0.scope, workerId: nil, name: $0.name, enabled: $0.enabled, status: $0.status, enabledInSession: nil) }
        }
        for w in workers {
            if let l: [McpServer] = try? await api.get("/api/workers/\(w)/mcp") {
                items += l.map { SessionMcp(id: $0.id, scope: "worker", workerId: w, name: $0.name, enabled: $0.enabled, status: $0.status, enabledInSession: nil) }
            }
        }
        mcp = items
    }

    var schedule: Schedule? {
        let cal = Calendar.current
        let h = cal.component(.hour, from: time), m = cal.component(.minute, from: time)
        let tz = TimeZone.current.identifier
        switch kind {
        case .daily: return .cron(expr: SchedulePreset.daily(h, m).cron, tz: tz)
        case .weekly: return weekdays.isEmpty ? nil : .cron(expr: SchedulePreset.weekly(weekdays, h, m).cron, tz: tz)
        case .hourly: return .cron(expr: SchedulePreset.hourly(minuteOfHour).cron, tz: tz)
        case .interval:
            guard let n = Int64(intervalMin.trimmingCharacters(in: .whitespaces)), n >= 5 else { return nil }
            return .interval(minutes: n)
        case .cron:
            let e = cron.trimmingCharacters(in: .whitespaces)
            return e.isEmpty ? nil : .cron(expr: e, tz: tz)
        case .once: return .once(at: Int64(onceAt.timeIntervalSince1970 * 1000))
        }
    }

    func save() {
        error = nil
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { error = "请填写名字"; return }
        guard let model else { error = "请选择模型"; return }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { error = "请填写提示词"; return }
        guard let schedule else {
            error = kind == .interval ? "间隔至少 5 分钟" : (kind == .weekly ? "请选择星期几" : "请填写计划")
            return
        }
        guard let api = store.api else { return }
        let input = TaskInput(name: name.trimmingCharacters(in: .whitespaces), workers: workers, model: model, prompt: prompt, permission: permission, disabledMcp: disabledMcp, schedule: schedule, missed: missed, reuseSession: reuse, notify: TaskNotify(onSuccess: notifySuccess, onFailure: notifyFailure), enabled: enabled)
        busy = true
        Task {
            defer { busy = false }
            do {
                if let task {
                    let _: LimonTask = try await api.call("PUT", "/api/tasks/\(task.id)", input)
                } else {
                    let _: LimonTask = try await api.call("POST", "/api/tasks", input)
                }
                await onChange()
                dismiss()
            } catch {
                self.error = APIError.from(error).message
            }
        }
    }

    func runNow(_ t: LimonTask) {
        guard let api = store.api else { return }
        Task {
            do {
                struct R: Decodable { var sessionId: String }
                let r: R = try await api.call("POST", "/api/tasks/\(t.id)/run")
                await store.loadSessions(reset: true)
                dismiss()
                store.openSession(r.sessionId)
            } catch { self.error = APIError.from(error).message }
        }
    }

    func remove(_ t: LimonTask) {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/tasks/\(t.id)")
                await onChange()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

/// 自动换行的横排（iOS 16 / macOS 13 用 Layout 协议）。
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW {
                y += rowH + spacing
                x = 0
                rowH = 0
            }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            w = max(w, x - spacing)
        }
        return CGSize(width: proposal.width ?? w, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX {
                y += rowH + spacing
                x = bounds.minX
                rowH = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
