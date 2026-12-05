import Foundation
import AppKit

/// 自测（开发用）：LIMON_WORKER_GUI_SELFTEST=1 LIMON_WORKER_DATA=<临时目录> LIMON_WORKER_JOIN_CODE=<注册码>
/// 走一遍界面背后的命令：加入 → 状态 → 设权限 → MCP 增改停删 → 退出服务器。不装登录自启服务。
@MainActor
enum WorkerSelfTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["LIMON_WORKER_GUI_SELFTEST"] == "1" }

    static func say(_ s: String) {
        print("[worker-selftest] " + s)
        fflush(stdout)
    }

    static func run(_ m: WorkerModel) {
        Task { @MainActor in
            var ok = true
            @MainActor func check(_ c: Bool, _ what: String) {
                say((c ? "通过 " : "失败 ") + what + (c ? "" : "：\(m.message ?? "")"))
                if !c { ok = false }
            }
            await m.refresh()
            say("limon-worker \(m.version)，数据目录 \(m.dataDir)，屏幕录制 \(m.screenOK ? "已授权" : "未授权")，辅助功能 \(m.axOK ? "已授权" : "未授权")")
            if let code = ProcessInfo.processInfo.environment["LIMON_WORKER_JOIN_CODE"] {
                check(await m.exec(["join", code]), "加入服务器")
                // 不装登录自启服务：自测里直接前台跑一个 worker 进程代替
                let p = Process()
                p.executableURL = URL(fileURLWithPath: CLI.path)
                p.arguments = ["run"]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                defer { if p.isRunning { p.terminate() } }
                for _ in 0..<50 {
                    await m.refresh()
                    if m.connected { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                check(m.joined && !m.name.isEmpty, "状态里已加入（\(m.name)）")
                check(m.running && m.connected, "worker 运行并连上服务器")
                await m.setPermission("confirm")
                check(m.permission == "confirm", "本机权限上限改为 confirm")
                var f = McpForm()
                f.name = "gui-test"
                f.command = "echo"
                f.args = "hello"
                f.env = [KV(key: "A", value: "1")]
                check(await m.add(f), "添加 MCP")
                for _ in 0..<25 where !m.mcp.contains(where: { $0.name == "gui-test" }) {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    await m.refresh()
                }
                check(m.mcp.contains { $0.name == "gui-test" }, "MCP 列表里有 gui-test（\(m.mcp.map(\.name))）")
                if let it = m.mcp.first(where: { $0.name == "gui-test" }) {
                    var g = McpForm(it)
                    g.args = "hello\nworld"
                    check(await m.edit(it, g), "编辑 MCP（mcp edit）")
                    for _ in 0..<25 where !m.mcp.contains(where: { $0.name == "gui-test" && $0.args.count == 2 }) {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        await m.refresh()
                    }
                    check(m.mcp.first { $0.name == "gui-test" }?.args == ["hello", "world"], "编辑后参数是 hello world（\(m.mcp.first { $0.name == "gui-test" }?.args ?? [])）")
                }
                if let it = m.mcp.first(where: { $0.name == "gui-test" }) {
                    await m.toggle(it, false)
                    for _ in 0..<25 where m.mcp.first(where: { $0.name == "gui-test" })?.enabled != false {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        await m.refresh()
                    }
                    check(m.mcp.first { $0.name == "gui-test" }?.enabled == false, "停用 MCP")
                    if let x = m.mcp.first(where: { $0.name == "gui-test" }) { await m.remove(x) }
                    for _ in 0..<25 where m.mcp.contains(where: { $0.name == "gui-test" }) {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        await m.refresh()
                    }
                    check(!m.mcp.contains { $0.name == "gui-test" }, "删除 MCP")
                }
                let logs = await m.logs()
                say("日志 \(logs.count) 字")
                if p.isRunning { p.terminate() }
                await m.leave()
                check(!m.joined, "退出服务器")
            }
            say(ok ? "结果：通过" : "结果：失败")
            exit(ok ? 0 : 1)
        }
    }
}
