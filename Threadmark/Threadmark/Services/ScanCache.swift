import Foundation

/// 每轮扫描独占一份快照；只缓存解析结果和文件指纹，不重复存储全文。
final class ScanCache {
    struct Entry: Equatable {
        let stamp: String
        let payload: String
    }

    let previous: [String: Entry]
    private(set) var current: [String: Entry] = [:]
    private(set) var reusedHeaders = 0
    private(set) var changedBodies: Set<String> = []

    init(previous: [String: Entry] = [:]) {
        self.previous = previous
    }

    static func stamp(_ url: URL) -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return "missing" }
        let m = info.st_mtimespec
        let c = info.st_ctimespec
        return "\(info.st_ino):\(info.st_size):\(m.tv_sec).\(m.tv_nsec):\(c.tv_sec).\(c.tv_nsec)"
    }

    static func databaseStamp(_ url: URL) -> String {
        // SQLite 的最新事务可能尚未合并到主文件，不能只看 .db 的修改时间。
        let wal = URL(fileURLWithPath: url.path + "-wal")
        return stamp(url) + ":" + stamp(wal)
    }

    func header<Value: Codable>(
        _ url: URL,
        stamp: String? = nil,
        read: () throws -> Value
    ) rethrows -> Value {
        let key = "header:" + url.path
        let fingerprint = stamp ?? Self.stamp(url)
        if let entry = previous[key], entry.stamp == fingerprint,
           let cached = try? JSONDecoder().decode(Value.self, from: Data(entry.payload.utf8)) {
            current[key] = entry
            reusedHeaders += 1
            return cached
        }
        let fresh = try read()
        if let data = try? JSONEncoder().encode(fresh) {
            current[key] = Entry(stamp: fingerprint, payload: String(decoding: data, as: UTF8.self))
        }
        return fresh
    }

    /// 正文与元数据分别失效。重命名、归档、移动目录时保留未变的 FTS 正文。
    func needsBody(_ record: SessionRecord, limit: Int, revision: String? = nil) -> Bool {
        let key = "body:" + record.id
        let stamp: String
        if let revision {
            stamp = "\(limit):\(revision)"
        } else if let file = record.transcriptURL {
            stamp = "\(limit):\(file.path):\(Self.stamp(file))"
        } else {
            stamp = "\(limit):none"
        }
        // 版本变化触发一次旧索引升级，之后在同一事务内复用正文与用量快照。
        var version = "v5:" + stamp
        if record.provider == .grok, let meta = record.metaURL {
            version += ":aggregate-v1:" + Self.stamp(meta.deletingLastPathComponent().appendingPathComponent("usage.json"))
        }
        if record.transcriptURL?.path.hasSuffix(".zst") == true {
            version += BinaryLocator.zstd == nil ? ":missing" : ":zstd"
        }
        if let saved = previous[key], saved.stamp == version {
            current[key] = saved
            let roleKey = "roles:" + record.id
            current[roleKey] = previous[roleKey]
            return false
        }
        current[key] = Entry(stamp: version, payload: "")
        changedBodies.insert(record.id)
        return limit > 0
    }

    /// 正数为用户、负数为助手。仅保存 UTF-8 字节数，正文仍只保留一份。
    func body(_ turns: [TranscriptTurn], id: String) -> String {
        var sizes: [Int] = []
        let parts = turns.compactMap { turn -> String? in
            guard !turn.text.isEmpty, turn.role == "user" || turn.role == "assistant" else { return nil }
            let text = turn.text.replacingOccurrences(of: "\0", with: " ")
            sizes.append(turn.role == "user" ? text.utf8.count : -text.utf8.count)
            return text
        }
        if !sizes.isEmpty, let data = try? JSONEncoder().encode(sizes) {
            current["roles:" + id] = Entry(stamp: "1", payload: String(decoding: data, as: UTF8.self))
        }
        return parts.joined(separator: "\n")
    }

    func recordUsage(_ rows: [UsageSample], id: String) {
        let key = "body:" + id
        guard let existing = current[key], !rows.isEmpty,
              let data = try? JSONEncoder().encode(rows) else { return }
        current[key] = Entry(stamp: existing.stamp, payload: String(decoding: data, as: UTF8.self))
    }
}
