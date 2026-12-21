import XCTest

final class PricingTests: XCTestCase {
    private let base = PriceTable.bundled(in: Bundle(for: PricingTests.self))

    private func row(_ model: String, speed: String = "standard", long: Bool = false) -> AggRow {
        AggRow(day: "2026-12-01", model: model, speed: speed, long: long, input: 1_000_000, output: 1_000_000,
               cc5m: 1_000_000, cc1h: 1_000_000, cacheRead: 1_000_000, count: 1)
    }

    private func overrides(_ json: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tally-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testBundledPricesLoad() {
        XCTAssertGreaterThan(base.models.count, 20)
    }

    func testCostAddsEveryTokenType() throws {
        // Opus 5.6: input 4 + output 20 + 5m write 5 + 1h write 8 + cache read 0.20
        XCTAssertEqual(try XCTUnwrap(base.cost(row("claude-opus-5-6"))), 37.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.cost(row("claude-opus-5-6", speed: "fast"))), 74.4, accuracy: 1e-9)
    }

    func testLongPromptRatesApplyOnlyWhereAModelHasThem() throws {
        XCTAssertEqual(try XCTUnwrap(base.cost(row("claude-haiku-5-5"))), 0.935, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.cost(row("claude-haiku-5-5", long: true))), 4.675, accuracy: 1e-9)
        XCTAssertEqual(base.cost(row("claude-opus-5-6", long: true)), base.cost(row("claude-opus-5-6")))
    }

    func testDatedModelIDsUseTheBasePrice() {
        XCTAssertEqual(base.cost(row("claude-haiku-4-5-20251001")), base.cost(row("claude-haiku-4-5")))
        XCTAssertNil(base.cost(row("claude-unheard-of-9")))
    }

    func testOverridesReplaceOneModelAndKeepTheRest() throws {
        let url = try overrides(#"{"models":{"claude-opus-5-6":{"input":1,"output":1,"cacheRead":1}}}"#)
        let (table, broken) = PriceTable.load(base: base, overrides: url)
        XCTAssertFalse(broken)
        XCTAssertEqual(table.models["claude-opus-5-6"]?.input, 1)
        XCTAssertEqual(table.models["claude-sonnet-5-6"]?.input, 2)
        XCTAssertEqual(table.models.count, base.models.count)
    }

    func testBrokenOverridesFallBackAndSaySo() throws {
        let (table, broken) = PriceTable.load(base: base, overrides: try overrides("{ oops"))
        XCTAssertTrue(broken)
        XCTAssertEqual(table.models.count, base.models.count)
    }

    func testTemplateIsValid() throws {
        let (table, broken) = PriceTable.load(base: base, overrides: try overrides(PriceTable.overridesTemplate))
        XCTAssertFalse(broken)
        XCTAssertEqual(table.models.count, base.models.count)
    }
}
