import XCTest
@testable import Threadmark

final class UsageTierTests: XCTestCase {
    private let json = Data("""
        {
          "base": {
            "input_cost_per_token": 0.000002,
            "cache_read_input_token_cost": 0.0000005,
            "output_cost_per_token": 0.000004,
            "input_cost_per_token_above_200k_tokens": 0.000006,
            "cache_read_input_token_cost_above_200k_tokens": 0,
            "output_cost_per_token_above_200k_tokens": 0.000010,
            "input_cost_per_token_above_100k_tokens": 0.000003,
            "input_cost_per_token_above_1k_tokens_priority": 0.000100,
            "input_cost_per_token_above_300k_tokens": true
          }
        }
        """.utf8)

    func testPublishedCodexRateAndInclusiveThreshold() throws {
        let rate = try XCTUnwrap(PriceCatalog.bundled.match("cpa/openai/gpt-6.3-astra-high")?.rate)
        XCTAssertEqual(rate.tiers?.map(\.above), [272_000])
        let boundary = TokenCounts(input: 1_000, read: 270_000, write: 1_000, output: 20_000)
        XCTAssertNil(rate.tier(for: boundary))
        XCTAssertNotNil(rate.tier(for: TokenCounts(read: 272_000, write: 1)))
        let request = TokenCounts(input: 2_594, read: 269_625, output: 224)
        XCTAssertEqual(rate.estimate(request), 0.270644, accuracy: 1e-9)
        XCTAssertEqual(rate.flatCost(request), 0.137562, accuracy: 1e-9)
    }

    func testMultipleThresholdsAndCacheFallback() throws {
        let book = try PriceCatalog.parse(json, source: .imported)
        let rate = try XCTUnwrap(book.rates["base"])
        XCTAssertEqual(rate.tiers?.map(\.above), [100_000, 200_000])
        XCTAssertEqual(rate.tier(for: TokenCounts(read: 200_000))?.rate.read, 0.5)
        let tier = try XCTUnwrap(rate.tier(for: TokenCounts(input: 200_001))?.rate)
        XCTAssertEqual(tier, ModelRate(input: 6, read: 0, write: 6, output: 10))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try book.write(to: file)
        XCTAssertEqual(try PriceCatalog.load(file).rates, book.rates)
        XCTAssertEqual(try JSONDecoder().decode(ModelRate.self, from: JSONEncoder().encode(rate)), rate)
    }

    func testUpgradeOnlyMatchingLegacyGitHubPrices() throws {
        let current = try PriceCatalog.parse(json, source: .bundled)
        var flat = try XCTUnwrap(current.rates["base"])
        flat.tiers = nil
        let old = PriceCatalog(source: .github, updatedAt: Date(), rates: ["base": flat])
        let upgraded = old.upgradingLegacyTiers(from: current)
        XCTAssertEqual(upgraded.rates, current.rates)
        let imported = PriceCatalog(source: .imported, updatedAt: Date(), rates: old.rates)
        XCTAssertEqual(imported.upgradingLegacyTiers(from: current).rates, old.rates)
        var newer = old
        newer.tierSchema = 1
        XCTAssertEqual(newer.upgradingLegacyTiers(from: current).rates, old.rates)
        flat.output = 44
        let changed = PriceCatalog(source: .github, updatedAt: Date(), rates: ["base": flat])
        XCTAssertEqual(changed.upgradingLegacyTiers(from: current).rates, changed.rates)
    }

    func testRequestLevelPricingAcrossGroupsAndTime() throws {
        let now = Date()
        let book = try PriceCatalog.parse(json, source: .imported)
        let model = "subapi/alias"
        let rows = [
            UsageSample(date: now, model: model, tokens: TokenCounts(input: 75_000)),
            UsageSample(date: now, model: model, tokens: TokenCounts(input: 75_000)),
            UsageSample(date: now, model: model, tokens: TokenCounts(input: 10_000, read: 210_000)),
            UsageSample(date: now, model: model, tokens: TokenCounts(input: 250_000), reportedUSD: 0.25),
            UsageSample(date: now, model: "unknown", tokens: TokenCounts(write: 30_000))
        ]
        let record = try JSONDecoder().decode(SessionRecord.self, from: Data(#"{"id":"one","provider":"codex"}"#.utf8))
        let snapshot = UsageSnapshot(
            records: [record], samples: ["one": rows], overrides: [:],
            mappings: [model: "base"], catalog: book,
            billing: BillingSettings(multipliers: ["subapi": 2]), now: now
        )
        let report = try XCTUnwrap(snapshot.report(for: "one"))
        let group = try XCTUnwrap(report.groups[model])
        XCTAssertEqual(group.requests, 4)
        XCTAssertEqual(group.estimated, 0.72, accuracy: 1e-9)
        XCTAssertEqual(group.recorded, 0.25)
        XCTAssertEqual(group.tieredRequests, 1)
        XCTAssertEqual(group.tierAdjustment, -0.13, accuracy: 1e-9)
        let summaries = [
            report.total,
            try XCTUnwrap(snapshot.daily[snapshot.today]),
            try XCTUnwrap(report.timeline.values.first)
        ]
        for totals in summaries {
            XCTAssertEqual(totals.requests, 5)
            XCTAssertEqual(totals.tokens.hitRateLabel, "32.31%")
            XCTAssertEqual(totals.unpriced, 30_000)
            XCTAssertEqual(totals.cost, 0.97, accuracy: 1e-9)
        }
        let filtered = UsageReport(
            points: snapshot.points, filter: UsageFilter(provider: .codex, model: "unknown", period: .today),
            prices: snapshot.prices, now: now
        )
        XCTAssertEqual(filtered.total.requests, 1)
        XCTAssertEqual(filtered.total.tokens.hitRateLabel, "0.00%")
        XCTAssertEqual(TokenCounts(output: 2).hitRateLabel, "—")
    }

    func testAggregateIsNotOneHugeRequest() throws {
        let book = try PriceCatalog.parse(json, source: .imported)
        let item = UsageSample(date: nil, model: "base", tokens: TokenCounts(input: 300_000), isAggregate: true)
        let point = UsagePoint(sessionID: "one", provider: .grok, project: "demo", sample: item)
        let report = UsageReport(points: [point], filter: UsageFilter(period: .all), overrides: [:], catalog: book)
        XCTAssertEqual(report.total.requestLabel, "—")
        XCTAssertEqual(report.total.tieredRequests, 0)
        XCTAssertEqual(report.total.cost, 0.6, accuracy: 1e-9)
    }

    func testMagpieSeparatesAuxiliaryCallsAndExcludesRetries() throws {
        let data = Data("""
            time,agent,kind,status,model,rejected,handed_on,input_tokens,cache_read_tokens,cache_write_tokens,output_tokens,cost_usd,notes
            2026-12-23T10:00:00+08:00,codex,,200,base,false,false,10,90,0,8,0.11,"a,b"
            2026-12-23T10:00:00+08:00,codex,,502,base,false,true,10,90,0,8,0.11,
            2026-12-23T10:00:00+08:00,codex,,499,base,false,false,0,0,0,0,,
            2026-12-23T10:00:00+08:00,codex,composer_predictions,200,base,false,false,1,8,1,2,0.01,
            2026-12-23T10:00:00+08:00,codex,,400,base,true,false,10,90,0,8,0.11,
            2026-12-23T10:00:00+08:00,claude,,200,base,false,false,10,90,0,8,0.11,
            2026-12-24T00:00:00+08:00,codex,,200,base,false,false,10,90,0,8,0.11,
            """.utf8)
        let end = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T00:00:00+08:00"))
        let report = try MagpieUsage.parse(data, range: end.addingTimeInterval(-86_400)..<end)
        XCTAssertEqual(report.total.requests, 3)
        XCTAssertEqual(report.total.cost, 0.12, accuracy: 1e-9)
        XCTAssertEqual(report.cancelled, 1)
        XCTAssertEqual(report.retries, 1)
        XCTAssertEqual(report.groups["输入预测"]?.requests, 1)
        XCTAssertEqual(report.total.tokens.hitRateLabel, "89.09%")
        XCTAssertThrowsError(try MagpieUsage.parse(Data("agent,name\ncodex,abc".utf8), range: nil))
    }
}
