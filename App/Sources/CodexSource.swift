import Foundation

/// Codex sessions: `rollout-*.jsonl` under `~/.codex/sessions` and `archived_sessions`.
/// Codex compresses older ones to `.jsonl.zst`.
///
/// Each file is read whole when it changes, because a line's model and speed come from earlier lines.
struct CodexSource: UsageSource {
    let tool = Tool.codex
    /// A Codex home to read instead of the usual ones; the tests set this.
    var home: URL?

    func files() -> [SourceFile] {
        var homes = home.map { [("main", $0)] } ?? Sources.homes(".codex")
        if home == nil, let custom = ProcessInfo.processInfo.environment["CODEX_HOME"], !custom.isEmpty,
           !homes.contains(where: { $0.1.path == custom }) {
            homes.append(("main", URL(fileURLWithPath: custom)))
        }
        return homes.flatMap { account, dir in
            ["sessions", "archived_sessions"].flatMap { name in
                Sources.walk(dir.appendingPathComponent(name), suffixes: [".jsonl", ".jsonl.zst"])
                    .map { SourceFile(path: $0, account: account) }
            }
        }
    }

    private static let needles = ["session_meta", "turn_context", "token_count", "token_usage_record", "thread_settings_applied"]
        .map { Array("\"\($0)\"".utf8) }

    func read(_ file: SourceFile, from _: Int64) -> Reading {
        var session = CodexSession(path: file.path, account: file.account)
        let visit = { (p: UnsafePointer<UInt8>, len: Int, _: Int64) in
            if let line = LineReader.jsonObject(p, len) { session.add(line) }
        }
        let read: (offset: Int64, bytes: Int64)?
        if file.path.hasSuffix(".zst") {
            guard let zstd = ZstdReader(path: file.path) else { return Reading(failed: true) }
            let all = LineReader.read(needles: Self.needles, match: .any, next: zstd.next, body: visit)
            read = zstd.failed ? nil : all
        } else {
            read = LineReader.read(path: file.path, from: 0, needles: Self.needles, match: .any, body: visit)
        }
        guard let read else { return Reading(failed: true) }
        return Reading(rows: session.rows, limits: session.limits, bytes: read.bytes)
    }
}

/// Turns one session's lines, in order, into usage rows.
struct CodexSession {
    private(set) var rows: [UsageRow] = []
    /// The latest report, which may leave out a limit an earlier one had.
    private(set) var limits: [LimitWindow] = []

    private var id: String
    private let account: String
    private var project = ""
    private var model: String?
    private var speed = "standard"
    /// A forked session starts with a copy of its parent's lines, all stamped as the fork is made.
    /// No reply can arrive this soon after, so anything up to here is the parent's usage.
    private var copiedUntil = -Double.infinity
    /// Newer versions log each request under its response ID, so the running totals aren't needed.
    private var hasRecords = false
    private var totals: [String: Any]?

    init(path: String, account: String) {
        id = path
        self.account = account
    }

    mutating func add(_ line: [String: Any]) {
        guard let payload = line.dict("payload") else { return }
        switch line["type"] as? String {
        case "session_meta":
            id = payload.string("id") ?? id
            project = payload.string("cwd") ?? project
            if payload.string("forked_from_id") != nil, let made = Self.time(payload["timestamp"]) { copiedUntil = made + 1 }
        case "turn_context":
            model = payload.string("model") ?? model
        case "token_usage_record":
            hasRecords = true
            guard let usage = payload.dict("usage"), let response = payload.string("response_id") else { return }
            add(usage, key: "codex:\(response)", at: line, model: payload.string("model"))
        case "event_msg" where payload["type"] as? String == "thread_settings_applied":
            guard let settings = payload.dict("thread_settings"), let tier = settings.string("service_tier") else { return }
            speed = tier == "ultrafast" ? tier : ["priority", "fast"].contains(tier) ? "fast" : "standard"
        case "event_msg" where payload["type"] as? String == "token_count":
            let before = totals
            totals = payload.dict("info")?.dict("total_token_usage") ?? before
            guard let at = Self.time(line["timestamp"]), at > copiedUntil else { return }
            if let reported = payload.dict("rate_limits") { addLimits(reported, at: at) }
            guard !hasRecords, let info = payload.dict("info"), let total = info.dict("total_token_usage") else { return }
            // Repeated whenever the limits refresh, so the running totals tell requests apart.
            let usage = info.dict("last_token_usage") ?? Self.difference(total, before)
            let key = ["input_tokens", "cached_input_tokens", "output_tokens"].map { String(total.int($0)) }.joined(separator: ":")
            add(usage, key: "codex:\(id):\(key)", at: line)
        default:
            return
        }
    }

    private mutating func add(_ usage: [String: Any], key: String, at line: [String: Any], model named: String? = nil) {
        guard let ts = Timestamp.seconds(line["timestamp"] as? String) else { return }
        // Cached and cache-writing tokens are part of input_tokens; reasoning is part of output_tokens.
        let cached = usage.int("cached_input_tokens"), written = usage.int("cache_write_input_tokens")
        let input = max(usage.int("input_tokens") - cached - written, 0), output = usage.int("output_tokens")
        guard input + output + cached + written > 0 else { return }
        rows.append(UsageRow(tool: .codex, key: key, ts: ts, account: account, model: named ?? model ?? "unknown", speed: speed,
                             input: input, output: output, cc5m: written, cc1h: 0, cacheRead: cached,
                             session: id, project: project))
    }

    private mutating func addLimits(_ reported: [String: Any], at: Double) {
        // Other IDs are separate allowances for single models.
        guard ["codex", nil].contains(reported.string("limit_id")) else { return }
        let latest = ["primary", "secondary"].compactMap { slot -> LimitWindow? in
            guard let w = reported.dict(slot), let used = w.double("used_percent"), let minutes = w.double("window_minutes"),
                  let kind = [300: "five_hour", 10_080: "seven_day"][minutes],
                  let resets = w.double("resets_at") ?? w.double("resets_in_seconds").map({ at + $0 }) else { return nil }
            return LimitWindow(tool: .codex, kind: kind, usedPercent: used, resetsAt: Date(timeIntervalSince1970: resets),
                               windowSeconds: minutes * 60, capturedAt: Date(timeIntervalSince1970: at))
        }
        if !latest.isEmpty { limits = latest }
    }

    private static func difference(_ now: [String: Any], _ before: [String: Any]?) -> [String: Any] {
        guard let before else { return now }
        return Dictionary(uniqueKeysWithValues: now.keys.map { ($0, max(now.int($0) - before.int($0), 0) as Any) })
    }

    /// Unix seconds with the fraction kept: a copy lands within a fraction of a second of the fork.
    private static func time(_ value: Any?) -> Double? {
        guard let text = value as? String, let whole = Timestamp.seconds(text) else { return nil }
        guard let dot = text.firstIndex(of: ".") else { return Double(whole) }
        let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
        return Double(whole) + (Double("0.\(digits)") ?? 0)
    }
}
