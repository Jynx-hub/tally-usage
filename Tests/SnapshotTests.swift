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
        XCTAssertEqual(Fmt.modelName("claude-haiku-4-5-20251001"), "Haiku 4.5")
    }

    func testChartPicksTheDayUnderThePointer() {
        let days = Snapshot.sample.days
        let bars = DayBars(days: days, palette: .light)
        XCTAssertEqual(bars.day(at: 0, width: 348), days.first?.day)
        XCTAssertEqual(bars.day(at: 348, width: 348), days.last?.day)
        XCTAssertNil(DayBars(days: [], palette: .light).day(at: 10, width: 348))
    }
}
