#if os(macOS)
import Foundation
import SwiftUI
import AppKit
import CryptoKit

/// 桌面检查更新（docs/client-dev.md）：经服务器镜像查最新版本；下载时先验 control 发布签名，再核对 SHA-256，
/// 校验通过后放进「下载」文件夹由用户替换（App 包要整体替换，不在运行中自己覆盖自己）。
@MainActor
enum Updater {
    /// crates/limon-update/keys/control.pub（Ed25519 公钥，base64）
    static let controlPub = "DAbPoTkCDBvnIDWaf7vFu5pWUD/ozKg9LQsSANfme2Q="
    static var timer: Timer?

    static func newer(_ a: String, than b: String) -> Bool {
        let p = { (s: String) -> [Int] in s.trimmingCharacters(in: CharacterSet(charactersIn: "v")).split(separator: ".").map { Int($0) ?? 0 } }
        let x = p(a), y = p(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    static func start(_ store: AppStore) {
        timer?.invalidate()
        Task { await check(store, manual: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak store] _ in
            Task { @MainActor in if let store { await check(store, manual: false) } }
        }
    }

    static func check(_ store: AppStore, manual: Bool) async {
        guard let api = store.api else { return }
        do {
            let l: UpdateLatest = try await api.get("/api/update/latest?component=control&os=macos&arch=universal")
            if let v = l.version, newer(v, than: ClientInfo.version), file(l) != nil {
                store.update = l
                if !manual { store.showToast("Limon 有新版本 \(v)") }
            } else {
                store.update = nil
                if manual { store.showToast("已是最新版本") }
            }
        } catch {
            if manual { store.showToast(APIError.from(error).message) }
        }
    }

    static func file(_ l: UpdateLatest) -> UpdateFile? {
        l.files?.first { $0.name.hasPrefix("limon-control-") && $0.name.hasSuffix("-macos-universal.zip") }
    }

    static func download(_ store: AppStore) async throws -> URL {
        guard let api = store.api, let l = store.update, let f = file(l), let sumsUrl = l.sumsUrl, let sigUrl = l.sigUrl else {
            throw APIError(status: 0, code: "invalid", message: "没有可下载的新版本")
        }
        let sums = try await api.download(sumsUrl)
        let sig = String(decoding: try await api.download(sigUrl), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pubData = Data(base64Encoded: controlPub), let sigData = Data(base64Encoded: sig),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData), key.isValidSignature(sigData, for: sums) else {
            throw APIError(status: 0, code: "invalid", message: "发布签名不对，已拒绝这个更新")
        }
        let want = String(decoding: sums, as: UTF8.self).split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { return nil }
            return (parts[0].lowercased(), parts.last!.trimmingCharacters(in: CharacterSet(charactersIn: "*")))
        }.first { $0.1 == f.name }?.0
        guard let want else { throw APIError(status: 0, code: "invalid", message: "签名清单里没有 \(f.name)") }
        let data = try await api.download(f.url)
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == want else { throw APIError(status: 0, code: "invalid", message: "下载的文件校验不对，请重试") }
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(f.name)
        try data.write(to: url)
        return url
    }
}

struct UpdateRow: View {
    @EnvironmentObject var store: AppStore
    @State var busy = false
    var body: some View {
        CardRow(icon: .download, title: "检查更新", subtitle: store.update?.version.map { "有新版本 \($0)" }) {
            if busy {
                Spinner().foregroundColor(LC.text2)
            } else if store.update != nil {
                Button("下载") { download() }.buttonStyle(.plain).foregroundColor(LC.accent).font(.system(size: LC.bodySize, weight: .semibold))
            } else {
                Button("检查") {
                    busy = true
                    Task {
                        await Updater.check(store, manual: true)
                        busy = false
                    }
                }
                .buttonStyle(.plain).foregroundColor(LC.accent).font(.lcBody)
            }
        }
    }

    func download() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let url = try await Updater.download(store)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                store.showToast("已下载并校验，解压后替换「应用程序」里的 Limon")
            } catch {
                store.showToast(APIError.from(error).message)
            }
        }
    }
}
#endif
