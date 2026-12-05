import Foundation
import CryptoKit
import LocalAuthentication
import Security

/// 生物识别解锁（docs/security.md 2.3）：P-256 密钥在 Secure Enclave 里生成，访问控制 biometryCurrentSet
/// （换了指纹 / 面容就作废），只有生物识别通过后才能签名。
///
/// 用 CryptoKit 的 SecureEnclave.P256 而不是把私钥存进钥匙串：Secure Enclave 私钥本身不出硬件，
/// `dataRepresentation` 只是硬件加密过的句柄，只能在这台设备的 Secure Enclave 里还原；
/// 这样 macOS 上自签名 / 临时签名的应用（没有 keychain-access-groups 描述文件）也能用。
/// 公钥 `x963Representation` 就是 65 字节未压缩点（与 SecKeyCopyExternalRepresentation 的结果相同）。
public enum Biometric {
    public enum Kind { case none, faceID, touchID, opticID }

    public static var kind: Kind {
        let ctx = LAContext()
        var err: NSError?
        guard SecureEnclave.isAvailable, ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else { return .none }
        switch ctx.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default:
            if #available(iOS 17.0, macOS 14.0, *), ctx.biometryType == .opticID { return .opticID }
            return .none
        }
    }

    public static var available: Bool { kind != .none }

    public static var name: String {
        switch kind {
        case .faceID: return "Face ID"
        case .touchID: return "触控 ID"
        case .opticID: return "Optic ID"
        case .none: return "生物识别"
        }
    }

    /// 不可用的原因（设置页说明用）。
    public static var unavailableReason: String {
        if !SecureEnclave.isAvailable { return "这台设备没有安全芯片，只能用验证码解锁。" }
        let ctx = LAContext()
        var err: NSError?
        if !ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            if let e = err as? LAError, e.code == .biometryNotEnrolled { return "系统里还没有录入面容或指纹。" }
            return "这台设备没有可用的生物识别，只能用验证码解锁。"
        }
        return ""
    }

    /// 生成新密钥，返回（封装数据, 65 字节公钥）。
    public static func createKey() throws -> (Data, Data) {
        var err: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &err) else {
            throw err!.takeRetainedValue() as Error
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: ac)
        return (key.dataRepresentation, key.publicKey.x963Representation)
    }

    /// 弹生物识别并签名，返回 DER 编码的 ECDSA 签名。
    public static func sign(_ message: Data, keyData: Data, reason: String) async throws -> Data {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: keyData, authenticationContext: ctx)
        return try key.signature(for: message).derRepresentation
    }

    /// 生物识别取消 / 失败时给用户看的话。
    public static func describe(_ e: Error) -> String? {
        if let la = e as? LAError {
            switch la.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback: return nil
            case .biometryLockout: return "生物识别已被锁定，请改用验证码"
            case .biometryNotEnrolled, .biometryNotAvailable: return "生物识别不可用，请改用验证码"
            default: return "没有通过验证"
            }
        }
        return "生物识别密钥失效（可能换过面容或指纹），请改用验证码，并在设置里重新开启"
    }
}
