import Foundation

/// Rates for requests whose prompt is over `above` tokens (default: the table's `longPromptThreshold`).
struct LongRates: Codable {
    var input: Double
    var output: Double
    var cacheRead: Double
    var above: Int?
}

/// An announced price change. Days from `from` ("yyyy-MM-dd") on use these rates.
struct NextRates: Codable {
    var from: String
    var input: Double
    var output: Double
    var cacheRead: Double
}

struct ModelPrice: Codable {
    var input: Double
    var output: Double
    var cacheRead: Double
    var fastMultiplier: Double?
    var long: LongRates?
    var next: NextRates?
}

/// API list prices per million tokens: the bundled `pricing.json` with the user's overrides on top.
struct PriceTable: Codable {
    var cacheWrite5mMultiplier: Double
    var cacheWrite1hMultiplier: Double
    var longPromptThreshold: Int
    var models: [String: ModelPrice]

    static let fallback = PriceTable(cacheWrite5mMultiplier: 1.25, cacheWrite1hMultiplier: 2,
                                     longPromptThreshold: 100_000, models: [:])

    /// Only what the user wants to change, so new versions can still ship new prices.
    struct Overrides: Codable {
        var cacheWrite5mMultiplier: Double?
        var cacheWrite1hMultiplier: Double?
        var longPromptThreshold: Int?
        var models: [String: ModelPrice]?
    }

    static let overridesTemplate = #"""
    {
      "_help": "USD per million tokens. Models listed here replace Tally's built-in price. Example: \"claude-example-1\": { \"input\": 4, \"output\": 20, \"cacheRead\": 0.2 }. Tally rereads this file every minute.",
      "models": {
      }
    }

    """#

    static func bundled(in bundle: Bundle = .main) -> PriceTable {
        guard let url = bundle.url(forResource: "pricing", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(PriceTable.self, from: data) else { return .fallback }
        return table
    }

    /// The merged table, and whether an overrides file exists but can't be read as JSON.
    static func load(base: PriceTable, overrides file: URL) -> (table: PriceTable, overridesBroken: Bool) {
        guard let data = try? Data(contentsOf: file) else { return (base, false) }
        guard let o = try? JSONDecoder().decode(Overrides.self, from: data) else { return (base, true) }
        var t = base
        if let v = o.cacheWrite5mMultiplier { t.cacheWrite5mMultiplier = v }
        if let v = o.cacheWrite1hMultiplier { t.cacheWrite1hMultiplier = v }
        if let v = o.longPromptThreshold { t.longPromptThreshold = v }
        t.models.merge(o.models ?? [:]) { _, user in user }
        return (t, false)
    }

    func price(for model: String) -> ModelPrice? { models[model] ?? models[ModelID.plain(model)] }

    /// Every prompt size above which some model charges more.
    var promptSizes: [Int] {
        Array(Set(models.values.compactMap { $0.long.map { $0.above ?? longPromptThreshold } }))
    }

    /// Dollars for one aggregate row, or nil when neither Tally nor the tool has a price for it.
    func cost(_ r: AggRow) -> Double? {
        guard let p = price(for: r.model) else { return r.recordedCost > 0 ? r.recordedCost : nil }
        var input = p.input, output = p.output, cacheRead = p.cacheRead
        if let n = p.next, r.day >= n.from {
            input = n.input
            output = n.output
            cacheRead = n.cacheRead
        }
        if let l = p.long, r.promptOver >= l.above ?? longPromptThreshold {
            input = l.input
            output = l.output
            cacheRead = l.cacheRead
        }
        var dollars = Double(r.input) * input
            + Double(r.cc5m) * input * cacheWrite5mMultiplier
            + Double(r.cc1h) * input * cacheWrite1hMultiplier
            + Double(r.cacheRead) * cacheRead
            + Double(r.output) * output
        if r.speed == "fast", let m = p.fastMultiplier { dollars *= m }
        return dollars / 1_000_000
    }
}
