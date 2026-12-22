import XCTest

final class PricingTests: XCTestCase {
    private let base = PriceTable.bundled(in: Bundle(for: PricingTests.self))

    private func row(_ model: String, speed: String = "standard", over: Int = 0, day: String = "2026-12-01") -> AggRow {
        AggRow(day: day, model: model, speed: speed, promptOver: over, input: 1_000_000, output: 1_000_000,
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
        XCTAssertEqual(try XCTUnwrap(base.cost(row("claude-haiku-5-5", over: 100_000))), 4.675, accuracy: 1e-9)
        XCTAssertEqual(base.cost(row("claude-opus-5-6", over: 100_000)), base.cost(row("claude-opus-5-6")))
    }

    func testDatedModelIDsUseTheBasePrice() {
        XCTAssertEqual(base.cost(row("claude-haiku-4-5-20251001")), base.cost(row("claude-haiku-4-5")))
        XCTAssertNil(base.cost(row("claude-unheard-of-9")))
    }

    func testOtherSpellingsUseTheSamePrice() {
        XCTAssertEqual(base.cost(row("anthropic/claude-haiku-4.5")), base.cost(row("claude-haiku-4-5")))
        XCTAssertEqual(base.cost(row("gpt-5.4-2026-03-05")), base.cost(row("gpt-5.4")))
        XCTAssertEqual(ModelID.plain("anthropic/claude-sonnet-4.5"), ModelID.plain("claude-sonnet-4-5-20250929"))
    }

    func testEachModelHasItsOwnLongPromptSize() throws {
        XCTAssertEqual(base.promptSizes.sorted(), [100_000, 200_000, 272_000])
        // GPT-5.6 Sol: input 5 + output 30 + 5m write 6.25 + 1h write 10 + cache read 0.50
        XCTAssertEqual(try XCTUnwrap(base.cost(row("gpt-5.6-sol", over: 200_000))), 51.75, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.cost(row("gpt-5.6-sol", over: 272_000))), 88.5, accuracy: 1e-9)
    }

    func testAnnouncedPriceChangeStartsOnItsDay() throws {
        let before = try XCTUnwrap(base.cost(row("gemini-3.8-flash", day: "2026-12-31")))
        XCTAssertEqual(try XCTUnwrap(base.cost(row("gemini-3.8-flash", day: "2027-01-01"))), before * 2, accuracy: 1e-9)
    }

    func testUltrafastHasItsOwnRate() throws {
        let standard = try XCTUnwrap(base.cost(row("gpt-6.2-sol")))
        XCTAssertEqual(try XCTUnwrap(base.cost(row("gpt-6.2-sol", speed: "ultrafast", day: "2027-02-28"))), standard * 3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.cost(row("gpt-6.2-sol", speed: "ultrafast", day: "2027-03-01"))), standard * 6, accuracy: 1e-9)
        // Without a rate of its own, it costs what fast mode does.
        XCTAssertEqual(base.cost(row("gpt-5.4", speed: "ultrafast")), base.cost(row("gpt-5.4", speed: "fast")))
    }

    func testRecordedCostIsUsedOnlyWithoutAPrice() {
        var unknown = row("some-new-model"), known = row("claude-opus-5-6")
        unknown.recordedCost = 1.25
        known.recordedCost = 1.25
        XCTAssertEqual(base.cost(unknown), 1.25)
        XCTAssertEqual(base.cost(known), base.cost(row("claude-opus-5-6")))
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
