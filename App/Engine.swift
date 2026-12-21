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

    @discardableResult
    func scan(progress: (Double) -> Void = { _ in }) -> ScanStats {
        (pricing, overridesBroken) = PriceTable.load(base: bundledPrices, overrides: TallyFiles.priceOverrides)
        return scanner.scan(sources: Sources.all, progress: progress)
    }

    func buildSnapshot(now: Date = Date()) -> Snapshot {
        tzset()  // SQLite's 'localtime' reads the C library's zone; refresh it after a time-zone change.
        let cal = Calendar.current
        let start30 = cal.date(byAdding: .day, value: -29, to: cal.startOfDay(for: now))!
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        let rows = usage(since: min(start30, monthStart))
        let reported = limits.read() + store.limits()
        let historyStart = store.earliestDay()

        func snapshot(_ rows: [AggRow], _ limits: [LimitWindow]) -> Snapshot {
            let (daily, unpriced) = dailyStats(rows)
            let days = (0..<30).map { i -> DayStat in
                let key = Fmt.dayKey(cal.date(byAdding: .day, value: i, to: start30)!)
                return daily[key] ?? .empty(key)
            }
            let monthKey = Fmt.dayKey(monthStart)
            return Snapshot(generatedAt: now, today: days.last!,
                            monthToDate: daily.filter { $0.key >= monthKey }.reduce(0) { $0 + $1.value.cost },
                            last30: days.reduce(0) { $0 + $1.cost },
                            activeDays30: days.filter { $0.requests > 0 }.count,
                            days: days, limits: limits, unpricedModels: unpriced.sorted(), historyStart: historyStart)
        }

        // A tool gets a tab while it's in use: something in the last 30 days, or a limit still running.
        let tabs = Tool.allCases.compactMap { tool -> ToolTab? in
            let s = snapshot(rows.filter { $0.tool == tool }, reported.filter { $0.tool == tool })
            return s.activeDays30 > 0 || s.limits.contains { now < $0.resetsAt } ? ToolTab(tool: tool, snapshot: s) : nil
        }
        var all = snapshot(rows, tabs.flatMap(\.snapshot.limits))
        all.tools = tabs.map(\.tool)
        if tabs.count > 1 { all.tabs = tabs }
        return all
    }

    private func usage(since: Date) -> [AggRow] {
        store.aggregate(since: Int64(since.timeIntervalSince1970), promptSizes: pricing.promptSizes)
    }

    /// Per-day totals keyed by local "yyyy-MM-dd", and the models without a price.
    private func dailyStats(_ rows: [AggRow]) -> ([String: DayStat], Set<String>) {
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
            let model = ModelID.plain(r.model)
            var m = models[r.day]?[model] ?? ModelStat(model: model, cost: 0, tokens: 0, requests: 0)
            m.cost += cost
            m.tokens += r.tokens
            m.requests += r.count
            models[r.day, default: [:]][model] = m
        }
        for (day, perModel) in models {
            days[day]?.models = perModel.values.sorted { $0.cost > $1.cost }
        }
        return (days, unpriced)
    }

    /// JSON lines for `--dump-days N`, one per tool and day, oldest first. Used to check numbers
    /// against scripts/verify.py.
    func dumpDays(_ n: Int, now: Date = Date()) -> String {
        let cal = Calendar.current
        let rows = usage(since: cal.date(byAdding: .day, value: -(n - 1), to: cal.startOfDay(for: now))!)
        return Tool.allCases.flatMap { tool in
            dailyStats(rows.filter { $0.tool == tool }).0.values.sorted { $0.day < $1.day }.compactMap { d -> String? in
                let obj: [String: Any] = ["tool": tool.rawValue, "day": d.day, "cost": (d.cost * 10_000).rounded() / 10_000,
                                          "input": d.input, "output": d.output, "cacheWrite": d.cacheWrite,
                                          "cacheRead": d.cacheRead, "requests": d.requests]
                guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
                return String(data: data, encoding: .utf8)
            }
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
    /// The tool shown in the popover and the menu bar; nil is all of them.
    @Published var tab: Tool? {
        didSet { UserDefaults.standard.set(tab?.rawValue, forKey: "tab") }
    }

    private var timer: Timer?
    private var running = false
    private var lastReload = Date.distantPast
    private var reloadedSignature: String?
    private var reloadedLimits: String?
    private var reloadedDay: String?

    init() {
        snapshot = SnapshotStore.load()
        tab = UserDefaults.standard.string(forKey: "tab").flatMap(Tool.init)
    }

    /// Fixed data for the preview pictures.
    init(preview: Snapshot, tab: Tool? = nil) {
        snapshot = preview
        self.tab = tab
        lastScan = preview.generatedAt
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
        NSWorkspace.shared.open(URL(string: "https://github.com/Jynx-hub/tally-usage#show-your-claude-limits")!)
    }
}
