// 生物识别解锁（docs/security.md 2.3）：P-256 密钥在 Secure Enclave 里生成，访问控制 biometryCurrentSet
// （换了指纹 / 面容就作废），只有生物识别通过后才能签名。
//
// 照旧 Apple 客户端：用 CryptoKit 的 SecureEnclave.P256 而不是把私钥存进钥匙串。Secure Enclave 私钥不出硬件，
// dataRepresentation 只是硬件加密过的句柄，只能在这台设备的 Secure Enclave 里还原；这样 macOS 上自签名的应用
// （没有 keychain-access-groups 描述文件）也能用。公钥 x963Representation 是 65 字节未压缩点。
//
// 通道 limon/biometric：
//   status → {kind: faceID/touchID/opticID/none, reason}
//   createKey → {keyData, publicKey}
//   sign {message, keyData, reason} → DER 签名
// 出错时 FlutterError 的 code：cancel / lockout / unavailable / failed / invalidated。
import CryptoKit
import Foundation
import LocalAuthentication
import Security

#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

public class LimonBiometricPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        #if os(iOS)
        let messenger = registrar.messenger()
        #else
        let messenger = registrar.messenger
        #endif
        let ch = FlutterMethodChannel(name: "limon/biometric", binaryMessenger: messenger)
        registrar.addMethodCallDelegate(LimonBiometricPlugin(), channel: ch)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "status":
            result(Self.status())
        case "createKey":
            do {
                var err: Unmanaged<CFError>?
                guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &err) else {
                    let e = err?.takeRetainedValue()
                    result(FlutterError(code: "failed", message: e.map { "\($0)" } ?? "生成密钥失败", details: nil))
                    return
                }
                let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: ac)
                result([
                    "keyData": FlutterStandardTypedData(bytes: key.dataRepresentation),
                    "publicKey": FlutterStandardTypedData(bytes: key.publicKey.x963Representation),
                ])
            } catch {
                result(FlutterError(code: "failed", message: "这台设备生成不了生物识别密钥：\(error.localizedDescription)", details: nil))
            }
        case "sign":
            guard let msg = (args["message"] as? FlutterStandardTypedData)?.data,
                  let keyData = (args["keyData"] as? FlutterStandardTypedData)?.data else {
                result(FlutterError(code: "failed", message: "参数不对", details: nil))
                return
            }
            let reason = args["reason"] as? String ?? "解锁 Limon"
            Self.sign(msg, keyData: keyData, reason: reason) { r in
                DispatchQueue.main.async { result(r) }
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    static func status() -> [String: Any] {
        let ctx = LAContext()
        var err: NSError?
        if !SecureEnclave.isAvailable {
            return ["kind": "none", "reason": "这台设备没有安全芯片，只能用验证码解锁。"]
        }
        if !ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            if let e = err as? LAError, e.code == .biometryNotEnrolled {
                return ["kind": "none", "reason": "系统里还没有录入面容或指纹。"]
            }
            return ["kind": "none", "reason": "这台设备没有可用的生物识别，只能用验证码解锁。"]
        }
        var kind = "none"
        switch ctx.biometryType {
        case .faceID: kind = "faceID"
        case .touchID: kind = "touchID"
        default:
            if #available(iOS 17.0, macOS 14.0, *), ctx.biometryType == .opticID { kind = "opticID" }
        }
        return ["kind": kind, "reason": kind == "none" ? "这台设备没有可用的生物识别，只能用验证码解锁。" : ""]
    }

    /// 弹生物识别并签名，回 DER 编码的 ECDSA 签名或 FlutterError。
    static func sign(_ message: Data, keyData: Data, reason: String, done: @escaping (Any) -> Void) {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
            if !ok {
                done(describe(error))
                return
            }
            do {
                let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: keyData, authenticationContext: ctx)
                let sig = try key.signature(for: message).derRepresentation
                done(FlutterStandardTypedData(bytes: sig))
            } catch {
                done(FlutterError(code: "invalidated", message: "生物识别密钥失效（可能换过面容或指纹），请改用验证码，并在设置里重新开启", details: nil))
            }
        }
    }

    /// 生物识别取消 / 失败 → 错误代码与给用户看的话（照旧客户端 Biometric.describe）。
    static func describe(_ e: Error?) -> FlutterError {
        if let la = e as? LAError {
            switch la.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback:
                return FlutterError(code: "cancel", message: nil, details: nil)
            case .biometryLockout:
                return FlutterError(code: "lockout", message: "生物识别已被锁定，请改用验证码", details: nil)
            case .biometryNotEnrolled, .biometryNotAvailable:
                return FlutterError(code: "unavailable", message: "生物识别不可用，请改用验证码", details: nil)
            default:
                return FlutterError(code: "failed", message: "没有通过验证", details: nil)
            }
        }
        return FlutterError(code: "failed", message: "没有通过验证", details: nil)
    }
}
