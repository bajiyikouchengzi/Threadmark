import AppKit
import XCTest
@testable import Threadmark

final class DesktopExperienceTests: XCTestCase {
    private let turns = [
        TranscriptTurn(role: "user", text: "🙂 片段\nTask_12 %", timestamp: nil),
        TranscriptTurn(role: "assistant", text: "任务\nTASK_34", timestamp: nil)
    ]

    func testQueryRoundTripAndRoleAwareNavigation() {
        var query = SessionQuery("provider:codex in:user case:yes regex:yes -- Task_\\d+")
        XCTAssertTrue(query.pattern.valid)
        XCTAssertEqual(query.scope, .user)
        XCTAssertEqual(query.text, "Task_\\d+")
        XCTAssertEqual(SessionQuery(query.serialized), query)
        XCTAssertEqual(ConversationReading.hits(in: turns, pattern: query.pattern, role: query.scope.role), [0])
        query.scope = .assistant
        XCTAssertTrue(ConversationReading.hits(in: turns, pattern: query.pattern, role: query.scope.role).isEmpty)
        query.sensitive = false
        XCTAssertEqual(ConversationReading.hits(in: turns, pattern: query.pattern, role: query.scope.role), [1])
        query.text = "model:demo -- (A|B)"
        XCTAssertEqual(SessionQuery(query.serialized), query)
        XCTAssertEqual(SessionQuery("git diff -- file").text, "git diff -- file")
    }

    func testInvalidAndZeroLengthPatterns() {
        XCTAssertFalse(SearchPattern("[", regex: true).valid)
        XCTAssertTrue(SearchPattern("^", regex: true).ranges(in: "abc").isEmpty)
        XCTAssertEqual(SearchPattern("x", regex: true).ranges(in: "XxX").count, 3)
        XCTAssertEqual(SearchPattern("x", sensitive: true).ranges(in: "XxX").count, 1)
        XCTAssertEqual(SearchPattern("a.b").ranges(in: "a.b aab").count, 1)
        XCTAssertEqual(SearchPattern("a.b", regex: true).ranges(in: "a.b aab").count, 2)
    }

    func testRoleBoundariesPersistAcrossIncrementalRefresh() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try JSONDecoder().decode(SessionRecord.self, from: Data(#"{"id":"role-test"}"#.utf8))
        let index = IndexStore(url: root.appendingPathComponent("index.sqlite"))
        let first = ScanCache()
        XCTAssertTrue(first.needsBody(item, limit: 1024))
        let joined = first.body(turns, id: item.id)
        let result = ScanResult(sessions: [item], bodyByID: [item.id: joined], errors: [])
        XCTAssertTrue(index.apply(result, cache: first))
        func find(_ input: String) -> String? {
            let query = SessionQuery(input)
            return index.snippets(for: query, pattern: query.pattern)[item.id]
        }
        XCTAssertNotNil(find("in:user 片段"))
        XCTAssertNil(find("in:assistant 片段"))
        XCTAssertNil(find("in:user TASK_34"))
        XCTAssertNotNil(find("in:assistant TASK_34"))
        XCTAssertNil(find("in:body case:yes task_12"))
        XCTAssertNotNil(find("in:assistant case:yes regex:yes -- TASK_\\d+"))
        XCTAssertNotNil(find("in:user _12 %"))
        XCTAssertNil(find("regex:yes -- ["))
        let second = index.scanCache()
        XCTAssertFalse(second.needsBody(item, limit: 1024))
        XCTAssertTrue(index.apply(ScanResult(sessions: [item], bodyByID: [:], errors: []), cache: second))
        XCTAssertNotNil(find("in:user 片段"))
        let disabled = index.scanCache()
        XCTAssertFalse(disabled.needsBody(item, limit: 0))
        XCTAssertTrue(index.apply(ScanResult(sessions: [item], bodyByID: [:], errors: []), cache: disabled))
        XCTAssertNil(find("in:user 片段"))
        XCTAssertNil(index.scanCache().previous["roles:" + item.id])
    }

    @MainActor
    func testSearchHistoryIsBoundedAndIndependentOfSavedQueries() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = SearchLibrary(defaults: defaults)
        for i in 0..<23 {
            library.record("item \(i)", fullText: true)
        }
        library.record("item 4", fullText: true)
        XCTAssertEqual(library.recent.first?.query, "item 4")
        XCTAssertEqual(library.recent.count, 20)
        library.record("in:user 代码", fullText: true, name: "提问")
        library.clearRecent()
        defaults.set(false, forKey: "search.history")
        library.record("私密", fullText: true)
        let reopened = SearchLibrary(defaults: defaults)
        XCTAssertTrue(reopened.recent.isEmpty)
        let entry = try XCTUnwrap(reopened.saved.first)
        XCTAssertEqual(entry.name, "提问")
        XCTAssertEqual(entry.query, "in:user 代码")
        reopened.remove(entry)
        XCTAssertTrue(SearchLibrary(defaults: defaults).saved.isEmpty)
    }

    @MainActor
    func testSavedFiltersDoNotOverwriteUnrelatedProjects() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = SearchLibrary(defaults: defaults)
        let first = SearchFilters(project: "/a/demo")
        let second = SearchFilters(project: "/b/demo")
        library.record("", fullText: true, name: "A 项目", filters: first)
        library.record("", fullText: true, name: "B 项目", filters: second)
        XCTAssertEqual(SearchLibrary(defaults: defaults).saved.compactMap(\.filters), [second, first])
    }

    func testShortcutRequiresModifierAndRoundTrips() throws {
        XCTAssertNil(KeyCombination(code: 0, modifiers: [], characters: "a"))
        XCTAssertNil(KeyCombination(code: 0, modifiers: [.shift], characters: "A"))
        let key = try XCTUnwrap(KeyCombination(code: 0, modifiers: [.command, .shift], characters: "a"))
        XCTAssertEqual(key.label, "⇧⌘A")
        XCTAssertEqual(try JSONDecoder().decode(KeyCombination.self, from: JSONEncoder().encode(key)), key)
    }

    func testTerminalScriptsDoNotInterpolatePaths() throws {
        let directory = "/tmp/中文 项目 & ?#"
        let link = try XCTUnwrap(TerminalChoice.warpURL(directory: directory))
        let parsed = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parsed.queryItems, [URLQueryItem(name: "path", value: directory)])
        XCTAssertNil(TerminalChoice.warp.script)
        for terminal in [TerminalChoice.terminal, .iterm, .ghostty] {
            let script = try XCTUnwrap(terminal.script)
            XCTAssertTrue(script.contains("item 1 of argv"))
            XCTAssertFalse(script.contains(directory))
        }
    }

    func testUpdateConfigurationRequiresHTTPSAndKey() {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        XCTAssertFalse(UpdateService.valid(feed: "http://example.org/feed", publicKey: key))
        XCTAssertFalse(UpdateService.valid(feed: "https://example.org/feed", publicKey: ""))
        XCTAssertTrue(UpdateService.valid(feed: "https://example.org/feed", publicKey: key))
    }
}
