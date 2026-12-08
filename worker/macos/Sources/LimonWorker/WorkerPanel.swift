import SwiftUI
import AppKit
import LimonUI

/// 菜单栏弹出窗口。
struct WorkerPanel: View {
    @ObservedObject var m: WorkerModel
    enum Page: Equatable { case main, mcp(McpItem?), logs, leave, clearBrowser }
    @State var page: Page = .main

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .main: main
            case let .mcp(item): McpFormView(m: m, item: item) { page = .main }
            case .logs: LogsView(m: m) { page = .main }
            case .leave: leaveConfirm
            case .clearBrowser: clearBrowserConfirm
            }
        }
        .frame(width: 380)
        .onAppear { Task { await m.refresh() } }
    }

    // MARK: 主页

    var main: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let msg = m.message {
                        MessageBar(text: msg, error: m.messageIsError)
                            .onTapGesture { m.message = nil }
                    }
                    if !m.loaded {
                        HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                    } else if !m.joined {
                        section("加入服务器") { JoinForm(m: m) }
                    } else {
                        serviceSection
                        updateSection
                        section("本机权限上限") {
                            HStack {
                                Picker("", selection: Binding(get: { m.permission }, set: { p in Task { await m.setPermission(p) } })) {
                                    Text("完全信任").tag("full")
                                    Text("危险操作需确认").tag("confirm")
                                    Text("只读").tag("readonly")
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .disabled(m.busy)
                            }
                            if let sp = m.serverPermission, sp != m.permission {
                                Text("管理员设的上限是「\(label(sp))」，两者取更严的。").font(.lcSmall).foregroundColor(LC.text2)
                            }
                        }
                    }
                    section("系统授权") { PermissionRows(m: m) }
                    if m.joined, let b = m.browser { browserSection(b) }
                    if m.joined { mcpSection }
                }
                .padding(14)
            }
            .frame(maxHeight: 460)
            Divider()
            footer
        }
    }

    var header: some View {
        HStack(spacing: 10) {
            AppLogo(size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.joined && !m.name.isEmpty ? m.name : "Limon Worker").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(stateColor).frame(width: 7, height: 7)
                    Text(stateText).font(.lcSmall).foregroundColor(LC.text2).lineLimit(1)
                }
            }
            Spacer()
            if m.busy { ProgressView().controlSize(.small) }
        }
        .padding(14)
        .help(m.server)
    }

    var stateColor: Color {
        if !m.joined { return LC.text2.opacity(0.5) }
        if m.connected { return LC.green }
        return m.running ? LC.warning : LC.text2.opacity(0.5)
    }

    var stateText: String {
        if !m.loaded { return "正在读取状态" }
        if !m.joined { return "还没有加入服务器" }
        if m.connected { return "已连接 " + host(m.server) }
        if m.running { return m.lastError.isEmpty ? "正在连接服务器" : "未连接：" + m.lastError }
        return "未运行"
    }

    func host(_ s: String) -> String { String(s.split(separator: "#").first ?? "") }

    func label(_ p: String) -> String {
        switch p {
        case "full": return "完全信任"
        case "confirm": return "危险操作需确认"
        default: return "只读"
        }
    }

    var serviceSection: some View {
        section("运行") {
            VStack(spacing: 8) {
                Toggle(isOn: Binding(get: { m.service != nil }, set: { on in Task { await m.setLoginStart(on) } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("登录时启动").font(.lcBody)
                        Text(m.service == "system" ? "已装成开机自启的无头服务" : (m.running ? "运行中" : "未运行")).font(.lcSmall).foregroundColor(LC.text2)
                    }
                }
                .toggleStyle(.switch)
                .disabled(m.busy || m.service == "system")
                if m.service != nil {
                    HStack {
                        if m.pending > 0 { Text("\(m.pending) 项改动等待同步").font(.lcSmall).foregroundColor(LC.text2) }
                        Spacer()
                        Button("重启服务") { Task { await m.restart() } }.controlSize(.small).disabled(m.busy)
                    }
                }
                if !m.hasGui {
                    Text("没有图形会话：不能截屏和操作鼠标键盘").font(.lcSmall).foregroundColor(LC.warning)
                }
            }
        }
    }

    // MARK: 升级（docs/worker-update.md 4）

    var updateSection: some View {
        let u = m.update
        let st = u?.state ?? ""
        let checking = st == "checking" || st == "downloading"
        return section("版本") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("版本 \(m.appVersion)").font(.lcBody)
                    Spacer()
                    if checking || m.checkStarted != nil { ProgressView().controlSize(.small) }
                    Button("检查更新") { Task { await m.checkUpdate() } }
                        .controlSize(.small)
                        .disabled(m.busy || checking || st == "installing")
                }
                if let u, u.hasNew {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("有新版本 \(u.latest)").font(.lcBody).foregroundColor(LC.accent)
                            if let note = updateNote(u) { Text(note).font(.lcSmall).foregroundColor(LC.text2) }
                        }
                        Spacer()
                        Button("立即升级") { Task { await m.upgradeNow() } }
                            .controlSize(.small)
                            .disabled(m.busy || u.state != "ready")
                    }
                } else if st == "installing" {
                    Text(u.map { $0.latest.isEmpty ? "正在升级…" : "正在升级到 \($0.latest)…" } ?? "正在升级…").font(.lcSmall).foregroundColor(LC.text2)
                } else if let u, st == "failed" {
                    Text((u.latest.isEmpty ? "检查更新失败：" : "升级失败：") + u.error)
                        .font(.lcSmall).foregroundColor(LC.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Toggle(isOn: Binding(get: { m.autoUpdate }, set: { on in Task { await m.setAutoUpdate(on) } })) {
                    HStack(spacing: 4) {
                        Text("自动升级").font(.lcBody)
                        InfoTip(text: "空闲超过 1 分钟时自动换上新版本。关掉后照样检查，有新版本时点「立即升级」。")
                    }
                }
                .toggleStyle(.switch)
                .disabled(m.busy)
            }
        }
    }

    func updateNote(_ u: UpdateInfo) -> String? {
        if u.state == "downloading" { return "正在下载…" }
        if u.state == "ready", m.autoUpdate, (m.idleSecs ?? 0) < 60 { return "空闲后自动升级" }
        return nil
    }

    var mcpSection: some View {
        section("MCP 服务器", trailing: AnyView(Button { page = .mcp(nil) } label: { HStack(spacing: 3) { Icon(.plus, size: 12); Text("添加") } }.buttonStyle(.plain).foregroundColor(LC.accent).font(.lcSmall))) {
            if m.mcp.isEmpty { Text("还没有 MCP").font(.lcSmall).foregroundColor(LC.text2) }
            VStack(spacing: 6) {
                ForEach(m.mcp) { x in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(dot(x)).frame(width: 7, height: 7).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(x.name).font(.lcBody)
                                Text(x.transport == "http" ? "HTTP" : "stdio").font(.system(size: 10)).foregroundColor(LC.text2)
                            }
                            Text(sub(x)).font(.lcSmall).foregroundColor(x.state == "error" ? LC.danger : LC.text2).lineLimit(3).textSelection(.enabled)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { x.enabled }, set: { on in Task { await m.toggle(x, on) } })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Menu {
                            Button("编辑") { page = .mcp(x) }
                            Button("删除", role: .destructive) { Task { await m.remove(x) } }
                        } label: { IconImage.image(.more, size: 16) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(LC.bg2))
                }
            }
        }
    }

    // MARK: 浏览器

    func browserSection(_ b: BrowserInfo) -> some View {
        section("浏览器") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { b.enabled }, set: { on in Task { await m.setBrowser(enabled: on) } })) {
                    Text("允许 AI 使用浏览器").font(.lcBody)
                }
                .toggleStyle(.switch)
                .disabled(m.busy)
                Toggle(isOn: Binding(get: { b.canShow && b.headed }, set: { on in Task { await m.setBrowser(headed: on) } })) {
                    HStack(spacing: 4) {
                        Text("显示浏览器窗口").font(.lcBody).foregroundColor(b.canShow ? LC.text : LC.text2)
                        if !b.canShow { InfoTip(text: "这台电脑没有图形会话，浏览器只能在后台运行。") }
                    }
                }
                .toggleStyle(.switch)
                .disabled(m.busy || !b.canShow)
                HStack {
                    Text("内核").font(.lcBody)
                    Spacer()
                    Text(b.engine).font(.lcSmall).foregroundColor(LC.text2).lineLimit(1).truncationMode(.middle).help(b.engine)
                }
                Text("一直允许的网站").font(.lcSmall).foregroundColor(LC.text2).padding(.top, 2)
                if b.alwaysSites.isEmpty {
                    Text("无").font(.lcSmall).foregroundColor(LC.text2)
                } else {
                    VStack(spacing: 6) {
                        ForEach(b.alwaysSites, id: \.self) { site in
                            HStack(spacing: 8) {
                                Icon(.globe, size: 14).foregroundColor(LC.text2)
                                Text(site).font(.lcBody).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer()
                                Button { Task { await m.removeSite(site) } } label: { Icon(.trash, size: 14) }
                                    .buttonStyle(.plain)
                                    .foregroundColor(LC.text2)
                                    .help("删除")
                                    .disabled(m.busy)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(LC.bg2))
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("清除浏览器数据") { page = .clearBrowser }.controlSize(.small).disabled(m.busy)
                }
            }
        }
    }

    var clearBrowserConfirm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("清除浏览器数据").font(.system(size: 15, weight: .semibold))
            Text("会清掉浏览器里的登录状态、Cookie 和缓存。").font(.lcBody).foregroundColor(LC.text2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { page = .main }
                Button("清除") { Task { await m.clearBrowser(); page = .main } }.foregroundColor(LC.danger)
            }
        }
        .padding(16)
    }

    func dot(_ x: McpItem) -> Color {
        if !x.enabled { return LC.text2.opacity(0.4) }
        switch x.state {
        case "connected": return LC.green
        case "connecting": return LC.warning
        case "error": return LC.danger
        default: return LC.text2.opacity(0.4)
        }
    }

    func sub(_ x: McpItem) -> String {
        if !x.enabled { return "已停用" }
        switch x.state {
        case "connected": return "已连接 · \(x.tools) 个工具"
        case "connecting": return "正在连接"
        case "error": return "出错：" + x.error
        case "": return x.transport == "http" ? x.url : ([x.command] + x.args).joined(separator: " ")
        default: return x.state
        }
    }

    var footer: some View {
        HStack(spacing: 14) {
            Button("日志") { page = .logs }
            if m.joined { Button("退出服务器") { page = .leave } }
            Spacer()
            if !m.joined { Text(m.appVersion).foregroundColor(LC.text2) }
            Button { NSApp.terminate(nil) } label: { Icon(.power, size: 14) }.help("退出 Limon Worker")
        }
        .buttonStyle(.plain)
        .font(.lcSmall)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    var leaveConfirm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("退出服务器").font(.system(size: 15, weight: .semibold))
            Text("会卸载登录自启服务并清除本机凭据。管理员可在后台删除这台 Worker；之后要用需要新的注册码。").font(.lcBody).foregroundColor(LC.text2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { page = .main }
                Button("退出服务器") { Task { await m.leave(); page = .main } }.foregroundColor(LC.danger)
            }
        }
        .padding(16)
    }

    func section<C: View>(_ title: String, trailing: AnyView? = nil, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(LC.text2)
                Spacer()
                trailing
            }
            c()
        }
    }
}

/// i 图标：点开看说明。
struct InfoTip: View {
    var text: String
    @State var show = false
    var body: some View {
        Button { show.toggle() } label: { Icon(.info, size: 13).foregroundColor(LC.text2) }
            .buttonStyle(.plain)
            .popover(isPresented: $show, arrowEdge: .bottom) {
                Text(text)
                    .font(.lcBody)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 240, alignment: .leading)
                    .padding(12)
            }
    }
}

// MARK: MCP 表单

struct McpFormView: View {
    @ObservedObject var m: WorkerModel
    var item: McpItem?
    var back: () -> Void
    @State var f = McpForm()
    @State var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { back() } label: { Icon(.chevronLeft, size: 16) }.buttonStyle(.plain)
                Text(item == nil ? "添加 MCP" : "编辑 MCP").font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("名字", text: $f.name).textFieldStyle(.roundedBorder)
                    Picker("", selection: $f.transport) {
                        Text("stdio").tag("stdio")
                        Text("HTTP").tag("http")
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    if f.transport == "http" {
                        TextField("URL", text: $f.url).textFieldStyle(.roundedBorder)
                        kvList("请求头", $f.headers)
                    } else {
                        TextField("命令，例如 npx", text: $f.command).textFieldStyle(.roundedBorder)
                        Text("参数（每行一个）").font(.lcSmall).foregroundColor(LC.text2)
                        TextEditor(text: $f.args).font(.system(size: 12, design: .monospaced)).frame(height: 70)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(LC.separator))
                        kvList("环境变量", $f.env)
                        TextField("工作目录（可不填）", text: $f.cwd).textFieldStyle(.roundedBorder)
                    }
                    Toggle("信任，不用确认", isOn: $f.trusted).toggleStyle(.switch).controlSize(.small)
                    if let error { MessageBar(text: error, error: true) }
                }
                .padding(14)
            }
            .frame(maxHeight: 460)
            Divider()
            HStack {
                Spacer()
                Button("取消") { back() }
                Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(m.busy)
            }
            .padding(12)
        }
        .onAppear { if let item { f = McpForm(item) } }
    }

    func kvList(_ title: String, _ items: Binding<[KV]>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.lcSmall).foregroundColor(LC.text2)
                Spacer()
                Button { items.wrappedValue.append(KV(key: "", value: "")) } label: { Icon(.plus, size: 12) }.buttonStyle(.plain)
            }
            ForEach(items) { $kv in
                HStack(spacing: 6) {
                    TextField("名称", text: $kv.key).textFieldStyle(.roundedBorder)
                    TextField("值", text: $kv.value).textFieldStyle(.roundedBorder)
                    Button { items.wrappedValue.removeAll { $0.id == kv.id } } label: { Icon(.x, size: 12) }.buttonStyle(.plain)
                }
            }
        }
    }

    func save() {
        error = nil
        guard !f.name.trimmingCharacters(in: .whitespaces).isEmpty else { error = "请填写名字"; return }
        if f.transport == "http" && f.url.isEmpty { error = "请填写 URL"; return }
        if f.transport != "http" && f.command.isEmpty { error = "请填写命令"; return }
        Task {
            let ok = item == nil ? await m.add(f) : await m.edit(item!, f)
            if ok { back() } else { error = m.message }
        }
    }
}

// MARK: 日志

struct LogsView: View {
    @ObservedObject var m: WorkerModel
    var back: () -> Void
    @State var text = "正在读取…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { back() } label: { Icon(.chevronLeft, size: 16) }.buttonStyle(.plain)
                Text("日志").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("刷新") { Task { text = await m.logs() } }.buttonStyle(.plain).font(.lcSmall)
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.dataDir).appendingPathComponent("worker.log")])
                }
                .buttonStyle(.plain).font(.lcSmall)
            }
            .padding(14)
            Divider()
            ScrollViewReader { p in
                ScrollView {
                    Text(text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .id("end")
                }
                .frame(height: 420)
                .onChange(of: text) { _ in p.scrollTo("end", anchor: .bottom) }
            }
        }
        .task { text = await m.logs(); if text.isEmpty { text = "（还没有日志）" } }
    }
}
