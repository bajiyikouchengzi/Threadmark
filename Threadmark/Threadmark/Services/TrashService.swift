import Foundation

/// App-owned, recoverable trash with copy-verify-commit semantics.
final class TrashService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "csm.trash")
    private let root: URL
    private let manifestURL: URL
    // 旧版仅认识 Claude 清单，分开保存可防止降级时误清理其他来源的备份。
    private let managedURL: URL
    private var revisions: [URL: Data] = [:]
    private var items: [TrashedSession] = []
    private var invalidManifest = false

    init(root: URL = AppPaths.trashDir) {
        self.root = root
        manifestURL = root.appendingPathComponent("manifest.json")
        managedURL = root.appendingPathComponent("managed-v1.json")
        do {
            try SafeArtifact.checkTestBoundary([root])
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let lock = try lockRoot()
            defer { close(lock) }
            try load()
        } catch {
            invalidManifest = true
        }
    }

    func list() -> [TrashedSession] {
        queue.sync { items.sorted { $0.trashedAt > $1.trashedAt } }
    }

    // 串行队列只保护当前实例。跨窗口或进程还要锁住整个清单读改写周期。
    private func lockRoot() throws -> Int32 {
        guard !invalidManifest else { throw TrashError.invalidManifest }
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw TrashError.invalidManifest }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw ManagementError("另一个进程正在操作回收站，请稍后重试。")
        }
        return descriptor
    }

    @discardableResult
    func moveToTrash(_ session: SessionRecord, settings: AppSettings? = nil) throws -> TrashedSession {
        try queue.sync {
            let lock = try lockRoot()
            defer { close(lock) }
            try validateManifests()
            guard !items.contains(where: { $0.id == session.id }) else {
                throw TrashError.alreadyTrashed
            }
            let source = try plan(session, settings: settings)
            return try moveManaged(session, source: source)
        }
    }

    private func plan(
        _ record: SessionRecord, settings: AppSettings?, restoring saved: ManagedSource? = nil
    ) throws -> ManagedSource {
        if record.provider != .claude {
            guard let settings else { throw TrashError.readOnlyProvider(record.provider.label) }
            return try ManagedSource(record, settings: settings, restoring: saved)
        }
        if let settings {
            try validateClaude(record, settings: settings, restoring: saved != nil)
        } else if !AppPaths.testing {
            throw ManagementError.unsafe
        }
        let source = try ManagedSource(claudeFiles: sourceArtifacts(for: record).map(\.source))
        if let saved {
            guard saved == source else { throw TrashError.invalidManifest }
            for file in source.files where SafeArtifact.exists(file) {
                throw TrashError.restoreConflict(file.path)
            }
        } else {
            for file in source.files { _ = try SafeArtifact.identity(file) }
            if let marker = deletedMarker(for: record), SafeArtifact.exists(marker) {
                throw TrashError.markerAlreadyExists(marker.path)
            }
        }
        return source
    }

    /// Restore only when every original destination is free. Existing files are
    /// never overwritten, because they may belong to a newly-created session.
    func restore(_ id: String, settings: AppSettings? = nil) throws {
        try queue.sync {
            let lock = try lockRoot()
            defer { close(lock) }
            guard let idx = items.firstIndex(where: { $0.id == id }) else {
                throw TrashError.notFound
            }
            let fm = FileManager.default
            let item = items[idx]
            try validateDirectory(item)
            if let backup = item.managed {
                let source = try plan(item.original, settings: settings, restoring: backup.source)
                let rows = try backup.verify(in: item.trashDirectory)
                let db = try source.database.map { try SessionDatabase(url: $0, record: item.original) }
                if let rows, let db { try db.restore(rows) }
                try backup.transfer(in: item.trashDirectory, restoring: true) {
                    if let marker = deletedMarker(for: item.original) {
                        // 只移走本次回收创建的空标记，同名新标记应原样保留。
                        guard try SafeArtifact.identity(marker) == backup.markerIdentity,
                              try marker.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0 else {
                            throw TrashError.restoreConflict(marker.path)
                        }
                        try SafeArtifact.moveExclusive(marker, to: item.trashDirectory.appendingPathComponent("marker"))
                    } else {
                        try db?.commit()
                    }
                }
                items.remove(at: idx)
                do {
                    try saveLocked(managed: true)
                } catch {
                    items.insert(item, at: idx)
                    throw ManagementError("原会话已恢复，但回收站清单保存失败，已保留副本。")
                }
                try? fm.removeItem(at: item.trashDirectory)
                AuditLog.write("trash.restore provider=\(item.original.provider.rawValue) id=\(id)")
                return
            }
            // 旧版备份没有原件与收据，只允许按原文件布局恢复。
            guard item.original.provider == .claude, settings != nil || AppPaths.testing else {
                throw ManagementError.unsafe
            }
            if let settings {
                try validateClaude(item.original, settings: settings, restoring: true)
            }
            let artifacts = try restorableArtifacts(for: item)
            try SafeArtifact.checkTestBoundary(artifacts.map(\.source))

            for artifact in artifacts where fm.fileExists(atPath: artifact.source.path) {
                throw TrashError.restoreConflict(artifact.source.path)
            }

            let marker = deletedMarker(for: item.original)
            let markerExisted = marker.map(SafeArtifact.exists) ?? false
            if let marker, markerExisted {
                _ = try SafeArtifact.identity(marker)
                guard try marker.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0 else {
                    throw TrashError.restoreConflict(marker.path)
                }
            }
            var restored: [URL] = []
            let oldItems = items

            do {
                for artifact in artifacts {
                    try fm.createDirectory(
                        at: artifact.source.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let temporary = artifact.source.deletingLastPathComponent()
                        .appendingPathComponent(".csm-restore-\(UUID().uuidString)")
                    let backup = item.trashDirectory.appendingPathComponent(artifact.storedName)
                    try fm.copyItem(at: backup, to: temporary)
                    defer { try? fm.removeItem(at: temporary) }
                    guard try filesMatch(backup, temporary) else { throw TrashError.verificationFailed(backup.path) }
                    try SafeArtifact.moveExclusive(temporary, to: artifact.source)
                    restored.append(artifact.source)
                }

                if let marker, markerExisted { try fm.removeItem(at: marker) }
                items.remove(at: idx)
                try saveLocked()
            } catch {
                items = oldItems
                for artifact in artifacts where restored.contains(artifact.source) {
                    let backup = item.trashDirectory.appendingPathComponent(artifact.storedName)
                    if (try? filesMatch(artifact.source, backup)) == true {
                        try? fm.removeItem(at: artifact.source)
                    }
                }
                if let marker, markerExisted, !fm.fileExists(atPath: marker.path) {
                    try? Data().write(to: marker, options: .withoutOverwriting)
                }
                AuditLog.write("trash.restore.fail id=\(id) err=\(error.localizedDescription)")
                throw error
            }

            try? fm.removeItem(at: item.trashDirectory)
            AuditLog.write("trash.restore id=\(id)")
        }
    }

    private func validateClaude(_ record: SessionRecord, settings: AppSettings, restoring: Bool) throws {
        guard record.source != .external, !record.nativeSessionID.isEmpty,
              !record.nativeSessionID.contains("/"), !record.nativeSessionID.contains("\0") else {
            throw ManagementError.unsafe
        }
        if let meta = record.metaURL {
            guard let base = settings.codeSessionsDirs.first(where: {
                meta.managementPath.hasPrefix($0.managementPath + "/")
            }), meta.lastPathComponent.hasPrefix("local_"), meta.pathExtension == "json" else {
                throw ManagementError.unsafe
            }
            try SafeArtifact.validate(meta, below: base)
            if !restoring {
                _ = try SafeArtifact.identity(meta)
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any]
                let desktop = json?["sessionId"] as? String ?? meta.deletingPathExtension().lastPathComponent
                let cli = json?["cliSessionId"] as? String ?? desktop.replacingOccurrences(of: "local_", with: "")
                guard json != nil, desktop == record.desktopSessionId, cli == record.nativeSessionID else {
                    throw TrashError.sourceChanged(meta.path)
                }
            }
        }
        if let log = record.transcriptURL {
            guard log.lastPathComponent == record.nativeSessionID + ".jsonl" else { throw ManagementError.unsafe }
            try SafeArtifact.validate(log, below: settings.projectsDir)
        }
        if !restoring {
            for artifact in sourceArtifacts(for: record) {
                let values = try artifact.source.resourceValues(forKeys: [.contentModificationDateKey])
                if let time = values.contentModificationDate, Date().timeIntervalSince(time) < 120 {
                    throw ManagementError.active
                }
            }
        }
    }

    private func validateDirectory(_ item: TrashedSession) throws {
        try validateManifests()
        let dir = item.trashDirectory
        guard item.id == item.original.id,
              dir.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              dir.lastPathComponent.hasPrefix("session-"),
              UUID(uuidString: String(dir.lastPathComponent.dropFirst(8))) != nil else {
            throw TrashError.invalidManifest
        }
        try SafeArtifact.validate(dir, below: root)
        let finderInfo = dir.appendingPathComponent(".DS_Store")
        if SafeArtifact.exists(finderInfo) {
            _ = try SafeArtifact.identity(finderInfo)
        }
        if var managed = item.managed {
            // 回收站清单和独立收据必须指向同一份备份，避免错删其他目录。
            let receipt = dir.appendingPathComponent("receipt.json")
            _ = try SafeArtifact.identity(receipt)
            let stored = try JSONDecoder().decode(TrashedSession.self, from: Data(contentsOf: receipt))
            managed.pending = true
            // 比较持久化字段，不把仅在内存中的置顶、备注等展示状态当作篡改。
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard stored.id == item.id, stored.trashedAt == item.trashedAt,
                  try encoder.encode(stored.original) == encoder.encode(item.original),
                  stored.trashDirectory == dir, stored.managed == managed else {
                throw TrashError.invalidManifest
            }
        } else {
            let artifacts = try restorableArtifacts(for: item)
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            guard Set(names).subtracting([".DS_Store"]) == Set(artifacts.map(\.storedName)) else {
                throw TrashError.invalidManifest
            }
            for artifact in artifacts {
                _ = try SafeArtifact.identity(dir.appendingPathComponent(artifact.storedName))
            }
        }
    }

    private func moveManaged(_ record: SessionRecord, source: ManagedSource) throws -> TrashedSession {
        let fm = FileManager.default
        let directory = root.appendingPathComponent("session-\(UUID().uuidString)", isDirectory: true)
        try SafeArtifact.validate(directory, below: root)
        let db = try source.database.map { try SessionDatabase(url: $0, record: record) }
        let rows = try db?.snapshot()
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var registered = false
        var committed = false
        do {
            var backup = try ManagedBackup(source: source, directory: directory, rows: rows)
            let marker = deletedMarker(for: record)
            let temporary = directory.appendingPathComponent("marker")
            if marker != nil {
                try Data().write(to: temporary, options: .withoutOverwriting)
                backup.markerIdentity = try SafeArtifact.identity(temporary)
            }
            let item = TrashedSession(
                id: record.id, original: record, trashedAt: Date(),
                trashDirectory: directory, managed: backup
            )
            // 先持久化待完成记录，崩溃后保留现场，禁止对未完成项自动清理。
            try JSONEncoder().encode(item).write(to: directory.appendingPathComponent("receipt.json"), options: .atomic)
            items.append(item)
            registered = true
            try saveLocked(managed: true)
            try validateDirectory(item)
            if let rows, let db { try db.remove(rows) }
            try backup.transfer(in: directory, restoring: false) {
                if let marker {
                    try SafeArtifact.moveExclusive(temporary, to: marker)
                } else {
                    try db?.commit()
                }
            }
            committed = true
            let index = items.count - 1
            items[index].managed?.pending = false
            try saveLocked(managed: true)
            AuditLog.write("trash.add provider=\(record.provider.rawValue) id=\(record.id)")
            return items[index]
        } catch {
            if committed {
                items[items.count - 1].managed?.pending = true
                throw ManagementError("移入已完成，但清单更新失败。备份保留在 \(directory.path)")
            }
            if case TrashError.incompleteRollback = error { throw error }
            if registered {
                items.removeLast()
                try saveLocked(managed: true)
            }
            try? fm.removeItem(at: directory)
            AuditLog.write("trash.add.fail provider=\(record.provider.rawValue) id=\(record.id)")
            throw error
        }
    }

    func purge(_ id: String) throws {
        try queue.sync {
            let lock = try lockRoot()
            defer { close(lock) }
            guard let idx = items.firstIndex(where: { $0.id == id }) else { throw TrashError.notFound }
            let item = items[idx]
            try validateDirectory(item)
            _ = try item.managed?.verify(in: item.trashDirectory)
            items.remove(at: idx)
            do {
                // 清单写失败时不提前销毁唯一副本。
                try saveLocked(managed: item.managed != nil)
                try FileManager.default.removeItem(at: item.trashDirectory)
                AuditLog.write("trash.purge id=\(id)")
            } catch {
                items.insert(item, at: idx)
                try? saveLocked(managed: item.managed != nil)
                throw error
            }
        }
    }

    func purgeExpired(retentionDays: Int, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(max(1, retentionDays)) * 86_400)
        // 旧版没有校验收据，四个新来源可能涉及共享库，均不自动清理。
        for item in list() where item.original.provider == .claude
            && item.managed?.pending == false && item.trashedAt < cutoff {
            do {
                try purge(item.id)
            } catch {
                AuditLog.write("trash.purgeExpired.fail id=\(item.id)")
            }
        }
    }

    private struct Artifact {
        let source: URL
        let storedName: String
    }

    private func sourceArtifacts(for session: SessionRecord) -> [Artifact] {
        var result: [Artifact] = []
        if let meta = session.metaURL {
            result.append(Artifact(source: meta, storedName: "meta_\(meta.lastPathComponent)"))
        }
        if let transcript = session.transcriptURL {
            result.append(Artifact(source: transcript, storedName: "transcript_\(transcript.lastPathComponent)"))
        }
        return result
    }

    private func restorableArtifacts(for item: TrashedSession) throws -> [Artifact] {
        let fm = FileManager.default
        var result: [Artifact] = []
        for expected in sourceArtifacts(for: item.original) {
            let modern = item.trashDirectory.appendingPathComponent(expected.storedName)
            if fm.fileExists(atPath: modern.path) {
                result.append(expected)
                continue
            }

            // Backward compatibility with v0.1.2 trash directories.
            let legacyName = expected.storedName.hasPrefix("transcript_")
                ? String(expected.storedName.dropFirst("transcript_".count))
                : expected.storedName
            let legacy = item.trashDirectory.appendingPathComponent(legacyName)
            guard fm.fileExists(atPath: legacy.path) else {
                throw TrashError.missingBackup(expected.source.path)
            }
            result.append(Artifact(source: expected.source, storedName: legacyName))
        }
        guard !result.isEmpty else { throw TrashError.noSourceFiles }
        return result
    }

    private func deletedMarker(for session: SessionRecord) -> URL? {
        guard session.provider == .claude, let meta = session.metaURL,
              !session.nativeSessionID.contains("/") else { return nil }
        return meta.deletingLastPathComponent()
            .appendingPathComponent("deleted_\(session.cliSessionId ?? session.id)")
    }

    private func filesMatch(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let fm = FileManager.default
        let left = try fm.attributesOfItem(atPath: lhs.path)[.size] as? NSNumber
        let right = try fm.attributesOfItem(atPath: rhs.path)[.size] as? NSNumber
        return left?.int64Value == right?.int64Value
            && fm.contentsEqual(atPath: lhs.path, andPath: rhs.path)
    }

    private func revision(_ url: URL) throws -> Data {
        guard SafeArtifact.exists(url) else { return Data() }
        _ = try SafeArtifact.identity(url)
        return try SafeArtifact.digest(url)
    }

    private func load() throws {
        var loaded: [TrashedSession] = []
        for url in [manifestURL, managedURL] {
            try SafeArtifact.validate(url, below: root)
            revisions[url] = try revision(url)
            guard SafeArtifact.exists(url) else { continue }
            _ = try SafeArtifact.identity(url)
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode([TrashedSession].self, from: data)
            for item in decoded {
                let managed = url == managedURL
                guard (item.managed != nil) == managed, managed || item.original.provider == .claude else {
                    throw TrashError.invalidManifest
                }
            }
            loaded.append(contentsOf: decoded)
        }
        guard Set(loaded.map(\.id)).count == loaded.count,
              Set(loaded.map { $0.trashDirectory.managementPath }).count == loaded.count else {
            throw TrashError.invalidManifest
        }
        items = loaded
    }

    private func validateManifests() throws {
        guard !invalidManifest else { throw TrashError.invalidManifest }
        for url in [manifestURL, managedURL] {
            try SafeArtifact.validate(url, below: root)
            guard try revision(url) == revisions[url] else {
                throw ManagementError("回收站清单已被其他进程改动，请重启 Threadmark 后核对。")
            }
        }
    }

    private func saveLocked(managed: Bool = false) throws {
        try validateManifests()
        let url = managed ? managedURL : manifestURL
        let data = try JSONEncoder().encode(items.filter { ($0.managed != nil) == managed })
        try data.write(to: url, options: .atomic)
        revisions[url] = try revision(url)
    }
}

enum TrashError: LocalizedError {
    case invalidManifest
    case incompleteRollback(String)
    case notFound
    case alreadyTrashed
    case noSourceFiles
    case verificationFailed(String)
    case sourceChanged(String)
    case markerAlreadyExists(String)
    case restoreConflict(String)
    case missingBackup(String)
    case readOnlyProvider(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest:
            return "回收站清单损坏或路径不安全，已停止写入。"
        case .incompleteRollback(let path):
            return "回滚出现冲突，未覆盖现有文件，请检查备份：\(path)"
        case .notFound:
            return "回收站中未找到该会话"
        case .alreadyTrashed:
            return "该会话已经在回收站中"
        case .noSourceFiles:
            return "没有找到可移动或恢复的会话文件"
        case let .verificationFailed(path):
            return "回收站副本校验失败：\(path)"
        case let .sourceChanged(path):
            return "会话文件在删除过程中发生变化，已取消并尝试回滚：\(path)"
        case let .markerAlreadyExists(path):
            return "删除标记已存在，为避免覆盖状态已停止操作：\(path)"
        case let .restoreConflict(path):
            return "恢复目标已存在，为避免覆盖已停止恢复：\(path)"
        case let .missingBackup(path):
            return "回收站备份不完整，缺少：\(path)"
        case let .readOnlyProvider(name):
            return "\(name) 会话是只读的，不能移入回收站"
        }
    }
}
