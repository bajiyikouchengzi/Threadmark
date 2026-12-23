import XCTest
@testable import Threadmark

final class PriceCatalogTests: XCTestCase {
    private let example = Data("""
    {
      "example": {
        "mode": "chat",
        "input_cost_per_token": 0.000002,
        "output_cost_per_token": 0.000008,
        "cache_read_input_token_cost": 0.00000025,
        "cache_creation_input_token_cost": 0
      },
      "zai/glm-test": {
        "input_cost_per_token": 0.000001,
        "output_cost_per_token": 0.000004
      },
      "example-20260101": {
        "mode": "responses",
        "input_cost_per_token": 0.000006,
        "output_cost_per_token": 0.000010
      },
      "invalid": {"input_cost_per_token": -1, "output_cost_per_token": 0.000003},
      "bad-type": {"input_cost_per_token": true, "output_cost_per_token": 0.000003},
      "not-text": {"mode": "embedding", "input_cost_per_token": 0.000002, "output_cost_per_token": 0},
      "no-price": {"input_cost_per_token": 0, "output_cost_per_token": 0}
    }
    """.utf8)

    func testBundleIncludesOfflinePricesAndLicense() {
        let book = PriceCatalog.bundled
        XCTAssertGreaterThan(book.rates.count, 1000)
        XCTAssertEqual(book.source, .bundled)
        XCTAssertNotNil(book.match("gpt-6.3-astra"))
        XCTAssertNotNil(book.match("glm-5.4"))
        XCTAssertNotNil(book.match("claude-sonnet-4-6"))
        XCTAssertNotNil(Bundle.main.url(forResource: "LiteLLM-LICENSE", withExtension: "txt"))
    }

    func testLiteLLMUnitsValidationAndAliases() throws {
        let catalog = try PriceCatalog.parse(example, source: .imported)
        XCTAssertEqual(catalog.rates.count, 3)
        XCTAssertEqual(catalog.match("Example")?.rate, ModelRate(input: 2, read: 0.25, write: 0, output: 8))
        XCTAssertEqual(catalog.match("example-20260101")?.rate.input, 6)
        XCTAssertEqual(catalog.match("example-2026-02-01")?.rate.input, 2)
        XCTAssertEqual(catalog.match("glm-test")?.rate, ModelRate(input: 1, read: 1, write: 1, output: 4))
        XCTAssertEqual(catalog.match("other/glm-test")?.name, "zai/glm-test")
        XCTAssertThrowsError(try PriceCatalog.parse(example, source: .github))
        XCTAssertThrowsError(try PriceCatalog.parse(Data("{}".utf8), source: .imported))
    }

    func testGeminiReasoningNamesMatchBundledPrices() throws {
        let book = PriceCatalog.bundled
        let variants = [
            "gemini-4-carbon-high": "gemini-4-carbon",
            "gemini-4-hydrogen-high": "gemini-4-hydrogen",
            "gemini-4-hydrogen-tiered-high": "gemini-4-hydrogen",
            "gemini-4-neon-high": "gemini-4-neon",
            "gemini-4-neon-xhigh": "gemini-4-neon",
            "gemini-helium-high": "gemini-helium",
            "gemini-helium-xhigh": "gemini-helium"
        ]
        for (raw, base) in variants {
            let expected = try XCTUnwrap(book.match(base))
            XCTAssertEqual(book.billingName(raw, overrides: [:]), base)
            XCTAssertEqual(book.match(raw)?.name, expected.name)
            XCTAssertEqual(book.match(raw)?.rate, expected.rate)
        }
        XCTAssertEqual(ModelIdentity("gemini-4-neon-xhigh").effort, "xhigh")
        XCTAssertEqual(ModelIdentity("gemini-4-hydrogen-tiered-high").effort, "tiered-high")
        XCTAssertEqual(book.match("vertex_ai/gemini-4-neon-high")?.name, "vertex_ai/gemini-4-neon")
        XCTAssertEqual(book.match("other/gemini-4-neon-high")?.name, "gemini/gemini-4-neon")
        XCTAssertNil(book.match("gemini-4-neon-preview"))
        XCTAssertNil(ModelIdentity("another-high").effort)
    }

    func testReasoningVariantsGroupAndShareBaseOverride() {
        let names = ["gemini-4-neon-high", "gemini-4-neon-xhigh", "gemini-4-carbon-high"]
        let points = names.map { name in
            UsagePoint(
                sessionID: name,
                provider: .antigravity,
                project: "/tmp",
                sample: UsageSample(date: Date(), model: name, tokens: TokenCounts(input: 1_000_000))
            )
        }
        let rate = ModelRate(input: 5, read: 1, write: 5, output: 10)
        let filter = UsageFilter(model: "gemini-4-neon", period: .all, dimension: .model)
        let report = UsageReport(points: points, filter: filter, overrides: ["gemini-4-neon": rate])
        XCTAssertEqual(report.models, ["gemini-4-carbon", "gemini-4-neon"])
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups["gemini-4-neon"]?.sessions.count, 2)
        XCTAssertEqual(report.total.estimated, 10)
        XCTAssertEqual(report.total.unpriced, 0)
    }

    func testSeparateReasoningTierPricesTakePrecedence() {
        let base = ModelRate(input: 3, read: 1, write: 3, output: 15)
        let special = ModelRate(input: 7, read: 2, write: 7, output: 25)
        let catalog = PriceCatalog(source: .imported, updatedAt: Date(), rates: [
            "gemini/gemini-4-neon": base,
            "gemini/gemini-4-neon-xhigh": special
        ])
        let high = "gemini-4-neon-high"
        let xhigh = "gemini-4-neon-xhigh"
        XCTAssertEqual(catalog.match(xhigh)?.rate, special)
        XCTAssertEqual(catalog.billingName(xhigh, overrides: [:]), xhigh)
        XCTAssertEqual(catalog.match(high)?.rate, base)
        XCTAssertEqual(catalog.billingName(high, overrides: [high: special]), high)
    }

    func testRepriceExistingUsageWithoutOverwritingReportedCosts() throws {
        let catalog = try PriceCatalog.parse(example, source: .imported)
        let points = [nil, 0.75].map { amount in
            UsagePoint(
                sessionID: "id",
                provider: .claude,
                project: "/tmp",
                sample: UsageSample(
                    date: Date(),
                    model: "example",
                    tokens: TokenCounts(input: 1_000_000),
                    reportedUSD: amount
                )
            )
        }
        let filter = UsageFilter(period: .all)
        let reference = UsageReport(points: points, filter: filter, overrides: [:], catalog: catalog)
        XCTAssertEqual(reference.total.cost, 2.75)
        let custom = ModelRate(input: 7, read: 0, write: 0, output: 10)
        let priced = UsageReport(points: points, filter: filter, overrides: ["example": custom], catalog: catalog)
        XCTAssertEqual(priced.total.recorded, 0.75)
        XCTAssertEqual(priced.total.estimated, 7)
    }

    func testOtherPlatformEffortSuffixesAndOfficialNamespaces() throws {
        let book = PriceCatalog.bundled
        let names = [
            "claude-opus-5-5-high": "claude-opus-5-5",
            "claude-sonnet-5-5-high": "claude-sonnet-5-5",
            "openai/gpt-5.4-xhigh": "openai/gpt-5.4",
            "grok-4.6-medium": "grok-4.6",
            "glm-5.4-low": "glm-5.4",
            "deepseek-v4-pro-high": "deepseek-v4-pro"
        ]
        for (raw, base) in names {
            XCTAssertEqual(ModelIdentity(raw).base, base)
            XCTAssertEqual(book.match(raw)?.rate, try XCTUnwrap(book.match(base)).rate)
        }
        XCTAssertEqual(book.match("kimi-k2.7-code")?.name, "moonshot/kimi-k2.7-code")
        XCTAssertEqual(book.match("qwen3.7-max")?.name, "dashscope/qwen3.7-max")
        for variant in ["grok-4.7-build", "deepseek-v4-flash-free", "qwen3.7-max", "gpt-6.2-sol"] {
            XCTAssertNil(ModelIdentity(variant).effort)
        }
        XCTAssertEqual(ModelIdentity("o3-high").base, "o3")
        XCTAssertEqual(book.match("private/gpt-5.4-xhigh")?.name, "gpt-5.4")
    }

    func testCatalogSearchSuggestsAutomaticMatch() {
        let book = PriceCatalog.bundled
        let alias = "private/gpt-6.3-astra"
        XCTAssertEqual(book.match(alias)?.name, "gpt-6.3-astra")
        XCTAssertEqual(book.candidates(for: alias, query: "").first, "gpt-6.3-astra")
        XCTAssertEqual(book.candidates(for: "private/GLM-5.4", query: "").first, "zai/glm-5.4")
        let results = book.candidates(for: alias, query: "GLM-5.4 ZAI/")
        XCTAssertTrue(results.contains("zai/glm-5.4"))
        XCTAssertTrue(results.allSatisfy { $0.contains("zai/") && $0.contains("glm-5.4") })
        XCTAssertTrue(book.candidates(for: alias, query: "nonexistent-model-test123").isEmpty)
    }

    func testChannelPricePrecedesProgressivePrefixFallback() {
        let standard = ModelRate(input: 1, read: 0, write: 0, output: 2)
        let upstream = ModelRate(input: 3, read: 0, write: 0, output: 4)
        let channel = ModelRate(input: 5, read: 0, write: 0, output: 6)
        let book = PriceCatalog(source: .imported, updatedAt: Date(), rates: [
            "gpt-example": standard,
            "openai/gpt-example": upstream,
            "cpa/openai/gpt-example": channel,
            "other/private-model": standard
        ])
        XCTAssertEqual(book.match(" CPA/OpenAI/GPT-Example ")?.rate, channel)
        XCTAssertEqual(book.match("subapi/openai/gpt-example")?.rate, upstream)
        XCTAssertEqual(book.match("cpa-2/gpt-example")?.rate, standard)
        XCTAssertEqual(book.match("proxy/subapi/gpt-example-20260305")?.rate, standard)
        XCTAssertEqual(book.match("subapi/gpt-example-high")?.rate, standard)
        XCTAssertNil(book.match("subapi/gpt-example-free"))
        XCTAssertNil(book.match("subapi/private-model"))
        XCTAssertNil(book.match("cpa/"))
        let results = book.candidates(for: "cpa/openai/gpt-example", query: "")
        XCTAssertEqual(results.first, "cpa/openai/gpt-example")
        XCTAssertEqual(Set(results).count, results.count)
    }

    func testChannelFallbackKeepsGroupsAndExplicitPrices() {
        let rate = ModelRate(input: 2, read: 0, write: 0, output: 3)
        let custom = ModelRate(input: 5, read: 0, write: 0, output: 6)
        let book = PriceCatalog(source: .imported, updatedAt: Date(), rates: ["gpt-test": rate, "other": custom])
        let points = ["cpa/gpt-test", "subapi/gpt-test", "cpa-2/gpt-test", "gpt-test"].map { name in
            UsagePoint(
                sessionID: name,
                provider: .codex,
                project: "/test",
                sample: UsageSample(date: Date(), model: name, tokens: TokenCounts(input: 1_000_000))
            )
        }
        let report = UsageReport(
            points: points,
            filter: UsageFilter(period: .all, dimension: .model),
            overrides: ["cpa-2/gpt-test": custom],
            mappings: ["subapi/gpt-test": "other"],
            catalog: book
        )
        XCTAssertEqual(report.groups.count, 4)
        XCTAssertEqual(report.groups["cpa/gpt-test"]?.estimated, 2)
        XCTAssertEqual(report.groups["subapi/gpt-test"]?.estimated, 5)
        XCTAssertEqual(report.groups["cpa-2/gpt-test"]?.estimated, 5)
        XCTAssertEqual(report.total.estimated, 14)
        XCTAssertEqual(report.total.unpriced, 0)
    }

    func testMappingsAreLiveReferencesAndKeepReportedCosts() throws {
        let alias = "private/local-name"
        let mapping = [alias: "provider/upstream"]
        let rows = [nil, 0.75].map { amount in
            UsagePoint(
                sessionID: "demo",
                provider: .codex,
                project: "/demo",
                sample: UsageSample(
                    date: Date(), model: alias, tokens: TokenCounts(input: 1_000_000), reportedUSD: amount
                )
            )
        }
        func report(_ price: Double?, manual: [String: ModelRate] = [:]) -> UsageReport {
            let rate = price.map { ModelRate(input: $0, read: 0, write: 0, output: 3) }
            var rates: [String: ModelRate] = [:]
            rates["provider/upstream"] = rate
            return UsageReport(
                points: rows,
                filter: UsageFilter(period: .all, dimension: .model),
                overrides: manual,
                mappings: mapping,
                catalog: PriceCatalog(source: .imported, updatedAt: Date(), rates: rates)
            )
        }
        XCTAssertEqual(report(2).total.cost, 2.75)
        XCTAssertEqual(report(6).total.cost, 6.75)
        XCTAssertEqual(report(6).models, [alias])
        XCTAssertEqual(report(nil).total.unpriced, 1_000_000)
        XCTAssertEqual(report(nil).total.recorded, 0.75)
        let custom = ModelRate(input: 5, read: 0, write: 0, output: 0)
        XCTAssertEqual(report(2, manual: [alias: custom]).total.cost, 5.75)
        let book = PriceCatalog.bundled
        let tier = "claude-opus-5-5-high"
        XCTAssertEqual(book.billingName(tier, overrides: [:], mappings: [tier: "gpt-5.4"]), tier)
        XCTAssertNil(book.rate(for: "gpt-5.4", mappings: ["gpt-5.4": "missing"]))
        XCTAssertNotNil(book.rate(for: "gpt-5.4", mappings: [:]))
    }

    @MainActor
    func testImportPersistsRollsBackOnFailureAndRestoresBundled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("prices.json")
        let cache = root.appendingPathComponent("cache.plist")
        let store = PriceLibrary(cacheURL: cache)
        try example.write(to: file)
        await store.update(from: file)
        XCTAssertFalse(store.failed)
        XCTAssertEqual(store.catalog.source, .imported)
        XCTAssertEqual(PriceLibrary(cacheURL: cache).catalog.match("example")?.rate.input, 2)
        let before = try Data(contentsOf: cache)
        try Data("bad response".utf8).write(to: file)
        await store.update(from: file)
        XCTAssertTrue(store.failed)
        XCTAssertEqual(store.catalog.match("example")?.rate.input, 2)
        XCTAssertEqual(try Data(contentsOf: cache), before)
        store.restoreBundled()
        XCTAssertFalse(store.failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(store.catalog.source, .bundled)
    }
}
