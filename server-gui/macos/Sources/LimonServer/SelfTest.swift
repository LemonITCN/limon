import Foundation
import AppKit
import LimonUI

/// 自测（开发用）：LIMON_SERVER_GUI_SELFTEST=1 LIMON_SERVER_GUI_DATA=<临时目录> LIMON_SERVER_GUI_PORT=<端口>
/// 前台启动服务器 → 读运行信息里的客户端地址与初始化网址 → 停止。
@MainActor
enum ServerSelfTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["LIMON_SERVER_GUI_SELFTEST"] == "1" }

    /// LIMON_GUI_SNAPSHOT=<目录>：把菜单栏面板按浅色 / 深色各画一张 PNG 后退出（核对界面用，不启动服务器）。
    static var snapshotDir: URL? { ProcessInfo.processInfo.environment["LIMON_GUI_SNAPSHOT"].map { URL(fileURLWithPath: $0) } }

    static func snapshot(_ m: ServerModel, dir: URL) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            await WindowSnapshot.write(ServerPanel(m: m), size: NSSize(width: 400, height: 0), name: "server-panel", dir: dir)
            say("界面截图已写到 \(dir.path)")
            exit(0)
        }
    }

    static func say(_ s: String) {
        print("[server-selftest] " + s)
        fflush(stdout)
    }

    static func run(_ m: ServerModel) {
        Task { @MainActor in
            if let p = ProcessInfo.processInfo.environment["LIMON_SERVER_GUI_PORT"] { m.port = p }
            m.publicHost = "127.0.0.1"
            try? await Task.sleep(nanoseconds: 500_000_000)
            say("limon-server \(m.version)，数据目录 \(m.dataDir.path)，系统服务 \(m.serviceInstalled ? "已安装" : "未安装")")
            m.start()
            var ok = false
            for _ in 0..<150 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if case .foreground = m.mode, !m.address.isEmpty { ok = true; break }
            }
            say("状态：\(m.mode)，地址：\(m.address)")
            say("初始化网址：\(m.setupURL.map { $0.replacingOccurrences(of: #"#.*"#, with: "#…", options: .regularExpression) } ?? "无")")
            say("管理网页：\(m.adminURL?.absoluteString ?? "")")
            say("日志 \(m.logs.count) 行：\(m.logs.suffix(3).joined(separator: " | "))")
            m.stop()
            for _ in 0..<50 where m.child != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            say("停止后：\(m.mode)")
            ok = ok && m.child == nil && m.setupURL != nil
            say(ok ? "结果：通过" : "结果：失败")
            exit(ok ? 0 : 1)
        }
    }
}
