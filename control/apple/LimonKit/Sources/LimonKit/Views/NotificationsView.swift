import SwiftUI

/// 通知（docs/ui.md 3.8）。
struct NotificationsView: View {
    @EnvironmentObject var store: AppStore
    @State var items: [LimonNotification] = []
    @State var more = false
    @State var loading = true

    var body: some View {
        List {
            ForEach(items) { n in
                Button { open(n) } label: { NotificationRow(n: n) }
                    .buttonStyle(.plain)
                    .listRowBackground(LC.bg)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 12))
                    .onAppear { if n.id == items.last?.id && more { Task { await load(reset: false) } } }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .lcPage()
        .overlay { if items.isEmpty && !loading { EmptyHint(icon: .bell, text: "没有通知") } }
        .navigationTitle("通知")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { readAll() } label: { HStack(spacing: 4) { Icon(.checkCheck, size: 16); Text("全部已读") } }
                    .disabled(store.unread == 0 && !items.contains { !$0.read })
            }
        }
        .task { await load(reset: true) }
        .refreshable { await load(reset: true) }
        .onReceive(NotificationCenter.default.publisher(for: .limonNotification)) { note in
            if let n = note.userInfo?["n"] as? LimonNotification, !items.contains(where: { $0.id == n.id }) { items.insert(n, at: 0) }
        }
    }

    func load(reset: Bool) async {
        guard let api = store.api else { return }
        loading = true
        var p = "/api/notifications?limit=50"
        if !reset, let last = items.last { p += "&before=\(last.createdAt)" }
        do {
            let l: NotificationList = try await api.get(p)
            if reset { items = l.items } else { items += l.items.filter { n in !items.contains { $0.id == n.id } } }
            more = l.items.count >= 50
            store.unread = Int(l.unread)
            store.notifier.setBadge(store.unread)
        } catch { store.showToast(APIError.from(error).message) }
        loading = false
    }

    func open(_ n: LimonNotification) {
        if !n.read, let api = store.api {
            if let i = items.firstIndex(where: { $0.id == n.id }) { items[i].read = true }
            store.unread = max(0, store.unread - 1)
            store.notifier.setBadge(store.unread)
            Task { try? await api.send("POST", "/api/notifications/read", ["ids": [n.id]]) }
        }
        if let sid = n.sessionId { store.openSession(sid) }
    }

    func readAll() {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("POST", "/api/notifications/read", ["all": true])
                for i in items.indices { items[i].read = true }
                store.unread = 0
                store.notifier.setBadge(0)
                store.notifier.clearDelivered()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

struct NotificationRow: View {
    var n: LimonNotification
    var icon: IconName {
        switch n.kind {
        case "task_done": return .check
        case "task_failed": return .x
        case "confirm": return .shieldCheck
        case "session_error": return .alertCircle
        default: return .bell
        }
    }
    var color: Color {
        switch n.kind {
        case "task_done": return LC.green
        case "task_failed", "session_error": return LC.danger
        case "confirm": return LC.warning
        default: return LC.text2
        }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(n.read ? Color.clear : LC.lemon).frame(width: 3)
            Icon(icon, size: 18).foregroundColor(color).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(n.title).font(.system(size: LC.bodySize, weight: n.read ? .regular : .semibold)).foregroundColor(LC.text).lineLimit(1)
                    Spacer()
                    Text(Fmt.time(n.createdAt)).font(.lcSmall).foregroundColor(LC.text2)
                }
                if !n.body.isEmpty { Text(n.body).font(.system(size: 13)).foregroundColor(LC.text2).lineLimit(3) }
            }
            .padding(.vertical, 10)
        }
        .contentShape(Rectangle())
    }
}
