import XCTest

final class ScannerTests: XCTestCase {
    private var dir: URL!
    private var store: Store!
    private var projects: URL { dir.appendingPathComponent("projects") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tally-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        store = try Store(path: dir.appendingPathComponent("usage.sqlite"))
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: dir)
    }

    private func reply(id: String = "msg_1", request: String = "req_1", model: String = "claude-opus-5-6",
                       at time: String = "2026-12-01T12:00:00.000Z", output: Int = 50) -> String {
        """
        {"type":"assistant","timestamp":"\(time)","requestId":"\(request)","sessionId":"s","cwd":"/tmp/demo","message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":10,"output_tokens":\(output),"cache_read_input_tokens":1000,"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":200}}}}
        """
    }

    private func write(_ text: String, to name: String = "a.jsonl") throws {
        try Data(text.utf8).write(to: projects.appendingPathComponent(name))
    }

    private func append(_ text: String, to name: String = "a.jsonl") throws {
        let fh = try FileHandle(forWritingTo: projects.appendingPathComponent(name))
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(text.utf8))
        try fh.close()
    }

    @discardableResult
    private func scan() -> ScanStats {
        Scanner(store: store).scan(sources: [ClaudeSource(roots: [("main", projects)])])
    }

    private func total() -> AggRow? { store.aggregate(since: 0, promptSizes: []).first }

    func testReadsTokensAndSplitsCacheWrites() throws {
        try write("{\"type\":\"user\"}\n" + reply() + "\n")
        scan()
        let row = try XCTUnwrap(total())
        XCTAssertEqual([row.input, row.output, row.cc5m, row.cc1h, row.cacheRead, row.count], [10, 50, 100, 200, 1000, 1])
    }

    func testAddsUpServerSideSteps() throws {
        let step = #"{"input_tokens":1,"output_tokens":2,"cache_read_input_tokens":3,"cache_creation_input_tokens":4}"#
        try write(#"{"type":"assistant","timestamp":"2026-12-01T12:00:00Z","requestId":"r","message":{"id":"m","model":"claude-opus-5-6","usage":{"input_tokens":1,"output_tokens":2,"iterations":[\#(step),\#(step),\#(step)]}}}"# + "\n")
        scan()
        let row = try XCTUnwrap(total())
        XCTAssertEqual([row.input, row.output, row.cacheRead, row.cc5m, row.cc1h], [3, 6, 9, 12, 0])
    }

    func testRepeatedReplyCountsOnceAtItsLargest() throws {
        try write([reply(output: 5), reply(output: 50), reply(output: 20)].joined(separator: "\n") + "\n")
        try write(reply(output: 50) + "\n", to: "resumed.jsonl")
        scan()
        XCTAssertEqual(store.rowCount(), 1)
        XCTAssertEqual(total()?.output, 50)
    }

    func testReadsOnlyWhatWasAppended() throws {
        try write(reply() + "\n")
        scan()
        let more = reply(id: "msg_2", request: "req_2") + "\n"
        try append(more)
        XCTAssertEqual(scan().bytesRead, Int64(more.utf8.count))
        XCTAssertEqual(store.rowCount(), 2)
        XCTAssertEqual(scan().filesRead, 0)
    }

    func testHalfWrittenLineIsPickedUpOnceComplete() throws {
        let line = reply()
        try write(String(line.prefix(120)))
        scan()
        XCTAssertEqual(store.rowCount(), 0)
        try append(String(line.dropFirst(120)) + "\n")
        scan()
        XCTAssertEqual(store.rowCount(), 1)
    }

    func testUnreadableTranscriptIsTriedAgain() throws {
        let path = projects.appendingPathComponent("a.jsonl").path
        try write(reply() + "\n")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        scan()
        XCTAssertEqual(store.rowCount(), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        scan()
        XCTAssertEqual(store.rowCount(), 1)
    }

    func testHistorySurvivesDeletedTranscripts() throws {
        try write(reply() + "\n")
        scan()
        try FileManager.default.removeItem(at: projects.appendingPathComponent("a.jsonl"))
        scan()
        XCTAssertEqual(store.rowCount(), 1)
    }

    func testSkipsSyntheticReplies() throws {
        try write(reply(model: "<synthetic>") + "\n")
        scan()
        XCTAssertEqual(store.rowCount(), 0)
        XCTAssertNil(store.earliestDay())
    }

    func testTimestamps() {
        XCTAssertEqual(Timestamp.seconds("1970-01-02T00:00:00.000Z"), 86_400)
        XCTAssertEqual(Timestamp.seconds("1970-01-02T00:00:00+02:00"), 86_400 - 7_200)
        XCTAssertNil(Timestamp.seconds("yesterday"))
        XCTAssertNil(Timestamp.seconds(nil))
    }
}
