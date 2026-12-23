import XCTest
@testable import Threadmark

final class UsageSearchTests: XCTestCase {
    private var root: URL!
    private var config: AppSettings!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = AppSettings.detectDefaults()
        config.claudeConfigDir = root.path
        config.claudeDesktopSupportDir = root.path
        config.scanBothDesktopVariants = false
        config.scanOpenCode = false
        config.scanCodex = false
        config.scanGrok = false
        config.scanAntigravity = false
        for folder in [config.projectsDir, config.codeSessionsDir] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func fixture() throws -> SessionRecord {
        try JSONDecoder().decode(SessionRecord.self, from: Data(#"{"id":"test","model":"unknown"}"#.utf8))
    }

    @discardableResult
    private func refresh(_ store: IndexStore) -> ScanCache {
        let cache = store.scanCache()
        let result = SessionScanner.scan(settings: config, includeBodies: config.enableFullTextSearch, cache: cache)
        XCTAssertTrue(store.apply(result, cache: cache))
        return cache
    }

    func testExactFragmentPastOldLimitAndUsagePersistence() throws {
        let path = config.projectsDir.appendingPathComponent("long.jsonl")
        let content = """
        {"type":"user","content":"第一条消息"}
        {"type":"tool","content":"\(String(repeating: "x", count: 2_010_000))"}
        {"type":"assistant","message":{"id":"msg-a","model":"claude-sonnet-4-6","content":"测试任意中文片段和foo_%Bar符号","usage":{"input_tokens":40,"cache_read_input_tokens":120,"cache_creation_input_tokens":10,"output_tokens":5}}}
        {"type":"assistant","message":{"id":"msg-a","model":"claude-sonnet-4-6","usage":{"input_tokens":40,"cache_read_input_tokens":120,"cache_creation_input_tokens":10,"output_tokens":7}}}
        """
        try content.write(to: path, atomically: true, encoding: .utf8)
        let store = IndexStore(url: root.appendingPathComponent("index.sqlite"))
        refresh(store)
        XCTAssertEqual(store.searchFullText(query: "意中文片"), ["long"])
        XCTAssertEqual(store.searchFullText(query: "o_%ba"), ["long"])
        XCTAssertTrue(store.searchFullText(query: "o_xba").isEmpty)
        XCTAssertTrue(store.searchFullText(query: "xxxxxx").isEmpty)
        XCTAssertTrue(refresh(store).changedBodies.isEmpty)
        let samples = try XCTUnwrap(store.usageSamples()["long"])
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.tokens.total, 177)
        config.enableFullTextSearch = false
        refresh(store)
        XCTAssertEqual(store.usageSamples()["long"], samples)
        XCTAssertTrue(store.searchFullText(query: "中文片").isEmpty)
        try FileManager.default.removeItem(at: path)
        refresh(store)
        XCTAssertTrue(store.usageSamples().isEmpty)
    }

    func testCompressedCodexAndCumulativeSnapshots() throws {
        guard let zstd = BinaryLocator.zstd else { throw XCTSkip("需要 zstd") }
        config.scanCodex = true
        config.codexHome = root.path
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = root.appendingPathComponent("sample")
        let output = folder.appendingPathComponent("rollout-test.jsonl.zst")
        let text = """
        {"type":"session_meta","payload":{"id":"codetest"}}
        {"type":"turn_context","payload":{"model":"gpt-5.4"}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"代码检索测试 ABCDEF"}]}}
        {"type":"response_item","payload":{"type":"reasoning","content":"不要索引"}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":50,"reasoning_output_tokens":22}}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":50}}}}
        {"type":"turn_context","payload":{"model":"gpt-5.5"}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":150,"cached_input_tokens":40,"output_tokens":70}}}}
        """
        try text.write(to: input, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = zstd
        process.arguments = ["-q", input.path, "-o", output.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let store = IndexStore(url: root.appendingPathComponent("index.sqlite"))
        refresh(store)
        let id = "codex:codetest"
        XCTAssertEqual(store.searchFullText(query: "检索测"), [id])
        XCTAssertEqual(store.searchFullText(query: "bcde"), [id])
        XCTAssertTrue(store.searchFullText(query: "不要索引").isEmpty)
        let samples = try XCTUnwrap(store.usageSamples()[id])
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples.first { $0.model == "gpt-5.4" }?.tokens.total, 150)
        XCTAssertEqual(samples.first { $0.model == "gpt-5.5" }?.tokens.total, 70)
        XCTAssertEqual(samples.map(\.tokens.read).reduce(0, +), 40)
    }

    func testDetailedCodexRecordsAvoidDoubleCounting() throws {
        var reader = UsageReader(try fixture())
        let usage = ["input_tokens": 300, "cached_input_tokens": 110, "output_tokens": 75, "reasoning_output_tokens": 22]
        let row: [String: Any] = [
            "type": "token_usage_record",
            "payload": ["model": "gpt-5.4", "response_id": "r1", "usage": usage] as [String: Any]
        ]
        reader.consume(row, provider: .codex)
        reader.consume(row, provider: .codex)
        reader.consume(["payload": ["type": "token_count", "info": ["total_token_usage": usage]] as [String: Any]], provider: .codex)
        XCTAssertEqual(reader.samples.count, 1)
        XCTAssertEqual(reader.samples.first?.tokens, TokenCounts(input: 190, read: 110, output: 75))
    }

    func testOpenCodeAntigravityAndGrok() throws {
        var reader = UsageReader(try fixture())
        reader.consume([
            "role": "assistant", "cost": 0.14, "modelID": "demo",
            "tokens": ["input": 5, "output": 20, "reasoning": 10, "cache": ["read": 13, "write": 2]] as [String: Any]
        ], provider: .opencode)
        reader.consume([
            "type": "PLANNER_RESPONSE", "model": "gemini-test", "input_tokens": 10,
            "output_tokens": 9, "cache_read_tokens": 30
        ], provider: .antigravity)
        XCTAssertEqual(reader.samples.first { $0.model == "demo" }?.tokens.total, 50)
        XCTAssertEqual(reader.samples.first { $0.model == "demo" }?.reportedUSD, 0.14)
        XCTAssertEqual(reader.samples.first { $0.model == "gemini-test" }?.tokens.total, 49)
        let file = root.appendingPathComponent("usage.json")
        let json = """
        {"turns":[{"endedAt":"2026-02-01T08:00:00Z","modelUsage":{"grok-test":{"inputTokens":100,"cachedReadTokens":40,"outputTokens":30,"reasoningTokens":8,"costUsdTicks":2000000000}}}],"session":{"totalTokens":130}}
        """
        try Data(json.utf8).write(to: file)
        var grok = UsageReader(try fixture())
        grok.loadGrok(file)
        XCTAssertEqual(grok.samples.count, 1)
        XCTAssertEqual(grok.samples.first?.tokens.total, 130)
        XCTAssertEqual(grok.samples.first?.reportedUSD, 0.2)
        XCTAssertNotNil(grok.samples.first?.date)
    }

    func testFiltersPricingAndUnknownAmounts() {
        let now = Date()
        let data = [
            UsagePoint(sessionID: "1", provider: .claude, project: "/a/demo", sample: UsageSample(
                date: now, model: "custom", tokens: TokenCounts(input: 1_000_000)
            )),
            UsagePoint(sessionID: "1", provider: .claude, project: "/a/demo", sample: UsageSample(
                date: now, model: "custom", tokens: TokenCounts(read: 1000), reportedUSD: 0.25
            )),
            UsagePoint(sessionID: "2", provider: .codex, project: "/b/demo", sample: UsageSample(
                date: now.addingTimeInterval(-60 * 86_400), model: "missing", tokens: TokenCounts(output: 125)
            ))
        ]
        let prices = ["custom": ModelRate(input: 2, read: 0.1, write: 1, output: 5)]
        var filter = UsageFilter(period: .all, dimension: .project)
        let all = UsageReport(points: data, filter: filter, overrides: prices)
        XCTAssertEqual(all.groups.count, 2)
        XCTAssertEqual(all.total.unpriced, 125)
        XCTAssertEqual(all.total.cost, 2.25)
        XCTAssertEqual(all.total.sessions.count, 2)
        filter.period = .today
        filter.provider = .claude
        filter.model = "custom"
        filter.project = "/a/demo"
        let summary = UsageReport(points: data, filter: filter, overrides: prices, now: now)
        XCTAssertEqual(summary.total.tokens.total, 1_001_000)
        XCTAssertEqual(summary.total.sessions.count, 1)
        XCTAssertEqual(summary.total.recorded, 0.25)
        XCTAssertEqual(summary.total.estimated, 2)
        XCTAssertEqual(summary.total.unpriced, 0)
        XCTAssertEqual(summary.timeline.count, 1)
    }
}
