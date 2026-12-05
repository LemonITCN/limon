import SwiftUI

/// 会话列表的一行（docs/ui.md 3.5）。
struct SessionRow: View {
    @EnvironmentObject var store: AppStore
    var s: Session

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if (s.agentId ?? "").isEmpty {
                        Mascot(size: 16)
                    } else if let ag = store.agent(s.agentId) {
                        AgentBadge(icon: ag.input.icon, color: ag.input.color, size: 16)
                    }
                    if s.pinned { Icon(.pin, size: 12).foregroundColor(LC.text2) }
                    if s.source == "task" { Icon(.clock, size: 12).foregroundColor(LC.text2) }
                    Text(s.title.isEmpty ? "新会话" : s.title)
                        .font(.system(size: LC.bodySize, weight: .medium))
                        .foregroundColor(LC.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Fmt.time(s.updatedAt)).font(.lcSmall).foregroundColor(LC.text2)
                }
                HStack(spacing: 6) {
                    workerBadges
                    Text(s.lastMessagePreview ?? "")
                        .font(.system(size: 13))
                        .foregroundColor(LC.text2)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    status
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder var workerBadges: some View {
        let ws = s.workers.compactMap { store.worker($0) }
        if !ws.isEmpty {
            HStack(spacing: 4) {
                ForEach(ws.prefix(2)) { w in
                    HStack(spacing: 2) {
                        Icon(OSIcon.of(w.os), size: 11)
                        Text(String(w.name.prefix(6))).font(.system(size: 11))
                    }
                    .foregroundColor(LC.text2)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(LC.separator.opacity(0.6)))
                }
                if ws.count > 2 { Text("+\(ws.count - 2)").font(.system(size: 11)).foregroundColor(LC.text2) }
            }
        }
    }

    @ViewBuilder var status: some View {
        switch s.status {
        case "running": Spinner(size: 12).foregroundColor(LC.text2).help("运行中")
        case "waiting_confirm": StatusDot(color: LC.warning).help("等待确认")
        case "error": StatusDot(color: LC.danger).help("出错")
        default: EmptyView()
        }
    }
}

/// 重命名 / 删除的确认状态（列表和侧边栏共用）。
struct SessionActions: ViewModifier {
    @EnvironmentObject var store: AppStore
    @Binding var renaming: Session?
    @Binding var deleting: Session?
    @State var title = ""

    func body(content: Content) -> some View {
        content
            .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("标题", text: $title)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let s = renaming { store.rename(s, to: title) }
                    renaming = nil
                }
            }
            .onChange(of: renaming) { s in title = s?.title ?? "" }
            .alert("删除会话", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("取消", role: .cancel) { deleting = nil }
                Button("删除", role: .destructive) {
                    if let s = deleting { store.delete(s) }
                    deleting = nil
                }
            } message: {
                Text("会话的消息与附件会一起删除，不能恢复。")
            }
    }
}

extension View {
    func sessionActions(renaming: Binding<Session?>, deleting: Binding<Session?>) -> some View {
        modifier(SessionActions(renaming: renaming, deleting: deleting))
    }
}

struct SessionGroup: Identifiable {
    var id: String
    var items: [Session]
}

extension AppStore {
    /// 置顶在前，其余按今天 / 昨天 / 7 天内 / 更早分组。
    var sessionGroups: [SessionGroup] {
        var out: [SessionGroup] = []
        let pinned = sessions.filter(\.pinned)
        if !pinned.isEmpty { out.append(SessionGroup(id: "置顶", items: pinned)) }
        for s in sessions where !s.pinned {
            let g = Fmt.group(s.updatedAt)
            if let i = out.firstIndex(where: { $0.id == g }) { out[i].items.append(s) } else { out.append(SessionGroup(id: g, items: [s])) }
        }
        return out
    }
}

/// 右键 / 长按菜单。
struct SessionContextMenu: View {
    @EnvironmentObject var store: AppStore
    var s: Session
    @Binding var renaming: Session?
    @Binding var deleting: Session?
    var body: some View {
        Button { store.togglePin(s) } label: { Text(s.pinned ? "取消置顶" : "置顶") }
        Button { renaming = s } label: { Text("重命名") }
        Divider()
        Button(role: .destructive) { deleting = s } label: { Text("删除") }
    }
}

// MARK: 手机：会话列表（导航栈第一页）

struct SessionListView: View {
    @EnvironmentObject var store: AppStore
    @State var renaming: Session?
    @State var deleting: Session?

    var body: some View {
        List {
            ForEach(store.sessionGroups) { g in
                Section(g.id) {
                    ForEach(g.items) { s in
                        NavigationLink(value: Route.session(s.id)) { SessionRow(s: s) }
                            .listRowBackground(LC.bg)
                            #if os(iOS)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { deleting = s } label: { Text("删除") }
                                Button { renaming = s } label: { Text("重命名") }.tint(.gray)
                                Button { store.togglePin(s) } label: { Text(s.pinned ? "取消置顶" : "置顶") }.tint(LC.accent)
                            }
                            #endif
                            .contextMenu { SessionContextMenu(s: s, renaming: $renaming, deleting: $deleting) }
                            .onAppear { if s.id == store.sessions.last?.id && store.sessionsMore { Task { await store.loadSessions(reset: false) } } }
                    }
                }
            }
            if store.sessionsLoading && !store.sessions.isEmpty {
                HStack { Spacer(); Spinner().foregroundColor(LC.text2); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .lcPage()
        .overlay {
            if store.sessions.isEmpty && !store.sessionsLoading { EmptyHint(mascot: "还没有会话") }
        }
        .refreshable { await store.loadSessions(reset: true) }
        .navigationTitle("对话")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { store.newSession() } label: { Icon(.squarePen, size: 20) }
                    .help("新会话")
            }
        }
        .sessionActions(renaming: $renaming, deleting: $deleting)
    }
}

// MARK: 宽屏：侧边栏

struct SidebarView: View {
    @EnvironmentObject var store: AppStore
    @State var renaming: Session?
    @State var deleting: Session?

    var selection: Binding<String?> {
        Binding(get: {
            if case let .session(id) = store.route { return store.sessionId(forKey: id) }
            return nil
        }, set: { v in
            if let v { store.route = .session(v) }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            Button { store.newSession() } label: {
                HStack(spacing: 8) {
                    Icon(.squarePen, size: 16)
                    Text("新会话")
                    Spacer()
                    #if os(macOS)
                    Text("⌘N").font(.lcSmall).foregroundColor(LC.onLemon.opacity(0.6))
                    #endif
                }
                .padding(.horizontal, 12)
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)

            List(selection: selection) {
                ForEach(store.sessionGroups) { g in
                    Section(g.id) {
                        ForEach(g.items) { s in
                            SessionRow(s: s)
                                .tag(s.id)
                                .contextMenu { SessionContextMenu(s: s, renaming: $renaming, deleting: $deleting) }
                                .onAppear { if s.id == store.sessions.last?.id && store.sessionsMore { Task { await store.loadSessions(reset: false) } } }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if store.sessions.isEmpty && !store.sessionsLoading { EmptyHint(mascot: "还没有会话", size: 48) }
            }
            #if os(iOS)
            .refreshable { await store.loadSessions(reset: true) }
            #endif

            Rectangle().fill(LC.separator).frame(height: 1)
            VStack(spacing: 2) {
                navItem(.workers, icon: .server, title: "Worker")
                navItem(.tasks, icon: .clock, title: "定时任务")
                navItem(.notifications, icon: .bell, title: "通知", badge: store.unread)
                navItem(.settings, icon: .settings, title: "设置")
            }
            .padding(8)
        }
        .sessionActions(renaming: $renaming, deleting: $deleting)
        .navigationTitle("Limon")
    }

    func navItem(_ r: Route, icon: IconName, title: String, badge: Int = 0) -> some View {
        let on = store.route == r
        return Button { store.route = r } label: {
            HStack(spacing: 10) {
                Icon(icon, size: 17)
                Text(title).font(.lcBody)
                Spacer()
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(LC.onLemon)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(LC.lemon))
                }
            }
            .foregroundColor(on ? LC.text : LC.text2)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? LC.separator.opacity(0.8) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
