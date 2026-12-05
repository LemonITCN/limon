import SwiftUI

/// worker 文件浏览器（docs/ui.md 6.2）：选电脑 → 驱动器 → 逐级进入，多选文件 / 文件夹作为引用。
struct WorkerFileBrowser: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    /// 会话已引用的 worker（排在前面）
    var preferred: [String]
    var onPick: ([FileRef]) -> Void

    @State var worker: String?
    @State var listing: FsListing?
    @State var loading = false
    @State var error: String?
    @State var selected: [FileRef] = []

    var computers: [WorkerInfo] {
        store.workers.filter(\.online).sorted { (preferred.contains($0.id) ? 0 : 1, $0.name) < (preferred.contains($1.id) ? 0 : 1, $1.name) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let w = worker {
                    breadcrumb(w)
                    Rectangle().fill(LC.separator).frame(height: 1)
                    entries(w)
                } else {
                    computerList
                }
                if !selected.isEmpty {
                    Rectangle().fill(LC.separator).frame(height: 1)
                    HStack {
                        Text("已选 \(selected.count) 项").font(.lcBody).foregroundColor(LC.text2)
                        Spacer()
                        Button("清除") { selected = [] }.buttonStyle(.plain).foregroundColor(LC.text2).font(.lcBody)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
            .lcPage()
            .navigationTitle(worker.flatMap { store.worker($0)?.name } ?? "从电脑选择")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "引用" : "引用 \(selected.count) 项") {
                        onPick(selected)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #else
        .presentationDetents([.large])
        #endif
        .onAppear {
            if worker == nil, computers.count == 1 { open(computers[0].id, path: "") }
        }
    }

    var computerList: some View {
        List {
            if computers.isEmpty {
                Text("没有在线的电脑").font(.lcBody).foregroundColor(LC.text2)
            }
            ForEach(computers) { w in
                Button { open(w.id, path: "") } label: {
                    HStack(spacing: 12) {
                        Icon(OSIcon.of(w.os), size: 22, weight: 1.6).foregroundColor(LC.text2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.name).font(.lcBody).foregroundColor(LC.text)
                            Text("\(OSIcon.label(w.os)) · \(w.hostname)").font(.lcSmall).foregroundColor(LC.text2)
                        }
                        Spacer()
                        if preferred.contains(w.id) { Tag(text: "已引用") }
                        Chevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(LC.bg)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    func breadcrumb(_ w: String) -> some View {
        let path = listing?.path ?? ""
        return HStack(spacing: 8) {
            Button {
                if path.isEmpty { worker = nil; listing = nil } else { open(w, path: listing?.parent ?? "") }
            } label: { Icon(.chevronLeft, size: 18) }
                .buttonStyle(.plain).foregroundColor(LC.text2)
                .help("返回上级")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button("全部位置") { open(w, path: "") }.buttonStyle(.plain).foregroundColor(path.isEmpty ? LC.text : LC.accent)
                    ForEach(Array(crumbs(path).enumerated()), id: \.offset) { _, c in
                        Icon(.chevronRight, size: 11).foregroundColor(LC.text2)
                        Button(c.0) { open(w, path: c.1) }.buttonStyle(.plain).foregroundColor(c.1 == path ? LC.text : LC.accent)
                    }
                }
                .font(.system(size: 13))
            }
            if !path.isEmpty {
                let r = FileRef(workerId: w, path: path, isDir: true)
                Button(selected.contains(r) ? "已选" : "选择当前文件夹") { toggle(r) }
                    .buttonStyle(.plain).foregroundColor(LC.accent).font(.system(size: 13, weight: .medium)).fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// 路径拆成面包屑（支持 / 与 \）。
    func crumbs(_ path: String) -> [(String, String)] {
        guard !path.isEmpty else { return [] }
        let win = path.contains("\\") && !path.hasPrefix("/")
        let sep: Character = win ? "\\" : "/"
        var out: [(String, String)] = []
        var acc = path.hasPrefix("/") ? "/" : ""
        if path.hasPrefix("/") { out.append(("/", "/")) }
        for part in path.split(separator: sep) {
            if acc.isEmpty || acc.hasSuffix(String(sep)) { acc += part } else { acc += String(sep) + part }
            out.append((String(part), win && out.isEmpty ? acc + "\\" : acc))
        }
        return out
    }

    @ViewBuilder func entries(_ w: String) -> some View {
        if loading && listing == nil {
            Spinner(size: 20).foregroundColor(LC.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let e = error {
            VStack { ErrorBar(text: e).padding(16); Spacer() }
        } else if let l = listing {
            List {
                let items = l.entries.sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
                ForEach(items) { it in row(w, it, home: l.home ?? "") }
                if l.truncated == true {
                    Text("只显示了前一部分").font(.lcSmall).foregroundColor(LC.text2).listRowBackground(Color.clear)
                }
                if items.isEmpty { Text("空文件夹").font(.lcBody).foregroundColor(LC.text2).listRowBackground(Color.clear) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .top) { if loading { ProgressView().padding(8) } }
        }
    }

    func row(_ w: String, _ it: FsEntry, home: String) -> some View {
        let r = FileRef(workerId: w, path: it.path, isDir: it.isDir)
        let on = selected.contains(r)
        let isHome = it.path == home && !home.isEmpty
        return HStack(spacing: 12) {
            Button { toggle(r) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).stroke(on ? LC.accent : LC.separator, lineWidth: 1.5).frame(width: 20, height: 20)
                    if on { Icon(.check, size: 13, weight: 3).foregroundColor(LC.accent) }
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(on ? "取消选择" : "选择")
            Button {
                if it.isDir { open(w, path: it.path) } else { toggle(r) }
            } label: {
                HStack(spacing: 10) {
                    Icon(it.isDrive == true ? (isHome ? .home : .hardDrive) : (it.isDir ? .folder : .file), size: 18).foregroundColor(it.isDir ? LC.accent : LC.text2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isHome && it.isDrive == true ? "主目录" : it.name).font(.lcBody).foregroundColor(LC.text).lineLimit(1)
                        let meta = [it.isDir ? nil : it.size.map(Fmt.size), (it.modified ?? 0) > 0 ? Fmt.dateTime(it.modified!) : nil, it.isDrive == true ? it.path : nil].compactMap { $0 }
                        if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.lcSmall).foregroundColor(LC.text2).lineLimit(1) }
                    }
                    Spacer()
                    if it.isDir { Chevron() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(LC.bg)
    }

    func toggle(_ r: FileRef) {
        if let i = selected.firstIndex(of: r) { selected.remove(at: i) } else { selected.append(r) }
    }

    func open(_ w: String, path: String) {
        guard let api = store.api else { return }
        worker = w
        loading = true
        error = nil
        let p = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? path
        Task {
            defer { loading = false }
            do {
                listing = try await api.get("/api/workers/\(w)/fs?path=\(p)")
            } catch {
                self.error = APIError.from(error).message
            }
        }
    }
}
