import Foundation
import SQLite3

/// 只备份目标会话的行，不复制整个共享库，也不读凭证表。
struct SessionRowBackup: Codable, Equatable {
    enum Value: Codable, Hashable {
        case null
        case integer(Int64)
        case number(Double)
        case text(Data)
        case blob(Data)

        var string: String? {
            if case .text(let data) = self { return String(data: data, encoding: .utf8) }
            return nil
        }
    }

    struct Table: Codable, Equatable {
        let name: String
        let key: String
        let columns: [String]
        let rows: [[Value]]
    }

    let database: URL
    let identity: String
    let schema: Int64
    let tables: [Table]
}

final class SessionDatabase {
    private typealias Value = SessionRowBackup.Value
    private let db: OpaquePointer
    private let path: URL
    private let record: SessionRecord
    private let identity: String
    private var committed = false

    init(url: URL, record: SessionRecord) throws {
        self.path = url
        self.record = record
        identity = try SafeArtifact.identity(url)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        // 只规范化已校验的父目录（macOS 的 /var 指向 /private/var），文件本身仍禁止跟随链接。
        guard let resolved = realpath(url.deletingLastPathComponent().path, nil) else { throw ManagementError.unsafe }
        defer { free(resolved) }
        let file = String(cString: resolved) + "/" + url.lastPathComponent
        guard sqlite3_open_v2(file, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw ManagementError("无法打开已配置的会话库，未创建或替换数据库。")
        }
        db = handle
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA trusted_schema = OFF")
        // 不等待其他写入者，也不在锁冲突后自动重试删除。
        try execute("BEGIN IMMEDIATE")
        guard try SafeArtifact.identity(url) == identity else { throw TrashError.sourceChanged(url.path) }
    }

    deinit {
        if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        sqlite3_close(db)
    }

    func commit() throws {
        guard try SafeArtifact.identity(path) == identity else { throw TrashError.sourceChanged(path.path) }
        try execute("COMMIT")
        committed = true
    }

    private var failure: ManagementError {
        ManagementError("会话库操作已停止：\(String(cString: sqlite3_errmsg(db)))")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    private func query(_ sql: String, _ values: [Value] = []) throws -> [[Value]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .null: status = sqlite3_bind_null(stmt, position)
            case .integer(let n): status = sqlite3_bind_int64(stmt, position, n)
            case .number(let n): status = sqlite3_bind_double(stmt, position, n)
            case .text(let data):
                status = (data + Data([0])).withUnsafeBytes {
                    sqlite3_bind_text(stmt, position, $0.baseAddress?.assumingMemoryBound(to: CChar.self),
                                      Int32(data.count), transient)
                }
            case .blob(let data):
                status = data.isEmpty ? sqlite3_bind_zeroblob(stmt, position, 0) : data.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, position, $0.baseAddress, Int32(data.count), transient)
                }
            }
            guard status == SQLITE_OK else { throw failure }
        }
        var rows: [[Value]] = []
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure }
            var row: [Value] = []
            for i in 0..<sqlite3_column_count(stmt) {
                let type = sqlite3_column_type(stmt, i)
                switch type {
                case SQLITE_INTEGER: row.append(.integer(sqlite3_column_int64(stmt, i)))
                case SQLITE_FLOAT: row.append(.number(sqlite3_column_double(stmt, i)))
                case SQLITE_NULL: row.append(.null)
                default:
                    let pointer = sqlite3_column_blob(stmt, i)
                    let count = Int(sqlite3_column_bytes(stmt, i))
                    let bytes = pointer.map { Data(bytes: $0, count: count) } ?? Data()
                    row.append(type == SQLITE_TEXT ? .text(bytes) : .blob(bytes))
                }
            }
            rows.append(row)
        }
    }

    private var id: Value { .text(Data(record.nativeSessionID.utf8)) }

    private func columns(_ table: String) throws -> [String] {
        let names = try query("PRAGMA table_info(\"\(table)\")").compactMap { $0[1].string }
        guard names.allSatisfy({ $0.range(of: #"^[a-zA-Z_][a-zA-Z_0-9]*$"#, options: .regularExpression) != nil }) else {
            throw ManagementError("无法识别数据库列，已停止操作。")
        }
        return names
    }

    private func hasRows(_ table: String, _ key: String) throws -> Bool {
        try !query("SELECT 1 FROM \"\(table)\" WHERE \"\(key)\" = ? LIMIT 1", [id]).isEmpty
    }

    private func layout() throws -> [(String, String)] {
        switch record.provider {
        case .opencode:
            if try columns("session").contains("parent_id"), try hasRows("session", "parent_id") {
                throw ManagementError("该 OpenCode 会话包含子会话，请先处理子会话。")
            }
            return [
                ("session", "id"), ("message", "session_id"), ("part", "session_id"),
                ("todo", "session_id"), ("session_share", "session_id")
            ]
        case .antigravity:
            if try columns("conversation_summaries").contains("parent_conversation_id"),
               try hasRows("conversation_summaries", "parent_conversation_id") {
                throw ManagementError("该 Antigravity 会话关联子任务，已停止操作。")
            }
            return [("conversation_summaries", "conversation_id"), ("conversations_fts", "conversation_id")]
        case .codex:
            let edges = try columns("thread_spawn_edges")
            let keys = ["parent_thread_id", "child_thread_id"]
            guard edges.isEmpty || keys.allSatisfy(edges.contains) else {
                throw ManagementError("无法识别 Codex 父子关联表，已停止操作。")
            }
            for key in keys where !edges.isEmpty {
                if try hasRows("thread_spawn_edges", key) { throw ManagementError("Codex 存在父子会话关联。") }
            }
            return [("threads", "id"), ("thread_dynamic_tools", "thread_id"), ("stage1_outputs", "thread_id")]
        default: throw ManagementError("此来源不使用共享会话库。")
        }
    }

    private func isFTS(_ name: String) throws -> Bool {
        let sql = try query(
            "SELECT sql FROM sqlite_schema WHERE type = 'table' AND name = ?", [.text(Data(name.utf8))]
        ).first?.first?.string?.lowercased() ?? ""
        guard sql.contains("virtual table") else { return false }
        guard sql.contains("using fts5"), sql.range(of: #"content\s*="#, options: .regularExpression) == nil else {
            throw ManagementError("不支持的全文索引，已停止操作。")
        }
        return true
    }

    func snapshot(restoring: Bool = false) throws -> SessionRowBackup {
        let layout = try layout()
        if record.provider == .opencode {
            // 阻止错误关联的 part 被一起带走，或留下无法恢复的悬空消息。
            let inconsistent = try query("""
                SELECT 1
                FROM part AS p
                LEFT JOIN message AS m ON m.id = p.message_id
                WHERE (p.session_id = ? OR m.session_id = ?)
                  AND (m.id IS NULL OR m.session_id IS NOT p.session_id)
                LIMIT 1
                """, [id, id])
            guard inconsistent.isEmpty else { throw ManagementError("OpenCode 消息关联不完整，已停止操作。") }
        }
        // 除了外键级联，还要阻止没有约束的未知关联表留下孤立数据。
        let keys = Set(layout.map { $0.1 }).subtracting(["id"])
        let known = Set(layout.map { $0.0 })
        let refs = try query("""
            SELECT s.name, c.name
            FROM sqlite_schema AS s
            JOIN pragma_table_info(s.name) AS c
            WHERE s.type = 'table'
              AND c.name IN ('session_id', 'conversation_id', 'thread_id')
            """)
        for pair in refs {
            guard let table = pair[0].string, let key = pair[1].string, keys.contains(key),
                  !known.contains(table) else { continue }
            guard !["credential", "credentials", "auth"].contains(table.lowercased()) else {
                throw ManagementError("关联表涉及凭证，拒绝读取或修改。")
            }
            guard table.range(of: #"^[A-Za-z_][A-Za-z_0-9]*$"#, options: .regularExpression) != nil,
                  try !hasRows(table, key) else {
                throw ManagementError("存在未支持的关联表 \(table)，已停止操作。")
            }
        }
        guard case .integer(let schema) = try query("PRAGMA schema_version").first?.first else { throw failure }
        var tables: [SessionRowBackup.Table] = []
        for (index, pair) in layout.enumerated() {
            let (name, key) = pair
            var fields = try columns(name)
            if name == "conversations_fts", try isFTS(name) {
                // 保留 FTS 的行标识；外部内容表与无内容索引不支持独立恢复。
                fields.insert("rowid", at: 0)
            }
            if fields.isEmpty && index > 0 && !(record.provider == .opencode && index <= 2) { continue }
            if name != "conversations_fts", try isFTS(name) { throw ManagementError.unsafe }
            guard fields.contains(key) else { throw ManagementError("不支持的表结构：\(name)，未修改数据库。") }
            let triggers = try query("""
                SELECT 1 FROM sqlite_schema
                WHERE type = 'trigger' AND tbl_name = ?
                LIMIT 1
                """, [.text(Data(name.utf8))])
            guard triggers.isEmpty else { throw ManagementError("表 \(name) 含自动触发器，请用原客户端管理。") }
            let projection = fields.map { "\"\($0)\"" }.joined(separator: ", ")
            let rows = try query("SELECT \(projection) FROM \"\(name)\" WHERE \"\(key)\" = ?", [id])
            guard let owner = fields.firstIndex(of: key), rows.allSatisfy({ $0[owner] == id }) else {
                throw ManagementError("库内会话标识与选中会话不完全一致。")
            }
            if restoring {
                guard rows.isEmpty else { throw TrashError.restoreConflict(name) }
            } else {
                if index == 0 {
                    guard rows.count == 1 else { throw ManagementError("会话不存在或 ID 不唯一。") }
                    try validateOwner(fields, rows[0])
                }
                for field in ["time_updated", "time_created", "updated_at", "last_modified_time"] {
                    guard let i = fields.firstIndex(of: field) else { continue }
                    for row in rows {
                        let date: Date?
                        switch row[i] {
                        case .integer(let n): date = SessionScanner.parseTimestamp(n)
                        case .number(let n): date = SessionScanner.parseTimestamp(n)
                        default: date = SessionScanner.parseTimestamp(row[i].string)
                        }
                        if let date, Date().timeIntervalSince(date) < 120 { throw ManagementError.active }
                    }
                }
            }
            tables.append(.init(name: name, key: key, columns: fields, rows: rows))
        }
        return SessionRowBackup(database: path, identity: identity, schema: schema, tables: tables)
    }

    private func validateOwner(_ fields: [String], _ row: [Value]) throws {
        func field(_ name: String) -> String? {
            fields.firstIndex(of: name).flatMap { row[$0].string }
        }
        if record.provider == .codex {
            guard let rollout = field("rollout_path"),
                  URL(fileURLWithPath: rollout).standardizedFileURL.path == record.transcriptURL?.standardizedFileURL.path else {
                throw ManagementError("Codex 索引和日志路径不一致。")
            }
        }
        if record.provider == .opencode {
            if let directory = field("directory"), directory != record.cwd {
                throw ManagementError("OpenCode 工作目录已改变。")
            }
            if let i = fields.firstIndex(of: "time_updated"), case .integer(let raw) = row[i],
               let modified = SessionScanner.millisDate(raw), let previous = record.lastActivityAt,
               abs(modified.timeIntervalSince(previous)) > 0.001 {
                throw ManagementError("OpenCode 会话已变化，请刷新后核对。")
            }
        }
        if field("parent_id")?.isEmpty == false || field("parent_conversation_id")?.isEmpty == false {
            throw ManagementError("子会话需要由原客户端处理。")
        }
    }

    func checkCodexArchive() throws {
        let fields = try columns("thread_spawn_edges")
        guard fields.contains("parent_thread_id"), fields.contains("child_thread_id") else {
            throw ManagementError("无法核对 Codex 的父子关系，已停止同步。")
        }
        _ = try snapshot()
        try commit()
    }

    func update(_ change: SourceChange) throws {
        let snapshot = try snapshot()
        let table: String
        let field: String
        let key: String
        let value: Value
        switch (record.provider, change) {
        case (.opencode, .title(let title)):
            (table, field, key) = ("session", "title", "id")
            value = .text(Data(title.utf8))
        case (.opencode, .archive(let archived)):
            (table, field, key) = ("session", "time_archived", "id")
            value = archived ? .integer(Int64(Date().timeIntervalSince1970 * 1000)) : .null
        case (.antigravity, .title(let title)):
            (table, field, key) = ("conversation_summaries", "title", "conversation_id")
            value = .text(Data(title.utf8))
        case (.antigravity, .archive(let archived)):
            (table, field, key) = ("conversations_fts", "archived", "conversation_id")
            value = .integer(archived ? 1 : 0)
        default:
            throw ManagementError.unsafe
        }
        guard let target = snapshot.tables.first(where: { $0.name == table }),
              target.columns.contains(field), target.rows.count == 1 else {
            throw ManagementError("没有可唯一定位的来源字段，请使用本机整理。")
        }
        _ = try query("""
            UPDATE OR ABORT "\(table)"
            SET "\(field)" = ?
            WHERE "\(key)" = ?
            """, [value, id])
        guard sqlite3_changes(db) == 1 else { throw failure }
    }

    func remove(_ backup: SessionRowBackup) throws {
        // 依赖表先删；未预期的级联变更会触发整个事务回滚。
        for table in backup.tables.reversed() where !table.rows.isEmpty {
            let internalIndex = try isFTS(table.name)
            let before = sqlite3_total_changes64(db)
            _ = try query("DELETE FROM \"\(table.name)\" WHERE \"\(table.key)\" = ?", [id])
            guard sqlite3_changes(db) == table.rows.count,
                  internalIndex || sqlite3_total_changes64(db) - before == table.rows.count else {
                throw ManagementError("检测到额外关联变更，已阻止级联删除。")
            }
        }
    }

    func restore(_ backup: SessionRowBackup) throws {
        let empty = try snapshot(restoring: true)
        guard empty.database.managementPath == backup.database.managementPath, empty.identity == backup.identity,
              empty.schema == backup.schema, empty.tables.count == backup.tables.count else {
            throw ManagementError("数据库文件或结构已改变，备份已保留。")
        }
        for (live, saved) in zip(empty.tables, backup.tables) {
            guard live.name == saved.name, live.key == saved.key, live.columns == saved.columns,
                  let index = live.columns.firstIndex(of: live.key) else {
                throw ManagementError("数据库结构不匹配。")
            }
            let fields = live.columns.map { "\"\($0)\"" }.joined(separator: ", ")
            let marks = Array(repeating: "?", count: live.columns.count).joined(separator: ", ")
            for row in saved.rows {
                guard row.count == live.columns.count, row[index] == id else {
                    throw ManagementError("备份行不属于当前会话。")
                }
                _ = try query("INSERT OR ABORT INTO \"\(live.name)\" (\(fields)) VALUES (\(marks))", row)
                guard sqlite3_changes(db) == 1 else { throw failure }
            }
            // 提交前逐列核对，包含 NULL、二进制和重复行；不要求 SQLite 返回顺序固定。
            let restored = try query("SELECT \(fields) FROM \"\(live.name)\" WHERE \"\(live.key)\" = ?", [id])
            guard counts(restored) == counts(saved.rows) else { throw TrashError.verificationFailed(live.name) }
        }
    }

    private func counts(_ rows: [[Value]]) -> [[Value]: Int] {
        rows.reduce(into: [:]) { result, row in
            result[row, default: 0] += 1
        }
    }
}
