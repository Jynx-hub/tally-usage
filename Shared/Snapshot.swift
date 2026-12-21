import Foundation

/// Everything the widget and popover draw. The app rebuilds it after every scan.
struct Snapshot: Codable, Equatable {
    var generatedAt: Date
    var today: DayStat
    var monthToDate: Double
    var last30: Double
    var activeDays30: Int
    /// The last 30 local days, oldest first. The last entry is today.
    var days: [DayStat]
    var limits: [LimitWindow]
    var unpricedModels: [String]
    /// The first day with any usage, or nil when Tally hasn't found any.
    var historyStart: String?

    var avgPerActiveDay: Double { activeDays30 > 0 ? last30 / Double(activeDays30) : 0 }
    var weekLimit: LimitWindow? { limits.first { $0.kind == "seven_day" } }

    /// What the widget shows, without reading times. Starts with today's day key.
    var widgetSignature: String {
        "\(today.day)|\(Int((today.cost * 100).rounded()))|\(Int(monthToDate.rounded()))|\(limitsSignature)"
    }

    /// Each limit's shown percent and reset time; ignores when it was captured.
    var limitsSignature: String {
        limits.map { "\($0.kind):\(Int($0.usedPercent.rounded())):\(Int($0.resetsAt.timeIntervalSince1970))" }
            .joined(separator: ",")
    }

    /// The same data seen from a later date: shifts the 30-day window so "today" is never
    /// yesterday's spend (the app was closed, or the widget outlived the snapshot's day).
    func rolled(to now: Date) -> Snapshot {
        let key = Fmt.dayKey(now)
        guard today.day < key else { return self }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -29, to: cal.startOfDay(for: now))!
        let byDay = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        var s = self
        s.days = (0..<30).map { i in
            let k = Fmt.dayKey(cal.date(byAdding: .day, value: i, to: start)!)
            return byDay[k] ?? .empty(k)
        }
        s.today = s.days.last!
        s.last30 = s.days.reduce(0) { $0 + $1.cost }
        s.activeDays30 = s.days.filter { $0.requests > 0 }.count
        if !cal.isDate(now, equalTo: generatedAt, toGranularity: .month) { s.monthToDate = 0 }
        return s
    }

    /// True when the app hasn't refreshed this in over an hour (closed, asleep).
    func isStale(at now: Date) -> Bool { now.timeIntervalSince(generatedAt) > 3600 }
}

struct DayStat: Codable, Equatable, Identifiable {
    var day: String
    var cost: Double
    var input: Int
    var output: Int
    var cacheWrite: Int
    var cacheRead: Int
    var requests: Int
    var models: [ModelStat]

    var id: String { day }
    var tokens: Int { input + output + cacheWrite + cacheRead }

    static func empty(_ day: String) -> DayStat {
        DayStat(day: day, cost: 0, input: 0, output: 0, cacheWrite: 0, cacheRead: 0, requests: 0, models: [])
    }
}

struct ModelStat: Codable, Equatable, Identifiable {
    var model: String
    var cost: Double
    var tokens: Int
    var requests: Int
    var id: String { model }
}

/// One Claude rate-limit window as Claude Code last reported it.
struct LimitWindow: Codable, Equatable, Identifiable {
    var kind: String
    var usedPercent: Double
    var resetsAt: Date
    var windowSeconds: Double
    var capturedAt: Date
    var id: String { kind }

    /// How long a window of this kind lasts, or nil for kinds Tally doesn't draw.
    static func seconds(for kind: String) -> Double? {
        if kind.hasPrefix("five_hour") { return 18_000 }
        if kind.hasPrefix("seven_day") { return 604_800 }
        return nil
    }

    /// Whether this reading should be shown instead of `old`. An idle Claude Code session keeps
    /// repeating the last percentage it saw, so for the same window the higher figure wins. After
    /// a day a lower one is believed, in case the limit was reset early.
    func replaces(_ old: LimitWindow) -> Bool {
        guard abs(resetsAt.timeIntervalSince(old.resetsAt)) <= 60 else { return resetsAt > old.resetsAt }
        return usedPercent >= old.usedPercent || capturedAt.timeIntervalSince(old.capturedAt) > 86_400
    }
}

enum Pace: Equatable {
    case reset
    case onPace
    case runsOut(Date)
    case limitReached
}

extension LimitWindow {
    var label: String {
        switch kind {
        case "five_hour": return "5-hour"
        case "seven_day": return "Week"
        default:
            let rest = kind.replacingOccurrences(of: "seven_day_", with: "")
                .replacingOccurrences(of: "five_hour_", with: "")
                .replacingOccurrences(of: "_", with: " ")
            return (kind.hasPrefix("five_hour") ? "5-hour · " : "Week · ") + rest.capitalized
        }
    }

    var windowStart: Date { resetsAt.addingTimeInterval(-windowSeconds) }

    func used(at now: Date) -> Double { now >= resetsAt ? 0 : usedPercent }

    /// How far through the window we are, 0...1.
    func elapsed(at now: Date) -> Double {
        min(max(now.timeIntervalSince(windowStart) / windowSeconds, 0), 1)
    }

    /// Projects the burn rate measured at `capturedAt` forward to see whether the
    /// window runs dry before it resets.
    func pace(at now: Date) -> Pace {
        if now >= resetsAt { return .reset }
        let used = usedPercent / 100
        if used >= 1 { return .limitReached }
        let spent = capturedAt.timeIntervalSince(windowStart)
        guard used > 0.01, spent > 60 else { return .onPace }
        let runsOut = windowStart.addingTimeInterval(spent / used)
        return runsOut < resetsAt ? .runsOut(runsOut) : .onPace
    }

    func isStale(at now: Date) -> Bool { now.timeIntervalSince(capturedAt) > 600 }
}

extension Snapshot {
    /// Made-up numbers for the widget gallery, the README screenshots and the tests.
    static var sample: Snapshot {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let costs: [Double] = [18, 26, 9, 0, 31, 44, 22, 17, 38, 52, 12, 0, 0, 27, 35, 41, 19, 24, 48, 61, 33, 15, 29, 46, 38, 22, 57, 43, 36, 41.2]
        let days = costs.enumerated().map { i, c -> DayStat in
            let d = cal.date(byAdding: .day, value: i - 29, to: today)!
            var s = DayStat.empty(Fmt.dayKey(d))
            s.cost = c
            s.input = Int(c * 900)
            s.output = Int(c * 9_000)
            s.cacheWrite = Int(c * 60_000)
            s.cacheRead = Int(c * 650_000)
            s.requests = Int(c * 9)
            // Every day splits 72 / 21 / 7 across three models.
            s.models = [("claude-opus-5-6", 0.72), ("claude-sonnet-5-6", 0.21), ("claude-haiku-5-5", 0.07)].map {
                ModelStat(model: $0.0, cost: c * $0.1, tokens: Int(Double(s.tokens) * $0.1), requests: Int(Double(s.requests) * $0.1))
            }
            return s
        }
        let week = LimitWindow(kind: "seven_day", usedPercent: 62,
                               resetsAt: Date().addingTimeInterval(3 * 86_400), windowSeconds: 604_800,
                               capturedAt: Date())
        let five = LimitWindow(kind: "five_hour", usedPercent: 38,
                               resetsAt: Date().addingTimeInterval(2.5 * 3_600), windowSeconds: 18_000,
                               capturedAt: Date())
        let month = String(days.last!.day.prefix(7))
        let monthToDate = days.filter { $0.day.hasPrefix(month) }.reduce(0) { $0 + $1.cost }
        return Snapshot(generatedAt: Date(), today: days.last!, monthToDate: monthToDate, last30: costs.reduce(0, +),
                        activeDays30: costs.filter { $0 > 0 }.count, days: days, limits: [five, week],
                        unpricedModels: [], historyStart: days.first?.day)
    }
}
