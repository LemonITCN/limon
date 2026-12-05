import Foundation
import LimonCore
#if os(iOS)
import UIKit
#endif

/// 给用户看的错误：`message` 直接显示（docs/client-dev.md）。
public struct APIError: Error, LocalizedError, Equatable {
    public var status: Int
    public var code: String
    public var message: String
    public var errorDescription: String? { message }

    static func from(_ e: Error) -> APIError {
        if let a = e as? APIError { return a }
        if let l = e as? LimonError {
            switch l {
            case let .Api(status, code, message): return APIError(status: Int(status), code: code, message: message)
            case let .Network(message): return APIError(status: 0, code: "network", message: message)
            case let .Invalid(message): return APIError(status: 0, code: "invalid", message: message)
            }
        }
        if e is DecodingError { return APIError(status: 0, code: "decode", message: "服务器返回的数据看不懂（版本不匹配？）") }
        return APIError(status: 0, code: "other", message: e.localizedDescription)
    }
}

public enum ClientInfo {
    public static var platform: String {
        #if os(macOS)
        return "macos"
        #else
        return "ios"
        #endif
    }

    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? coreVersion()
    }

    public static var coreVer: String { coreVersion() }

    @MainActor public static var deviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        return UIDevice.current.name
        #endif
    }
}

let jsonDecoder: JSONDecoder = {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
}()

let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.keyEncodingStrategy = .convertToSnakeCase
    return e
}()

/// limon-client 内核的薄封装：JSON 进、模型出。
public final class API: @unchecked Sendable {
    public let client: LimonClient
    public let server: String

    public init(server: String) throws {
        let c: LimonClient
        do {
            c = try LimonClient(server: server, clientName: "\(ClientInfo.platform)/\(ClientInfo.version)")
        } catch {
            throw APIError.from(error)
        }
        client = c
        self.server = c.serverAddress()
    }

    public static func normalize(_ address: String) throws -> String {
        do { return try normalizeServerAddress(address: address.trimmingCharacters(in: .whitespacesAndNewlines)) } catch { throw APIError.from(error) }
    }

    public func setToken(_ t: String?) { client.setToken(token: t) }

    public func raw(_ method: String, _ path: String, json body: String? = nil) async throws -> String {
        do {
            return try await client.request(method: method, path: path, body: body)
        } catch {
            throw APIError.from(error)
        }
    }

    /// body：字典（JSONSerialization）或 Encodable。
    public func call<T: Decodable>(_ method: String, _ path: String, _ body: Any? = nil, as: T.Type = T.self) async throws -> T {
        let s = try await raw(method, path, json: try Self.encode(body))
        do {
            return try jsonDecoder.decode(T.self, from: Data((s.isEmpty ? "{}" : s).utf8))
        } catch {
            throw APIError.from(error)
        }
    }

    public func send(_ method: String, _ path: String, _ body: Any? = nil) async throws {
        _ = try await raw(method, path, json: try Self.encode(body))
    }

    public func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        try await call("GET", path, nil, as: T.self)
    }

    static func encode(_ body: Any?) throws -> String? {
        guard let body else { return nil }
        if let e = body as? Encodable {
            return String(decoding: try jsonEncoder.encode(AnyEncodable(e)), as: UTF8.self)
        }
        let d = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])
        return String(decoding: d, as: UTF8.self)
    }

    public func upload(name: String, mime: String, data: Data) async throws -> AttachmentInfo {
        do {
            let s = try await client.upload(fileName: name, mime: mime, data: data)
            return try jsonDecoder.decode(AttachmentInfo.self, from: Data(s.utf8))
        } catch {
            throw APIError.from(error)
        }
    }

    /// 二进制请求体（Skill 附件 PUT、导入 zip），返回响应字节。
    @discardableResult
    public func bytes(_ method: String, _ path: String, body: Data, contentType: String) async throws -> Data {
        do { return try await client.requestBytes(method: method, path: path, body: body, contentType: contentType) } catch { throw APIError.from(error) }
    }

    final class Progress: ProgressListener, @unchecked Sendable {
        let f: (Double) -> Void
        init(_ f: @escaping (Double) -> Void) { self.f = f }
        func onProgress(sent: UInt64, total: UInt64) {
            guard total > 0 else { return }
            f(Double(sent) / Double(total))
        }
    }

    /// 上传附件并回报进度（回调在内核线程上）。
    public func uploadAttachment(name: String, mime: String, data: Data, progress: @escaping (Double) -> Void) async throws -> AttachmentInfo {
        do {
            let s = try await client.uploadWithProgress(fileName: name, mime: mime, data: data, progress: Progress(progress))
            return try jsonDecoder.decode(AttachmentInfo.self, from: Data(s.utf8))
        } catch {
            throw APIError.from(error)
        }
    }

    public func download(_ path: String) async throws -> Data {
        do { return try await client.download(path: path) } catch { throw APIError.from(error) }
    }
}

struct AnyEncodable: Encodable {
    let v: Encodable
    init(_ v: Encodable) { self.v = v }
    func encode(to encoder: Encoder) throws { try v.encode(to: encoder) }
}

/// 路径里的参数转义。
func q(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&=#"))) ?? s
}

/// 解析任意 JSON 文本。
func parseJSON(_ s: String) -> Any? {
    try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])
}

func toJSON(_ v: Any) -> String {
    guard JSONSerialization.isValidJSONObject(v) || v is String || v is NSNumber || v is NSNull else { return "null" }
    if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]) {
        return String(decoding: d, as: UTF8.self)
    }
    return "null"
}

func encodeJSON<T: Encodable>(_ v: T) -> String {
    (try? String(decoding: jsonEncoder.encode(v), as: UTF8.self)) ?? "null"
}
