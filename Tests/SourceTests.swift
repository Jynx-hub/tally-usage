import SQLite3
import XCTest

/// The tools other than Claude Code. Codex lines are cut down from real sessions; the rest follow
/// each tool's published format.
final class SourceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_130_000)  // 2026-12-01
    private var dir: URL!
    private var store: Store!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tally-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = try Store(path: dir.appendingPathComponent("usage.sqlite"))
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: dir)
    }

    private func write(_ lines: [String], to path: String) throws {
        try write(Data((lines.joined(separator: "\n") + "\n").utf8), to: path)
    }

    private func write(_ data: Data, to path: String) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    @discardableResult
    private func scan(_ source: UsageSource) -> [AggRow] {
        _ = Scanner(store: store).scan(sources: [source])
        return store.aggregate(since: 0, promptSizes: []).sorted { $0.model < $1.model }
    }

    /// [input, output, cache write, cache read, requests]
    private func counts(_ r: AggRow) -> [Int] { [r.input, r.output, r.cc5m, r.cacheRead, r.count] }

    // MARK: Codex

    private func meta(_ id: String, forkOf parent: String? = nil, at time: String = "2026-12-01T12:00:00.000Z") -> String {
        let fork = parent.map { #","forked_from_id":"\#($0)""# } ?? ""
        return #"{"timestamp":"\#(time)","type":"session_meta","payload":{"id":"\#(id)","timestamp":"\#(time)","cwd":"/tmp/demo"\#(fork)}}"#
    }

    private func turn(_ model: String = "gpt-5.6-sol") -> String {
        #"{"timestamp":"2026-12-01T12:00:00.100Z","type":"turn_context","payload":{"model":"\#(model)"}}"#
    }

    /// One request of 1,000 input (600 cached) and 50 output; `total` is the session's running input.
    private func count(total: Int, at time: String = "2026-12-01T12:00:10.000Z", week: Double = 20) -> String {
        """
        {"timestamp":"\(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(total),"cached_input_tokens":0,"output_tokens":50},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":50,"reasoning_output_tokens":30}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":5,"window_minutes":300,"resets_at":1796140000},"secondary":{"used_percent":\(week),"window_minutes":10080,"resets_at":1796600000}}}}
        """
    }

    private func codex() -> CodexSource { CodexSource(home: dir.appendingPathComponent("codex")) }

    func testCodexSplitsCachedInputAndSkipsRepeats() throws {
        try write([meta("a"), turn(), count(total: 1000), count(total: 1000), count(total: 2000)], to: "codex/sessions/2026/12/01/rollout-a.jsonl")
        let row = try XCTUnwrap(scan(codex()).first)
        XCTAssertEqual(counts(row), [800, 100, 0, 1200, 2])
        XCTAssertEqual(row.tool, .codex)
        XCTAssertEqual(row.model, "gpt-5.6-sol")
    }

    func testCodexForkDoesNotRepeatItsParent() throws {
        try write([meta("a"), turn(), count(total: 1000), count(total: 2000)], to: "codex/sessions/rollout-a.jsonl")
        try write([meta("b", forkOf: "a", at: "2026-12-01T13:00:00.000Z"), turn(),
                   count(total: 1000, at: "2026-12-01T13:00:00.170Z", week: 99), count(total: 2000, at: "2026-12-01T13:00:00.171Z", week: 99),
                   count(total: 3000, at: "2026-12-01T13:00:05.400Z", week: 21)], to: "codex/sessions/rollout-b.jsonl")
        XCTAssertEqual(scan(codex()).first?.count, 3)
        XCTAssertEqual(store.limits(now: now).first { $0.kind == "seven_day" }?.usedPercent, 21, "copied readings don't count either")
    }

    func testCodexReadsCompressedSessionsOnce() throws {
        let lines = [meta("a"), turn(), count(total: 1000)]
        try write(lines, to: "codex/sessions/rollout-a.jsonl")
        scan(codex())
        try FileManager.default.removeItem(at: dir.appendingPathComponent("codex/sessions/rollout-a.jsonl"))
        try write(Zstd.compress(Data((lines.joined(separator: "\n") + "\n").utf8)), to: "codex/sessions/rollout-a.jsonl.zst")
        XCTAssertEqual(scan(codex()).first?.count, 1, "same session, now compressed")
        try write(Zstd.compress(Data([meta("c"), turn(), count(total: 1000)].joined(separator: "\n").utf8)), to: "codex/archived_sessions/rollout-c.jsonl.zst")
        XCTAssertEqual(scan(codex()).first?.count, 2)
    }

    func testDamagedCompressedSessionIsTriedAgain() throws {
        let good = Zstd.compress(Data([meta("a"), turn(), count(total: 1000)].joined(separator: "\n").utf8))
        try write(good.prefix(good.count / 2), to: "codex/sessions/rollout-a.jsonl.zst")
        XCTAssertEqual(scan(codex()).count, 0)
        XCTAssertTrue(store.fileStates().isEmpty)
    }

    func testUnreadableCompressedSessionIsTriedAgain() throws {
        try write(Zstd.compress(Data("hello".utf8)), to: "a.zst")
        // Reading a file opened for writing fails at once, like a disk error on the first read.
        let reader = try XCTUnwrap(ZstdReader(file: FileHandle(forWritingAtPath: dir.appendingPathComponent("a.zst").path)))
        XCTAssertNil(reader.next())
        XCTAssertTrue(reader.failed)
    }

    func testCodexPrefersPerRequestRecords() throws {
        func record(_ id: String) -> String {
            #"{"timestamp":"2026-12-01T12:00:09.000Z","type":"token_usage_record","payload":{"response_id":"\#(id)","usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,"output_tokens":50}}}"#
        }
        let lines = [meta("a"), turn(), record("resp_1"), count(total: 1000), record("resp_2"), count(total: 2000)]
        try write(lines, to: "codex/sessions/rollout-a.jsonl")
        XCTAssertEqual(try counts(XCTUnwrap(scan(codex()).first)), [600, 100, 200, 1200, 2])
    }

    func testCodexFastModeAndLimits() throws {
        let fast = #"{"timestamp":"2026-12-01T12:00:01Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}}"#
        try write([meta("a"), turn(), fast, count(total: 1000, week: 20), count(total: 2000, at: "2026-12-01T12:05:00Z", week: 22)], to: "codex/sessions/rollout-a.jsonl")
        XCTAssertEqual(scan(codex()).first?.speed, "fast")
        let limits = store.limits(now: now).sorted { $0.kind < $1.kind }
        XCTAssertEqual(limits.map(\.kind), ["five_hour", "seven_day"])
        XCTAssertEqual(limits.last?.usedPercent, 22)
        XCTAssertEqual(limits.last?.tool, .codex)
        XCTAssertTrue(store.limits(now: now.addingTimeInterval(30 * 86_400)).isEmpty, "long expired")
    }

    func testCodexUltrafastIsItsOwnSpeed() throws {
        let ultra = #"{"timestamp":"2026-12-01T12:00:01Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"ultrafast"}}}"#
        try write([meta("a"), turn("gpt-6.2-sol"), ultra, count(total: 1000)], to: "codex/sessions/rollout-a.jsonl")
        XCTAssertEqual(scan(codex()).first?.speed, "ultrafast")
    }

    func testCodexDropsALimitItStopsReporting() throws {
        let weekly = """
        {"timestamp":"2026-12-02T12:00:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":30,"window_minutes":10080,"resets_at":1796600000},"secondary":null}}}
        """
        try write([meta("a"), turn(), count(total: 1000)], to: "codex/sessions/rollout-a.jsonl")
        scan(codex())
        XCTAssertEqual(store.limits(now: now).count, 2)
        try write([meta("b"), weekly], to: "codex/sessions/rollout-b.jsonl")
        scan(codex())
        XCTAssertEqual(store.limits(now: now).map(\.kind), ["seven_day"])
    }

    // MARK: Gemini CLI

    private func gemini(_ id: String, output: Int = 10) -> String {
        #"{"id":"\#(id)","timestamp":"2026-12-01T12:00:00.000Z","type":"gemini","content":"hi","model":"gemini-3.8-flash","tokens":{"input":100,"output":\#(output),"cached":40,"thoughts":5,"tool":3,"total":118}}"#
    }

    func testGeminiBothFormats() throws {
        try write([#"{"sessionId":"s","startTime":"2026-12-01T12:00:00.000Z"}"#, #"{"id":"u","type":"user","content":"\"tokens\""}"#,
                   gemini("1", output: 2), gemini("1"), #"{"$set":{"messages":[\#(gemini("1"))]}}"#], to: "gemini/abc/chats/session-1.jsonl")
        try write([#"{"sessionId":"t","messages":[\#(gemini("1")),\#(gemini("2"))]}"#], to: "gemini/abc/chats/session-0.json")
        try write(["[]"], to: "gemini/abc/logs.json")
        let row = try XCTUnwrap(scan(GeminiSource(root: dir.appendingPathComponent("gemini"))).first)
        XCTAssertEqual(counts(row), [126, 30, 0, 80, 2])
    }

    // MARK: Copilot CLI

    func testCopilotCountsEachCallOnce() throws {
        let call = #"{"type":"session.usage_record","id":"e1","timestamp":"2026-12-01T12:00:00Z","data":{"usage":{"model":"claude-sonnet-4.5-1m","inputTokens":1000,"outputTokens":50,"cacheReadTokens":600,"cacheWriteTokens":100,"reasoningTokens":20,"accounting":{"sourceSessionId":"one","sequence":1}}}}"#
        let close = #"{"type":"session.shutdown","id":"e2","timestamp":"2026-12-01T12:01:00Z","data":{"modelMetrics":{"claude-sonnet-4.5":{"usage":{"inputTokens":1000,"outputTokens":50}}}}}"#
        try write([call, close], to: "copilot/one/events.jsonl")
        try write([call], to: "copilot/two/events.jsonl")
        let rows = scan(CopilotSource(root: dir.appendingPathComponent("copilot")))
        XCTAssertEqual(rows.map(counts), [[300, 50, 100, 600, 1]])
        XCTAssertEqual(rows.first?.model, "claude-sonnet-4.5")
    }

    func testCopilotOlderSessionsUseTheChangeInTotals() throws {
        func close(_ id: String, input: Int, output: Int) -> String {
            #"{"type":"session.shutdown","id":"\#(id)","timestamp":"2026-12-01T12:01:00Z","data":{"modelMetrics":{"gpt-5.4":{"usage":{"inputTokens":\#(input),"outputTokens":\#(output),"cacheReadTokens":0,"cacheWriteTokens":0}}}}}"#
        }
        try write([close("a", input: 100, output: 10), close("b", input: 250, output: 30)], to: "copilot/one/events.jsonl")
        XCTAssertEqual(scan(CopilotSource(root: dir.appendingPathComponent("copilot"))).map(counts), [[250, 30, 0, 0, 2]])

        // Resumed after an update: the old totals stay, and later ones repeat calls logged one by one.
        let call = #"{"type":"session.usage_record","id":"c","timestamp":"2026-12-02T12:00:00Z","data":{"usage":{"model":"gpt-5.4","inputTokens":5,"outputTokens":1}}}"#
        try write([close("a", input: 100, output: 10), close("b", input: 250, output: 30), call, close("d", input: 255, output: 31)], to: "copilot/one/events.jsonl")
        XCTAssertEqual(scan(CopilotSource(root: dir.appendingPathComponent("copilot"))).reduce(0) { $0 + $1.input }, 255)
    }

    func testCopilotTotalsArentPricedAsOneLongPrompt() throws {
        let usage = #""inputTokens":1600000,"outputTokens":20000,"cacheReadTokens":1500000,"cacheWriteTokens":0"#
        let prices = PriceTable.bundled(in: Bundle(for: Self.self))
        func cost(_ event: String) throws -> Double {
            try write([event], to: "copilot/one/events.jsonl")
            _ = Scanner(store: store).scan(sources: [CopilotSource(root: dir.appendingPathComponent("copilot"))])
            return store.aggregate(since: 0, promptSizes: prices.promptSizes).reduce(0) { $0 + (prices.cost($1) ?? 0) }
        }
        // GPT-5.4, per million: 100K input at $2.50, 1.5M cache reads at $0.25, 20K output at $15.
        let total = try cost(#"{"type":"session.shutdown","id":"a","timestamp":"2026-12-01T12:01:00Z","data":{"modelMetrics":{"gpt-5.4":{"usage":{\#(usage)}}}}}"#)
        XCTAssertEqual(total, 0.925, accuracy: 1e-9)
        // One call that really was that long pays the long rates: $5, $0.50 and $22.50.
        let both = try cost(#"{"type":"session.usage_record","id":"b","timestamp":"2026-12-01T12:02:00Z","data":{"usage":{"model":"gpt-5.4",\#(usage)}}}"#)
        XCTAssertEqual(both - total, 1.7, accuracy: 1e-9)
    }

    // MARK: OpenCode

    private func openCode(_ sql: String) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("opencode"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("opencode/opencode.db").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private let tokens = #""tokens":{"input":100,"output":10,"reasoning":5,"cache":{"read":40,"write":20}},"time":{"created":1796126400000}"#

    func testOpenCodeVersion1() throws {
        let source = OpenCodeSource(root: dir.appendingPathComponent("opencode"))
        try openCode("""
            CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            INSERT INTO message VALUES
              ('m1','s',1796126400000,0,'{"role":"assistant","modelID":"some-new-model","providerID":"x","cost":0.5,\(tokens)}'),
              ('m2','s',1796126400000,0,'{"role":"user"}'),
              ('m3','s',1796126400000,0,'{"role":"assistant","modelID":"opus","providerID":"claude-agent",\(tokens)}');
            """)
        let row = try XCTUnwrap(scan(source).first)
        XCTAssertEqual(counts(row), [100, 15, 20, 40, 1])
        XCTAssertEqual(row.recordedCost, 0.5)
        // A reply that was still streaming on the last pass fills in later.
        try openCode(#"INSERT INTO message VALUES ('m4','s',1796126300000,0,'{"role":"assistant","modelID":"some-new-model",\#(tokens)}')"#)
        XCTAssertEqual(scan(source).first?.count, 2)
    }

    func testOpenCodeVersion1SkipsForkCopies() throws {
        let data = #"{"role":"assistant","modelID":"gpt-5.4","cost":0.5,\#(tokens)}"#
        try openCode("""
            CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            INSERT INTO message VALUES ('msg_9','fork',1796126400000,0,'\(data)'), ('msg_1','s',1796126400000,0,'\(data)'),
              ('msg_2','s',1796126400500,0,'\(data.replacingOccurrences(of: "1796126400000", with: "1796126400500"))');
            """)
        XCTAssertEqual(scan(OpenCodeSource(root: dir.appendingPathComponent("opencode"))).first?.count, 2)
    }

    func testOpenCodeVersion2SkipsForkCopies() throws {
        func data(_ time: Int) -> String {
            #"{"model":{"id":"gpt-5.4","providerID":"openai"},\#(tokens)}"#.replacingOccurrences(of: "1796126400000", with: String(time))
        }
        try openCode("""
            CREATE TABLE session_v2(id TEXT, fork_session_id TEXT, fork_boundary TEXT);
            CREATE TABLE session_message(id TEXT, session_id TEXT, type TEXT, seq INTEGER, time_created INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES ('s',NULL,NULL), ('f','s','{"type":"before","messageID":"b"}');
            INSERT INTO session_message VALUES
              ('a','s','assistant',1,1796126400000,'\(data(1796126400000))'), ('b','s','assistant',4,1796126400100,'\(data(1796126400100))'),
              ('a2','f','assistant',1,1796126400200,'\(data(1796126400200))'), ('c','f','assistant',5,1796126400300,'\(data(1796126400300))'),
              ('u','s','user',2,1796126400000,'{}');
            """)
        XCTAssertEqual(scan(OpenCodeSource(root: dir.appendingPathComponent("opencode"))).first?.count, 3)
    }

    func testOpenCodeForkIsntCountedAgainOnceItsParentIsDeleted() throws {
        let source = OpenCodeSource(root: dir.appendingPathComponent("opencode"))
        let reply = #"{"role":"assistant","modelID":"gpt-5.4","cost":0.5,\#(tokens)}"#
        try openCode("""
            CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            INSERT INTO message VALUES ('msg_1','s',1796126400000,0,'\(reply)');
            CREATE TABLE session_v2(id TEXT, fork_session_id TEXT, fork_boundary TEXT);
            CREATE TABLE session_message(id TEXT, session_id TEXT, type TEXT, seq INTEGER, time_created INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES ('t',NULL,NULL);
            INSERT INTO session_message VALUES ('msg_2','t','assistant',1,1796126500000,'\(reply.replacingOccurrences(of: "1796126400000", with: "1796126500000"))');
            """)
        XCTAssertEqual(scan(source).first?.count, 2)
        // Both sessions are forked and deleted between two passes, and one fork goes on.
        try openCode("""
            UPDATE message SET id = 'msg_8', session_id = 'fork';
            UPDATE session_v2 SET id = 'fork2', fork_session_id = 't', fork_boundary = '{"type":"through","messageID":"msg_2"}';
            UPDATE session_message SET id = 'msg_9_1', session_id = 'fork2';
            INSERT INTO message VALUES ('msg_a','fork',1796126600000,0,'\(reply.replacingOccurrences(of: "1796126400000", with: "1796126600000"))');
            """)
        XCTAssertEqual(scan(source).first?.count, 3)
    }

    func testLockedOpenCodeDatabaseIsTriedAgain() throws {
        let source = OpenCodeSource(root: dir.appendingPathComponent("opencode"))
        try openCode(#"CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT); INSERT INTO message VALUES ('m1','s',1796126400000,0,'{"role":"assistant","modelID":"gpt-5.4",\#(tokens)}')"#)
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("opencode/opencode.db").path, &other), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(other, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(scan(source).count, 0)
        XCTAssertTrue(store.fileStates().isEmpty, "not marked as read")
        sqlite3_close(other)
        XCTAssertEqual(scan(source).first?.count, 1)
    }

    // MARK: History

    func testHistoryFromVersion1IsKeptAsClaude() throws {
        let path = dir.appendingPathComponent("old.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE usage(key TEXT PRIMARY KEY, ts INTEGER NOT NULL, account TEXT NOT NULL, model TEXT NOT NULL,
                speed TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL, cc5m INTEGER NOT NULL,
                cc1h INTEGER NOT NULL, cache_read INTEGER NOT NULL, session TEXT, project TEXT);
            INSERT INTO usage VALUES ('k',1796126400,'main','claude-opus-5-6','standard',1,2,3,4,5,'','');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        for _ in 0..<2 {  // Opening it again changes nothing.
            let rows = try Store(path: path).aggregate(since: 0, promptSizes: [])
            XCTAssertEqual(rows.map(\.tool), [.claude])
            XCTAssertEqual(rows.first?.output, 2)
        }
    }
}
