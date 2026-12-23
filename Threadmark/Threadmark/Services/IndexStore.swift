import Foundation
import SQLite3

/// Lightweight SQLite + FTS5 index for session metadata and body search.
/// Uses the system SQLite (no third-party deps) to stay lightweight.
final class IndexStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "csm.index", qos: .userInitiated)
    private let path: String

    init(url: URL = AppPaths.indexDB) {
        path = url.path
        openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func openAndMigrate() {
        if sqlite3_open(path, &db) != SQLITE_OK {
            db = nil
            return
        }
        exec("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS sessions (
          id TEXT PRIMARY KEY,
          source TEXT,
          title TEXT,
          cwd TEXT,
          project_name TEXT,
          model TEXT,
          effort TEXT,
          created_at REAL,
          last_activity_at REAL,
          byte_size INTEGER,
          message_count INTEGER,
          completed_turns INTEGER,
          is_archived INTEGER,
          git_branch TEXT,
          desktop_session_id TEXT,
          cli_session_id TEXT,
          meta_path TEXT,
          transcript_path TEXT,
          parse_error TEXT,
          title_source TEXT
        );
        CREATE TABLE IF NOT EXISTS scan_cache (
          key TEXT PRIMARY KEY,
          stamp TEXT NOT NULL,
          payload TEXT NOT NULL
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS sessions_fts USING fts5(
          id UNINDEXED,
          title,
          cwd,
          body,
          tokenize = 'unicode61'
        );
        CREATE INDEX IF NOT EXISTS idx_sessions_activity ON sessions(last_activity_at DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_cwd ON sessions(cwd);
        """)
        if !hasColumn("provider") {
            exec("ALTER TABLE sessions ADD COLUMN provider TEXT")
        }
        if !hasColumn("container_path") {
            exec("ALTER TABLE sessions ADD COLUMN container_path TEXT")
        }
    }

    private func hasColumn(_ name: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(sessions)", -1, &statement, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let cString = sqlite3_column_text(statement, 1), String(cString: cString) == name {
                return true
            }
        }
        return false
    }

    func scanCache() -> ScanCache {
        queue.sync {
            var entries: [String: ScanCache.Entry] = [:]
            var statement: OpaquePointer?
            let sql = "SELECT key, stamp, payload FROM scan_cache"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                return ScanCache()
            }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                let key = String(cString: sqlite3_column_text(statement, 0))
                entries[key] = ScanCache.Entry(
                    stamp: String(cString: sqlite3_column_text(statement, 1)),
                    payload: String(cString: sqlite3_column_text(statement, 2))
                )
            }
            return ScanCache(previous: entries)
        }
    }

    /// 首次升级对齐 sessions 和 FTS 的 rowid；之后只写入发生变化的行。
    @discardableResult
    func apply(_ result: ScanResult, cache: ScanCache) -> Bool {
        queue.sync {
            guard !Task.isCancelled, exec("BEGIN IMMEDIATE") else { return false }
            var committed = false
            defer {
                if !committed { exec("ROLLBACK") }
            }

            let initial = cache.previous.isEmpty
            if initial {
                guard exec("DELETE FROM sessions; DELETE FROM sessions_fts; DELETE FROM scan_cache") else {
                    return false
                }
            }
            let incoming = Set(result.sessions.map(\.id))
            let old = Dictionary(uniqueKeysWithValues: allSessionsLocked().map { ($0.id, $0) })
            for id in old.keys where !incoming.contains(id) {
                guard deleteLocked(id: id) else { return false }
            }
            for record in result.sessions {
                if Task.isCancelled { return false }
                let dirty = initial || cache.changedBodies.contains(record.id) || old[record.id] == nil
                if !dirty, let existing = old[record.id], metadataMatches(existing, record) { continue }
                let body = dirty ? result.bodyByID[record.id, default: ""] : nil
                guard insertLocked(record, body: body) else { return false }
            }

            for key in cache.previous.keys where cache.current[key] == nil {
                guard exec("DELETE FROM scan_cache WHERE key = \(sqlString(key))") else { return false }
            }
            for (key, value) in cache.current where cache.previous[key] != value {
                guard exec("""
                    INSERT OR REPLACE INTO scan_cache (key, stamp, payload)
                    VALUES (\(sqlString(key)), \(sqlString(value.stamp)), \(sqlString(value.payload)))
                    """) else { return false }
            }
            guard !Task.isCancelled else { return false }
            committed = exec("COMMIT")
            return committed
        }
    }

    func replaceAll(_ sessions: [SessionRecord], bodyByID: [String: String]) {
        let result = ScanResult(sessions: sessions, bodyByID: bodyByID, errors: [])
        apply(result, cache: ScanCache())
    }

    func upsert(_ session: SessionRecord, body: String?) {
        queue.sync {
            guard exec("BEGIN") else { return }
            if !insertLocked(session, body: body) || !exec("COMMIT") { exec("ROLLBACK") }
        }
    }

    func delete(id: String) {
        queue.sync {
            guard exec("BEGIN") else { return }
            if !deleteLocked(id: id) || !exec("COMMIT") { exec("ROLLBACK") }
        }
    }

    private func deleteLocked(id: String) -> Bool {
        let quoted = sqlString(id)
        return exec("""
            DELETE FROM sessions_fts
            WHERE rowid = (SELECT rowid FROM sessions WHERE id = \(quoted));
            DELETE FROM sessions WHERE id = \(quoted);
            DELETE FROM scan_cache WHERE key = \(sqlString("body:" + id));
            DELETE FROM scan_cache WHERE key = \(sqlString("roles:" + id));
            """)
    }

    func allSessions() -> [SessionRecord] {
        queue.sync { allSessionsLocked() }
    }

    private func allSessionsLocked() -> [SessionRecord] {
        var result: [SessionRecord] = []
        let sql = """
        SELECT id, source, title, cwd, project_name, model, effort,
               created_at, last_activity_at, byte_size, message_count, completed_turns,
               is_archived, git_branch, desktop_session_id, cli_session_id,
               meta_path, transcript_path, parse_error, title_source,
               provider, container_path
        FROM sessions
        ORDER BY COALESCE(last_activity_at, created_at, 0) DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let s = rowToSession(stmt) { result.append(s) }
        }
        return result
    }

    func usageSamples(ids: Set<String>? = nil) -> [String: [UsageSample]] {
        if ids?.isEmpty == true { return [:] }
        return queue.sync {
            // 监听触发时仅解码变更的会话，启动时才读取完整用量。
            let restriction = ids.map { keys in
                let values = keys.map { sqlString("body:" + $0) }.joined(separator: ", ")
                return "AND key IN (\(values))"
            } ?? ""
            let sql = """
            SELECT substr(key, 6), payload
            FROM scan_cache
            WHERE key LIKE 'body:%' AND payload <> ''
              \(restriction)
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(stmt) }
            var rows: [String: [UsageSample]] = [:]
            let decoder = JSONDecoder()
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let data = Data(bytes: sqlite3_column_blob(stmt, 1), count: Int(sqlite3_column_bytes(stmt, 1)))
                rows[id] = try? decoder.decode([UsageSample].self, from: data)
            }
            return rows
        }
    }

    func searchMeta(query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return queue.sync {
            let literal = "lower(" + sqlString(q) + ")"
            return selectIDs("""
                SELECT id
                FROM sessions
                WHERE instr(lower(title), \(literal)) > 0
                   OR instr(lower(cwd), \(literal)) > 0
                   OR instr(lower(project_name), \(literal)) > 0
                   OR instr(lower(id), \(literal)) > 0
                ORDER BY COALESCE(last_activity_at, 0) DESC
                """)
        }
    }

    /// FTS 支持词前缀；对中文词中间、路径、标点和代码片段，另按字面子串匹配。
    func searchFullText(query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let hits = snippets(query: q)
        return Array(Set(hits.keys).union(searchMeta(query: q)))
    }

    func snippets(for criteria: SessionQuery, pattern: SearchPattern) -> [String: String] {
        guard criteria.needsBody, pattern.valid else { return [:] }
        let role = criteria.scope.role
        if role == nil && !criteria.sensitive && !criteria.regex { return snippets(query: criteria.text) }

        // 使用独立的只读连接，不让逐条正则匹配阻塞后台索引和会话列表。
        var connection: OpaquePointer?
        guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return [:]
        }
        defer { sqlite3_close(connection) }
        let sql = """
            SELECT f.id, f.body, r.payload
            FROM sessions_fts AS f
            LEFT JOIN scan_cache AS r ON r.key = 'roles:' || f.id
            WHERE f.body <> ''
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result: [String: String] = [:]
        let decoder = JSONDecoder()
        while !Task.isCancelled && sqlite3_step(statement) == SQLITE_ROW {
            guard let data = sqlite3_column_blob(statement, 1) else { continue }
            let bytes = UnsafeRawBufferPointer(start: data, count: Int(sqlite3_column_bytes(statement, 1)))
            let sizes: [Int]
            if let raw = sqlite3_column_blob(statement, 2) {
                let json = Data(bytes: raw, count: Int(sqlite3_column_bytes(statement, 2)))
                sizes = (try? decoder.decode([Int].self, from: json)) ?? []
            } else {
                sizes = role == nil ? [bytes.count] : []
            }
            var start = 0
            for size in sizes {
                guard !Task.isCancelled, size != Int.min, abs(size) <= bytes.count - start else { break }
                let end = start + abs(size)
                defer { start = end + 1 }
                if let role, (size > 0) != (role == "user") { continue }
                let text = String(decoding: bytes[start..<end], as: UTF8.self)
                guard let match = pattern.first(in: text) else { continue }
                let prefix = text.index(match.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
                let id = String(cString: sqlite3_column_text(statement, 0))
                result[id] = text[prefix...].prefix(96).replacingOccurrences(of: "\n", with: " ")
                break
            }
        }
        return result
    }

    func snippets(query: String) -> [String: String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [:] }
        return queue.sync {
            guard !Task.isCancelled else { return [:] }
            var result: [String: String] = [:]
            var stmt: OpaquePointer?
            // instr 不会把用户输入的 % 和 _ 当作通配符，也不要求中文有分词边界。
            let sql = """
                SELECT id, substr(body, max(1, pos - 24), 96)
                FROM (
                    SELECT id, body, instr(lower(body), lower(\(sqlString(q)))) AS pos
                    FROM sessions_fts
                )
                WHERE pos > 0
                """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(stmt) }
            while !Task.isCancelled && sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let snippet = String(cString: sqlite3_column_text(stmt, 1))
                result[id] = snippet.replacingOccurrences(of: "\n", with: " ")
            }

            // 保留原有多关键词检索，不让标点被 FTS 忽略后产生大量假命中。
            let words = q.split(whereSeparator: \.isWhitespace)
            if !Task.isCancelled, words.count > 1, words.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber } }) {
                let match = "body : (" + ftsQuery(from: q) + ")"
                let ids = selectIDs("""
                    SELECT id FROM sessions_fts
                    WHERE sessions_fts MATCH \(sqlString(match))
                    """)
                for id in ids where result[id] == nil { result[id] = "正文中包含多个关键词" }
            }
            return result
        }
    }

    // MARK: - Internals

    private func metadataMatches(_ saved: SessionRecord, _ current: SessionRecord) -> Bool {
        // Date 和 SQLite REAL 使用不同的时间原点，往返转换会丢失亚微秒精度。
        // 文件变化由纳秒级指纹判断，只有元数据比较允许这一浮点误差。
        var normalized = saved
        if let a = saved.createdAt, let b = current.createdAt, abs(a.timeIntervalSince(b)) < 0.000001 {
            normalized.createdAt = b
        }
        if let a = saved.lastActivityAt, let b = current.lastActivityAt, abs(a.timeIntervalSince(b)) < 0.000001 {
            normalized.lastActivityAt = b
        }
        return normalized == current
    }

    private func insertLocked(_ s: SessionRecord, body: String?) -> Bool {
        let id = sqlString(s.id)
        let rowID = "(SELECT rowid FROM sessions WHERE id = \(id))"
        let sql = """
        INSERT OR REPLACE INTO sessions (
          rowid, id, source, title, cwd, project_name, model, effort,
          created_at, last_activity_at, byte_size, message_count, completed_turns,
          is_archived, git_branch, desktop_session_id, cli_session_id,
          meta_path, transcript_path, parse_error, title_source,
          provider, container_path
        ) VALUES (
          \(rowID), \(id),
          \(sqlString(s.source.rawValue)),
          \(sqlString(s.title)),
          \(sqlString(s.cwd)),
          \(sqlString(s.projectName)),
          \(sqlString(s.model)),
          \(sqlString(s.effort)),
          \(sqlDouble(s.createdAt)),
          \(sqlDouble(s.lastActivityAt)),
          \(s.byteSize),
          \(sqlInt(s.messageCount)),
          \(sqlInt(s.completedTurns)),
          \(s.isArchived ? 1 : 0),
          \(sqlString(s.gitBranch)),
          \(sqlString(s.desktopSessionId)),
          \(sqlString(s.cliSessionId)),
          \(sqlString(s.metaURL?.path)),
          \(sqlString(s.transcriptURL?.path)),
          \(sqlString(s.parseError)),
          \(sqlString(s.titleSource)),
          \(sqlString(s.provider.rawValue)),
          \(sqlString(s.containerURL?.path))
        );
        """
        guard exec(sql) else { return false }
        // nil 表示仅修改元数据；空字符串才表示清除已建立的正文。
        let content = body.map { sqlString($0) }
            ?? "COALESCE((SELECT body FROM sessions_fts WHERE rowid = \(rowID)), '')"
        return exec("""
            INSERT OR REPLACE INTO sessions_fts (rowid, id, title, cwd, body)
            VALUES (\(rowID), \(id), \(sqlString(s.title)), \(sqlString(s.cwd)), \(content))
            """)
    }

    private func selectIDs(_ sql: String) -> [String] {
        var ids: [String] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) {
                ids.append(String(cString: c))
            }
        }
        return ids
    }

    private func rowToSession(_ stmt: OpaquePointer?) -> SessionRecord? {
        guard let stmt else { return nil }
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            let s = String(cString: c)
            return s.isEmpty ? nil : s
        }
        func date(_ i: Int32) -> Date? {
            if sqlite3_column_type(stmt, i) == SQLITE_NULL { return nil }
            let v = sqlite3_column_double(stmt, i)
            if v == 0 { return nil }
            return Date(timeIntervalSince1970: v)
        }
        func intOpt(_ i: Int32) -> Int? {
            if sqlite3_column_type(stmt, i) == SQLITE_NULL { return nil }
            return Int(sqlite3_column_int64(stmt, i))
        }

        guard let id = text(0) else { return nil }
        let source = SessionSource(rawValue: text(1) ?? "") ?? .codeJsonl
        let provider = SessionProvider(rawValue: text(20) ?? "") ?? .claude
        return SessionRecord(
            id: id,
            provider: provider,
            source: source,
            title: text(2) ?? "",
            cwd: text(3),
            projectName: text(4),
            model: text(5),
            effort: text(6),
            createdAt: date(7),
            lastActivityAt: date(8),
            byteSize: sqlite3_column_int64(stmt, 9),
            messageCount: intOpt(10),
            completedTurns: intOpt(11),
            isArchived: sqlite3_column_int(stmt, 12) != 0,
            isFavorite: false,
            tags: [],
            gitBranch: text(13),
            desktopSessionId: text(14),
            cliSessionId: text(15),
            metaURL: text(16).map { URL(fileURLWithPath: $0) },
            transcriptURL: text(17).map { URL(fileURLWithPath: $0) },
            parseError: text(18),
            titleSource: text(19),
            containerURL: text(21).map { URL(fileURLWithPath: $0) }
        )
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "sqlite error \(rc)"
            if let err { sqlite3_free(err) }
            #if DEBUG
            print("[IndexStore] SQL error: \(message)")
            #endif
            AuditLog.write("index.sql.error \(message)")
            return false
        }
        return true
    }

    private func sqlString(_ value: String?) -> String {
        guard let value else { return "NULL" }
        let escaped = value
            .replacingOccurrences(of: "\0", with: " ")
            .replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }

    private func sqlDouble(_ date: Date?) -> String {
        guard let date else { return "NULL" }
        return String(date.timeIntervalSince1970)
    }

    private func sqlInt(_ value: Int?) -> String {
        guard let value else { return "NULL" }
        return String(value)
    }

    private func ftsQuery(from raw: String) -> String {
        let parts = raw
            .split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "-" })
            .map(String.init)
            .filter { !$0.isEmpty }
        if parts.isEmpty { return raw }
        // AND together token prefixes; quote tokens containing special chars simply by stripping.
        return parts.map { token -> String in
            let cleaned = token.replacingOccurrences(of: "\"", with: "")
            if cleaned.isEmpty { return "" }
            return "\"\(cleaned)\"*"
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
