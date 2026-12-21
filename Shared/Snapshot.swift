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
    /// The same figures for each tool in use, when there's more than one.
    var tabs: [ToolTab] = []
    /// Every tool in use, even when there's just one and so no tabs.
    var tools: [Tool] = []

    /// One tool's figures, or everything together when `tool` is nil or no longer in use.
    func view(_ tool: Tool?) -> Snapshot { tabs.first { $0.tool == tool }?.snapshot ?? self }

    var avgPerActiveDay: Double { activeDays30 > 0 ? last30 / Double(activeDays30) : 0 }

    /// The limits to list: all of them for one tool, or each tool's weekly one side by side.
    var listedLimits: [LimitWindow] {
        guard !tabs.isEmpty else { return limits }
        return Tool.allCases.compactMap { tool in
            let own = limits.filter { $0.tool == tool }
            return own.first { $0.kind == "seven_day" } ?? own.first
        }
    }

    /// The weekly limit closest to running out.
    func weekLimit(at now: Date) -> LimitWindow? {
        limits.filter { $0.kind == "seven_day" }.max { $0.used(at: now) < $1.used(at: now) }
    }

    /// What the widget shows, without reading times. Starts with today's day key.
    var widgetSignature: String {
        "\(today.day)|\(Int((today.cost * 100).rounded()))|\(Int(monthToDate.rounded()))|\(limitsSignature)"
    }

    /// Each limit's shown percent and reset time; ignores when it was captured.
    var limitsSignature: String {
        limits.map { "\($0.id):\(Int($0.usedPercent.rounded())):\(Int($0.resetsAt.timeIntervalSince1970))" }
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
        s.tabs = tabs.map { ToolTab(tool: $0.tool, snapshot: $0.snapshot.rolled(to: now)) }
        return s
    }

    /// True when the app hasn't refreshed this in over an hour (closed, asleep).
    func isStale(at now: Date) -> Bool { now.timeIntervalSince(generatedAt) > 3600 }
}

/// Snapshots saved by 1.0 have no tools in them, and are shown until the first scan finishes.
extension Snapshot {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        today = try c.decode(DayStat.self, forKey: .today)
        monthToDate = try c.decode(Double.self, forKey: .monthToDate)
        last30 = try c.decode(Double.self, forKey: .last30)
        activeDays30 = try c.decode(Int.self, forKey: .activeDays30)
        days = try c.decode([DayStat].self, forKey: .days)
        limits = try c.decode([LimitWindow].self, forKey: .limits)
        unpricedModels = try c.decode([String].self, forKey: .unpricedModels)
        historyStart = try c.decodeIfPresent(String.self, forKey: .historyStart)
        tabs = try c.decodeIfPresent([ToolTab].self, forKey: .tabs) ?? []
        tools = try c.decodeIfPresent([Tool].self, forKey: .tools) ?? [.claude]
    }
}

struct ToolTab: Codable, Equatable, Identifiable {
    var tool: Tool
    var snapshot: Snapshot
    var id: Tool { tool }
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

/// One usage limit as its tool last reported it.
struct LimitWindow: Codable, Equatable, Identifiable {
    var tool = Tool.claude
    var kind: String
    var usedPercent: Double
    var resetsAt: Date
    var windowSeconds: Double
    var capturedAt: Date
    var id: String { "\(tool.rawValue).\(kind)" }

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

extension LimitWindow {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = try c.decodeIfPresent(Tool.self, forKey: .tool) ?? .claude
        kind = try c.decode(String.self, forKey: .kind)
        usedPercent = try c.decode(Double.self, forKey: .usedPercent)
        resetsAt = try c.decode(Date.self, forKey: .resetsAt)
        windowSeconds = try c.decode(Double.self, forKey: .windowSeconds)
        capturedAt = try c.decode(Date.self, forKey: .capturedAt)
    }
}

enum Pace: Equatable {
    case reset
    case onPace
    case runsOut(Date)
    case limitReached
}

extension LimitWindow {
    /// "Week", or "Codex · Week" where limits from several tools sit together.
    func label(named: Bool) -> String { named ? "\(tool.name) · \(label)" : label }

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
    static var sample: Snapshot { sample([.claude, .codex]) }

    /// The first tool gets most of the usage; the rest split what's left. Totals stay the same.
    static func sample(_ tools: [Tool]) -> Snapshot {
        let models: [Tool: [String]] = [
            .claude: ["claude-opus-5-6", "claude-sonnet-5-6"] + (tools.count == 1 ? ["claude-haiku-5-5"] : []),
            .codex: ["gpt-6.2-sol"], .gemini: ["gemini-3.8-flash"],
            .opencode: ["claude-sonnet-5-6"], .copilot: ["gpt-6.1-terra"],
        ]
        let limits: [Tool: (five: Double, week: Double, resets: Double)] = [.claude: (38, 62, 3), .codex: (12, 24, 5)]
        func share(_ tool: Tool) -> Double {
            if tools.count == 1 { return 1 }
            return tool == tools[0] ? 0.8 : 0.2 / Double(tools.count - 1)
        }
        func snapshot(_ part: [Tool]) -> Snapshot {
            let days = sampleDays(part.flatMap { tool -> [(String, Double)] in
                let names = models[tool]!
                let weights = [[1], [0.78, 0.22], [0.72, 0.21, 0.07]][names.count - 1]
                return zip(names, weights).map { ($0, $1 * share(tool)) }
            })
            let month = String(days.last!.day.prefix(7))
            let now = Date()
            let windows = part.flatMap { tool -> [LimitWindow] in
                guard let l = limits[tool] else { return [] }
                return [LimitWindow(tool: tool, kind: "five_hour", usedPercent: l.five, resetsAt: now.addingTimeInterval(2.5 * 3_600),
                                    windowSeconds: 18_000, capturedAt: now),
                        LimitWindow(tool: tool, kind: "seven_day", usedPercent: l.week, resetsAt: now.addingTimeInterval(l.resets * 86_400),
                                    windowSeconds: 604_800, capturedAt: now)]
            }
            return Snapshot(generatedAt: now, today: days.last!,
                            monthToDate: days.filter { $0.day.hasPrefix(month) }.reduce(0) { $0 + $1.cost },
                            last30: days.reduce(0) { $0 + $1.cost }, activeDays30: days.filter { $0.cost > 0 }.count,
                            days: days, limits: windows, unpricedModels: [], historyStart: days.first?.day, tools: part)
        }
        var all = snapshot(tools)
        if tools.count > 1 { all.tabs = tools.map { ToolTab(tool: $0, snapshot: snapshot([$0])) } }
        return all
    }

    /// `models`: each model's share of the day.
    private static func sampleDays(_ models: [(name: String, share: Double)]) -> [DayStat] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let costs: [Double] = [18, 26, 9, 0, 31, 44, 22, 17, 38, 52, 12, 0, 0, 27, 35, 41, 19, 24, 48, 61, 33, 15, 29, 46, 38, 22, 57, 43, 36, 41.2]
        let part = models.reduce(0) { $0 + $1.share }
        return costs.enumerated().map { i, total -> DayStat in
            var s = DayStat.empty(Fmt.dayKey(cal.date(byAdding: .day, value: i - 29, to: today)!))
            let c = total * part
            s.cost = c
            s.input = Int(c * 900)
            s.output = Int(c * 9_000)
            s.cacheWrite = Int(c * 60_000)
            s.cacheRead = Int(c * 650_000)
            s.requests = Int(c * 9)
            s.models = models.map {
                ModelStat(model: $0.name, cost: total * $0.share, tokens: Int(Double(s.tokens) * $0.share / part),
                          requests: Int(Double(s.requests) * $0.share / part))
            }.sorted { $0.cost > $1.cost }
            return s
        }
    }
}
