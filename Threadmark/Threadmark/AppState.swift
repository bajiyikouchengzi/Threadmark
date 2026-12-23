import Foundation
import AppKit
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var sessions: [SessionRecord] = [] {
        didSet { cachedSummary = nil }
    }

    // 仅会话变化时重算统计，避免每次选中、搜索都按项目重复遍历所有会话。
    private var cachedSummary: LibrarySummary?
    var summary: LibrarySummary {
        if let cachedSummary { return cachedSummary }
        let summary = LibrarySummary(sessions: sessions)
        cachedSummary = summary
        return summary
    }

    @Published var trashed: [TrashedSession] = []
    @Published var selectedID: String?
    @Published var selectedIDs: Set<String> = []
    @Published var searchText: String = "" {
        didSet { searchQuery = SessionQuery(searchText) }
    }
    private(set) var searchQuery = SessionQuery()
    @Published var useFullTextSearch = true
    @Published var showAdvancedSearch = false
    let searches = SearchLibrary()

    var searchFilters: SearchFilters {
        SearchFilters(
            section: filter.rawValue, provider: providerFilter.rawValue,
            project: projectFilter, tag: tagFilter
        )
    }

    func repeatSearch(_ entry: SearchEntry) {
        page = .sessions
        resetFilters()
        if let saved = entry.filters {
            filter = SessionFilter(rawValue: saved.section) ?? .all
            providerFilter = ProviderFilter(rawValue: saved.provider) ?? .all
            projectFilter = saved.project
            tagFilter = saved.tag
        }
        useFullTextSearch = entry.fullText && settingsStore.settings.enableFullTextSearch
        searchText = entry.query
        applySearch()
    }

    func rememberSearch() {
        searches.record(searchText, fullText: useFullTextSearch)
    }

    enum Page {
        case overview, sessions, usage
    }

    @Published var page: Page = .overview
    @Published var usageFilter = UsageFilter()
    let usage: UsageStore
    @Published private(set) var indexRevision = 0
    @Published private(set) var searchSnippets: [String: String] = [:]
    @Published private(set) var searching = false
    private var searchTask: Task<Void, Never>?
    @Published var sort: SessionSort = .lastActivity
    @Published var filter: SessionFilter = .all
    @Published var providerFilter: ProviderFilter = .all
    @Published var projectFilter: String? = nil
    @Published var tagFilter: String?
    @Published private(set) var previewRevision = 0
    @Published var isScanning: Bool = false
    @Published var scanPhase: String = ""
    @Published var scanCurrent: Int = 0
    @Published var scanTotal: Int = 0
    @Published var statusMessage: String?
    @Published var lastErrors: [String] = []

    let settingsStore: SettingsStore
    private let indexStore = IndexStore()
    private let overlayStore = OverlayStore()
    private let trashService = TrashService()
    private var searchIDs: Set<String>? = nil
    private let watcher = SessionWatcher()
    private var scanAgain = false
    private var notifyOnFinish = false
    private var scanTask: Task<Void, Never>?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        usage = UsageStore(index: indexStore)
        useFullTextSearch = settingsStore.settings.enableFullTextSearch
        // Load cached index for instant UI, then refresh.
        let cached = indexStore.allSessions().map { applyOverlay($0) }
        sessions = cached
        usage.reload(cached)
        trashed = trashService.list()
        trashService.purgeExpired(retentionDays: settingsStore.settings.trashRetentionDays)
        trashed = trashService.list()
        watcher.onChange = { [weak self] in
            guard let self else { return }
            if self.isScanning {
                self.scanAgain = true
            } else {
                self.refresh()
            }
        }
        Task { @MainActor in
            self.refresh()
        }
    }

    var selectedSession: SessionRecord? {
        guard let selectedID else { return nil }
        return sessions.first { $0.id == selectedID }
    }

    var selectedSessions: [SessionRecord] {
        let ids = effectiveSelectionIDs
        return sessions.filter { ids.contains($0.id) }
    }

    /// Prefer multi-selection; fall back to the focused single row.
    var effectiveSelectionIDs: Set<String> {
        if !selectedIDs.isEmpty { return selectedIDs }
        if let selectedID { return [selectedID] }
        return []
    }

    func resetFilters() {
        filter = .all
        tagFilter = nil
        projectFilter = nil
        providerFilter = .all
        searchText = ""
        applySearch()
    }

    func selectOnly(_ id: String) {
        selectedID = id
        selectedIDs = [id]
    }

    func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
            if selectedID == id { selectedID = selectedIDs.first }
        } else {
            selectedIDs.insert(id)
            selectedID = id
        }
    }

    func selectAllVisible() {
        let ids = Set(visibleSessions.map(\.id))
        selectedIDs = ids
        selectedID = ids.first
    }

    func clearSelection() {
        selectedIDs = []
        selectedID = nil
    }

    func setArchived(ids: [String], archived: Bool) {
        var changed = 0
        var skipped = 0
        for id in ids {
            if setArchived(sessionID: id, archived: archived, announce: false) {
                changed += 1
            } else if sessions.contains(where: { $0.id == id }) {
                skipped += 1
            }
        }
        var parts: [String] = []
        if changed > 0 {
            parts.append(archived ? "已归档 \(changed) 项" : "已取消归档 \(changed) 项")
        }
        if skipped > 0 {
            parts.append("已跳过只读会话 \(skipped) 项")
        }
        statusMessage = parts.isEmpty ? "没有可归档的会话" : parts.joined(separator: "；")
    }

    func sessionCount(provider: SessionProvider) -> Int {
        summary.providers[provider, default: 0]
    }

    func editableSessions(inProject projectID: String) -> [SessionRecord] {
        sessions(inProject: projectID).filter(\.canEditSource)
    }

    var visibleSessions: [SessionRecord] {
        var list = sessions

        switch filter {
        case .all:
            break
        case .favorites:
            list = list.filter(\.isFavorite)
        case .active:
            list = list.filter { !$0.isArchived }
        case .archived:
            list = list.filter(\.isArchived)
        case .large:
            list = list.filter(\.isLarge)
        case .trash:
            return []
        }

        if let projectFilter, !projectFilter.isEmpty {
            list = list.filter { $0.projectID == projectFilter }
        }

        if let provider = providerFilter.provider {
            list = list.filter { $0.provider == provider }
        }

        if let tagFilter {
            list = list.filter { $0.tags.contains(tagFilter) }
        }

        if let searchIDs {
            list = list.filter { searchIDs.contains($0.id) }
        }

        switch sort {
        case .lastActivity:
            list.sort { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
        case .created:
            list.sort { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        case .size:
            list.sort { $0.byteSize > $1.byteSize }
        case .title:
            list.sort { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        }
        // 先按选定规则排序，再稳定分组，确保置顶区内仍遵循当前排序。
        return list.filter(\.isPinned) + list.filter { !$0.isPinned }
    }

    var totalByteSize: Int64 {
        summary.totalBytes
    }

    // MARK: - Scan / Search

    func refresh(fullText: Bool? = nil, rebuild: Bool = false) {
        scanTask?.cancel()
        scanAgain = false
        let includeBodies = fullText ?? settingsStore.settings.enableFullTextSearch
        if rebuild { notifyOnFinish = true }
        isScanning = true
        scanPhase = "准备扫描…"
        scanCurrent = 0
        scanTotal = 0
        let settings = settingsStore.settings
        let listening = watcher.configure(settings)
        let store = indexStore
        let report: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            // 合并进度通知，避免每索引一条会话就重绘整个三栏界面。
            let stride = max(1, (progress.total + 99) / 100)
            guard !Task.isCancelled,
                  progress.current == progress.total || progress.current % stride == 0 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isScanning else { return }
                self.scanPhase = progress.phase
                self.scanCurrent = progress.current
                self.scanTotal = progress.total
            }
        }
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let cache = rebuild ? ScanCache() : store.scanCache()
            guard !Task.isCancelled else { return }
            var result = SessionScanner.scan(
                settings: settings,
                includeBodies: includeBodies,
                cache: cache,
                progress: report
            )
            guard !Task.isCancelled else { return }
            let saved = store.apply(result, cache: cache)
            if !listening { result.errors.append("实时监听启动失败，可手动刷新索引。") }
            if !saved { result.errors.append("索引更新失败，已保留上次索引。") }
            await self?.finishScan(result, changed: cache.changedBodies, saved: saved)
        }
    }

    private func finishScan(_ result: ScanResult, changed: Set<String>, saved: Bool) {
        guard !Task.isCancelled else { return }
        if saved {
            let loaded = result.sessions.map { applyOverlay($0) }
            let needsRefresh = loaded != sessions || !changed.isEmpty
            if loaded != sessions { sessions = loaded }
            if let tagFilter, summary.tagCounts[tagFilter] == nil { self.tagFilter = nil }
            if let selectedID, changed.contains(selectedID) { previewRevision += 1 }
            if needsRefresh {
                indexRevision += 1
                usage.reload(sessions, changed: changed)
                applySearch()
            }
        }
        lastErrors = result.errors
        isScanning = false
        scanPhase = ""
        statusMessage = saved
            ? "共 \(sessions.count) 个会话 · 更新 \(changed.count) 项"
            : "索引更新失败"
        if scanAgain {
            refresh()
        } else if notifyOnFinish {
            notifyOnFinish = false
            DesktopAlerts.post(saved ? "索引重建完成，共 \(sessions.count) 个会话。" : "索引重建失败。")
        }
    }

    func openUsage(day: Date? = nil) {
        if let day {
            usageFilter = UsageFilter(period: .custom, start: day, end: day, dimension: .model)
        }
        page = .usage
    }

    struct SearchResult {
        let sessions: [SessionRecord]
        let snippets: [String: String]
    }

    // 全局面板和主窗口复用搜索实现；面板不受当前侧栏筛选条件限制。
    func lookup(_ query: String, includeBody: Bool) async -> SearchResult {
        let store = indexStore
        let records = sessions
        let criteria = SessionQuery(query)
        let enabled = (includeBody || criteria.scope.bodyOnly) && settingsStore.settings.enableFullTextSearch
        let task = Task.detached(priority: .userInitiated) {
            let pattern = criteria.pattern
            guard pattern.valid else { return SearchResult(sessions: [], snippets: [:]) }
            let snippets = enabled ? store.snippets(for: criteria, pattern: pattern) : [:]
            let matches = records.filter { record in
                criteria.matches(record, bodyHit: snippets[record.id] != nil, compiled: pattern)
            }
            return SearchResult(sessions: matches, snippets: snippets)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func applySearch() {
        searchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchIDs = nil
            searchSnippets = [:]
            searching = false
            return
        }
        searching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled else { return }
            let result = await lookup(q, includeBody: useFullTextSearch)
            guard !Task.isCancelled else { return }
            searchIDs = Set(result.sessions.map(\.id))
            searchSnippets = result.snippets
            searching = false
        }
    }

    func openSearchResult(id: String, query: String) {
        page = .sessions
        resetFilters()
        useFullTextSearch = settingsStore.settings.enableFullTextSearch
        searchText = query
        rememberSearch()
        selectOnly(id)
        applySearch()
    }

    func readingMark(for id: String) -> ReadingMark? {
        overlayStore.overlay(for: id).readingMark
    }

    func saveReadingMark(_ mark: ReadingMark?, for id: String) {
        guard readingMark(for: id) != mark else { return }
        // 阅读进度不触发会话列表排序、搜索或重新索引。
        if !overlayStore.update(id, mutate: { $0.readingMark = mark }) {
            statusMessage = "阅读进度保存失败，请检查本地数据目录。"
        }
    }

    // MARK: - Mutations

    func rename(sessionID: String, to newTitle: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        guard sessions[idx].canEditSource else {
            statusMessage = "\(sessions[idx].provider.label) 会话是只读的，不能在这里改标题"
            return
        }
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        sessions[idx].title = title
        sessions[idx].titleSource = "user"
        _ = MetaWriter.updateMeta(at: sessions[idx].metaURL, title: title)
        overlayStore.update(sessionID) { $0.titleOverride = title }
        indexStore.upsert(sessions[idx], body: nil)
        statusMessage = "已重命名"
    }

    @discardableResult
    func setArchived(sessionID: String, archived: Bool, announce: Bool = true) -> Bool {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return false }
        guard sessions[idx].canEditSource else {
            if announce {
                statusMessage = "\(sessions[idx].provider.label) 会话是只读的，不能在这里归档"
            }
            return false
        }
        sessions[idx].isArchived = archived
        _ = MetaWriter.updateMeta(at: sessions[idx].metaURL, isArchived: archived)
        overlayStore.update(sessionID) { $0.isArchivedOverride = archived }
        indexStore.upsert(sessions[idx], body: nil)
        if announce {
            statusMessage = archived ? "已归档" : "已取消归档"
        }
        return true
    }

    func toggleFavorite(sessionID: String) {
        updateOrganization(sessionID) { $0.isFavorite.toggle() }
    }

    func togglePin(sessionID: String) {
        updateOrganization(sessionID) { $0.isPinned = !($0.isPinned ?? false) }
    }

    func saveAnnotations(sessionID: String, tags: String, notes: String) -> Bool {
        updateOrganization(sessionID) { overlay in
            overlay.tags = SessionOverlay.normalizedTags(tags)
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            overlay.notes = trimmed.isEmpty ? nil : trimmed
        }
    }

    @discardableResult
    private func updateOrganization(_ id: String, change: (inout SessionOverlay) -> Void) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              overlayStore.update(id, mutate: change) else {
            statusMessage = "保存失败，请检查本地数据目录。"
            return false
        }
        sessions[index] = applyOverlay(sessions[index])
        if let tagFilter, summary.tagCounts[tagFilter] == nil { self.tagFilter = nil }
        applySearch()
        statusMessage = "已保存到本机"
        return true
    }

    func moveToTrash(ids: [String], allowRecentlyActive: Bool = false) {
        var freed: Int64 = 0
        var movedCount = 0
        var skippedActive = 0
        var skippedReadOnly = 0
        var failures: [String] = []
        for id in ids {
            guard let idx = sessions.firstIndex(where: { $0.id == id }) else { continue }
            let session = sessions[idx]
            if !session.canEditSource {
                skippedReadOnly += 1
                continue
            }
            if session.isRecentlyActive && !allowRecentlyActive {
                skippedActive += 1
                continue
            }
            do {
                _ = try trashService.moveToTrash(session)
                freed += session.byteSize
                movedCount += 1
                sessions.remove(at: idx)
                indexStore.delete(id: id)
                selectedIDs.remove(id)
                if selectedID == id { selectedID = selectedIDs.first }
            } catch {
                failures.append("\(session.displayTitle): \(error.localizedDescription)")
            }
        }
        trashed = trashService.list()
        // 防止移动前启动的扫描在回收后把旧会话重新写回列表。
        if movedCount > 0 {
            indexRevision += 1
            usage.reload(sessions)
            if isScanning { refresh() }
        }
        var parts: [String] = []
        if movedCount > 0 {
            parts.append("已移入回收站 \(movedCount) 项 · 约 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))")
        }
        if skippedActive > 0 { parts.append("已跳过活跃会话 \(skippedActive) 项") }
        if skippedReadOnly > 0 { parts.append("已跳过只读会话 \(skippedReadOnly) 项") }
        if !failures.isEmpty { parts.append("失败 \(failures.count) 项：\(failures.joined(separator: "；"))") }
        statusMessage = parts.isEmpty ? "没有可删除的会话" : parts.joined(separator: "；")
    }

    func exportSelection(format: ExportFormat) {
        let targets = selectedSessions
        guard !targets.isEmpty else {
            statusMessage = "请先选择会话"
            return
        }
        export(sessions: targets, format: format)
    }

    func archiveSelection(archived: Bool = true) {
        let ids = Array(effectiveSelectionIDs)
        guard !ids.isEmpty else { return }
        setArchived(ids: ids, archived: archived)
    }

    func favoriteRecent(limit: Int = 8) -> [SessionRecord] {
        Array(sessions.sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }.prefix(limit))
    }

    func largeSessions(limit: Int = 8) -> [SessionRecord] {
        Array(sessions.sorted { $0.byteSize > $1.byteSize }.prefix(limit))
    }

    func sessions(inProject projectID: String) -> [SessionRecord] {
        sessions.filter { $0.projectID == projectID }
    }

    func sessionCount(inProject projectID: String) -> Int {
        summary.projectCounts[projectID, default: 0]
    }

    func byteSize(inProject projectID: String) -> Int64 {
        sessions(inProject: projectID).reduce(0) { $0 + $1.byteSize }
    }

    /// Archive / unarchive sessions for one exact normalized project path.
    func setArchived(projectID: String, archived: Bool) {
        let items = editableSessions(inProject: projectID)
        let ids = items.map(\.id)
        let name = sessions(inProject: projectID).first?.projectName ?? URL(fileURLWithPath: projectID).lastPathComponent
        guard !ids.isEmpty else {
            statusMessage = "项目「\(name)」下没有可归档的 Claude 会话"
            return
        }
        setArchived(ids: ids, archived: archived)
        statusMessage = archived
            ? "已归档项目「\(name)」的 \(ids.count) 个会话"
            : "已取消归档项目「\(name)」的 \(ids.count) 个会话"
    }

    /// Move every session in a project into the app trash.
    func moveProjectToTrash(projectID: String, allowRecentlyActive: Bool = false) {
        let items = editableSessions(inProject: projectID)
        let ids = items.map(\.id)
        let name = sessions(inProject: projectID).first?.projectName ?? URL(fileURLWithPath: projectID).lastPathComponent
        guard !ids.isEmpty else {
            statusMessage = "项目「\(name)」下没有可删除的 Claude 会话"
            return
        }
        moveToTrash(ids: ids, allowRecentlyActive: allowRecentlyActive)
        if projectFilter == projectID && sessions(inProject: projectID).isEmpty {
            projectFilter = nil
        }
    }

    func exportProject(projectID: String, format: ExportFormat) {
        let items = sessions(inProject: projectID)
        let name = items.first?.projectName ?? URL(fileURLWithPath: projectID).lastPathComponent
        guard !items.isEmpty else {
            statusMessage = "项目「\(name)」下没有会话"
            return
        }
        export(sessions: items, format: format)
    }

    func revealProjectFolder(projectID: String) {
        guard FileManager.default.fileExists(atPath: projectID) else {
            statusMessage = "找不到项目目录：\(PathDetector.abbreviate(projectID))"
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: projectID, isDirectory: true))
    }

    func restoreFromTrash(id: String) {
        do {
            try trashService.restore(id)
            trashed = trashService.list()
            refresh()
            statusMessage = "已恢复，正在刷新列表…"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func purgeTrash(id: String) {
        do {
            try trashService.purge(id)
            trashed = trashService.list()
            statusMessage = "已永久删除"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func emptyTrash() {
        for item in trashService.list() {
            try? trashService.purge(item.id)
        }
        trashed = []
        statusMessage = "回收站已清空"
    }

    // MARK: - Export / Actions

    func export(sessions sessionsToExport: [SessionRecord], format: ExportFormat) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        panel.message = "选择导出目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        do {
            let urls = try ExportService.exportMany(sessionsToExport, format: format, to: dir)
            statusMessage = "已导出 \(urls.count) 个文件"
            DesktopAlerts.post("已导出 \(urls.count) 个文件。")
            if let first = urls.first {
                NSWorkspace.shared.activateFileViewerSelecting(urls.count == 1 ? [first] : [dir])
            }
        } catch {
            statusMessage = "导出失败: \(error.localizedDescription)"
        }
    }

    func copyResume(session: SessionRecord) {
        ResumeAction.copyCommand(for: session)
        statusMessage = "恢复命令已复制"
    }

    func reveal(session: SessionRecord) {
        ResumeAction.reveal(session)
    }

    func openTerminal(session: SessionRecord) {
        Task {
            statusMessage = await TerminalChoice.selected.launch(
                command: ResumeAction.command(for: session), directory: session.cwd
            )
        }
    }

    // MARK: - Overlay

    private func applyOverlay(_ session: SessionRecord) -> SessionRecord {
        overlayStore.overlay(for: session.id).applying(to: session)
    }
}
