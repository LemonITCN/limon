import SwiftUI
import LimonCore

/// 保存的网站账号（docs/api.md：GET /api/me/credentials）。服务器不返回密码。
struct SavedCredential: Codable, Identifiable, Equatable {
    var id: String
    var origin: String
    var username: String
    var createdAt: Int64
    var lastUsedAt: Int64?
}

/// 已保存的网站密码：worker 内置浏览器「填写登录信息」时保存的账号，可逐条删除。
struct SavedCredentialsView: View {
    @EnvironmentObject var store: AppStore
    @State var list: [SavedCredential] = []
    @State var loaded = false
    @State var deleting: SavedCredential?

    var body: some View {
        Group {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if list.isEmpty {
                EmptyHint(icon: .key, text: "没有保存的网站密码")
            } else {
                PageScroll {
                    Card {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, c in
                            if i > 0 { RowDivider() }
                            CardRow(icon: .globe, title: c.origin, subtitle: subtitle(c)) {
                                Button { deleting = c } label: { Icon(.trash, size: 16) }
                                    .iconButton()
                                    .help("删除")
                            }
                        }
                    }
                }
            }
        }
        .lcPage()
        .navigationTitle("已保存的网站密码")
        .task { await load() }
        .refreshable { await load() }
        .alert("删除保存的密码", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let c = deleting { remove(c) }
                deleting = nil
            }
        } message: { Text("删除后，下次登录「\(deleting?.origin ?? "")」需要重新填写。") }
    }

    func subtitle(_ c: SavedCredential) -> String {
        let t = Fmt.dateTime(c.lastUsedAt ?? 0)
        return t.isEmpty ? c.username : "\(c.username) · 上次使用 \(t)"
    }

    func load() async {
        guard let api = store.api else { return }
        do { list = try await api.get("/api/me/credentials") } catch { store.showToast(APIError.from(error).message) }
        loaded = true
    }

    func remove(_ c: SavedCredential) {
        guard let api = store.api else { return }
        let id = c.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? c.id
        Task {
            do {
                try await api.send("DELETE", "/api/me/credentials/\(id)")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}
