import Foundation

/// 时间与文案格式（docs/ui.md 5）。
public enum Fmt {
    static var cal: Calendar { Calendar.current }

    static func df(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "zh_CN")
        d.dateFormat = f
        return d
    }

    /// 今天 HH:mm；昨天「昨天 HH:mm」；今年 M月d日；更早 yyyy年M月d日
    public static func time(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        if cal.isDateInToday(d) { return df("HH:mm").string(from: d) }
        if cal.isDateInYesterday(d) { return "昨天 " + df("HH:mm").string(from: d) }
        if cal.component(.year, from: d) == cal.component(.year, from: Date()) { return df("M月d日").string(from: d) }
        return df("yyyy年M月d日").string(from: d)
    }

    /// 带具体时刻：今天 HH:mm / 昨天 HH:mm / M月d日 HH:mm / yyyy年M月d日 HH:mm
    public static func dateTime(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        if cal.isDateInToday(d) { return "今天 " + df("HH:mm").string(from: d) }
        if cal.isDateInYesterday(d) { return "昨天 " + df("HH:mm").string(from: d) }
        if cal.isDateInTomorrow(d) { return "明天 " + df("HH:mm").string(from: d) }
        if cal.component(.year, from: d) == cal.component(.year, from: Date()) { return df("M月d日 HH:mm").string(from: d) }
        return df("yyyy年M月d日 HH:mm").string(from: d)
    }

    /// 侧边栏分组：今天 / 昨天 / 7 天内 / 更早
    public static func group(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        if cal.isDateInToday(d) { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        if let w = cal.date(byAdding: .day, value: -7, to: Date()), d > w { return "7 天内" }
        return "更早"
    }

    public static func lastSeen(_ ms: Int64) -> String {
        ms > 0 ? "最后在线 " + time(ms) : "从未在线"
    }

    public static func size(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: n)
    }

    static let weekNames = ["日", "一", "二", "三", "四", "五", "六"]

    /// 计划的自然语言描述：「每天 09:00」「每周一、三 09:00」「每 30 分钟」「12月6日 08:00 一次」
    public static func schedule(_ s: Schedule) -> String {
        switch s {
        case let .interval(m):
            if m % 60 == 0 && m >= 60 { return "每 \(m / 60) 小时" }
            return "每 \(m) 分钟"
        case let .once(at):
            return df("M月d日 HH:mm").string(from: Date(timeIntervalSince1970: Double(at) / 1000)) + " 一次"
        case let .cron(expr, _):
            switch SchedulePreset.parse(expr) {
            case let .daily(h, m): return String(format: "每天 %02d:%02d", h, m)
            case let .weekly(days, h, m):
                return "每周" + days.sorted { ($0 == 0 ? 7 : $0) < ($1 == 0 ? 7 : $1) }.map { weekNames[$0] }.joined(separator: "、") + String(format: " %02d:%02d", h, m)
            case let .hourly(m): return m == 0 ? "每小时整点" : "每小时第 \(m) 分"
            case .none: return "Cron " + expr
            }
        }
    }
}

/// 计划编辑页的分段控件与 cron 表达式互转。
public enum SchedulePreset: Equatable {
    case daily(Int, Int)
    case weekly(Set<Int>, Int, Int)
    case hourly(Int)

    static func parse(_ expr: String) -> SchedulePreset? {
        let f = expr.split(separator: " ").map(String.init)
        guard f.count == 5, let m = Int(f[0]), (0...59).contains(m), f[2] == "*", f[3] == "*" else { return nil }
        if f[1] == "*" && f[4] == "*" { return .hourly(m) }
        guard let h = Int(f[1]), (0...23).contains(h) else { return nil }
        if f[4] == "*" { return .daily(h, m) }
        let days = f[4].split(separator: ",").compactMap { Int($0) }.map { $0 == 7 ? 0 : $0 }
        guard !days.isEmpty, days.allSatisfy({ (0...6).contains($0) }), days.count == f[4].split(separator: ",").count else { return nil }
        return .weekly(Set(days), h, m)
    }

    var cron: String {
        switch self {
        case let .daily(h, m): return "\(m) \(h) * * *"
        case let .weekly(d, h, m): return "\(m) \(h) * * " + d.sorted().map(String.init).joined(separator: ",")
        case let .hourly(m): return "\(m) * * * *"
        }
    }
}

/// 5 段 cron（分 时 日 月 周），算接下来几次执行时间（本地预览用，服务器才是准的）。
public struct Cron {
    let minute: Set<Int>, hour: Set<Int>, dom: Set<Int>, month: Set<Int>, dow: Set<Int>
    let domStar: Bool, dowStar: Bool

    public init?(_ expr: String) {
        let f = expr.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard f.count == 5 else { return nil }
        guard let mi = Cron.field(f[0], 0, 59), let h = Cron.field(f[1], 0, 23), let d = Cron.field(f[2], 1, 31),
              let mo = Cron.field(f[3], 1, 12, names: ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]),
              let w = Cron.field(f[4], 0, 7, names: ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]) else { return nil }
        minute = mi; hour = h; dom = d; month = mo
        dow = Set(w.map { $0 == 7 ? 0 : $0 })
        domStar = f[2] == "*" || f[2] == "?"
        dowStar = f[4] == "*" || f[4] == "?"
    }

    static func field(_ s: String, _ lo: Int, _ hi: Int, names: [String] = []) -> Set<Int>? {
        var out = Set<Int>()
        for part in s.lowercased().split(separator: ",") {
            var range = String(part)
            var step = 1
            if let i = range.firstIndex(of: "/") {
                guard let st = Int(range[range.index(after: i)...]), st > 0 else { return nil }
                step = st
                range = String(range[..<i])
            }
            func val(_ t: String) -> Int? {
                if let v = Int(t) { return v }
                if let i = names.firstIndex(of: t) { return i + (lo == 1 ? 1 : 0) }
                return nil
            }
            var a = lo, b = hi
            if range == "*" || range == "?" {
            } else if let dash = range.firstIndex(of: "-") {
                guard let x = val(String(range[..<dash])), let y = val(String(range[range.index(after: dash)...])) else { return nil }
                a = x; b = y
            } else {
                guard let x = val(range) else { return nil }
                a = x
                b = step > 1 ? hi : x
            }
            guard a >= lo, b <= hi, a <= b else { return nil }
            var v = a
            while v <= b {
                out.insert(v)
                v += step
            }
        }
        return out.isEmpty ? nil : out
    }

    func dayMatches(_ c: DateComponents) -> Bool {
        guard let d = c.day, let w = c.weekday, let mo = c.month, month.contains(mo) else { return false }
        let dm = dom.contains(d), wm = dow.contains(w - 1)
        if domStar && dowStar { return true }
        if domStar { return wm }
        if dowStar { return dm }
        return dm || wm
    }

    /// 从 `after` 之后（不含）起的下 n 次。
    public func next(_ n: Int, after: Date = Date(), tz: TimeZone = .current) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var out: [Date] = []
        guard var day = cal.date(from: cal.dateComponents([.year, .month, .day], from: after)) else { return [] }
        let hours = hour.sorted(), mins = minute.sorted()
        for _ in 0..<(366 * 5) {
            let c = cal.dateComponents([.year, .month, .day, .weekday], from: day)
            if dayMatches(c) {
                for h in hours {
                    for m in mins {
                        var dc = DateComponents()
                        dc.year = c.year; dc.month = c.month; dc.day = c.day; dc.hour = h; dc.minute = m
                        if let t = cal.date(from: dc), t > after {
                            out.append(t)
                            if out.count >= n { return out }
                        }
                    }
                }
            }
            guard let nd = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = nd
        }
        return out
    }
}
