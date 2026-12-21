import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Where the scanner stopped in one file.
struct FileState {
    var path: String
    var inode: UInt64
    var size: Int64
    var mtime: Double
    var offset: Int64
}

/// One API response's usage. `key` identifies the response, so a copy of it counts once.
struct UsageRow {
    var tool = Tool.claude
    var key: String
    var ts: Int64
    var account: String
    var model: String
    var speed: String
    var input: Int64
    var output: Int64
    var cc5m: Int64
    var cc1h: Int64
    var cacheRead: Int64
    var session: String
    var project: String
    /// Dollars the tool itself recorded, used only when Tally has no price for the model.
    var recordedCost = 0.0
    /// Many requests added up, so its size says nothing about how long any one prompt was.
    var combined = false
    /// Set by tools that copy replies under new IDs: what a copy has in common with its original.
    var content = ""
}

/// Usage summed per local day, tool, model, speed and prompt size.
struct AggRow {
    var tool = Tool.claude
    var day: String
    var model: String
    var speed: String
    /// The largest of the asked-for prompt sizes these requests went over, or 0.
    var promptOver: Int
    var input: Int
    var output: Int
    var cc5m: Int
    var cc1h: Int
    var cacheRead: Int
    var count: Int
    var recordedCost = 0.0
    var tokens: Int { input + output + cc5m + cc1h + cacheRead }
}

enum StoreError: Error { case open(String), sql(String) }

/// SQLite history. Rows outlive the logs they came from, which Claude Code prunes after 30 days.
final class Store {
    private var db: OpaquePointer?
    private let lock = NSLock()

    init(path: URL) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path.path, &db, flags, nil) == SQLITE_OK else {
            throw StoreError.open(String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_busy_timeout(db, 5000)
        try exec("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS files(
                path TEXT PRIMARY KEY, inode INTEGER NOT NULL, size INTEGER NOT NULL,
                mtime REAL NOT NULL, offset INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS usage(
                key TEXT PRIMARY KEY, ts INTEGER NOT NULL, account TEXT NOT NULL, model TEXT NOT NULL,
                speed TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL, cc5m INTEGER NOT NULL,
                cc1h INTEGER NOT NULL, cache_read INTEGER NOT NULL, session TEXT, project TEXT);
            CREATE INDEX IF NOT EXISTS usage_ts ON usage(ts);
            CREATE TABLE IF NOT EXISTS limits(
                tool TEXT NOT NULL, kind TEXT NOT NULL, used REAL NOT NULL, resets_at REAL NOT NULL,
                seconds REAL NOT NULL, captured_at REAL NOT NULL, PRIMARY KEY(tool, kind));
            """)
        // Added in 1.1. Everything recorded before then came from Claude Code.
        try addColumn("tool TEXT NOT NULL DEFAULT 'claude'")
        try addColumn("recorded_cost REAL NOT NULL DEFAULT 0")
        try addColumn("combined INTEGER NOT NULL DEFAULT 0")
        try addColumn("content TEXT NOT NULL DEFAULT ''")
    }

    private func addColumn(_ definition: String) throws {
        let name = definition.prefix { $0 != " " }
        guard let stmt = prepare("SELECT 1 FROM pragma_table_info('usage') WHERE name = '\(name)'") else { return }
        let exists = sqlite3_step(stmt) == SQLITE_ROW
        sqlite3_finalize(stmt)
        if !exists { try exec("ALTER TABLE usage ADD COLUMN \(definition)") }
    }

    deinit { sqlite3_close(db) }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(err)
            throw StoreError.sql(message)
        }
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        return stmt
    }

    func fileStates() -> [String: FileState] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: FileState] = [:]
        guard let stmt = prepare("SELECT path, inode, size, mtime, offset FROM files") else { return out }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let path = String(cString: sqlite3_column_text(stmt, 0))
            out[path] = FileState(path: path,
                                  inode: UInt64(bitPattern: sqlite3_column_int64(stmt, 1)),
                                  size: sqlite3_column_int64(stmt, 2),
                                  mtime: sqlite3_column_double(stmt, 3),
                                  offset: sqlite3_column_int64(stmt, 4))
        }
        return out
    }

    /// Writes usage rows and the file offsets that produced them in one transaction,
    /// so a crash never skips lines. A repeated key keeps the largest count of each kind.
    @discardableResult
    func commit(rows: [UsageRow], files: [FileState], limits: [LimitWindow] = []) -> Bool {
        guard !rows.isEmpty || !files.isEmpty || !limits.isEmpty else { return true }
        lock.lock(); defer { lock.unlock() }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var ok = true

        // A copy has a later ID than its original, which may have been deleted since it was saved here.
        if !rows.isEmpty, let stmt = prepare("""
            INSERT INTO usage(key, ts, account, model, speed, input, output, cc5m, cc1h, cache_read, session, project, tool, recorded_cost, combined, content)
            SELECT ?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16
            WHERE ?16 = '' OR NOT EXISTS (SELECT 1 FROM usage WHERE ts = ?2 AND content = ?16 AND key < ?1)
            ON CONFLICT(key) DO UPDATE SET
                ts = MIN(ts, excluded.ts),
                input = MAX(input, excluded.input),
                output = MAX(output, excluded.output),
                cc5m = MAX(cc5m, excluded.cc5m),
                cc1h = MAX(cc1h, excluded.cc1h),
                cache_read = MAX(cache_read, excluded.cache_read),
                recorded_cost = MAX(recorded_cost, excluded.recorded_cost),
                content = excluded.content
            """) {
            for r in rows {
                sqlite3_bind_text(stmt, 1, r.key, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, r.ts)
                sqlite3_bind_text(stmt, 3, r.account, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 4, r.model, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 5, r.speed, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 6, r.input)
                sqlite3_bind_int64(stmt, 7, r.output)
                sqlite3_bind_int64(stmt, 8, r.cc5m)
                sqlite3_bind_int64(stmt, 9, r.cc1h)
                sqlite3_bind_int64(stmt, 10, r.cacheRead)
                sqlite3_bind_text(stmt, 11, r.session, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 12, r.project, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 13, r.tool.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 14, r.recordedCost)
                sqlite3_bind_int(stmt, 15, r.combined ? 1 : 0)
                sqlite3_bind_text(stmt, 16, r.content, -1, SQLITE_TRANSIENT)
                if sqlite3_step(stmt) != SQLITE_DONE { ok = false; break }
                sqlite3_reset(stmt)
            }
            sqlite3_finalize(stmt)
        } else if !rows.isEmpty {
            ok = false
        }

        if ok, let stmt = prepare("""
            INSERT INTO files(path, inode, size, mtime, offset) VALUES (?,?,?,?,?)
            ON CONFLICT(path) DO UPDATE SET inode = excluded.inode, size = excluded.size,
                mtime = excluded.mtime, offset = excluded.offset
            """) {
            for f in files {
                sqlite3_bind_text(stmt, 1, f.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, Int64(bitPattern: f.inode))
                sqlite3_bind_int64(stmt, 3, f.size)
                sqlite3_bind_double(stmt, 4, f.mtime)
                sqlite3_bind_int64(stmt, 5, f.offset)
                if sqlite3_step(stmt) != SQLITE_DONE { ok = false; break }
                sqlite3_reset(stmt)
            }
            sqlite3_finalize(stmt)
        } else if ok {
            ok = false
        }

        if ok, !limits.isEmpty {
            if let stmt = prepare("""
                INSERT INTO limits(tool, kind, used, resets_at, seconds, captured_at) VALUES (?,?,?,?,?,?)
                ON CONFLICT(tool, kind) DO UPDATE SET used = excluded.used, resets_at = excluded.resets_at,
                    seconds = excluded.seconds, captured_at = excluded.captured_at
                WHERE excluded.captured_at >= captured_at
                """) {
                for w in limits {
                    sqlite3_bind_text(stmt, 1, w.tool.rawValue, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(stmt, 2, w.kind, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_double(stmt, 3, w.usedPercent)
                    sqlite3_bind_double(stmt, 4, w.resetsAt.timeIntervalSince1970)
                    sqlite3_bind_double(stmt, 5, w.windowSeconds)
                    sqlite3_bind_double(stmt, 6, w.capturedAt.timeIntervalSince1970)
                    if sqlite3_step(stmt) != SQLITE_DONE { ok = false; break }
                    sqlite3_reset(stmt)
                }
                sqlite3_finalize(stmt)
            } else {
                ok = false
            }
        }

        if ok, sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK { return true }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        return false
    }

    /// `promptSizes`: the prompt sizes above which some model charges more.
    func aggregate(since: Int64, promptSizes: [Int]) -> [AggRow] {
        lock.lock(); defer { lock.unlock() }
        var out: [AggRow] = []
        let tiers = promptSizes.sorted(by: >).map { "WHEN combined = 0 AND input + cc5m + cc1h + cache_read > \($0) THEN \($0)" }
        let promptOver = tiers.isEmpty ? "0" : "CASE \(tiers.joined(separator: " ")) ELSE 0 END"
        guard let stmt = prepare("""
            SELECT date(ts, 'unixepoch', 'localtime') AS d, model, speed, \(promptOver) AS band,
                   SUM(input), SUM(output), SUM(cc5m), SUM(cc1h), SUM(cache_read), COUNT(*),
                   tool, SUM(recorded_cost)
            FROM usage WHERE ts >= ?
            GROUP BY d, tool, model, speed, band
            """) else { return out }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, since)
        while sqlite3_step(stmt) == SQLITE_ROW {
            // A tool this version doesn't know was written by a newer one.
            guard let tool = Tool(rawValue: String(cString: sqlite3_column_text(stmt, 10))) else { continue }
            out.append(AggRow(tool: tool,
                              day: String(cString: sqlite3_column_text(stmt, 0)),
                              model: String(cString: sqlite3_column_text(stmt, 1)),
                              speed: String(cString: sqlite3_column_text(stmt, 2)),
                              promptOver: Int(sqlite3_column_int64(stmt, 3)),
                              input: Int(sqlite3_column_int64(stmt, 4)),
                              output: Int(sqlite3_column_int64(stmt, 5)),
                              cc5m: Int(sqlite3_column_int64(stmt, 6)),
                              cc1h: Int(sqlite3_column_int64(stmt, 7)),
                              cacheRead: Int(sqlite3_column_int64(stmt, 8)),
                              count: Int(sqlite3_column_int64(stmt, 9)),
                              recordedCost: sqlite3_column_double(stmt, 11)))
        }
        return out
    }

    /// The limits in each tool's latest report. One left out of it, or that reset over a week ago,
    /// no longer applies: plans change.
    func limits(now: Date = Date()) -> [LimitWindow] {
        lock.lock(); defer { lock.unlock() }
        var out: [LimitWindow] = []
        guard let stmt = prepare("""
            SELECT tool, kind, used, resets_at, seconds, captured_at FROM limits
            WHERE captured_at >= (SELECT MAX(captured_at) FROM limits newest WHERE newest.tool = limits.tool) - 1
              AND resets_at > ?
            """) else { return out }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - 604_800)
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let tool = Tool(rawValue: String(cString: sqlite3_column_text(stmt, 0))) else { continue }
            out.append(LimitWindow(tool: tool, kind: String(cString: sqlite3_column_text(stmt, 1)),
                                   usedPercent: sqlite3_column_double(stmt, 2),
                                   resetsAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                                   windowSeconds: sqlite3_column_double(stmt, 4),
                                   capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))))
        }
        return out
    }

    func rowCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = prepare("SELECT COUNT(*) FROM usage") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func earliestDay() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = prepare("SELECT date(MIN(ts), 'unixepoch', 'localtime') FROM usage") else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }
}
