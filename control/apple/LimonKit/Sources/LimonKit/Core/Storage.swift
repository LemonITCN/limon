import Foundation
import Security

/// 登录凭据：令牌只存系统钥匙串（docs/security.md 1）。
public struct Credentials: Codable, Equatable {
    public var server: String
    public var token: String
    public var tokenId: String?
    public var username: String
    /// 生物识别解锁：服务器给的 key_id 与 Secure Enclave 私钥的封装数据（只能在本机安全硬件里使用）
    public var bioKeyId: String?
    public var bioKeyData: Data?
}

public enum Keychain {
    static let service = "cn.lemonit.limon"
    static let account = "credentials"
    /// 自测模式下不碰钥匙串（重新编译的临时签名应用访问旧条目会弹授权框）
    nonisolated(unsafe) static var memoryOnly = false
    nonisolated(unsafe) static var memory: Data?

    static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public static func load() -> Credentials? {
        if memoryOnly { return memory.flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) } }
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: d)
    }

    public static func save(_ c: Credentials?) {
        guard let c, let data = try? JSONEncoder().encode(c) else {
            if memoryOnly { memory = nil; return }
            SecItemDelete(baseQuery() as CFDictionary)
            return
        }
        if memoryOnly { memory = data; return }
        let q = baseQuery()
        let attrs: [String: Any] = [kSecValueData as String: data]
        let st = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if st == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            #if os(iOS)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// 本机偏好（不含敏感信息）。
@MainActor
public final class Prefs: ObservableObject {
    public static let shared = Prefs()
    let d = UserDefaults.standard

    /// system / light / dark
    @Published public var appearance: String { didSet { d.set(appearance, forKey: "appearance") } }
    /// enter / cmdEnter
    @Published public var sendKey: String { didSet { d.set(sendKey, forKey: "sendKey") } }
    @Published public var systemNotify: Bool { didSet { d.set(systemNotify, forKey: "systemNotify") } }
    @Published public var serverHistory: [String] { didSet { d.set(serverHistory, forKey: "serverHistory") } }
    @Published public var lastUsername: String { didSet { d.set(lastUsername, forKey: "lastUsername") } }

    init() {
        appearance = d.string(forKey: "appearance") ?? "system"
        sendKey = d.string(forKey: "sendKey") ?? "enter"
        systemNotify = d.object(forKey: "systemNotify") as? Bool ?? true
        serverHistory = d.stringArray(forKey: "serverHistory") ?? []
        lastUsername = d.string(forKey: "lastUsername") ?? ""
    }

    /// 记最近 5 个服务器地址。
    public func remember(server: String) {
        var h = serverHistory.filter { $0 != server }
        h.insert(server, at: 0)
        serverHistory = Array(h.prefix(5))
    }

    /// 新会话沿用上次的模型与 worker。
    public var lastModel: ModelRef? {
        get {
            guard let p = d.string(forKey: "lastModel.provider"), let m = d.string(forKey: "lastModel.model") else { return nil }
            return ModelRef(providerId: p, modelId: m)
        }
        set {
            d.set(newValue?.providerId, forKey: "lastModel.provider")
            d.set(newValue?.modelId, forKey: "lastModel.model")
        }
    }

    public var lastWorkers: [String] {
        get { d.stringArray(forKey: "lastWorkers") ?? [] }
        set { d.set(newValue, forKey: "lastWorkers") }
    }

    public var lastPermission: Permission {
        get { Permission(rawValue: d.string(forKey: "lastPermission") ?? "") ?? .full }
        set { d.set(newValue.rawValue, forKey: "lastPermission") }
    }
}
