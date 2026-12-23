import XCTest
import SQLite3
@testable import Threadmark

final class IncrementalTests: XCTestCase {
    private var root: URL!
    private var settings: AppSettings!
    private var store: IndexStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        settings = AppSettings.detectDefaults()
        settings.claudeConfigDir = root.path
        settings.claudeDesktopSupportDir = root.path
        settings.scanBothDesktopVariants = false
        settings.scanAntigravity = false
        settings.scanCodex = false
        settings.scanOpenCode = false
        settings.scanGrok = false
        for url in [settings.projectsDir, settings.codeSessionsDir] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        store = IndexStore(url: root.appendingPathComponent("index.sqlite"))
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func update() -> ScanCache {
        let cache = store.scanCache()
        let result = SessionScanner.scan(
            settings: settings,
            includeBodies: settings.enableFullTextSearch,
            cache: cache
        )
        XCTAssertEqual(result.errors, [])
        XCTAssertTrue(store.apply(result, cache: cache))
        return cache
    }

    private func write(_ message: String, id: String) throws {
        let file = settings.projectsDir.appendingPathComponent("\(id).jsonl")
        let data = """
        {"type":"user","content":"title"}
        {"type":"assistant","content":"\(message)"}
        """
        try data.write(to: file, atomically: true, encoding: .utf8)
    }

    func testPersistentCacheAndFTSChanges() throws {
        try write("original", id: "one")
        try write("untouched", id: "two")
        XCTAssertEqual(update().changedBodies, ["one", "two"])
        store = IndexStore(url: root.appendingPathComponent("index.sqlite"))
        let warm = update()
        XCTAssertEqual(warm.reusedHeaders, 2)
        XCTAssertTrue(warm.changedBodies.isEmpty)
        XCTAssertEqual(store.searchFullText(query: "original"), ["one"])

        // 同长度原子替换也必须失效，且不能误删未变会话的正文。
        try write("replaced", id: "one")
        let delta = update()
        XCTAssertEqual(delta.reusedHeaders, 1)
        XCTAssertEqual(delta.changedBodies, ["one"])
        XCTAssertEqual(store.searchFullText(query: "original"), [])
        XCTAssertEqual(store.searchFullText(query: "replaced"), ["one"])
        XCTAssertEqual(store.searchFullText(query: "untouched"), ["two"])

        var record = try XCTUnwrap(store.allSessions().first { $0.id == "two" })
        record.title = "renamed"
        record.isArchived = true
        store.upsert(record, body: nil)
        XCTAssertEqual(store.searchFullText(query: "untouched"), ["two"])
        XCTAssertEqual(store.searchMeta(query: "renamed"), ["two"])
        try FileManager.default.removeItem(at: settings.projectsDir.appendingPathComponent("one.jsonl"))
        _ = update()
        XCTAssertEqual(store.searchFullText(query: "replaced"), [])
        XCTAssertEqual(store.allSessions().map(\.id), ["two"])
        XCTAssertNil(store.scanCache().previous["body:one"])
        XCTAssertEqual(store.searchFullText(query: "untouched"), ["two"])
    }

    func testIndexSettingsInvalidateBodyAndKeepMetadata() throws {
        try write("specialtoken", id: "id")
        _ = update()
        settings.enableFullTextSearch = false
        XCTAssertEqual(update().changedBodies, ["id"])
        XCTAssertEqual(store.searchFullText(query: "specialtoken"), [])
        XCTAssertEqual(store.searchMeta(query: "title"), ["id"])
        settings.enableFullTextSearch = true
        settings.indexEntireConversation = false
        settings.fullTextMaxBytesPerSession = 35
        _ = update()
        XCTAssertEqual(store.searchFullText(query: "specialtoken"), [])
        settings.fullTextMaxBytesPerSession = 500
        XCTAssertEqual(update().changedBodies, ["id"])
        XCTAssertEqual(store.searchFullText(query: "specialtoken"), ["id"])
    }

    func testDesktopMetadataAndTranscriptAreIndependent() throws {
        try write("keepbody", id: "plain")
        let meta = settings.codeSessionsDir.appendingPathComponent("local_abc.json")
        try #"{"cliSessionId":"plain","title":"initial"}"#.write(to: meta, atomically: true, encoding: .utf8)
        _ = update()
        try #"{"cliSessionId":"plain","title":"after"}"#.write(to: meta, atomically: true, encoding: .utf8)
        XCTAssertTrue(update().changedBodies.isEmpty)
        XCTAssertEqual(store.searchMeta(query: "after"), ["plain"])
        XCTAssertEqual(store.searchFullText(query: "keepbody"), ["plain"])
        try FileManager.default.removeItem(at: meta)
        _ = update()
        XCTAssertEqual(store.allSessions().first?.source, .codeJsonl)
        XCTAssertEqual(store.searchFullText(query: "keepbody"), ["plain"])
    }

    func testUnchangedScanDoesNotWriteSQLite() throws {
        try write("unchanged", id: "plain")
        _ = update()
        var db: OpaquePointer?
        let path = root.appendingPathComponent("index.sqlite").path
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func version() -> Int32 {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA data_version", -1, &statement, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            return sqlite3_column_int(statement, 0)
        }
        let before = version()
        XCTAssertTrue(update().changedBodies.isEmpty)
        XCTAssertEqual(version(), before)
    }

    func testIncrementalExternalLogsAndDisabledSource() throws {
        settings.scanAntigravity = true
        settings.antigravityHome = root.path
        settings.scanCodex = true
        settings.codexHome = root.path
        settings.scanGrok = true
        settings.grokHome = root.path
        let antigravity = root.appendingPathComponent("brain/ag/.system_generated/logs")
        let grok = root.appendingPathComponent("sessions/project/grok")
        for directory in [antigravity, grok] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let log = antigravity.appendingPathComponent("transcript.jsonl")
        try Data(#"{"type":"USER_INPUT","content":"fixture"}"#.utf8).write(to: log)
        let grokLog = grok.appendingPathComponent("chat_history.jsonl")
        try Data(#"{"type":"user","content":"first"}"#.utf8).write(to: grokLog)
        try Data(#"{"generated_title":"grok"}"#.utf8).write(to: grok.appendingPathComponent("summary.json"))
        let codex = root.appendingPathComponent("sessions/rollout-test.jsonl")
        let text = """
        {"type":"session_meta","payload":{"id":"code","cwd":"/tmp"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":"hello"}}
        """
        try Data(text.utf8).write(to: codex)
        XCTAssertEqual(update().changedBodies, ["antigravity:ag", "codex:code", "grok:grok"])
        XCTAssertTrue(update().changedBodies.isEmpty)
        try Data(#"{"type":"PLANNER_RESPONSE","content":"updatedneedle"}"#.utf8).write(to: log)
        XCTAssertEqual(update().changedBodies, ["antigravity:ag"])
        XCTAssertEqual(store.searchFullText(query: "updatedneedle"), ["antigravity:ag"])
        settings.scanAntigravity = false
        _ = update()
        XCTAssertEqual(store.searchFullText(query: "updatedneedle"), [])
        XCTAssertEqual(store.allSessions().count, 2)
    }

    func testOpenCodeWALUpdatesOnlyChangedSession() throws {
        let url = root.appendingPathComponent("opencode.db")
        settings.scanOpenCode = true
        settings.openCodeDatabase = url.path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let setup = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE session (
            id TEXT, title TEXT, directory TEXT, model TEXT, time_created INTEGER,
            time_updated INTEGER, time_archived INTEGER, project_id TEXT
        );
        CREATE TABLE project (id TEXT, name TEXT, worktree TEXT);
        CREATE TABLE message (session_id TEXT, id TEXT, data TEXT, time_created INTEGER, time_updated INTEGER);
        CREATE TABLE part (session_id TEXT, message_id TEXT, data TEXT, time_created INTEGER, time_updated INTEGER);
        INSERT INTO session (id, title) VALUES ('a', 'first'), ('b', 'second');
        INSERT INTO message VALUES
            ('a', 'a1', '{"role":"user"}', 1, 1),
            ('b', 'b1', '{"role":"user"}', 1, 1);
        INSERT INTO part VALUES
            ('a', 'a1', '{"type":"text","text":"abc"}', 1, 1),
            ('b', 'b1', '{"type":"text","text":"keepme"}', 1, 1);
        """
        XCTAssertEqual(sqlite3_exec(db, setup, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(update().changedBodies.count, 2)
        XCTAssertTrue(update().changedBodies.isEmpty)
        let change = """
        UPDATE part
        SET data = '{"type":"text","text":"xyz"}', time_updated = 2
        WHERE session_id = 'a'
        """
        XCTAssertEqual(sqlite3_exec(db, change, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(update().changedBodies, ["opencode:a"])
        XCTAssertEqual(store.searchFullText(query: "xyz"), ["opencode:a"])
        XCTAssertEqual(store.searchFullText(query: "keepme"), ["opencode:b"])
    }

    @MainActor
    func testWatcherReceivesChangesAndStops() async throws {
        let watcher = SessionWatcher()
        let event = expectation(description: "收到会话文件变化")
        watcher.onChange = { event.fulfill() }
        XCTAssertTrue(watcher.configure(settings))
        try write("watch", id: "event")
        await fulfillment(of: [event], timeout: 7)
        settings.watchForChanges = false
        XCTAssertTrue(watcher.configure(settings))
        let stopped = expectation(description: "停止监听后不再刷新")
        stopped.isInverted = true
        watcher.onChange = { stopped.fulfill() }
        try write("updated", id: "event")
        await fulfillment(of: [stopped], timeout: 1.4)
    }
}
