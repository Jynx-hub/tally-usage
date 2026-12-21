import Foundation

/// GitHub Copilot CLI sessions: `~/.copilot/session-state/<id>/events.jsonl`.
struct CopilotSource: UsageSource {
    let tool = Tool.copilot
    /// A folder to read instead of `~/.copilot/session-state`; the tests set this.
    var root: URL?

    func files() -> [SourceFile] {
        Sources.walk(root ?? Sources.home.appendingPathComponent(".copilot/session-state"), suffixes: ["/events.jsonl"])
            .map { SourceFile(path: $0) }
    }

    private static let needles = ["\"session.usage_record\"", "\"session.shutdown\""].map { Array($0.utf8) }

    func read(_ file: SourceFile, from _: Int64) -> Reading {
        let session = URL(fileURLWithPath: file.path).deletingLastPathComponent().lastPathComponent
        var events: [[String: Any]] = []
        let read = LineReader.read(path: file.path, from: 0, needles: Self.needles, match: .any) { p, len, _ in
            if let event = LineReader.jsonObject(p, len) { events.append(event) }
        }
        guard let read else { return Reading(failed: true) }
        return Reading(rows: Self.rows(from: events, session: session), bytes: read.bytes)
    }

    /// Current versions log every call as a `session.usage_record`. Older ones only wrote running
    /// totals per model when a session closed, so each of those counts as one request, at the price
    /// for prompts of normal length.
    static func rows(from events: [[String: Any]], session: String) -> [UsageRow] {
        var rows: [UsageRow] = []
        var totals: [String: [String: Any]] = [:]
        var logsCalls = false
        for event in events {
            guard let data = event.dict("data"), let ts = Timestamp.seconds(event.string("timestamp")) else { continue }
            let eventID = event.string("id") ?? String(ts)
            switch event["type"] as? String {
            case "session.usage_record":
                logsCalls = true
                guard let usage = data.dict("usage"), let model = usage.string("model") else { continue }
                var key = "\(session):\(eventID)"
                // The same call can be logged in more than one session's file.
                if let call = usage.dict("accounting"), let source = call.string("sourceSessionId"), call.int("sequence") > 0 {
                    key = "\(source):#\(call.int("sequence"))"
                }
                rows.append(contentsOf: row(usage, key: key, ts: ts, model: model, session: session))
            case "session.shutdown":
                // Once calls are logged one by one, here or in the session this one continues,
                // later totals would count them twice.
                let marks = data.dict("usageAccountingWatermarks") ?? [:]
                logsCalls = logsCalls || marks.keys.contains { marks.int($0) > 0 }
                if logsCalls { continue }
                for (model, metrics) in data.dict("modelMetrics") ?? [:] {
                    guard let total = (metrics as? [String: Any])?.dict("usage") else { continue }
                    var usage = total
                    if let before = totals[model], fields.allSatisfy({ total.int($0) >= before.int($0) }) {
                        for field in fields { usage[field] = total.int(field) - before.int(field) }
                    }
                    totals[model] = total
                    rows.append(contentsOf: row(usage, key: "\(session):\(eventID):\(model)", ts: ts, model: model, session: session, combined: true))
                }
            default:
                continue
            }
        }
        return rows
    }

    private static let fields = ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]

    private static func row(_ usage: [String: Any], key: String, ts: Int64, model: String, session: String,
                            combined: Bool = false) -> [UsageRow] {
        // inputTokens includes both kinds of cached token; reasoning is part of outputTokens.
        let read = usage.int("cacheReadTokens"), written = usage.int("cacheWriteTokens"), output = usage.int("outputTokens")
        let input = max(usage.int("inputTokens") - read - written, 0)
        guard input + output + read + written > 0 else { return [] }
        // "claude-sonnet-5.5-1m-internal" is Copilot's name for a larger context window.
        let name = model.replacingOccurrences(of: #"-1m(-internal)?$"#, with: "", options: .regularExpression)
        return [UsageRow(tool: .copilot, key: "copilot:\(key)", ts: ts, account: "main", model: name, speed: "standard",
                         input: input, output: output, cc5m: written, cc1h: 0, cacheRead: read, session: session, project: "", combined: combined)]
    }
}
