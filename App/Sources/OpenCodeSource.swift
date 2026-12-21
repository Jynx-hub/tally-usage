import Foundation
import SQLite3

/// OpenCode's database: `~/.local/share/opencode/opencode*.db`, opened read-only.
struct OpenCodeSource: UsageSource {
    let tool = Tool.opencode
    /// A folder to read instead of `~/.local/share/opencode`; the tests set this.
    var root: URL?

    func files() -> [SourceFile] {
        let dir = root ?? Sources.home.appendingPathComponent(".local/share/opencode")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("opencode") && $0.hasSuffix(".db") }.sorted()
            .map { SourceFile(path: dir.appendingPathComponent($0).path) }
    }

    /// New rows sit in the write-ahead log for a while, so a change there counts too.
    func fingerprint(_ path: String) -> Fingerprint? {
        guard var print = Fingerprint(path) else { return nil }
        if let log = Fingerprint(path + "-wal") {
            print.size += log.size
            print.mtime = max(print.mtime, log.mtime)
        }
        return print
    }

    /// `offset` is when the newest message seen so far was created, in milliseconds. Messages fill
    /// in while they stream, so each pass looks two days further back than that.
    func read(_ file: SourceFile, from offset: Int64) -> Reading {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return Reading(failed: true) }
        sqlite3_busy_timeout(db, 2000)

        var reading = Reading(offset: offset)
        let since = max(offset - 2 * 86_400_000, 0)
        // A forked session holds copies of its parent's messages under later IDs. `Store.commit` catches
        // the ones whose parent was deleted after an earlier pass.
        var firsts: [String: UsageRow] = [:]
        // Version 1 keeps messages in `message`, version 2 in `session_message`. An upgraded
        // database can hold both, with the same IDs.
        for (table, type) in [("message", "''"), ("session_message", "type")] {
            guard let exists = hasTable(table, db) else { return Reading(failed: true) }
            if !exists { continue }
            guard let copies = table == "session_message" ? forkCopies(db) : [:] else { return Reading(failed: true) }
            let seq = copies.isEmpty ? "0" : "seq"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT id, session_id, time_created, data, \(type), \(seq) FROM \(table) WHERE time_created >= ?",
                                     -1, &stmt, nil) == SQLITE_OK else { return Reading(failed: true) }
            sqlite3_bind_int64(stmt, 1, since)
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                let created = sqlite3_column_int64(stmt, 2)
                reading.offset = max(reading.offset, created)
                if let id = text(stmt, 0), let session = text(stmt, 1), let data = text(stmt, 3) {
                    reading.bytes += Int64(data.utf8.count)
                    let copied = copies[session].map { sqlite3_column_int64(stmt, 5) <= $0 } ?? false
                    if !copied, let message = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any],
                       var row = Self.row(from: message, id: id, session: session, type: text(stmt, 4) ?? "", created: created) {
                        row.content = "\(created) \(row.model) \(row.input) \(row.output) \(row.cc5m) \(row.cacheRead) \(row.recordedCost)"
                        if firsts[row.content].map({ row.key < $0.key }) ?? true { firsts[row.content] = row }
                    }
                }
                step = sqlite3_step(stmt)
            }
            // Busy or locked partway: keep nothing and let the next pass start over.
            guard step == SQLITE_DONE else { return Reading(failed: true) }
        }
        reading.rows = Array(firsts.values)
        return reading
    }

    static func row(from message: [String: Any], id: String, session: String, type: String, created: Int64) -> UsageRow? {
        guard type.isEmpty ? message["role"] as? String == "assistant" : ["assistant", "compaction"].contains(type),
              let tokens = message.dict("tokens") else { return nil }
        let ref = message.dict("model") ?? [:]
        guard let model = ref.string("id") ?? ref.string("modelID") ?? message.string("modelID") else { return nil }
        // This provider runs Claude Code, which logs the same replies itself.
        if (ref.string("providerID") ?? message.string("providerID")) == "claude-agent" { return nil }

        let cache = tokens.dict("cache") ?? [:]
        let input = tokens.int("input"), output = tokens.int("output") + tokens.int("reasoning")
        guard input + output + cache.int("read") + cache.int("write") > 0 else { return nil }
        let at = message.dict("time")?.int("created") ?? 0
        return UsageRow(tool: .opencode, key: "opencode:\(id)", ts: (at > 0 ? at : created) / 1000, account: "main", model: model,
                        speed: "standard", input: input, output: output, cc5m: cache.int("write"), cc1h: 0,
                        cacheRead: cache.int("read"), session: session, project: message.dict("path")?.string("cwd") ?? "",
                        recordedCost: max(message.double("cost") ?? 0, 0))
    }

    /// Version 2 records where each session was forked. Returns the `seq` of the last copy in each fork,
    /// or nil when the database can't be read right now.
    private func forkCopies(_ db: OpaquePointer?) -> [String: Int64]? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let prepared = sqlite3_prepare_v2(db, """
            SELECT f.id, CASE json_extract(f.fork_boundary, '$.type')
                WHEN 'through' THEN b.seq
                WHEN 'before' THEN (SELECT MAX(seq) FROM session_message WHERE session_id = b.session_id AND seq < b.seq)
                END
            FROM session_v2 f JOIN session_message b
                ON b.session_id = f.fork_session_id AND b.id = json_extract(f.fork_boundary, '$.messageID')
            """, -1, &stmt, nil)
        // SQLITE_ERROR is a missing column: a database from before forks were recorded this way.
        guard prepared == SQLITE_OK else { return prepared == SQLITE_ERROR ? [:] : nil }
        var out: [String: Int64] = [:]
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            if let id = text(stmt, 0), sqlite3_column_type(stmt, 1) != SQLITE_NULL { out[id] = sqlite3_column_int64(stmt, 1) }
            step = sqlite3_step(stmt)
        }
        return step == SQLITE_DONE ? out : nil
    }

    /// Nil when the database can't be read right now, such as while another program has it locked.
    private func hasTable(_ name: String, _ db: OpaquePointer?) -> Bool? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '\(name)'", -1, &stmt, nil) == SQLITE_OK else { return nil }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }

    private func text(_ stmt: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(stmt, column).map { String(cString: $0) }
    }
}
