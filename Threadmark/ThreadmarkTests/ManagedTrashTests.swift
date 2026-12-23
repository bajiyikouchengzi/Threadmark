import SQLite3
import XCTest
@testable import Threadmark

/// 所有路径均显式指向当前用例的唯一临时目录；不启动客户端或读取真实会话。
final class ManagedTrashTests: XCTestCase {
    private var root: URL!
    private var config: AppSettings!
    private var trash: URL { root.appendingPathComponent("Trash") }
    private let id = "22222222-2222-4222-8222-222222222222"
    private let fm = FileManager.default
    private let old = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("ManagedTrash-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        config = AppSettings.detectDefaults()
        config.claudeConfigDir = root.path
        config.claudeDesktopSupportDir = root.path
        config.scanBothDesktopVariants = false
        config.codexHome = root.appendingPathComponent("codex").path
        config.grokHome = root.appendingPathComponent("grok").path
        config.openCodeDatabase = root.appendingPathComponent("opencode.db").path
        config.antigravityHome = root.appendingPathComponent("gemini").path
        config.watchForChanges = false
        XCTAssertTrue(AppPaths.testing)
        XCTAssertTrue(AppPaths.supportRoot.path.hasPrefix(fm.temporaryDirectory.path))
    }

    override func tearDownWithError() throws {
        if let root, root.lastPathComponent.hasPrefix("ManagedTrash-"),
           root.deletingLastPathComponent().path == fm.temporaryDirectory.path {
            try fm.removeItem(at: root)
        }
    }

    private func write(_ text: String, _ path: String) throws -> URL {
        let file = root.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try age(file)
        return file
    }

    private func age(_ url: URL) throws {
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }

    private func scan() -> [SessionRecord] {
        SessionScanner.scan(settings: config, includeBodies: true).sessions
    }

    private func sql(_ file: URL, _ statement: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        if sqlite3_exec(db, statement, nil, nil, nil) != SQLITE_OK {
            throw ManagementError(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func grok() throws -> URL {
        let folder = "grok/sessions/project/\(id)"
        _ = try write("""
            {"info":{"id":"\(id)","cwd":"/tmp/demo"},"generated_title":"demo","updated_at":1700000000}
            """, folder + "/summary.json")
        _ = try write(#"{"type":"user","content":"Hello"}"#, folder + "/chat_history.jsonl")
        _ = try write("{}", folder + "/usage.json")
        _ = try write("extra", folder + "/.hidden")
        let directory = root.appendingPathComponent(folder)
        try age(directory)
        return directory
    }

    private func codex() throws -> URL {
        try write("""
            {"type":"session_meta","payload":{"id":"\(id)","cwd":"/tmp/demo"}}
            {"type":"response_item","payload":{"role":"user","type":"message","content":"question"}}
            """, "codex/sessions/2026/01/02/rollout-demo-\(id).jsonl")
    }

    private func openCode() throws -> URL {
        let db = config.openCodeDatabaseURL
        try sql(db, """
            CREATE TABLE project (id TEXT PRIMARY KEY, name TEXT, worktree TEXT);
            CREATE TABLE session (
                id TEXT PRIMARY KEY, project_id TEXT, title TEXT, model TEXT, directory TEXT,
                time_created INTEGER, time_updated INTEGER, time_archived INTEGER, parent_id TEXT
            );
            CREATE TABLE message (
                id TEXT PRIMARY KEY, session_id TEXT REFERENCES session(id) ON DELETE CASCADE,
                data TEXT, time_created INTEGER
            );
            CREATE TABLE part (
                id TEXT PRIMARY KEY, message_id TEXT REFERENCES message(id) ON DELETE CASCADE,
                session_id TEXT, data TEXT, time_created INTEGER
            );
            CREATE TABLE todo (session_id TEXT, content BLOB, priority REAL);
            CREATE TABLE credential (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO credential VALUES ('1','test-only');
            INSERT INTO project VALUES ('demo','example','/tmp/demo');
            INSERT INTO session VALUES
                ('s','demo','target',NULL,'/tmp/demo',1000,2000,NULL,NULL),
                ('other','demo','other',NULL,'/tmp/demo',1000,2000,NULL,NULL);
            INSERT INTO message VALUES ('msg','s','{"role":"user"}',3000);
            INSERT INTO part VALUES ('p','msg','s','{"type":"text","text":"hello"}',4000);
            INSERT INTO todo VALUES ('s',X'000102ff',1.25);
            """)
        return db
    }

    func testCodexRolloutAndStateRestoreAcrossRestart() throws {
        let file = try codex()
        let db = root.appendingPathComponent("codex/state_5.sqlite")
        try sql(db, """
            CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('\(id)','\(file.path)',1700000000);
            CREATE TABLE thread_dynamic_tools (thread_id TEXT, tool TEXT);
            INSERT INTO thread_dynamic_tools VALUES ('\(id)','fixture');
            """)
        let record = try XCTUnwrap(scan().first)
        let original = try Data(contentsOf: file)
        try TrashService(root: trash).moveToTrash(record, settings: config)
        XCTAssertFalse(SafeArtifact.exists(file))
        XCTAssertTrue(scan().isEmpty)
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT id FROM threads")?.count, 0)
        try TrashService(root: trash).restore(record.id, settings: config)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(scan().first?.id, record.id)
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT tool FROM thread_dynamic_tools")?.count, 1)
    }

    func testUnknownCodexEdgeLayoutStopsBeforeMovingRollout() throws {
        let file = try codex()
        let db = root.appendingPathComponent("codex/state_5.sqlite")
        try sql(db, """
            CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('\(id)','\(file.path)',1700000000);
            CREATE TABLE thread_spawn_edges (parent TEXT, child TEXT);
            INSERT INTO thread_spawn_edges VALUES ('\(id)','other');
            """)
        let record = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        XCTAssertThrowsError(try service.moveToTrash(record, settings: config))
        XCTAssertTrue(SafeArtifact.exists(file))
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT id FROM threads")?.count, 1)
        XCTAssertTrue(service.list().isEmpty)
    }

    func testClaudeReplacementMarkerRemainsUntouched() throws {
        let meta = try write("""
            {"sessionId":"local_\(id)","cliSessionId":"\(id)","title":"demo"}
            """, "claude-code-sessions/local_\(id).json")
        let record = try XCTUnwrap(scan().first { $0.provider == .claude })
        let service = TrashService(root: trash)
        let entry = try service.moveToTrash(record, settings: config)
        let marker = meta.deletingLastPathComponent().appendingPathComponent("deleted_\(id)")
        let saved = root.appendingPathComponent("saved-marker")
        try fm.moveItem(at: marker, to: saved)
        try Data().write(to: marker)
        let replacement = try SafeArtifact.identity(marker)
        XCTAssertThrowsError(try service.restore(entry.id, settings: config))
        XCTAssertFalse(SafeArtifact.exists(meta))
        XCTAssertEqual(try SafeArtifact.identity(marker), replacement)
        XCTAssertEqual(service.list().count, 1)
        try fm.moveItem(at: marker, to: root.appendingPathComponent("replacement"))
        try fm.moveItem(at: saved, to: marker)
        try service.restore(entry.id, settings: config)
        XCTAssertTrue(SafeArtifact.exists(meta))
        XCTAssertFalse(SafeArtifact.exists(marker))
    }

    func testGrokIncludesHiddenFilesAndNeverOverwritesReplacement() throws {
        let folder = try grok()
        let hash = try SafeArtifact.digest(folder)
        let service = TrashService(root: trash)
        let record = try XCTUnwrap(scan().first)
        try service.moveToTrash(record, settings: config)
        XCTAssertFalse(SafeArtifact.exists(folder))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertThrowsError(try service.restore(record.id, settings: config))
        XCTAssertTrue(SafeArtifact.exists(folder))
        XCTAssertEqual(service.list().count, 1)
        try fm.removeItem(at: folder)
        try service.restore(record.id, settings: config)
        XCTAssertEqual(try SafeArtifact.digest(folder), hash)
        XCTAssertTrue(service.list().isEmpty)
    }

    func testOpenCodeRestoresOnlySessionRowsAndPreservesTypedValues() throws {
        let db = try openCode()
        let service = TrashService(root: trash)
        let item = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        let entry = try service.moveToTrash(item, settings: config)
        XCTAssertEqual(scan().map(\.nativeSessionID), ["other"])
        let rows = try JSONDecoder().decode(
            SessionRowBackup.self,
            from: Data(contentsOf: entry.trashDirectory.appendingPathComponent("rows.json"))
        )
        XCTAssertFalse(rows.tables.contains { $0.name == "credential" || $0.name == "project" })
        try sql(db, "UPDATE session SET title = 'new' WHERE id = 'other'")
        try service.restore(item.id, settings: config)
        let restored = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        XCTAssertEqual(TranscriptStream.allTurns(restored).first?.text, "hello")
        let read = try XCTUnwrap(ReadOnlySQLite(path: db.path))
        XCTAssertEqual(read.query("SELECT title FROM session WHERE id = 'other'")?.first?.string(0), "new")
        XCTAssertEqual(read.query("SELECT hex(content) FROM todo WHERE priority = 1.25")?.first?.string(0), "000102FF")
        XCTAssertEqual(read.query("SELECT value FROM credential")?.first?.string(0), "test-only")
    }

    func testOpenCodePrimaryKeyConflictRollsBackAllRestoredRows() throws {
        let db = try openCode()
        let service = TrashService(root: trash)
        let item = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        try service.moveToTrash(item, settings: config)
        try sql(db, "INSERT INTO message VALUES ('msg','other','{}',123)")
        XCTAssertThrowsError(try service.restore(item.id, settings: config))
        XCTAssertEqual(scan().map(\.nativeSessionID), ["other"])
        XCTAssertEqual(service.list().count, 1)
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT session_id FROM message")?.first?.string(0), "other")
    }

    func testAntigravityDatabaseContainerAndBrainRoundTrip() throws {
        let file = try write("fixture", "gemini/antigravity/conversations/\(id).pb")
        let log = try write("""
            {"type":"USER_INPUT","content":"question","created_at":"2023-11-10T12:00:00Z"}
            """, "gemini/antigravity/brain/\(id)/.system_generated/logs/transcript.jsonl")
        let brain = root.appendingPathComponent("gemini/antigravity/brain/\(id)")
        try age(log.deletingLastPathComponent())
        try age(brain.appendingPathComponent(".system_generated"))
        try age(brain)
        let db = root.appendingPathComponent("gemini/antigravity/conversation_summaries.db")
        try sql(db, """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY, title TEXT, parent_conversation_id TEXT,
                last_modified_time TEXT
            );
            CREATE TABLE conversations_fts (conversation_id TEXT, archived INTEGER);
            INSERT INTO conversation_summaries VALUES ('\(id)','demo',NULL,'2023-11-10T12:00:00Z');
            INSERT INTO conversations_fts VALUES ('\(id)',1);
            """)
        let item = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        try service.moveToTrash(item, settings: config)
        XCTAssertTrue(scan().isEmpty)
        XCTAssertFalse(SafeArtifact.exists(brain))
        XCTAssertFalse(SafeArtifact.exists(file))
        try service.restore(item.id, settings: config)
        XCTAssertTrue(SafeArtifact.exists(log))
        XCTAssertTrue(SafeArtifact.exists(file))
        XCTAssertEqual(scan().first?.title, "demo")
        XCTAssertEqual(scan().first?.isArchived, true)
    }

    func testRejectionOfActiveTamperedAndLinkedFiles() throws {
        let folder = try grok()
        let item = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        let usage = folder.appendingPathComponent("usage.json")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: usage.path)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        try age(usage)
        let link = folder.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        try age(folder)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        XCTAssertTrue(SafeArtifact.exists(usage))
        try fm.removeItem(at: link)
        try age(folder)
        let entry = try service.moveToTrash(item, settings: config)
        let copy = entry.trashDirectory.appendingPathComponent("copy-0/.hidden")
        try "other".write(to: copy, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try service.restore(entry.id, settings: config))
        XCTAssertThrowsError(try service.purge(entry.id))
        XCTAssertEqual(service.list().count, 1)
    }

    func testUnknownCascadeAndChildAreBlocked() throws {
        let db = try openCode()
        let item = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        let service = TrashService(root: trash)
        try sql(db, "UPDATE session SET parent_id = 's' WHERE id = 'other'")
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        try sql(db, """
            UPDATE session SET parent_id = NULL;
            CREATE TABLE extra (session_id TEXT REFERENCES session(id) ON DELETE CASCADE);
            INSERT INTO extra VALUES ('s');
            """)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        XCTAssertEqual(scan().count, 2)
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT * FROM extra")?.count, 1)
        XCTAssertTrue(service.list().isEmpty)
    }

    func testDuplicateCodexAndChangedRootRefuseOperation() throws {
        let file = try codex()
        let other = root.appendingPathComponent("codex/archived_sessions/rollout-copy-\(id).jsonl")
        let item = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: file, to: other)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        try fm.removeItem(at: other)
        try service.moveToTrash(item, settings: config)
        var changed = config!
        changed.codexHome = root.appendingPathComponent("different").path
        XCTAssertThrowsError(try service.restore(item.id, settings: changed))
        XCTAssertEqual(service.list().count, 1)
        try service.restore(item.id, settings: config)
        XCTAssertTrue(SafeArtifact.exists(file))
    }

    func testMetadataChangesPreserveOtherSourcesAndRequireExplicitSync() throws {
        let folder = try grok()
        let db = try openCode()
        let before = try SafeArtifact.digest(folder)
        let records = scan()
        let item = try XCTUnwrap(records.first { $0.nativeSessionID == "s" })
        let grokRecord = try XCTUnwrap(records.first { $0.provider == .grok })
        try SourceChange.title("new 'title'").apply(to: item, settings: config)
        try SourceChange.archive(true).apply(to: item, settings: config)
        let changed = try XCTUnwrap(scan().first { $0.id == item.id })
        XCTAssertEqual(changed.title, "new 'title'")
        XCTAssertTrue(changed.isArchived)
        XCTAssertEqual(try SafeArtifact.digest(folder), before)
        try SourceChange.archive(false).apply(to: changed, settings: config)
        XCTAssertFalse(try XCTUnwrap(scan().first { $0.id == item.id }).isArchived)
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT title FROM session WHERE id = 'other'")?.first?.string(0), "other")
        try SourceChange.title("Grok 标题").apply(to: grokRecord, settings: config)
        XCTAssertEqual(scan().first { $0.provider == .grok }?.title, "Grok 标题")
        XCTAssertThrowsError(try SourceChange.archive(true).apply(to: grokRecord, settings: config))
        XCTAssertTrue(SafeArtifact.exists(folder.appendingPathComponent("usage.json")))
    }

    func testCodexUsesMetadataProtocolAndDoesNotLaunchRealClientInTests() throws {
        _ = try codex()
        _ = try write(
            "{\"id\":\"\(id)\",\"thread_name\":\"custom\"}",
            "codex/session_index.jsonl"
        )
        let item = try XCTUnwrap(scan().first)
        XCTAssertEqual(item.title, "custom")
        let title = CodexMetadataClient.request(.title("demo"), id: id)
        XCTAssertEqual(title["method"] as? String, "thread/name/set")
        XCTAssertEqual(title["params"] as? [String: String], ["name": "demo", "threadId": id])
        XCTAssertEqual(CodexMetadataClient.request(.archive(true), id: id)["method"] as? String, "thread/archive")
        XCTAssertEqual(CodexMetadataClient.request(.archive(false), id: id)["method"] as? String, "thread/unarchive")
        XCTAssertThrowsError(try SourceChange.title("demo").apply(to: item, settings: config))
        XCTAssertThrowsError(try SourceChange.archive(true).apply(to: item, settings: config))
    }

    func testDatabaseLockAndSchemaChangePreserveOriginalOrBackup() throws {
        let db = try openCode()
        let service = TrashService(root: trash)
        let item = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &connection), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        sqlite3_close(connection)
        XCTAssertEqual(scan().count, 2)
        let receipt = try service.moveToTrash(item, settings: config)
        try sql(db, "ALTER TABLE session ADD COLUMN new_field TEXT")
        XCTAssertThrowsError(try service.restore(item.id, settings: config))
        XCTAssertTrue(SafeArtifact.exists(receipt.trashDirectory.appendingPathComponent("rows.json")))
        XCTAssertEqual(scan().count, 1)
        XCTAssertEqual(service.list().count, 1)
    }

    func testRollbackAfterFileMoveAndNoOverwriteDuringRollback() throws {
        let folder = try grok()
        let item = try XCTUnwrap(scan().first)
        let source = try ManagedSource(item, settings: config)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let backup = try ManagedBackup(source: source, directory: trash, rows: nil)
        let oldDigest = try SafeArtifact.digest(folder)
        XCTAssertThrowsError(try backup.transfer(in: trash, restoring: false) {
            throw ManagementError("模拟提交失败")
        })
        XCTAssertEqual(try SafeArtifact.digest(folder), oldDigest)
        XCTAssertThrowsError(try backup.transfer(in: trash, restoring: false) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            throw ManagementError("模拟写入冲突")
        }) { error in
            guard case TrashError.incompleteRollback = error else { return XCTFail("必须保留冲突副本") }
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        XCTAssertEqual(try SafeArtifact.digest(trash.appendingPathComponent("original-0")), oldDigest)
        XCTAssertEqual(try SafeArtifact.digest(trash.appendingPathComponent("copy-0")), oldDigest)
    }

    func testCorruptManifestBlocksNewDeletion() throws {
        let folder = try grok()
        let record = try XCTUnwrap(scan().first)
        let manifest = try write("invalid", "Trash/manifest.json")
        let service = TrashService(root: trash)
        XCTAssertThrowsError(try service.moveToTrash(record, settings: config))
        XCTAssertTrue(SafeArtifact.exists(folder))
        XCTAssertEqual(try String(contentsOf: manifest, encoding: .utf8), "invalid")
    }

    func testBusyTrashRejectsMoveWithoutChangingSource() throws {
        let directory = try grok()
        let item = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        let lock = open(trash.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(lock, 0)
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try service.moveToTrash(item, settings: config))
        XCTAssertTrue(SafeArtifact.exists(directory))
        XCTAssertTrue(service.list().isEmpty)
    }

    func testRollbackLeavesReplacementAtItsPath() throws {
        let original = try grok()
        let item = try XCTUnwrap(scan().first)
        let source = try ManagedSource(item, settings: config)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let backup = try ManagedBackup(source: source, directory: trash, rows: nil)
        let held = trash.appendingPathComponent("original-0")
        let displaced = root.appendingPathComponent("displaced")
        XCTAssertThrowsError(try backup.transfer(in: trash, restoring: false) {
            try fm.moveItem(at: held, to: displaced)
            try fm.createDirectory(at: held, withIntermediateDirectories: false)
            throw ManagementError("模拟提交冲突")
        }) { error in
            guard case TrashError.incompleteRollback = error else { return XCTFail("应保留现场") }
        }
        XCTAssertTrue(SafeArtifact.exists(held))
        XCTAssertFalse(SafeArtifact.exists(original))
        XCTAssertEqual(try SafeArtifact.digest(displaced), try SafeArtifact.digest(trash.appendingPathComponent("copy-0")))
    }

    func testClaudeCorruptionStopsRestorePurgeAndExpiry() throws {
        let file = try write("{}\n", "projects/demo/\(id).jsonl")
        let item = try XCTUnwrap(scan().first { $0.provider == .claude })
        let entry = try TrashService(root: trash).moveToTrash(item, settings: config)
        let copy = entry.trashDirectory.appendingPathComponent("copy-0")
        try Data("[]\n".utf8).write(to: copy)
        let service = TrashService(root: trash)
        XCTAssertThrowsError(try service.restore(item.id, settings: config))
        XCTAssertThrowsError(try service.purge(item.id))
        service.purgeExpired(retentionDays: 1, now: entry.trashedAt.addingTimeInterval(2 * 86_400))
        XCTAssertFalse(SafeArtifact.exists(file))
        XCTAssertTrue(SafeArtifact.exists(copy))
        XCTAssertEqual(service.list().count, 1)
    }

    func testChangedReceiptDateCannotForceExpiry() throws {
        _ = try write("{}\n", "projects/demo/\(id).jsonl")
        let item = try XCTUnwrap(scan().first { $0.provider == .claude })
        var entry = try TrashService(root: trash).moveToTrash(item, settings: config)
        entry.trashedAt = old
        try JSONEncoder().encode([entry]).write(to: trash.appendingPathComponent("managed-v1.json"))
        let service = TrashService(root: trash)
        service.purgeExpired(retentionDays: 1)
        XCTAssertTrue(SafeArtifact.exists(entry.trashDirectory))
        XCTAssertThrowsError(try service.purge(item.id))
    }

    func testVerifiedClaudeBackupCanExpire() throws {
        _ = try write("{}\n", "projects/demo/\(id).jsonl")
        let item = try XCTUnwrap(scan().first { $0.provider == .claude })
        let entry = try TrashService(root: trash).moveToTrash(item, settings: config)
        let service = TrashService(root: trash)
        service.purgeExpired(retentionDays: 1, now: entry.trashedAt.addingTimeInterval(2 * 86_400))
        XCTAssertTrue(service.list().isEmpty)
        XCTAssertFalse(SafeArtifact.exists(entry.trashDirectory))
    }

    func testLegacyClaudeBackupIsManualOnlyAndRestorable() throws {
        let file = try write("{}\n", "projects/demo/\(id).jsonl")
        let item = try XCTUnwrap(scan().first { $0.provider == .claude })
        let folder = trash.appendingPathComponent("session-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        let entry = TrashedSession(id: item.id, original: item, trashedAt: old, trashDirectory: folder)
        try JSONEncoder().encode([entry]).write(to: trash.appendingPathComponent("manifest.json"))
        let service = TrashService(root: trash)
        service.purgeExpired(retentionDays: 1)
        XCTAssertEqual(service.list().count, 1)
        try service.restore(item.id, settings: config)
        XCTAssertEqual(try Data(contentsOf: file), Data("{}\n".utf8))
    }

    func testManagedTrashDoesNotExpireAndPurgeOnlyRemovesBackup() throws {
        let folder = try grok()
        let item = try XCTUnwrap(scan().first)
        let entry = try TrashService(root: trash).moveToTrash(item, settings: config)
        XCTAssertFalse(SafeArtifact.exists(trash.appendingPathComponent("manifest.json")))
        let service = TrashService(root: trash)
        service.purgeExpired(retentionDays: 1, now: entry.trashedAt.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(service.list().count, 1)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try service.purge(item.id)
        XCTAssertTrue(SafeArtifact.exists(folder))
        XCTAssertFalse(SafeArtifact.exists(entry.trashDirectory))
        XCTAssertTrue(service.list().isEmpty)
    }

    func testAntigravityMetadataFTSAndContainerOnlyRestore() throws {
        let file = try write("session", "gemini/antigravity/conversations/\(id).pb")
        let db = root.appendingPathComponent("gemini/antigravity/conversation_summaries.db")
        try sql(db, """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY, title TEXT, parent_conversation_id TEXT
            );
            CREATE VIRTUAL TABLE conversations_fts USING fts5(conversation_id, archived, text);
            INSERT INTO conversation_summaries VALUES ('\(id)','before',NULL);
            INSERT INTO conversations_fts(rowid, conversation_id, archived, text) VALUES (42,'\(id)',1,'message');
            """)
        let item = try XCTUnwrap(scan().first)
        try SourceChange.title("after").apply(to: item, settings: config)
        try SourceChange.archive(false).apply(to: item, settings: config)
        XCTAssertEqual(scan().first?.title, "after")
        XCTAssertEqual(scan().first?.isArchived, false)
        let service = TrashService(root: trash)
        try service.moveToTrash(item, settings: config)
        XCTAssertTrue(scan().isEmpty)
        try service.restore(item.id, settings: config)
        XCTAssertTrue(SafeArtifact.exists(file))
        XCTAssertEqual(ReadOnlySQLite(path: db.path)?.query("SELECT text FROM conversations_fts WHERE rowid = 42")?.first?.string(0), "message")
    }

    func testInterruptedReceiptProtectedFromRestoreAndPurge() throws {
        _ = try grok()
        let item = try XCTUnwrap(scan().first)
        var entry = try TrashService(root: trash).moveToTrash(item, settings: config)
        entry.managed?.pending = true
        try JSONEncoder().encode([entry]).write(to: trash.appendingPathComponent("managed-v1.json"))
        let service = TrashService(root: trash)
        XCTAssertThrowsError(try service.restore(item.id, settings: config))
        XCTAssertThrowsError(try service.purge(item.id))
        XCTAssertTrue(SafeArtifact.exists(entry.trashDirectory.appendingPathComponent("receipt.json")))
        XCTAssertTrue(SafeArtifact.exists(entry.trashDirectory.appendingPathComponent("copy-0")))
    }

    func testStaleManifestAndTamperedRowsCannotBeCommitted() throws {
        let file = try openCode()
        let record = try XCTUnwrap(scan().first { $0.nativeSessionID == "s" })
        let stale = TrashService(root: trash)
        let service = TrashService(root: trash)
        let entry = try service.moveToTrash(record, settings: config)
        let other = try XCTUnwrap(scan().first)
        XCTAssertThrowsError(try stale.moveToTrash(other, settings: config))
        let backup = entry.trashDirectory.appendingPathComponent("rows.json")
        try Data("[]".utf8).write(to: backup)
        XCTAssertThrowsError(try service.restore(record.id, settings: config))
        XCTAssertThrowsError(try service.purge(record.id))
        XCTAssertTrue(SafeArtifact.exists(file))
        XCTAssertEqual(scan().map(\.id), [other.id])
        XCTAssertEqual(service.list().count, 1)
    }

    func testReplacedSourceDirectoryAndWrongRootAreRejected() throws {
        let directory = try grok()
        let record = try XCTUnwrap(scan().first)
        let service = TrashService(root: trash)
        let temporary = root.appendingPathComponent("replacement")
        try fm.moveItem(at: directory, to: temporary)
        try fm.createSymbolicLink(at: directory, withDestinationURL: temporary)
        XCTAssertThrowsError(try service.moveToTrash(record, settings: config))
        XCTAssertTrue(SafeArtifact.exists(temporary.appendingPathComponent("summary.json")))
        XCTAssertTrue(service.list().isEmpty)
    }

    @MainActor
    func testLocalChangesAndHiddenSearchDoNotTouchSource() async throws {
        let directory = try grok()
        let baseline = try SafeArtifact.digest(directory)
        let store = SettingsStore()
        store.settings = config
        let state = AppState(
            settingsStore: store,
            indexStore: IndexStore(url: root.appendingPathComponent("local-index.sqlite")),
            overlayStore: OverlayStore(url: root.appendingPathComponent("local-overlay.json")),
            trashService: TrashService(root: trash)
        )
        for _ in 0..<100 {
            if !state.isScanning && state.sessions.contains(where: { $0.provider == .grok }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let original = try XCTUnwrap(state.sessions.first { $0.provider == .grok })
        state.rename(sessionID: original.id, to: "local title")
        state.setArchived(sessionID: original.id, archived: true)
        let edited = try XCTUnwrap(state.sessions.first { $0.id == original.id })
        XCTAssertTrue(edited.isArchived)
        XCTAssertEqual(edited.title, "local title")
        state.setHidden([edited], hidden: true)
        let results = await state.lookup("local title", includeBody: false)
        XCTAssertTrue(results.sessions.isEmpty)
        XCTAssertTrue(state.summary.recent.isEmpty)
        XCTAssertEqual(state.hiddenSessions.count, 1)
        state.setHidden([edited], hidden: false)
        XCTAssertEqual(state.sessions.first?.title, "local title")
        XCTAssertEqual(try SafeArtifact.digest(directory), baseline)
    }

    @MainActor
    func testBatchPreservesActiveAndUnselectedSessionsAndRestoresAfterRefresh() async throws {
        let codexFile = try codex()
        let grokFolder = try grok()
        let database = try openCode()
        let container = try write("fixture", "gemini/antigravity/conversations/\(id).pb")
        let active = try write("""
            {"type":"user","content":"active session"}
            """, "projects/demo/active.jsonl")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: active.path)
        let settings = SettingsStore()
        settings.settings = config
        let service = TrashService(root: trash)
        let state = AppState(
            settingsStore: settings,
            indexStore: IndexStore(url: root.appendingPathComponent("batch-index.sqlite")),
            overlayStore: OverlayStore(url: root.appendingPathComponent("batch-overlays.json")),
            trashService: service
        )

        func waitForIndex(_ count: Int) async throws {
            for _ in 0..<250 {
                if !state.managingSources && !state.isScanning && state.sessions.count == count { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("索引未完成：\(state.managementReport ?? state.statusMessage ?? "无状态")")
        }

        try await waitForIndex(6)
        let selected = state.sessions.filter { $0.nativeSessionID != "other" }
        XCTAssertEqual(selected.count, 5)
        state.moveToTrash(selected)
        try await waitForIndex(2)
        XCTAssertEqual(state.trashed.count, 4)
        XCTAssertTrue(SafeArtifact.exists(active))
        XCTAssertTrue(SafeArtifact.exists(database))
        XCTAssertEqual(Set(state.sessions.map(\.nativeSessionID)), ["active", "other"])
        XCTAssertTrue(state.managementReport?.contains("未处理 1 项") == true)
        XCTAssertFalse(SafeArtifact.exists(codexFile))
        XCTAssertFalse(SafeArtifact.exists(grokFolder))
        XCTAssertFalse(SafeArtifact.exists(container))

        let removed = state.trashed
        for (index, entry) in removed.enumerated() {
            state.restoreFromTrash(id: entry.id)
            try await waitForIndex(3 + index)
        }
        XCTAssertTrue(state.trashed.isEmpty)
        XCTAssertTrue(SafeArtifact.exists(codexFile))
        XCTAssertTrue(SafeArtifact.exists(grokFolder))
        XCTAssertTrue(SafeArtifact.exists(container))
        XCTAssertTrue(SafeArtifact.exists(active))
    }
}
