import XCTest
@testable import Threadmark

final class OverviewTests: XCTestCase {
    private let rate = ModelRate(input: 2, read: 0.25, write: 3, output: 8)
    private let now = Date(timeIntervalSince1970: 1_741_600_800)

    private func record(_ id: String) throws -> SessionRecord {
        try JSONDecoder().decode(SessionRecord.self, from: Data("{\"id\":\"\(id)\"}".utf8))
    }

    private func sample(_ model: String, reported: Double? = nil) -> UsageSample {
        UsageSample(
            date: now, model: model,
            tokens: TokenCounts(input: 1_000_000, read: 1_000_000, write: 1_000_000, output: 1_000_000),
            reportedUSD: reported
        )
    }

    func testOuterChannelOnlyAndRecordedCostsAreUnchanged() throws {
        let billing = BillingSettings(currency: .cny, yuanPerDollar: 7, multipliers: ["cpa": 0.5, "openai": 3])
        let book = PriceCatalog(source: .imported, updatedAt: now, rates: ["openai/gpt-demo": rate])
        let name = "CPA/openai/gpt-demo-high"
        let snapshot = UsageSnapshot(
            records: [try record("a"), try record("b")],
            samples: [
                "a": [sample(name), sample(name, reported: 1.5), sample("cpa/missing")],
                "b": [sample("openai/gpt-demo", reported: 0)],
                "removed": [sample(name)]
            ],
            overrides: [:], mappings: [:], catalog: book, billing: billing, now: now
        )
        let row = try XCTUnwrap(snapshot.daily[snapshot.today])
        XCTAssertEqual(row.sessions, ["a", "b"])
        XCTAssertEqual(row.tokens.total, 16_000_000)
        XCTAssertEqual(row.estimated, 6.625)
        XCTAssertEqual(row.recorded, 1.5)
        XCTAssertEqual(row.unpriced, 4_000_000)
        XCTAssertEqual(row.pricedSamples, 3)
        XCTAssertEqual(billing.money(1.5), "¥10.50")
        XCTAssertNil(snapshot.report(for: "removed"))
        let detail = try XCTUnwrap(snapshot.report(for: "a"))
        XCTAssertEqual(detail.groups["CPA/openai/gpt-demo"]?.cost, row.cost)
        XCTAssertEqual(detail.total.sessions, ["a"])
        XCTAssertEqual(detail.total.tokens.total, 12_000_000)
        let report = UsageReport(
            points: snapshot.points,
            filter: UsageFilter(period: .custom, start: now, end: now),
            prices: snapshot.prices, now: now
        )
        XCTAssertEqual(report.total.cost, row.cost)
        XCTAssertEqual(report.total.unpriced, row.unpriced)
        XCTAssertEqual(report.total.tokens, row.tokens)
        XCTAssertEqual(report.granularity, .hour)
    }

    func testMultiplierUsesSourceChannelForMappedAndCustomRates() throws {
        let book = PriceCatalog(source: .imported, updatedAt: now, rates: ["upstream/demo": rate])
        let snapshot = UsageSnapshot(
            records: [try record("a")],
            samples: ["a": [sample("subapi/alias"), sample("cpa/manual"), sample("manual"), sample("cpa/missing")]],
            overrides: ["cpa/manual": rate, "manual": rate],
            mappings: ["subapi/alias": "upstream/demo"], catalog: book,
            billing: BillingSettings(multipliers: ["subapi": 2, "upstream": 7, "cpa": 0])
        )
        let detail = try XCTUnwrap(snapshot.report(for: "a"))
        XCTAssertEqual(detail.groups["subapi/alias"]?.cost, 26.5)
        XCTAssertEqual(detail.groups["cpa/manual"]?.cost, 0)
        XCTAssertEqual(detail.groups["manual"]?.cost, 13.25)
        XCTAssertEqual(detail.total.pricedSamples, 3)
        XCTAssertEqual(detail.total.unpriced, 4_000_000)
    }

    func testBillingValidationAndPersistence() throws {
        for text in ["nan", "inf", "0", "-2", "1e30", ""] {
            XCTAssertNil(BillingSettings.parseRate(text))
        }
        XCTAssertEqual(BillingSettings.parseRate(" 7.12 "), 7.12)
        XCTAssertEqual(BillingSettings.parseRate("0", allowZero: true), 0)
        XCTAssertNil(BillingSettings.channel("gpt-demo"))
        XCTAssertEqual(BillingSettings.channel("CPA/agent/model"), "cpa")
        let settings = BillingSettings(currency: .cny, yuanPerDollar: 7.12, multipliers: ["cpa": 0.2])
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(BillingSettings.self, from: data), settings)
        XCTAssertEqual(BillingSettings().cost(UsageTotals()), "未计价")
    }

    func testGridAcrossDaylightSavingAndMissingDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        let previous = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: end))
        let samples = [end, previous, previous, nil].map { date in
            UsageSample(date: date, model: "test", tokens: TokenCounts(output: 1))
        }
        let snapshot = UsageSnapshot(
            records: [try record("a")], samples: ["a": samples],
            overrides: [:], mappings: [:], catalog: .bundled, billing: BillingSettings(),
            now: end, calendar: calendar
        )
        let grid = snapshot.grid
        XCTAssertEqual(grid.days.last, end)
        XCTAssertEqual(grid.days.count, 366)
        XCTAssertEqual(Set(grid.days).count, grid.days.count)
        XCTAssertEqual(calendar.component(.weekday, from: try XCTUnwrap(grid.days.first)), 2)
        XCTAssertTrue(grid.days.allSatisfy { calendar.startOfDay(for: $0) == $0 })
        XCTAssertEqual(grid.activeDays, 2)
        XCTAssertEqual(grid.level(0), 0)
        XCTAssertGreaterThan(grid.level(2), grid.level(1))
        XCTAssertEqual(snapshot.weekTokens, 3)
        XCTAssertEqual(snapshot.report(for: "a")?.total.tokens.total, 4)
    }

    func testRecentSessionsExcludeArchivedAndIgnorePinOrder() throws {
        var records: [SessionRecord] = []
        for index in 0..<9 {
            var item = try record(String(index))
            item.lastActivityAt = now.addingTimeInterval(Double(index))
            item.isArchived = index == 8
            item.isPinned = index == 0
            records.append(item)
        }
        XCTAssertEqual(LibrarySummary(sessions: records).recent.map(\.id), ["7", "6", "5", "4", "3", "2"])
    }

    func testIncrementalSnapshotRepricesAndRemovesOldUsage() throws {
        let original = try ["keep", "empty", "deleted"].map(record)
        let initial = UsageSnapshot(
            records: original,
            samples: Dictionary(uniqueKeysWithValues: original.map { ($0.id, [sample("cpa/demo")]) }),
            overrides: ["cpa/demo": rate], mappings: [:], catalog: .bundled, billing: BillingSettings()
        )
        var keep = original[0]
        keep.cwd = "/projects/new"
        let snapshot = UsageSnapshot(
            records: [keep, original[1], try record("new")],
            samples: ["new": [sample("new", reported: 4)]],
            overrides: ["cpa/demo": rate], mappings: [:], catalog: .bundled,
            billing: BillingSettings(multipliers: ["cpa": 2]),
            previous: initial, changed: ["new", "empty"]
        )
        XCTAssertEqual(snapshot.points.count, 2)
        XCTAssertEqual(snapshot.points.first?.project, "/projects/new")
        XCTAssertEqual(snapshot.report(for: "keep")?.total.cost, 26.5)
        XCTAssertEqual(snapshot.report(for: "new")?.total.cost, 4)
        XCTAssertNil(snapshot.report(for: "empty"))
        XCTAssertNil(snapshot.report(for: "deleted"))
    }

    func testIncrementalReadOnlyReturnsRequestedIDs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = IndexStore(url: folder.appendingPathComponent("usage.db"))
        let records = [try record("a'b"), try record("codex:2")]
        let cache = ScanCache()
        for item in records {
            _ = cache.needsBody(item, limit: 1000)
            cache.recordUsage([sample(item.id)], id: item.id)
        }
        XCTAssertTrue(index.apply(ScanResult(sessions: records, bodyByID: [:], errors: []), cache: cache))
        XCTAssertEqual(index.usageSamples().count, 2)
        XCTAssertEqual(index.usageSamples(ids: ["a'b"]), ["a'b": [sample("a'b")]])
        XCTAssertTrue(index.usageSamples(ids: []).isEmpty)
    }
}
