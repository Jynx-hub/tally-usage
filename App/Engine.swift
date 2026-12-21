import AppKit
import Foundation
import ServiceManagement
import WidgetKit

/// Scan → store → aggregate. Thread-agnostic; runs on a background queue.
final class Core {
    static let shared = Core()

    let store: Store
    let scanner: Scanner
    let limits = LimitsReader()
    private let bundledPrices = PriceTable.bundled()
    private(set) var pricing: PriceTable
    /// True when price-overrides.json isn't valid, so bundled prices are in use.
    private(set) var overridesBroken: Bool

    private init() {
        try? FileManager.default.createDirectory(at: TallyFiles.dir, withIntermediateDirectories: true)
        do {
            store = try Store(path: TallyFiles.database)
        } catch {
            fatalError("Tally can't open its database: \(error)")
        }
        scanner = Scanner(store: store)
        (pricing, overridesBroken) = PriceTable.load(base: bundledPrices, overrides: TallyFiles.priceOverrides)
    }

    /// `~/.claude`, `~/.config/claude`, and every `~/.claude-*` (extra accounts set up with
    /// CLAUDE_CONFIG_DIR), when they hold transcripts.
    static func discoverRoots() -> [ScanRoot] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let fm = FileManager.default
        let extra = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).filter { $0.hasPrefix(".claude-") }.sorted()
        return ([".claude", ".config/claude"] + extra).compactMap { name in
            let dir = home.appendingPathComponent(name).appendingPathComponent("projects")
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return ScanRoot(account: name.hasPrefix(".claude-") ? String(name.dropFirst(".claude-".count)) : "main", dir: dir)
        }
    }

    @discardableResult
    func scan(progress: (Double) -> Void = { _ in }) -> ScanStats {
        (pricing, overridesBroken) = PriceTable.load(base: bundledPrices, overrides: TallyFiles.priceOverrides)
        return scanner.scan(roots: Core.discoverRoots(), progress: progress)
    }

    func buildSnapshot(now: Date = Date()) -> Snapshot {
        tzset()  // SQLite's 'localtime' reads the C library's zone; refresh it after a time-zone change.
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let start30 = cal.date(byAdding: .day, value: -29, to: todayStart)!
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        let (daily, unpriced) = dailyStats(since: min(start30, monthStart))

        let days = (0..<30).map { i -> DayStat in
            let key = Fmt.dayKey(cal.date(byAdding: .day, value: i, to: start30)!)
            return daily[key] ?? .empty(key)
        }
        let monthKey = Fmt.dayKey(monthStart)
        let monthToDate = daily.filter { $0.key >= monthKey }.reduce(0) { $0 + $1.value.cost }

        return Snapshot(generatedAt: now, today: days.last!, monthToDate: monthToDate,
                        last30: days.reduce(0) { $0 + $1.cost },
                        activeDays30: days.filter { $0.requests > 0 }.count,
                        days: days, limits: limits.read(), unpricedModels: unpriced.sorted(),
                        historyStart: store.earliestDay())
    }

    /// Per-day totals since `since`, keyed by local "yyyy-MM-dd".
    func dailyStats(since: Date) -> ([String: DayStat], Set<String>) {
        let rows = store.aggregate(since: Int64(since.timeIntervalSince1970), longThreshold: pricing.longPromptThreshold)
        var days: [String: DayStat] = [:]
        var models: [String: [String: ModelStat]] = [:]
        var unpriced = Set<String>()
        for r in rows {
            let cost = pricing.cost(r) ?? { unpriced.insert(r.model); return 0 }()
            var d = days[r.day] ?? .empty(r.day)
            d.cost += cost
            d.input += r.input
            d.output += r.output
            d.cacheWrite += r.cc5m + r.cc1h
            d.cacheRead += r.cacheRead
            d.requests += r.count
            days[r.day] = d
            var m = models[r.day]?[r.model] ?? ModelStat(model: r.model, cost: 0, tokens: 0, requests: 0)
            m.cost += cost
            m.tokens += r.tokens
            m.requests += r.count
            models[r.day, default: [:]][r.model] = m
        }
        for (day, perModel) in models {
            days[day]?.models = perModel.values.sorted { $0.cost > $1.cost }
        }
        return (days, unpriced)
    }

    /// JSON lines for `--dump-days N`, oldest first. Used to check numbers against scripts/verify.py.
    func dumpDays(_ n: Int, now: Date = Date()) -> String {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(n - 1), to: cal.startOfDay(for: now))!
        let (daily, _) = dailyStats(since: start)
        return daily.keys.sorted().compactMap { key -> String? in
            guard let d = daily[key] else { return nil }
            let obj: [String: Any] = ["day": d.day, "cost": (d.cost * 10_000).rounded() / 10_000,
                                      "input": d.input, "output": d.output, "cacheWrite": d.cacheWrite,
                                      "cacheRead": d.cacheRead, "requests": d.requests]
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
            return String(data: data, encoding: .utf8)
        }.joined(separator: "\n")
    }
}

/// Main-thread state for the menu bar and popover.
@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()

    @Published private(set) var snapshot: Snapshot?
    /// Set while a long first pass is indexing, 0...1.
    @Published private(set) var progress: Double?
    @Published private(set) var lastScan: Date?
    @Published private(set) var overridesBroken = false

    private var timer: Timer?
    private var running = false
    private var lastReload = Date.distantPast
    private var reloadedSignature: String?
    private var reloadedLimits: String?
    private var reloadedDay: String?

    init(preview: Snapshot? = nil) {
        snapshot = preview ?? SnapshotStore.load()
        lastScan = preview?.generatedAt
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in Engine.shared.refresh() }
        }
    }

    func refresh() {
        guard !running else { return }
        running = true
        DispatchQueue.global(qos: .utility).async {
            Core.shared.scan { fraction in
                DispatchQueue.main.async { Engine.shared.progress = fraction }
            }
            let snap = Core.shared.buildSnapshot()
            DispatchQueue.main.async { Engine.shared.finish(snap) }
        }
    }

    private func finish(_ snap: Snapshot) {
        running = false
        progress = nil
        lastScan = Date()
        snapshot = snap
        overridesBroken = Core.shared.overridesBroken
        try? SnapshotStore.save(snap)
        // WidgetKit budgets reloads. Push at once when a shown limit % or reset time moves or
        // the day rolls over; otherwise at most every 15 minutes, and only if a shown number changed.
        let signature = snap.widgetSignature
        let limits = snap.limitsSignature
        let urgent = limits != reloadedLimits || snap.today.day != reloadedDay
        if signature != reloadedSignature, urgent || Date().timeIntervalSince(lastReload) >= 900 {
            WidgetCenter.shared.reloadAllTimelines()
            lastReload = Date()
            reloadedSignature = signature
            reloadedLimits = limits
            reloadedDay = snap.today.day
        }
    }

    // MARK: Login item

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        objectWillChange.send()
    }

    // MARK: Menu actions

    /// Opens the overrides file in the user's editor, creating an empty one the first time.
    func openPriceOverrides() {
        let url = TallyFiles.priceOverrides
        if !FileManager.default.fileExists(atPath: url.path) {
            try? Data(PriceTable.overridesTemplate.utf8).write(to: url)
        }
        NSWorkspace.shared.open(url)
    }

    func openLimitSetup() {
        NSWorkspace.shared.open(URL(string: "https://github.com/Jynx-hub/tally-usage#show-your-weekly-limit")!)
    }
}
