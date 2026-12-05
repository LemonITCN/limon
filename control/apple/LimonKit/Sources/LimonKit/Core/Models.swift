import Foundation

// 数据结构（docs/api.md；权威定义 crates/limon-proto/src/api.rs）。JSON 是 snake_case，解码时自动转成驼峰。

public struct User: Codable, Equatable {
    public var id: String
    public var username: String
    public var displayName: String
    public var email: String?
    public var role: String
}

public struct BiometricKeyInfo: Codable, Equatable {
    public var id: String
    public var label: String
    public var createdAt: Int64
    public var currentDevice: Bool?
}

public struct SecurityInfo: Codable, Equatable {
    public var totpEnabled: Bool
    public var twofaMode: String
    public var launchMethod: String
    public var lockAfterS: Int64
    public var biometricKeys: [BiometricKeyInfo]
}

public struct Me: Codable, Equatable {
    public var user: User
    public var security: SecurityInfo
    public var locked: Bool
    public var mustChangePassword: Bool?
}

public struct LoginResult: Codable {
    public var token: String?
    public var user: User?
    public var mustChangePassword: Bool?
    public var needTotp: Bool?
    public var ticket: String?
}

public struct TokenInfo: Codable, Identifiable, Equatable {
    public var id: String
    public var deviceName: String
    public var platform: String
    public var lastIp: String
    public var lastSeen: Int64
    public var createdAt: Int64
    public var current: Bool
}

public struct EmailPrefs: Codable, Equatable {
    public var taskDone: Bool
    public var taskFailed: Bool
    public var confirm: Bool
    public var sessionError: Bool
}

public struct NotifyPrefs: Codable, Equatable {
    public var email: EmailPrefs
}

public struct ModelRef: Codable, Hashable {
    public var providerId: String
    public var modelId: String
    public init(providerId: String, modelId: String) {
        self.providerId = providerId
        self.modelId = modelId
    }
}

public struct ModelInfo: Codable, Identifiable, Equatable {
    public var providerId: String
    public var providerName: String
    public var modelId: String
    public var name: String
    public var vision: Bool
    public var context: Int64
    public var reasoning: Bool?
    public var kind: String?
    public var id: String { providerId + "/" + modelId }
    public var ref: ModelRef { ModelRef(providerId: providerId, modelId: modelId) }
    public var isImage: Bool { kind == "image" }
}

public enum Permission: String, Codable, CaseIterable, Identifiable {
    case full, confirm, readonly
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .full: return "完全信任"
        case .confirm: return "危险操作需确认"
        case .readonly: return "只读"
        }
    }
    public var short: String {
        switch self {
        case .full: return "完全信任"
        case .confirm: return "需确认"
        case .readonly: return "只读"
        }
    }
    var icon: IconName {
        switch self {
        case .full: return .zap
        case .confirm: return .shieldCheck
        case .readonly: return .eye
        }
    }
    var rank: Int {
        switch self {
        case .readonly: return 0
        case .confirm: return 1
        case .full: return 2
        }
    }
}

public struct WorkerInfo: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var online: Bool
    public var hostname: String
    public var os: String
    public var arch: String
    public var version: String
    public var hasGui: Bool
    public var maxPermission: Permission
    public var lastSeen: Int64
    public var mcpCount: Int64
    public var updateVersion: String?
}

public struct KeyValue: Codable, Equatable, Identifiable {
    public var key: String
    public var value: String
    public var id = UUID()
    enum CodingKeys: String, CodingKey { case key, value }
    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct McpToolInfo: Codable, Equatable {
    public var name: String
    public var description: String?
}

public struct McpStatus: Codable, Equatable {
    public var state: String
    public var error: String?
    public var tools: [McpToolInfo]?
}

public struct McpServer: Codable, Identifiable, Equatable {
    public var id: String
    public var scope: String?
    public var workerId: String?
    public var name: String
    public var enabled: Bool
    public var trusted: Bool?
    public var transport: String?
    public var command: String?
    public var args: [String]?
    public var env: [KeyValue]?
    public var cwd: String?
    public var url: String?
    public var headers: [KeyValue]?
    public var status: McpStatus
}

/// POST / PUT 用的 MCP 配置。
public struct McpServerInput: Codable, Equatable {
    public var name = ""
    public var enabled = true
    public var trusted = false
    public var transport = "stdio"
    public var command = ""
    public var args: [String] = []
    public var env: [KeyValue] = []
    public var cwd = ""
    public var url = ""
    public var headers: [KeyValue] = []

    public init() {}
    public init(_ s: McpServer) {
        name = s.name
        enabled = s.enabled
        trusted = s.trusted ?? false
        transport = s.transport ?? "stdio"
        command = s.command ?? ""
        args = s.args ?? []
        env = s.env ?? []
        cwd = s.cwd ?? ""
        url = s.url ?? ""
        headers = s.headers ?? []
    }
}

/// GET /api/sessions/{id}/mcp 的一项。
public struct SessionMcp: Codable, Identifiable, Equatable {
    public var id: String
    public var scope: String?
    public var workerId: String?
    public var name: String
    public var enabled: Bool
    public var status: McpStatus
    public var enabledInSession: Bool?
}

public struct ConfirmInfo: Codable, Equatable {
    public var id: String
    public var kind: String?
    public var tool: String
    public var workerId: String?
    public var summary: String
    public var reason: String
    public var expiresAt: Int64
}

public struct Session: Codable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var model: ModelRef
    public var permission: Permission
    public var workers: [String]
    public var disabledMcp: [String]
    public var status: String
    public var source: String
    public var taskId: String?
    public var pinned: Bool
    public var createdAt: Int64
    public var updatedAt: Int64
    public var lastMessagePreview: String?
    public var pendingConfirm: ConfirmInfo?
}

public struct AttachmentInfo: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var mime: String
    public var size: Int64
}

/// 只取宿主要用的字段（消息原样交给渲染器）。
public struct MessageLite: Codable {
    public var id: String
    public var seq: Int64
    public var role: String
    public var text: String
    public var attachments: [AttachmentInfo]?
    public var queued: Bool?
}

public struct LimonNotification: Codable, Identifiable, Equatable {
    public var id: String
    public var kind: String
    public var title: String
    public var body: String
    public var sessionId: String?
    public var taskId: String?
    public var read: Bool
    public var createdAt: Int64
}

public struct NotificationList: Codable {
    public var items: [LimonNotification]
    public var unread: Int64
}

public enum Schedule: Codable, Equatable {
    case cron(expr: String, tz: String)
    case interval(minutes: Int64)
    case once(at: Int64)

    enum K: String, CodingKey { case kind, expr, tz, minutes, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "interval": self = .interval(minutes: try c.decode(Int64.self, forKey: .minutes))
        case "once": self = .once(at: try c.decode(Int64.self, forKey: .at))
        default: self = .cron(expr: try c.decode(String.self, forKey: .expr), tz: (try? c.decode(String.self, forKey: .tz)) ?? "")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        switch self {
        case let .cron(expr, tz):
            try c.encode("cron", forKey: .kind)
            try c.encode(expr, forKey: .expr)
            try c.encode(tz, forKey: .tz)
        case let .interval(m):
            try c.encode("interval", forKey: .kind)
            try c.encode(m, forKey: .minutes)
        case let .once(at):
            try c.encode("once", forKey: .kind)
            try c.encode(at, forKey: .at)
        }
    }
}

public struct TaskNotify: Codable, Equatable {
    public var onSuccess: Bool
    public var onFailure: Bool
}

public struct TaskRun: Codable, Identifiable, Equatable {
    public var id: String
    public var taskId: String
    public var sessionId: String?
    public var startedAt: Int64
    public var finishedAt: Int64?
    public var status: String
    public var summary: String?
    public var error: String?
}

public struct TaskInput: Codable, Equatable {
    public var name: String
    public var workers: [String]
    public var model: ModelRef
    public var prompt: String
    public var permission: Permission
    public var disabledMcp: [String]
    public var schedule: Schedule
    public var missed: String
    public var reuseSession: Bool
    public var notify: TaskNotify
    public var enabled: Bool
}

public struct LimonTask: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var workers: [String]
    public var model: ModelRef
    public var prompt: String
    public var permission: Permission
    public var disabledMcp: [String]
    public var schedule: Schedule
    public var missed: String
    public var reuseSession: Bool
    public var notify: TaskNotify
    public var enabled: Bool
    public var nextRunAt: Int64?
    public var lastRun: TaskRun?
    public var createdAt: Int64

    public var input: TaskInput {
        TaskInput(name: name, workers: workers, model: model, prompt: prompt, permission: permission, disabledMcp: disabledMcp, schedule: schedule, missed: missed, reuseSession: reuseSession, notify: notify, enabled: enabled)
    }
}

public struct ServerInfo: Codable {
    public var product: String
    public var version: String
    public var time: Int64
}

public struct UpdateFile: Codable {
    public var name: String
    public var size: Int64
    public var sha256: String
    public var url: String
}

public struct UpdateLatest: Codable {
    public var version: String?
    public var notes: String?
    public var files: [UpdateFile]?
    public var sumsUrl: String?
    public var sigUrl: String?
}
