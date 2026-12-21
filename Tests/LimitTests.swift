import XCTest

final class LimitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func payload(_ limits: String) -> Data {
        Data(#"{"model":{"id":"claude-opus-5-6","display_name":"Opus 5.6"},"rate_limits":\#(limits)}"#.utf8)
    }

    private func file() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tally-\(UUID().uuidString)/rate-limits.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return url
    }

    func testStatusLinePayloadIsSaved() throws {
        let url = file()
        try RateLimitFile.record(payload: payload(#"{"seven_day":{"used_percentage":62.4,"resets_at":1800100000}}"#), to: url, now: now)
        let week = try XCTUnwrap(RateLimitFile.windows(in: url).first)
        XCTAssertEqual(week.kind, "seven_day")
        XCTAssertEqual(week.usedPercent, 62.4)
        XCTAssertEqual(week.capturedAt, now)
        XCTAssertEqual(week.windowSeconds, 604_800)
    }

    func testMissingWindowsKeepTheirLastReading() throws {
        let url = file()
        try RateLimitFile.record(payload: payload(#"{"seven_day":{"used_percentage":62,"resets_at":1800100000}}"#), to: url, now: now)
        try RateLimitFile.record(payload: payload(#"{"five_hour":{"used_percentage":12,"resets_at":1800010000}}"#), to: url, now: now)
        try RateLimitFile.record(payload: payload("null"), to: url, now: now)
        try RateLimitFile.record(payload: Data("not json".utf8), to: url, now: now)
        XCTAssertEqual(Set(RateLimitFile.windows(in: url).map(\.kind)), ["seven_day", "five_hour"])
    }

    func testIdleSessionsCantLowerTheReading() throws {
        let url = file()
        func used(_ percent: Int, resets: Int, after seconds: Double) throws -> Double? {
            try RateLimitFile.record(payload: payload(#"{"seven_day":{"used_percentage":\#(percent),"resets_at":\#(resets)}}"#),
                                     to: url, now: now.addingTimeInterval(seconds))
            return RateLimitFile.windows(in: url).first?.usedPercent
        }
        XCTAssertEqual(try used(62, resets: 1_800_200_000, after: 0), 62)
        XCTAssertEqual(try used(30, resets: 1_800_200_000, after: 60), 62, "same window, older figure")
        XCTAssertEqual(try used(90, resets: 1_799_999_000, after: 120), 62, "a window that already ended")
        XCTAssertEqual(try used(64, resets: 1_800_200_000, after: 180), 64)
        XCTAssertEqual(try used(5, resets: 1_800_200_000, after: 90_000), 5, "limit reset early")
        XCTAssertEqual(try used(1, resets: 1_800_800_000, after: 90_060), 1, "next window")
    }

    func testStatusLineCommandForms() {
        XCTAssertEqual(Statusline.arguments(for: ["/bin/ls"]), ["/usr/bin/env", "/bin/ls"])
        XCTAssertEqual(Statusline.arguments(for: ["jq", "-r", ".model"]), ["/usr/bin/env", "jq", "-r", ".model"])
        XCTAssertEqual(Statusline.arguments(for: ["input=$(cat); echo hi"]), ["/bin/sh", "-c", "input=$(cat); echo hi"])
        XCTAssertNil(Statusline.arguments(for: []))
        XCTAssertNil(Statusline.arguments(for: [""]))
        XCTAssertNil(Statusline.arguments(for: ["A=1", "B=2"]))
    }

    func testNoLimitsWritesNothing() throws {
        let url = file()
        try RateLimitFile.record(payload: Data(#"{"model":{}}"#.utf8), to: url, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDefaultStatusLine() {
        let both = payload(#"{"five_hour":{"used_percentage":12,"resets_at":1800010000},"seven_day":{"used_percentage":62,"resets_at":1800100000}}"#)
        XCTAssertEqual(Statusline.line(for: both), "Opus 5.6 · week 62% · 5h 12%")
        XCTAssertEqual(Statusline.line(for: Data()), "")
    }

    func testT3LogLine() throws {
        let line: [String: Any] = ["event": ["payload": [
            "type": "rate_limit_event", "written_at": "2027-01-15T08:00:00Z",
            "rate_limit_info": ["rateLimitType": "seven_day", "resetsAt": 1_800_100_000,
                                "unifiedWindows": ["seven_day": ["utilization": 0.5], "seven_day_overage": ["utilization": 1]]],
        ]]]
        let windows = LimitsReader.windows(fromLogLine: line)
        XCTAssertEqual(windows.map(\.kind), ["seven_day"])
        XCTAssertEqual(windows.first?.usedPercent, 50)
    }

    func testPace() {
        func week(_ used: Double, daysLeft: Double) -> LimitWindow {
            LimitWindow(kind: "seven_day", usedPercent: used, resetsAt: now.addingTimeInterval(daysLeft * 86_400),
                        windowSeconds: 604_800, capturedAt: now)
        }
        XCTAssertEqual(week(40, daysLeft: 3.5).pace(at: now), .onPace)
        // 70% used halfway through: runs dry after 5 of 7 days, so 1.5 days from now.
        guard case .runsOut(let date) = week(70, daysLeft: 3.5).pace(at: now) else { return XCTFail("should run out") }
        XCTAssertEqual(date.timeIntervalSince(now), 1.5 * 86_400, accuracy: 1)
        XCTAssertEqual(week(100, daysLeft: 1).pace(at: now), .limitReached)
        XCTAssertEqual(week(80, daysLeft: 0).pace(at: now), .reset)
        XCTAssertEqual(week(80, daysLeft: 0).used(at: now), 0)
    }
}
