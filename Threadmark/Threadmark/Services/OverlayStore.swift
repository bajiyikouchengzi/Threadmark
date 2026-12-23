import Foundation

/// Overlay metadata owned by this app (tags, favorites, title overrides).
struct SessionOverlay: Codable, Hashable {
    var titleOverride: String?
    var isArchivedOverride: Bool?
    var isFavorite: Bool
    var tags: [String]
    var notes: String?
    // 旧版覆盖文件没有置顶字段，缺省按未置顶处理。
    var isPinned: Bool?
    var readingMark: ReadingMark?
    var isHidden: Bool?

    static func normalizedTags(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    func applying(to record: SessionRecord) -> SessionRecord {
        var result = record
        if let titleOverride, !titleOverride.isEmpty { result.title = titleOverride }
        if let isArchivedOverride { result.isArchived = isArchivedOverride }
        result.isFavorite = isFavorite
        result.tags = tags
        result.notes = notes
        result.isPinned = isPinned ?? false
        return result
    }

    static let empty = SessionOverlay(titleOverride: nil, isArchivedOverride: nil, isFavorite: false, tags: [], notes: nil)
}

final class OverlayStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "csm.overlay")
    private var map: [String: SessionOverlay] = [:]
    private var damaged = false
    private let url: URL

    init(url: URL = AppPaths.overlaysURL) {
        self.url = url
        load()
    }

    func overlay(for id: String) -> SessionOverlay {
        queue.sync { map[id] ?? .empty }
    }

    @discardableResult
    func update(_ id: String, mutate: (inout SessionOverlay) -> Void) -> Bool {
        queue.sync {
            guard !damaged else { return false }
            let old = map[id]
            var value = old ?? .empty
            mutate(&value)
            map[id] = value
            guard saveLocked() else {
                map[id] = old
                return false
            }
            return true
        }
    }

    func remove(_ id: String) {
        queue.sync {
            map.removeValue(forKey: id)
            saveLocked()
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: SessionOverlay].self, from: data) else {
            damaged = true
            return
        }
        map = decoded
    }

    @discardableResult
    private func saveLocked() -> Bool {
        guard !damaged else { return false }
        do {
            let data = try JSONEncoder().encode(map)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
