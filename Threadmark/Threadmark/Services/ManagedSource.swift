import Foundation
import CryptoKit

struct ManagementError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }

    static let active = ManagementError("最近两分钟仍有写入，请退出原客户端并稍后再试。")
    static let unsafe = ManagementError("来源路径、会话标识或文件类型不符合预期，已停止操作。")
    static let ambiguous = ManagementError("存在重复记录或无法确定唯一来源，请先在原客户端核对。")
}

extension URL {
    // Finder、目录枚举和 SQLite 可能分别返回 /var 与 /private/var。
    // 目标移入回收站后已不存在，不能依赖 standardizedFileURL 的存在性相关行为。
    var managementPath: String {
        let raw = path
        for prefix in ["/var/", "/tmp/"] where raw.hasPrefix(prefix) {
            return "/private" + raw
        }
        return raw
    }
}

enum SafeArtifact {
    static let fm = FileManager.default

    static func checkTestBoundary(_ urls: [URL]) throws {
        guard AppPaths.testing else { return }
        let sandbox = fm.temporaryDirectory.resolvingSymlinksInPath().managementPath + "/"
        for url in urls {
            guard url.resolvingSymlinksInPath().managementPath.hasPrefix(sandbox) else {
                throw ManagementError("测试进程只能处理系统临时目录下的模拟数据。")
            }
        }
    }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    static func identity(_ url: URL, allowDirectory: Bool = false) throws -> String {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw ManagementError.unsafe }
        let kind = info.st_mode & S_IFMT
        guard (kind == S_IFREG && info.st_nlink == 1) || (allowDirectory && kind == S_IFDIR) else {
            throw ManagementError.unsafe
        }
        return "\(info.st_dev):\(info.st_ino)"
    }

    static func validate(_ url: URL, below root: URL) throws {
        let base = root.managementPath
        let target = url.managementPath
        guard url.isFileURL, root.isFileURL, base != "/",
              !target.contains("\0"), !base.contains("\0"),
              !url.pathComponents.contains(".."), !root.pathComponents.contains(".."),
              target.hasPrefix(base + "/") else { throw ManagementError.unsafe }
        // 逐层拒绝软链接，包括指向合法会话的链接和悬空恢复目标。
        var current = target
        while true {
            var info = stat()
            if lstat(current, &info) == 0 {
                guard (info.st_mode & S_IFMT) != S_IFLNK else { throw ManagementError.unsafe }
            } else if errno != ENOENT {
                throw ManagementError.unsafe
            }
            if current == base { break }
            current = (current as NSString).deletingLastPathComponent
            guard current.count >= base.count else { throw ManagementError.unsafe }
        }
    }

    /// 包括隐藏文件和空目录；拒绝符号链接、硬链接和特殊文件，分块校验避免读入整份日志。
    static func digest(_ url: URL, rejectActive: Bool = false) throws -> Data {
        let before = ScanCache.stamp(url)
        let info = try fm.attributesOfItem(atPath: url.path)
        if rejectActive, let date = info[.modificationDate] as? Date, Date().timeIntervalSince(date) < 120 {
            throw ManagementError.active
        }
        var hash = SHA256()
        if info[.type] as? FileAttributeType == .typeDirectory {
            hash.update(data: Data([1]))
            let names = try fm.contentsOfDirectory(atPath: url.path).sorted()
            guard !names.contains(".git") else { throw ManagementError.unsafe }
            for name in names {
                hash.update(data: Data(name.utf8) + Data([0]))
                hash.update(data: try digest(url.appendingPathComponent(name), rejectActive: rejectActive))
            }
        } else {
            _ = try identity(url)
            hash.update(data: Data([0]))
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {
                hash.update(data: bytes)
            }
        }
        guard before == ScanCache.stamp(url) else { throw TrashError.sourceChanged(url.path) }
        return Data(hash.finalize())
    }

    static func moveExclusive(_ from: URL, to: URL) throws {
        // 同卷原子移动，禁止替换；不同卷或目标在检查后被创建时均失败关闭。
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw TrashError.restoreConflict(to.path) }
            if errno == EXDEV { throw ManagementError("来源与回收站不在同一卷，请改用隐藏。") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

/// 只从配置目录及已知文件布局生成操作计划，不接受任意索引路径。
struct ManagedSource: Codable, Hashable {
    var files: [URL] = []
    var database: URL?

    init(claudeFiles: [URL]) throws {
        guard !claudeFiles.isEmpty else { throw TrashError.noSourceFiles }
        try SafeArtifact.checkTestBoundary(claudeFiles)
        files = claudeFiles
    }

    init(_ record: SessionRecord, settings: AppSettings, restoring saved: ManagedSource? = nil) throws {
        let id = record.nativeSessionID
        guard record.source == .external, record.id == record.provider.storageID(id),
              !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\0") else {
            throw ManagementError.unsafe
        }
        if saved == nil {
            guard record.provider.isEnabled(in: settings) else { throw ManagementError("该数据源已停用，请重新扫描。") }
            if record.isRecentlyActive { throw ManagementError.active }
        }
        switch record.provider.management {
        case .rollout:
            try codex(record, home: settings.codexHomeURL, restoring: saved != nil)
        case .directory:
            try grok(record, home: settings.grokHomeURL, restoring: saved != nil)
        case .sessionRows:
            let db = settings.openCodeDatabaseURL
            guard record.containerURL?.managementPath == db.managementPath,
                  ["db", "sqlite", "sqlite3"].contains(db.pathExtension) else {
                throw ManagementError.unsafe
            }
            try SafeArtifact.validate(db, below: db.deletingLastPathComponent())
            database = db
        case .conversation:
            try antigravity(record, roots: settings.antigravityRoots, saved: saved)
        case .claudeFiles: throw ManagementError.unsafe
        }
        if let saved, saved.files.map(\.managementPath) != files.map(\.managementPath)
            || saved.database?.managementPath != database?.managementPath {
            throw ManagementError("数据源或原路径已改变，请先恢复原配置。")
        }
        guard !files.isEmpty || database != nil else { throw TrashError.noSourceFiles }
        try SafeArtifact.checkTestBoundary(files + [database].compactMap { $0 })
        for file in files {
            if saved == nil && !SafeArtifact.exists(file) { throw TrashError.noSourceFiles }
            if let path = record.projectID {
                let project = URL(fileURLWithPath: path).managementPath
                guard project != file.managementPath, !project.hasPrefix(file.managementPath + "/") else {
                    throw ManagementError.unsafe
                }
            }
            if saved != nil, SafeArtifact.exists(file) { throw TrashError.restoreConflict(file.path) }
            guard SafeArtifact.fm.fileExists(atPath: file.deletingLastPathComponent().path) else {
                throw ManagementError("原目录已不存在，请先检查来源路径。")
            }
        }
    }

    private mutating func codex(_ record: SessionRecord, home: URL, restoring: Bool) throws {
        let id = record.nativeSessionID
        guard let file = record.transcriptURL, UUID(uuidString: id) != nil,
              file.lastPathComponent.hasPrefix("rollout-"),
              [".jsonl", ".jsonl.zst"].contains(where: { file.lastPathComponent.hasSuffix("-" + id + $0) }) else {
            throw ManagementError.unsafe
        }
        try SafeArtifact.validate(file, below: home)
        let roots = ["sessions", "archived_sessions"].map { home.appendingPathComponent($0) }
        guard roots.contains(where: { file.managementPath.hasPrefix($0.managementPath + "/") }) else {
            throw ManagementError.unsafe
        }
        for root in roots where SafeArtifact.exists(root) {
            try SafeArtifact.validate(root, below: home)
            var failed = false
            guard let entries = SafeArtifact.fm.enumerator(
                at: root, includingPropertiesForKeys: nil, errorHandler: { _, _ in
                    failed = true
                    return false
                }
            ) else { throw ManagementError.unsafe }
            for case let other as URL in entries where other.lastPathComponent.contains(id) {
                if other.managementPath != file.managementPath && other.lastPathComponent.hasPrefix("rollout-") {
                    throw ManagementError.ambiguous
                }
            }
            if failed { throw ManagementError.unsafe }
        }
        if !restoring {
            _ = try SafeArtifact.identity(file)
            let attributes = try SafeArtifact.fm.attributesOfItem(atPath: file.path)
            guard let date = attributes[.modificationDate] as? Date, let indexed = record.lastActivityAt,
                  abs(date.timeIntervalSince(indexed)) < 0.001 else { throw TrashError.sourceChanged(file.path) }
            let header = TranscriptText.inspectCodex(url: file, maxBytes: 1_024 * 1_024)
            guard header.nativeID == id, header.cwd == record.cwd else { throw ManagementError.unsafe }
            if header.isSubagent { throw ManagementError("Codex 子会话需由原客户端处理。") }
        }
        files = [file]
        let states = try SafeArtifact.fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("state_") && $0.pathExtension == "sqlite" }
        guard states.count <= 1 else { throw ManagementError.ambiguous }
        if let db = states.first {
            guard db.lastPathComponent.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil else {
                throw ManagementError.unsafe
            }
            try SafeArtifact.validate(db, below: home)
            database = db
        }
    }

    private mutating func grok(_ record: SessionRecord, home: URL, restoring: Bool) throws {
        guard let meta = record.metaURL, meta.lastPathComponent == "summary.json" else {
            throw ManagementError.unsafe
        }
        let directory = meta.deletingLastPathComponent()
        try SafeArtifact.validate(meta, below: home)
        let chat = directory.appendingPathComponent("chat_history.jsonl")
        guard directory.lastPathComponent == record.nativeSessionID,
              directory.deletingLastPathComponent().deletingLastPathComponent().managementPath
                == home.appendingPathComponent("sessions").managementPath,
              record.transcriptURL == nil || record.transcriptURL?.managementPath == chat.managementPath else {
            throw ManagementError.unsafe
        }
        let projects = try SafeArtifact.fm.contentsOfDirectory(
            at: home.appendingPathComponent("sessions"), includingPropertiesForKeys: nil
        )
        for project in projects {
            guard (try project.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { continue }
            let candidate = project.appendingPathComponent(record.nativeSessionID)
            if candidate.managementPath != directory.managementPath, SafeArtifact.exists(candidate) {
                throw ManagementError.ambiguous
            }
        }
        if !restoring {
            _ = try SafeArtifact.identity(meta)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any]
            let info = json?["info"] as? [String: Any]
            guard info?["id"] as? String == record.nativeSessionID,
                  (info?["cwd"] as? String ?? record.cwd) == record.cwd else { throw ManagementError.unsafe }
        }
        files = [directory]
    }

    private mutating func antigravity(_ record: SessionRecord, roots: [URL], saved: ManagedSource?) throws {
        let id = record.nativeSessionID
        guard UUID(uuidString: id) != nil else { throw ManagementError.unsafe }
        for root in roots {
            let db = root.appendingPathComponent("conversation_summaries.db")
            if SafeArtifact.exists(db) {
                try SafeArtifact.validate(db, below: root)
                if saved?.database?.managementPath == db.managementPath {
                    database = db
                } else {
                    guard let reader = ReadOnlySQLite(path: db.path),
                          let rows = reader.query("""
                              SELECT conversation_id FROM conversation_summaries
                              WHERE conversation_id = '\(id)'
                              """) else { throw ManagementError.unsafe }
                    let columns = reader.query("PRAGMA table_info(conversation_summaries)") ?? []
                    if columns.contains(where: { $0.string(1) == "parent_conversation_id" }) {
                        guard let children = reader.query("""
                            SELECT 1 FROM conversation_summaries
                            WHERE parent_conversation_id = '\(id)'
                            LIMIT 1
                            """), children.isEmpty else {
                            throw ManagementError("其他客户端中存在关联子任务，请先核对。")
                        }
                    }
                    if !rows.isEmpty {
                        guard database == nil, saved == nil else { throw ManagementError.ambiguous }
                        database = db
                    }
                }
            }
            for relative in ["brain/\(id)", "conversations/\(id).db", "conversations/\(id).pb"] {
                let file = root.appendingPathComponent(relative)
                try SafeArtifact.validate(file, below: root)
                if file.pathExtension == "db" {
                    for ext in ["-wal", "-shm", "-journal"] where SafeArtifact.exists(URL(fileURLWithPath: file.path + ext)) {
                        throw ManagementError("会话容器仍有数据库日志，请先退出 Antigravity。")
                    }
                }
                if SafeArtifact.exists(file) || saved?.files.contains(where: { $0.managementPath == file.managementPath }) == true {
                    if saved == nil {
                        let info = try SafeArtifact.fm.attributesOfItem(atPath: file.path)
                        if relative.hasPrefix("brain/") {
                            guard info[.type] as? FileAttributeType == .typeDirectory,
                                  !SafeArtifact.exists(file.appendingPathComponent(".git")) else {
                                throw ManagementError.unsafe
                            }
                        } else {
                            _ = try SafeArtifact.identity(file)
                        }
                    }
                    files.append(file)
                }
            }
        }
        if let transcript = record.transcriptURL {
            guard files.contains(where: {
                transcript.managementPath.hasPrefix($0.managementPath + "/.system_generated/logs/")
            }) else {
                throw ManagementError.unsafe
            }
        }
        if let container = record.containerURL,
           !files.contains(where: { $0.managementPath == container.managementPath }) {
            throw ManagementError.unsafe
        }
        guard record.transcriptURL != nil || record.containerURL != nil || database != nil else {
            throw ManagementError.unsafe
        }
    }
}
