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

    @Published private(set) var hiddenSessions: [SessionRecord] = []
    @Published private(set) var managingSources = false
    @Published var managementReport: String?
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
    private let indexStore: IndexStore
    private let overlayStore: OverlayStore
    private let trashService: TrashService
    private var searchIDs: Set<String>? = nil
    private let watcher = SessionWatcher()
    private var scanAgain = false
    private var notifyOnFinish = false
    private var scanTask: Task<Void, Never>?

    init(
        settingsStore: SettingsStore,
        indexStore: IndexStore = IndexStore(),
        overlayStore: OverlayStore = OverlayStore(),
        trashService: TrashService = TrashService()
    ) {
        self.indexStore = indexStore
        self.overlayStore = overlayStore
        self.trashService = trashService
        self.settingsStore = settingsStore
        usage = UsageStore(index: indexStore)
        useFullTextSearch = settingsStore.settings.enableFullTextSearch
        // Load cached index for instant UI, then refresh.
        let cached = indexStore.allSessions().map { applyOverlay($0) }
        splitHidden(cached)
        usage.reload(cached)
        if !AppPaths.testing {
            trashService.purgeExpired(retentionDays: settingsStore.settings.trashRetentionDays)
        }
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
            parts.append("未能保存 \(skipped) 项")
        }
        if changed > 0 { indexRevision += 1 }
        applySearch()
        statusMessage = parts.isEmpty ? "没有可归档的会话" : parts.joined(separator: "；")
    }

    func sessionCount(provider: SessionProvider) -> Int {
        summary.providers[provider, default: 0]
    }

    private func splitHidden(_ records: [SessionRecord]) {
        let hidden = records.filter { overlayStore.overlay(for: $0.id).isHidden == true }
        let ids = Set(hidden.map(\.id))
        let shown = records.filter { !ids.contains($0.id) }
        if sessions != shown { sessions = shown }
        if hiddenSessions != hidden { hiddenSessions = hidden }
    }

    func setHidden(_ records: [SessionRecord], hidden: Bool) {
        guard !managingSources else { return }
        var failures = 0
        for record in records {
            if !overlayStore.update(record.id, mutate: { $0.isHidden = hidden }) { failures += 1 }
        }
        splitHidden(sessions + hiddenSessions)
        indexRevision += 1
        applySearch()
        statusMessage = hidden ? "已在本机隐藏，原始记录未变" : "已取消隐藏"
        if let projectFilter, !sessions.contains(where: { $0.projectID == projectFilter }) {
            self.projectFilter = nil
        }
        if let tagFilter, summary.tagCounts[tagFilter] == nil { self.tagFilter = nil }
        if failures > 0 { managementReport = "\(failures) 项保存失败，请检查本地数据目录。" }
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
        guard !managingSources else {
            if rebuild { notifyOnFinish = true }
            return
        }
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
            let previous = sessions
            let previousHidden = hiddenSessions
            splitHidden(loaded)
            let needsRefresh = sessions != previous || hiddenSessions != previousHidden || !changed.isEmpty
            if let tagFilter, summary.tagCounts[tagFilter] == nil { self.tagFilter = nil }
            if let selectedID, changed.contains(selectedID) { previewRevision += 1 }
            if needsRefresh {
                indexRevision += 1
                usage.reload(loaded, changed: changed)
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
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !managingSources else { return }
        let record = sessions[idx]
        guard updateOrganization(sessionID, change: { $0.titleOverride = title }) else { return }
        if record.canEditSource {
            _ = MetaWriter.updateMeta(at: record.metaURL, title: title)
            sessions[idx].titleSource = "user"
            indexStore.upsert(sessions[idx], body: nil)
        }
        statusMessage = record.canEditSource ? "已重命名" : "已在 Threadmark 中重命名"
    }

    @discardableResult
    func setArchived(sessionID: String, archived: Bool, announce: Bool = true) -> Bool {
        guard !managingSources, let idx = sessions.firstIndex(where: { $0.id == sessionID }),
              overlayStore.update(sessionID, mutate: { $0.isArchivedOverride = archived }) else { return false }
        sessions[idx].isArchived = archived
        if sessions[idx].canEditSource {
            _ = MetaWriter.updateMeta(at: sessions[idx].metaURL, isArchived: archived)
            indexStore.upsert(sessions[idx], body: nil)
        }
        if announce {
            statusMessage = archived ? "已归档" : "已取消归档"
            indexRevision += 1
            applySearch()
        }
        return true
    }

    func resetOrganization(_ record: SessionRecord) {
        guard !record.canEditSource, !managingSources else { return }
        if overlayStore.update(record.id, mutate: {
            $0.titleOverride = nil
            $0.isArchivedOverride = nil
        }) {
            refresh()
        } else {
            managementReport = "恢复原始标题和归档状态失败。"
        }
    }

    func sync(_ change: SourceChange, to record: SessionRecord) {
        guard sessions.contains(record) else {
            managementReport = "会话发生变化，请刷新后重试。"
            return
        }
        let store = overlayStore
        manage { _, settings in
            do {
                try change.apply(to: record, settings: settings)
                let saved = store.update(record.id) { overlay in
                    switch change {
                    case .archive: overlay.isArchivedOverride = nil
                    case .title: overlay.titleOverride = nil
                    }
                }
                AuditLog.write("metadata.sync provider=\(record.provider.rawValue) id=\(record.id)")
                return [saved ? "来源已更新，正在刷新会话。" : "来源已更新，但本机覆盖层保存失败。"]
            } catch {
                return ["来源同步未完成：\(error.localizedDescription)"]
            }
        }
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
        indexRevision += 1
        applySearch()
        statusMessage = "已保存到本机"
        return true
    }

    // 在后台串行处理文件和数据库；扫描、监听和二次点击都不得插入事务中间。
    private func manage(_ operation: @escaping @Sendable (TrashService, AppSettings) -> [String]) {
        guard !managingSources else { return }
        managingSources = true
        let running = scanTask
        running?.cancel()
        isScanning = false
        let service = trashService
        let settings = settingsStore.settings
        Task {
            await running?.value
            let result = await Task.detached(priority: .userInitiated) {
                operation(service, settings)
            }.value
            trashed = service.list()
            managingSources = false
            managementReport = result.joined(separator: "\n")
            refresh(rebuild: notifyOnFinish)
        }
    }

    func moveToTrash(_ records: [SessionRecord]) {
        // 确认框持有固定快照，不在用户确认后重新扩大到整个项目。
        let current = Set(sessions)
        manage { service, settings in
            var count = 0
            var failures: [String] = []
            for record in records {
                do {
                    guard current.contains(record) else { throw ManagementError("会话已改变，请刷新后重试。") }
                    guard !record.isRecentlyActive else { throw ManagementError.active }
                    try service.moveToTrash(record, settings: settings)
                    count += 1
                } catch {
                    failures.append("\(record.provider.label) · \(record.displayTitle)：\(error.localizedDescription)")
                }
            }
            return ["已移入回收站 \(count) 项，未处理 \(failures.count) 项。"] + failures
        }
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

    func setArchived(projectID: String, archived: Bool) {
        setArchived(ids: sessions(inProject: projectID).map(\.id), archived: archived)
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
        guard !(sessions + hiddenSessions).contains(where: { $0.id == id }) else {
            managementReport = "已有同 ID 会话，未覆盖现有数据。"
            return
        }
        manage { service, settings in
            do {
                try service.restore(id, settings: settings)
                return ["已恢复会话，正在刷新索引。"]
            } catch {
                return ["恢复失败，备份已保留：\(error.localizedDescription)"]
            }
        }
    }

    func purgeTrash(_ records: [TrashedSession]) {
        manage { service, _ in
            var failures: [String] = []
            let existing = Set(service.list())
            for item in records {
                do {
                    guard existing.contains(item) else { throw TrashError.notFound }
                    try service.purge(item.id)
                } catch {
                    failures.append("\(item.original.displayTitle)：\(error.localizedDescription)")
                }
            }
            return ["已清理 \(records.count - failures.count) 项，失败 \(failures.count) 项。"] + failures
        }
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
