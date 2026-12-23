import Foundation
import CryptoKit

struct ManagedBackup: Codable, Hashable {
    let source: ManagedSource
    let checksums: [Data]
    let rowsDigest: Data?
    var pending = true
    var markerIdentity: String?

    init(source: ManagedSource, directory: URL, rows: SessionRowBackup?) throws {
        self.source = source
        var hashes: [Data] = []
        for (index, file) in source.files.enumerated() {
            let digest = try SafeArtifact.digest(file, rejectActive: true)
            let copy = directory.appendingPathComponent("copy-\(index)")
            try FileManager.default.copyItem(at: file, to: copy)
            guard try SafeArtifact.digest(copy) == digest else { throw TrashError.verificationFailed(file.path) }
            hashes.append(digest)
        }
        checksums = hashes
        if let rows {
            let data = try JSONEncoder().encode(rows)
            let url = directory.appendingPathComponent("rows.json")
            try data.write(to: url, options: .atomic)
            let bytes = try Data(contentsOf: url)
            guard data == bytes, try JSONDecoder().decode(SessionRowBackup.self, from: bytes) == rows else {
                throw TrashError.verificationFailed(url.path)
            }
            rowsDigest = Data(SHA256.hash(data: data))
        } else {
            rowsDigest = nil
        }
    }

    func verify(in directory: URL) throws -> SessionRowBackup? {
        guard source.files.count == checksums.count, !pending else {
            throw ManagementError("上次操作中断，自动清理已停用。请保留备份并核对：\(directory.path)")
        }
        guard (source.database != nil) == (rowsDigest != nil) else {
            throw TrashError.invalidManifest
        }
        var expected = Set(["receipt.json"])
        if rowsDigest != nil { expected.insert("rows.json") }
        for index in checksums.indices {
            expected.insert("copy-\(index)")
            expected.insert("original-\(index)")
        }
        let filenames = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard Set(filenames) == expected || Set(filenames) == expected.union([".DS_Store"]) else {
            throw ManagementError("备份目录内容已改变，请手动核对。")
        }
        for (index, sum) in checksums.enumerated() {
            for name in ["copy-\(index)", "original-\(index)"] {
                let file = directory.appendingPathComponent(name)
                guard try SafeArtifact.digest(file) == sum else { throw TrashError.verificationFailed(file.path) }
            }
        }
        guard let rowsDigest else { return nil }
        let file = directory.appendingPathComponent("rows.json")
        _ = try SafeArtifact.identity(file)
        let bytes = try Data(contentsOf: file)
        guard Data(SHA256.hash(data: bytes)) == rowsDigest else { throw TrashError.verificationFailed(file.path) }
        return try JSONDecoder().decode(SessionRowBackup.self, from: bytes)
    }

    /// 先把原件原子移入私有目录，保留独立校验副本；数据库最后提交。
    /// 恢复走逆向流程。任何失败都不允许覆盖新出现的文件。
    func transfer(in directory: URL, restoring: Bool, commit: () throws -> Void) throws {
        var moved: [(from: URL, to: URL, identity: String)] = []
        do {
            for (index, live) in source.files.enumerated() {
                let held = directory.appendingPathComponent("original-\(index)")
                let from = restoring ? held : live
                let to = restoring ? live : held
                let identity = try SafeArtifact.identity(from, allowDirectory: true)
                guard try SafeArtifact.digest(from, rejectActive: !restoring) == checksums[index] else {
                    throw TrashError.sourceChanged(from.path)
                }
                try SafeArtifact.moveExclusive(from, to: to)
                moved.append((from, to, identity))
                guard try SafeArtifact.digest(to) == checksums[index] else {
                    throw TrashError.verificationFailed(to.path)
                }
            }
            // 多文件会话搬完后再复核一次，防止原客户端在搬运后继续写入旧句柄。
            for (index, pair) in moved.enumerated() {
                guard !SafeArtifact.exists(pair.from),
                      try SafeArtifact.identity(pair.to, allowDirectory: true) == pair.identity,
                      try SafeArtifact.digest(pair.to) == checksums[index] else {
                    throw TrashError.sourceChanged(pair.to.path)
                }
            }
            try commit()
        } catch {
            var failed = false
            for pair in moved.reversed() {
                do {
                    // 回滚只能搬回本次移动的原件，避免把原客户端新建的同名文件挪走。
                    guard try SafeArtifact.identity(pair.to, allowDirectory: true) == pair.identity else {
                        throw TrashError.sourceChanged(pair.to.path)
                    }
                    try SafeArtifact.moveExclusive(pair.to, to: pair.from)
                } catch {
                    failed = true
                }
            }
            if !restoring {
                for (index, original) in source.files.enumerated() {
                    if (try? SafeArtifact.digest(original)) != checksums[index] { failed = true }
                }
            }
            if failed { throw TrashError.incompleteRollback(directory.path) }
            throw error
        }
    }
}
