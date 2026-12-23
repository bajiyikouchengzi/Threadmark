import Foundation

enum AntigravityReader {
    private struct Entry {
        var title: String?
        var cwd: String?
        var modified: Date?
        var archived = false
        var isEmptyPlaceholder = false
        var transcript: URL?
        var container: URL?
    }

    struct Inspection {
        var turns: [TranscriptTurn] = []
        var model: String?
    }

    private struct LogInfo: Codable {
        var title: String?
        var createdAt: Date?
        var model: String?
        var messageCount: Int?
    }

    static func sessions(
        roots: [URL],
        includeBodies: Bool,
        maxBodyBytes: Int,
        cache: ScanCache = ScanCache()
    ) -> ForeignScanResult {
        var result = ForeignScanResult()
        var entries: [String: Entry] = [:]
        var children: Set<String> = []
        for root in roots {
            readSummaries(
                root: root,
                cache: cache,
                entries: &entries,
                children: &children,
                errors: &result.errors
            )
            collectFiles(root: root, entries: &entries)
        }

        // 多个客户端可能缓存同一会话；先按原生 ID 合并，再解析一次正文。
        for (id, entry) in entries where !children.contains(id) {
            // CLI 会预建空会话容器；有日志时仍允许从日志恢复信息。
            if entry.isEmptyPlaceholder && entry.transcript == nil { continue }
            if Task.isCancelled { break }
            var info = LogInfo()
            let revision = entry.transcript.map { $0.path + ":" + ScanCache.stamp($0) }
            if let url = entry.transcript, let revision {
                let limit = includeBodies ? min(maxBodyBytes, 2_000_000) : 128 * 1024
                info = cache.header(url, stamp: "\(revision):\(limit)") {
                    let log = inspect(url: url, maxBytes: limit)
                    let first = log.turns.first { $0.role == "user" }
                    return LogInfo(
                        title: first.map { TranscriptText.summarize($0.text) },
                        createdAt: SessionScanner.parseTimestamp(log.turns.first?.timestamp),
                        model: log.model,
                        messageCount: log.turns.count
                    )
                }
            }
            let title = entry.title ?? info.title
            let file = entry.container ?? entry.transcript
            let values = try? file?.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let record = SessionRecord(
                id: SessionProvider.antigravity.storageID(id),
                provider: .antigravity,
                source: .external,
                title: title ?? "Antigravity · \(id.prefix(8))",
                cwd: entry.cwd,
                projectName: SessionScanner.projectName(from: entry.cwd),
                model: info.model,
                effort: nil,
                createdAt: info.createdAt,
                lastActivityAt: entry.modified ?? values?.contentModificationDate,
                byteSize: Int64(values?.fileSize ?? 0),
                messageCount: info.messageCount,
                completedTurns: nil,
                isArchived: entry.archived,
                isFavorite: false,
                tags: [],
                gitBranch: nil,
                desktopSessionId: nil,
                cliSessionId: id,
                metaURL: nil,
                transcriptURL: entry.transcript,
                parseError: entry.transcript == nil ? "未找到消息日志，仅显示会话信息" : nil,
                titleSource: entry.title == nil ? "transcript" : "summary",
                containerURL: entry.container
            )
            result.sessions.append(record)
            let limit = includeBodies ? maxBodyBytes : 0
            _ = cache.needsBody(record, limit: limit, revision: revision)
            if cache.changedBodies.contains(record.id) {
                let log = TranscriptStream.index(record, limit: limit, cache: cache)
                if !log.isEmpty { result.bodies[record.id] = log }
            }
        }
        return result
    }

    private struct Summary: Codable {
        let id: String
        let title: String?
        let modified: Date?
        let cwd: String?
        let archived: Bool
        let isChild: Bool
        let placeholder: Bool
    }

    private static func readSummaries(
        root: URL,
        cache: ScanCache,
        entries: inout [String: Entry],
        children: inout Set<String>,
        errors: inout [String]
    ) {
        let url = root.appendingPathComponent("conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let summaries: [Summary]
        do {
            summaries = try cache.header(url, stamp: ScanCache.databaseStamp(url)) {
                try loadDatabase(path: url.path)
            }
        } catch {
            errors.append("Antigravity 摘要库读取失败：\(url.path)")
            return
        }
        for item in summaries {
            let id = item.id
            // 子代理也有独立日志，不能在扫描 brain 目录时重新加入列表。
            if item.isChild {
                children.insert(id)
                continue
            }
            var entry = entries[id] ?? Entry()
            if item.placeholder {
                if entry.modified == nil && entry.title == nil {
                    entries[id, default: Entry()].isEmptyPlaceholder = true
                }
                continue
            }
            entry.isEmptyPlaceholder = false
            let newer = (item.modified ?? .distantPast) > (entry.modified ?? .distantPast)
            if newer || entry.title == nil { entry.title = item.title ?? entry.title }
            if newer || entry.cwd == nil { entry.cwd = item.cwd ?? entry.cwd }
            if newer || entry.modified == nil {
                entry.modified = item.modified
                entry.archived = item.archived
            }
            entries[id] = entry
        }
    }

    private static func loadDatabase(path: String) throws -> [Summary] {
        let fm = FileManager.default
        // 离线 WAL 库可能没有共享内存文件；有活动 WAL 时仍需读取未合并的记录。
        let immutable = !fm.fileExists(atPath: path + "-wal")
        guard let db = ReadOnlySQLite(path: path, immutable: immutable),
              let columns = db.query("PRAGMA table_info(conversation_summaries)") else {
            throw CocoaError(.fileReadUnknown)
        }
        let names = Set(columns.compactMap { $0.string(1) })
        let fields = [
            "title", "workspace_uris", "last_modified_time", "parent_conversation_id",
            "preview", "step_count"
        ].map { names.contains($0) ? $0 : "NULL" }
        guard let rows = db.query("""
            SELECT conversation_id, \(fields.joined(separator: ", "))
            FROM conversation_summaries
            """) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let archived = db.query("""
            SELECT DISTINCT conversation_id
            FROM conversations_fts
            WHERE archived = 1
            """) ?? []
        let archivedIDs = Set(archived.compactMap { $0.string(0) })
        return rows.compactMap { row in
            guard let id = row.string(0) else { return nil }
            let title = row.string(1) ?? row.string(5).map(TranscriptText.summarize)
            let timestamp = row.string(3)?.replacingOccurrences(of: " ", with: "T")
            return Summary(
                id: id,
                title: title,
                modified: SessionScanner.parseTimestamp(timestamp),
                cwd: workspace(row.string(2)),
                archived: archivedIDs.contains(id),
                isChild: row.string(4) != nil,
                placeholder: row.int64(6) == 0 && title == nil
            )
        }
    }

    private static func workspace(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let paths = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? [raw]
        for path in paths {
            if path.hasPrefix("/") { return path }
            if let url = URL(string: path), url.isFileURL,
               url.host == nil || url.host == "" || url.host == "localhost" {
                return url.path
            }
        }
        return nil
    }

    private static func collectFiles(root: URL, entries: inout [String: Entry]) {
        let fm = FileManager.default
        let brain = root.appendingPathComponent("brain", isDirectory: true)
        let directories = (try? fm.contentsOfDirectory(
            at: brain,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for directory in directories {
            let logs = directory.appendingPathComponent(".system_generated/logs", isDirectory: true)
            let candidates = ["transcript_full.jsonl", "transcript.jsonl"]
                .map { logs.appendingPathComponent($0) }
            guard let log = candidates.first(where: { fileSize($0) > 0 }) else { continue }
            let id = directory.lastPathComponent
            if newerFile(log, than: entries[id]?.transcript) {
                entries[id, default: Entry()].transcript = log
            }
        }

        // 单会话容器仅用于体积统计和 Finder 定位，不解析二进制内容或打包共享库。
        let conversations = root.appendingPathComponent("conversations", isDirectory: true)
        let files = (try? fm.contentsOfDirectory(
            at: conversations,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for file in files where ["db", "pb"].contains(file.pathExtension) {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil, fileSize(file) > 0 else { continue }
            if newerFile(file, than: entries[id]?.container) {
                entries[id, default: Entry()].container = file
            }
        }
    }

    private static func fileSize(_ url: URL) -> Int {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true ? values?.fileSize ?? 0 : 0
    }

    private static func newerFile(_ url: URL, than existing: URL?) -> Bool {
        guard let existing else { return true }
        let new = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let old = try? existing.resourceValues(forKeys: [.contentModificationDateKey])
        return (new?.contentModificationDate ?? .distantPast) > (old?.contentModificationDate ?? .distantPast)
    }

    private struct Step: Decodable {
        let type: String
        let content: String?
        let createdAt: String?
        let model: String?

        enum CodingKeys: String, CodingKey {
            case type, content, model
            case createdAt = "created_at"
        }
    }

    static func inspect(url: URL?, maxBytes: Int) -> Inspection {
        var result = Inspection()
        guard let url, maxBytes > 0, let handle = try? FileHandle(forReadingFrom: url) else {
            return result
        }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: maxBytes)
        let decoder = JSONDecoder()
        // 仅取公开消息字段，跳过工具输出、思考过程、系统消息和未写完的尾行。
        for line in data.split(separator: 0x0A) {
            guard let step = try? decoder.decode(Step.self, from: line) else { continue }
            if let model = step.model, !model.isEmpty { result.model = model }
            if let turn = turn(type: step.type, content: step.content, createdAt: step.createdAt) {
                result.turns.append(turn)
            }
        }
        return result
    }

    static func turn(type: String, content: String?, createdAt: String?) -> TranscriptTurn? {
        let role: String
        var text = content ?? ""
        switch type {
        case "USER_INPUT":
            role = "user"
            if let start = text.range(of: "<USER_REQUEST>") { text = String(text[start.upperBound...]) }
            if let end = text.range(of: "</USER_REQUEST>") ?? text.range(of: "<ADDITIONAL_METADATA>") {
                text = String(text[..<end.lowerBound])
            }
        case "PLANNER_RESPONSE":
            role = "assistant"
        default:
            return nil
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : TranscriptTurn(role: role, text: text, timestamp: createdAt)
    }
}
