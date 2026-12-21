import Foundation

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

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5".
    static func modelName(_ id: String) -> String {
        var s = id.hasPrefix("claude-") ? String(id.dropFirst(7)) : id
        if let r = s.range(of: #"-\d{8}$"#, options: .regularExpression) { s.removeSubrange(r) }
        let parts = s.split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }
}
