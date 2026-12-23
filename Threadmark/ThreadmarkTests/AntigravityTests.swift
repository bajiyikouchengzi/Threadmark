import SQLite3
import XCTest
@testable import Threadmark

final class AntigravityTests: XCTestCase {
    private var root: URL!
    private let id = "11111111-1111-1111-1111-111111111111"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntigravityTests-\(UUID().uuidString)", isDirectory: true)
        for name in ["projects", "claude-code-sessions"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name),
                withIntermediateDirectories: true
            )
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private var settings: AppSettings {
        var settings = AppSettings.detectDefaults()
        settings.claudeConfigDir = root.path
        settings.claudeDesktopSupportDir = root.path
        settings.scanBothDesktopVariants = false
        settings.scanCodex = false
        settings.scanGrok = false
        settings.scanOpenCode = false
        settings.antigravityHome = root.path
        return settings
    }

    func testMergeSearchPreviewAndReadOnlyActions() throws {
        let app = root.appendingPathComponent("antigravity")
        let ide = root.appendingPathComponent("antigravity-ide")
        let cli = root.appendingPathComponent("antigravity-cli")
        let log = try makeLog(in: app, id: id, full: true)
        try "无效的短版日志".write(
            to: log.deletingLastPathComponent().appendingPathComponent("transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        _ = try makeLog(in: ide, id: "child", full: false)
        try makeDatabase(in: cli)
        let database = cli.appendingPathComponent("conversation_summaries.db")
        let original = try Data(contentsOf: database)

        let result = SessionScanner.scan(settings: settings, includeBodies: true)
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.sessions.count, 1)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.id, "antigravity:\(id)")
        XCTAssertEqual(session.provider, ProviderFilter.antigravity.provider)
        XCTAssertEqual(session.title, "会话标题")
        XCTAssertEqual(session.cwd, "/tmp/My Project")
        XCTAssertEqual(session.projectName, "My Project")
        XCTAssertTrue(session.isArchived)
        XCTAssertEqual(session.model, "demo-model")
        XCTAssertEqual(session.messageCount, 2)
        XCTAssertEqual(session.createdAt, SessionScanner.parseTimestamp("2026-09-10T01:02:03Z"))
        XCTAssertEqual(session.lastActivityAt, SessionScanner.parseTimestamp("2026-09-10T01:02:04.123Z"))
        XCTAssertEqual(session.transcriptURL?.standardizedFileURL.path, log.standardizedFileURL.path)
        XCTAssertNil(session.metaURL)
        XCTAssertFalse(session.canEditSource)
        XCTAssertEqual(
            ResumeAction.command(for: session),
            "cd '/tmp/My Project' && agy --conversation \(id)"
        )
        let preview = TranscriptText.previewTurns(for: session, limit: 5)
        XCTAssertEqual(preview.map(\.role), ["user", "assistant"])
        XCTAssertEqual(preview.map(\.text), ["问一个问题", "answerneedle"])
        XCTAssertEqual(result.bodyByID[session.id], "问一个问题\nanswerneedle")

        let store = IndexStore(url: root.appendingPathComponent("index.sqlite"))
        store.replaceAll(result.sessions, bodyByID: result.bodyByID)
        XCTAssertEqual(store.searchFullText(query: "answerneedle"), [session.id])
        XCTAssertEqual(store.searchFullText(query: "hidden"), [])
        XCTAssertEqual(store.allSessions().first?.provider, .antigravity)
        let markdown = ExportService.renderMarkdown(session)
        XCTAssertTrue(markdown.contains("answerneedle"))
        XCTAssertFalse(markdown.contains("hidden"))
        let trash = TrashService(root: root.appendingPathComponent("Trash"))
        XCTAssertThrowsError(try trash.moveToTrash(session))
        XCTAssertEqual(try Data(contentsOf: database), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.path))
    }

    func testLogFallbackDisabledIndexAndSettingsMigration() throws {
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.scanAntigravity)
        XCTAssertEqual(legacy.antigravityHome, "~/.gemini")
        let log = try makeLog(in: root, id: id, full: false)
        var config = settings
        let result = SessionScanner.scan(settings: config, includeBodies: false)
        XCTAssertTrue(result.bodyByID.isEmpty)
        XCTAssertEqual(result.sessions.count, 1)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.title, "问一个问题")
        XCTAssertEqual(session.transcriptURL?.standardizedFileURL.path, log.standardizedFileURL.path)
        XCTAssertEqual(TranscriptText.turns(for: session, maxBytes: 5), [])
        config.scanAntigravity = false
        let saved = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: saved)
        XCTAssertEqual(decoded, config)
        XCTAssertTrue(SessionScanner.scan(settings: decoded, includeBodies: true).sessions.isEmpty)
    }

    func testZipContainsOnlyVisibleMessages() throws {
        _ = try makeLog(in: root, id: id, full: true)
        let result = SessionScanner.scan(settings: settings, includeBodies: false)
        let session = try XCTUnwrap(result.sessions.first)
        let zip = try ExportService.export(session, format: .zipBundle, to: root)
        let output = root.appendingPathComponent("extracted")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, output.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let files = try FileManager.default.subpathsOfDirectory(atPath: output.path)
        XCTAssertFalse(files.contains { $0.hasSuffix(".jsonl") || $0.hasSuffix(".db") })
        for name in ["transcript.md", "transcript.json"] {
            let path = try XCTUnwrap(files.first { $0.hasSuffix(name) })
            let text = try String(contentsOf: output.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(text.contains("answerneedle"))
            XCTAssertFalse(text.contains("hidden"))
        }
    }

    func testCorruptDatabaseDoesNotHideFiles() throws {
        let db = root.appendingPathComponent("conversation_summaries.db")
        try Data("invalid database".utf8).write(to: db)
        let folder = root.appendingPathComponent("conversations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = folder.appendingPathComponent("\(id).pb")
        try Data([0x01, 0x02]).write(to: container)
        let result = SessionScanner.scan(settings: settings, includeBodies: true)
        XCTAssertEqual(result.errors.count, 1)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.containerURL?.standardizedFileURL.path, container.standardizedFileURL.path)
        XCTAssertNotNil(session.parseError)
        XCTAssertNil(session.transcriptURL)
        XCTAssertEqual(session.byteSize, 2)
        XCTAssertTrue(result.bodyByID.isEmpty)
    }

    private func makeLog(in home: URL, id: String, full: Bool) throws -> URL {
        let logs = home.appendingPathComponent("brain/\(id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let log = logs.appendingPathComponent(full ? "transcript_full.jsonl" : "transcript.jsonl")
        let text = """
        {"type":"SYSTEM_MESSAGE","content":"hidden system"}
        {"type":"USER_INPUT","created_at":"2026-09-10T01:02:03Z","content":"<USER_REQUEST>问一个问题</USER_REQUEST><ADDITIONAL_METADATA>hidden</ADDITIONAL_METADATA>"}
        {"type":"PLANNER_RESPONSE","thinking":"hidden","model":"demo-model","tool_calls":[{"name":"hidden"}]}
        {"type":"GENERIC","content":"hidden tool output"}
        {"type":"PLANNER_RESPONSE","content":"answerneedle","thinking":"hidden"}
        {"type":"USER_INPUT","content":
        """
        try text.write(to: log, atomically: true, encoding: .utf8)
        return log
    }

    private func makeDatabase(in home: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let url = home.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT,
            workspace_uris TEXT,
            last_modified_time TEXT,
            parent_conversation_id TEXT
        );
        INSERT INTO conversation_summaries
        VALUES
            ('\(id)', '会话标题', '["file:///tmp/My%20Project"]', '2026-09-10 01:02:04.123+00:00', ''),
            ('child', '子任务', '[]', NULL, '\(id)');
        CREATE TABLE conversations_fts (conversation_id TEXT, archived INTEGER);
        INSERT INTO conversations_fts VALUES ('\(id)', 1);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }
}
