import Foundation

/// 查新版本的两个来源（docs/spec.md 10）：官网镜像 current.json 与 GitHub Releases。
/// 只认正式版（v 开头、没有 - 后缀）；取版本号大的，一样新时用官网；一边查失败用另一边。
enum UpdateSource {
    static let defaultPortal = "https://product.lemonit.cn/limon/releases/"
    static let portalPage = URL(string: "https://product.lemonit.cn/limon/")!
    static let githubAPI = URL(string: "https://api.github.com/repos/LemonITCN/limon/releases?per_page=30")!

    struct Found {
        let version: String
        let page: URL
    }

    enum Failure: LocalizedError {
        case http(String, Int)
        case bad(String)
        var errorDescription: String? {
            switch self {
            case .http(let w, let c): return "\(w) 返回 HTTP \(c)"
            case .bad(let w): return "\(w) 返回的内容无法解析"
            }
        }
    }

    /// 官网镜像地址：环境变量 LIMON_UPDATE_PORTAL 可覆盖，off 表示不查官网。只允许 https（本机可 http）。
    static func portalBase() -> URL? {
        var v = (ProcessInfo.processInfo.environment["LIMON_UPDATE_PORTAL"] ?? "").trimmingCharacters(in: .whitespaces)
        if v.isEmpty { v = defaultPortal }
        if ["off", "0", "false"].contains(v.lowercased()) { return nil }
        if !v.hasSuffix("/") { v += "/" }
        guard let u = URL(string: v), let host = u.host else { return nil }
        if u.scheme == "https" || (u.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)) { return u }
        return nil
    }

    /// 解析「主.次.修订」（可带 v）；预发布或无法解析返回 nil。
    static func parse(_ v: String) -> [Int]? {
        var s = v.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") { s.removeFirst() }
        if s.isEmpty || s.contains("-") { return nil }
        var out: [Int] = []
        for p in s.split(separator: ".", omittingEmptySubsequences: false) {
            guard !p.isEmpty, p.count <= 9, p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    static func compare(_ a: String, _ b: String) -> Int {
        guard let x = parse(a) else { return parse(b) == nil ? 0 : -1 }
        guard let y = parse(b) else { return 1 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r ? 1 : -1 }
        }
        return 0
    }

    /// 官网 current.json；404 或预发布当作没有（nil）。
    static func portalLatest() async -> Result<Found?, Error> {
        guard let base = portalBase() else { return .success(nil) }
        var req = URLRequest(url: base.appendingPathComponent("current.json"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return .success(nil) }
            guard code == 200 else { return .failure(Failure.http("官网", code)) }
            guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], var v = o["version"] as? String,
                  o["dir"] as? String == "\(v.hasPrefix("v") ? String(v.dropFirst()) : v)/" else { return .failure(Failure.bad("官网")) }
            if v.hasPrefix("v") { v.removeFirst() }
            if v.contains("-") { return .success(nil) }
            guard parse(v) != nil else { return .failure(Failure.bad("官网")) }
            return .success(Found(version: v, page: portalPage))
        } catch {
            return .failure(error)
        }
    }

    /// GitHub 发布列表里 v* 标签、版本号最大的正式版。
    static func githubLatest() async -> Result<Found?, Error> {
        var req = URLRequest(url: githubAPI)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return .failure(Failure.http("GitHub", code)) }
            guard let list = try JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return .failure(Failure.bad("GitHub")) }
            var best: Found?
            for r in list {
                if (r["draft"] as? Bool) == true || (r["prerelease"] as? Bool) == true { continue }
                guard let tag = r["tag_name"] as? String, tag.hasPrefix("v"), parse(tag) != nil else { continue }
                let v = String(tag.dropFirst())
                if let b = best, compare(v, b.version) <= 0 { continue }
                let page = (r["html_url"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://github.com/LemonITCN/limon/releases")!
                best = Found(version: v, page: page)
            }
            return .success(best)
        } catch {
            return .failure(error)
        }
    }

    /// 合并：取版本号大的，一样新用官网；一边失败用另一边。两边都没有结果返回 nil。
    static func pick(portal: Result<Found?, Error>, github: Result<Found?, Error>) -> Found? {
        let p = try? portal.get(), g = try? github.get()
        switch (p ?? nil, g ?? nil) {
        case (nil, nil): return nil
        case (let x?, nil): return x
        case (nil, let y?): return y
        case (let x?, let y?): return compare(y.version, x.version) > 0 ? y : x
        }
    }
}
