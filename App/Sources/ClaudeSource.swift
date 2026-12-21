import Foundation

/// Claude Code transcripts: `<config>/projects/**/*.jsonl`.
struct ClaudeSource: UsageSource {
    let tool = Tool.claude
    let resumes = true
    /// Folders to read instead of the usual ones; the tests set this.
    var roots: [(account: String, dir: URL)]?

    func files() -> [SourceFile] {
        (roots ?? ClaudeSource.discoverRoots()).flatMap { root in
            Sources.walk(root.dir, suffixes: [".jsonl"]).map { SourceFile(path: $0, account: root.account) }
        }
    }

    /// `~/.claude`, `~/.config/claude`, and every `~/.claude-*` (extra accounts set up with
    /// CLAUDE_CONFIG_DIR), when they hold transcripts.
    static func discoverRoots() -> [(account: String, dir: URL)] {
        var homes = Sources.homes(".claude")
        homes.insert(("main", Sources.home.appendingPathComponent(".config/claude")), at: 1)
        return homes.map { ($0.account, $0.dir.appendingPathComponent("projects")) }
    }

    private static let needles = ["\"usage\"", "\"assistant\""].map { Array($0.utf8) }

    func read(_ file: SourceFile, from offset: Int64) -> Reading {
        var rows: [UsageRow] = []
        let read = LineReader.read(path: file.path, from: offset, needles: Self.needles) { p, len, lineOffset in
            guard let obj = LineReader.jsonObject(p, len),
                  let row = Self.row(from: obj, fallbackKey: "\(file.path):\(lineOffset)", account: file.account) else { return }
            rows.append(row)
        }
        guard let read else { return Reading(failed: true) }
        return Reading(rows: rows, offset: read.offset, bytes: read.bytes)
    }

    static func row(from obj: [String: Any], fallbackKey: String, account: String) -> UsageRow? {
        guard obj["type"] as? String == "assistant",
              let msg = obj["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any],
              let model = msg["model"] as? String, model != "<synthetic>",
              let ts = Timestamp.seconds(obj["timestamp"] as? String) else { return nil }

        var counts = tokenCounts(usage)
        // A request with server-side steps (compaction, fallback) itemizes each step.
        if let iterations = usage["iterations"] as? [[String: Any]], iterations.count > 1 {
            counts = (0, 0, 0, 0, 0)
            for step in iterations {
                let c = tokenCounts(step)
                counts.0 += c.0
                counts.1 += c.1
                counts.2 += c.2
                counts.3 += c.3
                counts.4 += c.4
            }
        }
        let (input, output, read, cc5m, cc1h) = counts
        guard input + output + read + cc5m + cc1h > 0 else { return nil }

        let key: String
        let id = msg["id"] as? String
        let request = obj["requestId"] as? String
        if let id, let request { key = "\(id):\(request)" } else if let id { key = id } else { key = fallbackKey }

        return UsageRow(key: key, ts: ts, account: account, model: model,
                        speed: usage["speed"] as? String ?? "standard",
                        input: input, output: output, cc5m: cc5m, cc1h: cc1h, cacheRead: read,
                        session: obj["sessionId"] as? String ?? "", project: obj["cwd"] as? String ?? "")
    }

    /// (input, output, cache read, cache write 5m, cache write 1h)
    private static func tokenCounts(_ u: [String: Any]) -> (Int64, Int64, Int64, Int64, Int64) {
        func int(_ d: [String: Any], _ k: String) -> Int64 { (d[k] as? NSNumber)?.int64Value ?? 0 }
        let create = int(u, "cache_creation_input_tokens")
        var cc5m = create
        var cc1h: Int64 = 0
        if let split = u["cache_creation"] as? [String: Any] {
            let e5 = int(split, "ephemeral_5m_input_tokens")
            let e1 = int(split, "ephemeral_1h_input_tokens")
            if e5 + e1 > 0 {
                cc1h = e1
                cc5m = create >= e1 ? create - e1 : e5
            }
        }
        return (int(u, "input_tokens"), int(u, "output_tokens"), int(u, "cache_read_input_tokens"), cc5m, cc1h)
    }
}
