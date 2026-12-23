import Foundation

struct LibrarySummary {
    private(set) var filters: [SessionFilter: Int] = [:]
    private(set) var providers: [SessionProvider: Int] = [:]
    private(set) var sizes: [SessionProvider: Int64] = [:]
    private(set) var projectCounts: [String: Int] = [:]
    private(set) var projects: [ProjectGroup] = []
    private(set) var tagCounts: [String: Int] = [:]
    private(set) var recent: [SessionRecord] = []
    private(set) var totalBytes: Int64 = 0

    init(sessions: [SessionRecord]) {
        filters[.all] = sessions.count
        for session in sessions {
            filters[session.isArchived ? .archived : .active, default: 0] += 1
            if session.isFavorite { filters[.favorites, default: 0] += 1 }
            if session.isLarge { filters[.large, default: 0] += 1 }
            providers[session.provider, default: 0] += 1
            sizes[session.provider, default: 0] += session.byteSize
            totalBytes += session.byteSize
            for tag in session.tags { tagCounts[tag, default: 0] += 1 }
            // 按完整路径而非末级目录名分组，避免合并同名项目。
            guard let id = session.projectID else { continue }
            projectCounts[id, default: 0] += 1
            if projectCounts[id] == 1 {
                let name = session.projectName.flatMap { $0.isEmpty ? nil : $0 }
                    ?? URL(fileURLWithPath: id).lastPathComponent
                projects.append(ProjectGroup(id: id, name: name))
            }
        }
        recent = Array(sessions.filter { !$0.isArchived }.sorted {
            ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast)
        }.prefix(6))
        projects.sort {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }
}
