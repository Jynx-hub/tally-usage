import Foundation

enum ModelID {
    /// Tools spell the same model differently: "claude-opus-5-5-20260801" and
    /// "anthropic/claude-opus-5.5" are both "claude-opus-5-5".
    static func plain(_ id: String) -> String {
        var s = id.split(separator: "/").last.map(String.init) ?? id
        if s.hasPrefix("claude-") { s = s.replacingOccurrences(of: ".", with: "-") }
        if let date = s.range(of: #"-(\d{8}|\d{4}-\d{2}-\d{2})$"#, options: .regularExpression) { s.removeSubrange(date) }
        return s
    }
}

enum Fmt {
    static func money(_ v: Double) -> String {
        if v >= 999.995 { return "$" + grouped(Int(v.rounded())) }
        return String(format: "$%.2f", v)
    }

    /// Menu bar form: "$4.12", "$41", "$1,240".
    static func moneyShort(_ v: Double) -> String {
        if v >= 999.5 { return "$" + grouped(Int(v.rounded())) }
        if v >= 9.995 { return String(format: "$%.0f", v) }
        return String(format: "$%.2f", v)
    }

    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func tokens(_ n: Int) -> String {
        let d = Double(n)
        if d >= 999_500_000 { return String(format: "%.2fB", d / 1e9) }
        if d >= 99_950_000 { return String(format: "%.0fM", d / 1e6) }
        if d >= 999_500 { return String(format: "%.1fM", d / 1e6) }
        if d >= 999.5 { return String(format: "%.0fK", d / 1e3) }
        return "\(n)"
    }

    static func requests(_ n: Int) -> String { n == 1 ? "1 request" : "\(n) requests" }

    static func percent(_ p: Double) -> String { "\(Int(p.rounded()))%" }

    // MARK: Days and times

    private static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func dayKey(_ date: Date) -> String { dayParser.string(from: date) }
    static func date(fromDay day: String) -> Date? { dayParser.date(from: day) }

    static func dayLabel(_ day: String, now: Date = Date()) -> String {
        let cal = Calendar.current
        guard let d = date(fromDay: day) else { return day }
        if cal.isDate(d, inSameDayAs: now) { return "Today" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return "Yesterday" }
        return format(d, "EEE, MMM d")
    }

    static func time(_ d: Date) -> String { format(d, "h:mm a") }

    /// "7:00 PM" today, "Thu 7:00 PM" otherwise.
    static func weekdayTime(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? time(d) : format(d, "EEE h:mm a")
    }

    /// Short form for tight widget space: "7 PM", "Thu 7 PM".
    static func weekdayHour(_ d: Date, now: Date = Date()) -> String {
        let minutes = Calendar.current.component(.minute, from: d)
        let clock = minutes == 0 ? "h a" : "h:mm a"
        return Calendar.current.isDate(d, inSameDayAs: now) ? format(d, clock) : format(d, "EEE " + clock)
    }

    private static func format(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = pattern
        return f.string(from: d)
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5",
    /// "gpt-5.6-sol" → "GPT-5.6 Sol", "gemini-3.1-pro-preview" → "Gemini 3.1 Pro".
    static func modelName(_ id: String) -> String {
        var s = ModelID.plain(id)
        if s.hasSuffix("-preview") { s.removeLast("-preview".count) }
        guard s.hasPrefix("claude-") else {
            let words = s.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return words.joined(separator: " ").replacingOccurrences(of: "Gpt ", with: "GPT-")
        }
        let parts = s.dropFirst(7).split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }
}
