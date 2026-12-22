import XCTest

final class SnapshotTests: XCTestCase {
    func testYesterdaysSpendNeverShowsAsToday() {
        let s = Snapshot.sample
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let rolled = s.rolled(to: tomorrow)
        XCTAssertEqual(rolled.today.cost, 0)
        XCTAssertEqual(rolled.today.day, Fmt.dayKey(tomorrow))
        XCTAssertEqual(rolled.days.count, 30)
        XCTAssertEqual(rolled.days[28], s.today)
        XCTAssertEqual(s.rolled(to: Date()), s)
    }

    func testSnapshotRoundTrips() throws {
        let data = try SnapshotStore.encoder.encode(Snapshot.sample)
        XCTAssertEqual(try SnapshotStore.decoder.decode(Snapshot.self, from: data).days, Snapshot.sample.days)
    }

    func testFormatting() {
        XCTAssertEqual(Fmt.tokens(999), "999")
        XCTAssertEqual(Fmt.tokens(999_600), "1.0M")
        XCTAssertEqual(Fmt.money(1_234.5), "$1,235")
        XCTAssertEqual([0, 1, 2].map(Fmt.requests), ["0 requests", "1 request", "2 requests"])
        XCTAssertEqual(Fmt.modelName("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(Fmt.modelName("anthropic/claude-sonnet-4.5"), "Sonnet 4.5")
        XCTAssertEqual(Fmt.modelName("gpt-5.1-codex-max"), "GPT-5.1 Codex Max")
        XCTAssertEqual(Fmt.modelName("gemini-3.1-pro-preview"), "Gemini 3.1 Pro")
    }

    func testSnapshotSavedByVersion1StillLoads() throws {
        let sample = Snapshot.sample([.claude])
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: SnapshotStore.encoder.encode(sample)) as? [String: Any])
        old["tabs"] = nil
        old["tools"] = nil
        old["limits"] = (old["limits"] as? [[String: Any]])?.map { $0.filter { $0.key != "tool" } }
        let loaded = try SnapshotStore.decoder.decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(loaded.days, sample.days)
        XCTAssertEqual(loaded.limits.map(\.tool), [.claude, .claude])
        XCTAssertEqual(loaded.tools, [.claude])
    }

    /// Apple's SVG reader skips path data it can't parse, so a bad file draws a speck instead of failing.
    func testEveryToolHasALogoThatDraws() throws {
        for tool in Tool.allCases {
            let logo = try XCTUnwrap(Bundle(for: Self.self).image(forResource: tool.logo), "\(tool.logo) is missing from Logos.xcassets")
            let side = 56
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            logo.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            let inked = (0..<side * side).filter { (bitmap.colorAt(x: $0 % side, y: $0 / side)?.alphaComponent ?? 0) > 0.5 }
            let columns = inked.map { $0 % side }, rows = inked.map { $0 / side }
            let height = (rows.max() ?? 0) - (rows.min() ?? 0), width = (columns.max() ?? 0) - (columns.min() ?? 0)
            XCTAssertGreaterThan(height, side * 7 / 10, "\(tool.logo) is cut short")
            XCTAssertGreaterThan(width, side / 2, "\(tool.logo) is too narrow")
            XCTAssertGreaterThan(inked.count, side * side / 6, "\(tool.logo) is mostly empty")
        }
    }

    func testOneToolHasNoTabs() {
        let s = Snapshot.sample([.claude])
        XCTAssertTrue(s.tabs.isEmpty)
        XCTAssertEqual(s.listedLimits, s.limits)
        XCTAssertEqual(s.view(.codex), s)
        XCTAssertEqual(MenuBarBadge(snapshot: s, now: Date()).spoken, "Weekly 62%")
    }

    func testTabsAddUpAndMenuBarFollows() {
        let s = Snapshot.sample([.claude, .codex, .gemini])
        XCTAssertEqual(s.tabs.reduce(0) { $0 + $1.snapshot.last30 }, s.last30, accuracy: 0.001)
        XCTAssertEqual(s.listedLimits.map { $0.label(named: true) }, ["Claude · Week", "Codex · Week"])
        func menuBar(_ tab: Tool?) -> String { MenuBarBadge(snapshot: s, tab: tab, now: Date()).spoken }
        XCTAssertEqual(menuBar(nil), "Claude 62%", "the limit closest to running out")
        XCTAssertEqual(menuBar(.codex), "Codex 24%")
        XCTAssertEqual(menuBar(.gemini), "Gemini $4.12")
        XCTAssertEqual(menuBar(.copilot), "Claude 62%", "a tool that's no longer in use")
    }

    func testTabsRollOverAtMidnightToo() {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        XCTAssertEqual(Snapshot.sample.rolled(to: tomorrow).view(.codex).today.cost, 0)
    }

    func testChartPicksTheDayUnderThePointer() {
        let days = Snapshot.sample.days
        let bars = DayBars(days: days, palette: .light)
        XCTAssertEqual(bars.day(at: 0, width: 348), days.first?.day)
        XCTAssertEqual(bars.day(at: 348, width: 348), days.last?.day)
        XCTAssertNil(DayBars(days: [], palette: .light).day(at: 10, width: 348))
    }
}
