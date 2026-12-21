import Foundation

/// Claude's usage limits from two local sources, merged with `LimitWindow.replaces`.
/// - `rate-limits.json`, saved by `Tally --statusline` during terminal sessions.
/// - T3 Code's provider logs, where the Claude Agent SDK's `rate_limit_event` lands every few
///   minutes while a T3 session runs. Skipped when T3 Code isn't installed.
final class LimitsReader {
    static var t3LogDir: String { NSHomeDirectory() + "/.t3/userdata/logs/provider" }

    private static let needle = Array("\"rate_limit_event\"".utf8)
    private var offsets: [String: (inode: UInt64, offset: Int64)] = [:]
    private var fromLogs: [String: LimitWindow] = [:]

    func read() -> [LimitWindow] {
        scanT3Logs()
        var merged = fromLogs
        for w in RateLimitFile.windows(in: TallyFiles.rateLimits) where merged[w.kind].map(w.replaces) ?? true {
            merged[w.kind] = w
        }
        func rank(_ k: String) -> Int { k == "five_hour" ? 0 : k == "seven_day" ? 1 : 2 }
        return merged.values.sorted { (rank($0.kind), $0.kind) < (rank($1.kind), $1.kind) }
    }

    // MARK: T3 provider logs

    /// Reads only what each log gained since the last call; the first call looks back 8 days.
    private func scanT3Logs() {
        let dir = Self.t3LogDir
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        let cutoff = Date().addingTimeInterval(-8 * 86_400).timeIntervalSince1970
        for name in names where name.hasPrefix("events.") && name.contains(".log") {
            let path = dir + "/" + name
            var st = stat()
            guard stat(path, &st) == 0, Double(st.st_mtimespec.tv_sec) > cutoff else { continue }
            let size = Int64(st.st_size)
            let inode = UInt64(st.st_ino)
            var start: Int64 = 0
            if let prev = offsets[path], prev.inode == inode, prev.offset <= size {
                if prev.offset == size { continue }
                start = prev.offset
            }
            let read = LineReader.read(path: path, from: start, needles: [Self.needle]) { p, len, _ in
                guard let line = LineReader.jsonObject(p, len) else { return }
                for w in Self.windows(fromLogLine: line) where w.capturedAt > (fromLogs[w.kind]?.capturedAt ?? .distantPast) {
                    fromLogs[w.kind] = w
                }
            }
            if let read { offsets[path] = (inode, read.offset) }
        }
    }

    /// `{"event":{"payload":{"type":"rate_limit_event","rate_limit_info":{...},"written_at":"..."}}}`
    static func windows(fromLogLine line: [String: Any]) -> [LimitWindow] {
        guard let event = line["event"] as? [String: Any],
              let payload = event["payload"] as? [String: Any],
              payload["type"] as? String == "rate_limit_event",
              let info = payload["rate_limit_info"] as? [String: Any],
              let written = Timestamp.seconds(payload["written_at"] as? String) else { return [] }
        let capturedAt = Date(timeIntervalSince1970: Double(written))

        var raw: [String: [String: Any]] = [:]
        if let unified = info["unifiedWindows"] as? [String: [String: Any]] {
            raw = unified
        } else if let kind = info["rateLimitType"] as? String {
            raw[kind] = info
        }
        return raw.compactMap { kind, w -> LimitWindow? in
            let ownReset = w["resetsAt"] as? NSNumber
            let topReset = kind == info["rateLimitType"] as? String ? info["resetsAt"] as? NSNumber : nil
            guard !kind.contains("overage"),
                  let seconds = LimitWindow.seconds(for: kind),
                  let resets = (ownReset ?? topReset)?.doubleValue else { return nil }
            var used = ((w["utilization"] as? NSNumber)?.doubleValue ?? 0) * 100
            if let status = w["status"] as? String, status == "rejected" { used = max(used, 100) }
            return LimitWindow(kind: kind, usedPercent: used, resetsAt: Date(timeIntervalSince1970: resets),
                               windowSeconds: seconds, capturedAt: capturedAt)
        }
    }
}
