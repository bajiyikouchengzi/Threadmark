import SwiftUI
import AppKit

struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.openWindow) private var openWindow
    @State private var tabs: [String] = []
    @State private var editing: SessionRecord?
    @State private var renameText: String = ""
    @State private var showRename = false
    @State private var confirmTrash = false
    @State private var confirmActiveTrash = false
    @State private var pendingTrashIDs: [String] = []
    @State private var confirmProjectTrash = false
    @State private var confirmActiveProjectTrash = false
    @State private var pendingProject: ProjectGroup?

    @State private var sidebarWidth: CGFloat = 228
    @State private var listWidth: CGFloat = 356
    @State private var dragOrigin: CGFloat?

    var body: some View {
        let visible = appState.page == .sessions ? appState.visibleSessions : []
        GeometryReader { proxy in
            // 缩小窗口时优先收窄列表，保证正文和底部操作始终可用。
            let available = max(488, proxy.size.width - 362)
            let sidebar = min(sidebarWidth, available - 300)
            let list = min(listWidth, available - sidebar)
            HStack(spacing: 0) {
                LibrarySidebar { project in
                    projectContextMenu(for: project)
                }
                .frame(width: sidebar)
                splitHandle(width: $sidebarWidth, range: 188...min(280, available - 300))
                switch appState.page {
                case .overview:
                    OverviewView()
                case .usage:
                    UsageDashboard(filter: $appState.usageFilter)
                case .sessions:
                    SessionBrowser(sessions: visible) { session in
                        contextMenu(for: session)
                    }
                    .frame(width: list)
                    splitHandle(width: $listWidth, range: 300...min(520, available - sidebar))
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(LibraryStyle.paper)
                }
            }
        }
        .environmentObject(appState.usage)
        .foregroundStyle(LibraryStyle.ink)
        .tint(LibraryStyle.accent)
        .overlay(alignment: .top) {
            TitleDragArea().frame(height: 20)
        }
        .ignoresSafeArea()
        .onChange(of: appState.page == .sessions ? visible.map(\.id) : nil, initial: true) { _, selection in
            guard let ids = selection else { return }
            // 过滤后清除隐藏选择，批量操作只能作用于列表中仍可见的会话。
            let retained = appState.effectiveSelectionIDs.intersection(ids)
            if retained.isEmpty {
                if let first = ids.first {
                    appState.selectOnly(first)
                } else {
                    appState.clearSelection()
                }
            } else if retained != appState.effectiveSelectionIDs {
                appState.selectedIDs = retained
                if !retained.contains(appState.selectedID ?? "") {
                    appState.selectedID = ids.first(where: retained.contains)
                }
            }
        }
        .onChange(of: appState.indexRevision) {
            let live = Set(appState.sessions.map(\.id))
            tabs.removeAll { !live.contains($0) }
        }
        .sheet(item: $editing) { record in
            AnnotationEditor(session: record)
        }
        .alert("重命名会话", isPresented: $showRename) {
            TextField("标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let id = appState.selectedID {
                    appState.rename(sessionID: id, to: renameText)
                }
            }
        } message: {
            Text("将同时写回 Desktop 元数据（若存在）与本地覆盖层。")
        }
        .confirmationDialog(
            "移入回收站？",
            isPresented: $confirmTrash,
            titleVisibility: .visible
        ) {
            Button(activeCount(in: pendingTrashIDs) > 0 ? "仅删除非活跃会话" : "移入回收站", role: .destructive) {
                appState.moveToTrash(ids: pendingTrashIDs)
                pendingTrashIDs = []
            }
            if activeCount(in: pendingTrashIDs) > 0 {
                Button("继续确认删除活跃会话…", role: .destructive) {
                    DispatchQueue.main.async { confirmActiveTrash = true }
                }
            }
            Button("取消", role: .cancel) {
                pendingTrashIDs = []
            }
        } message: {
            let size = pendingTrashIDs
                .compactMap { id in appState.sessions.first { $0.id == id }?.byteSize }
                .reduce(Int64(0), +)
            let active = activeCount(in: pendingTrashIDs)
            Text("将处理 \(pendingTrashIDs.count) 个会话（约 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))）。\(active > 0 ? "其中 \(active) 个在最近 2 分钟内仍有活动，默认会跳过。" : "")可在 \(settingsStore.settings.trashRetentionDays) 天内恢复。")
        }
        .confirmationDialog(
            "确认删除活跃会话？",
            isPresented: $confirmActiveTrash,
            titleVisibility: .visible
        ) {
            Button("仍然移入回收站", role: .destructive) {
                appState.moveToTrash(ids: pendingTrashIDs, allowRecentlyActive: true)
                pendingTrashIDs = []
            }
            Button("取消", role: .cancel) { pendingTrashIDs = [] }
        } message: {
            Text("有 \(activeCount(in: pendingTrashIDs)) 个会话可能仍被 Claude 写入。强制移动可能中断当前会话，请确认 Claude 已停止使用这些会话。")
        }
        .confirmationDialog(
            projectTrashTitle,
            isPresented: $confirmProjectTrash,
            titleVisibility: .visible
        ) {
            Button(projectActiveCount > 0 ? "仅删除非活跃会话" : "删除该项目全部会话", role: .destructive) {
                if let project = pendingProject {
                    appState.moveProjectToTrash(projectID: project.id)
                }
                pendingProject = nil
            }
            if projectActiveCount > 0 {
                Button("继续确认删除活跃会话…", role: .destructive) {
                    DispatchQueue.main.async { confirmActiveProjectTrash = true }
                }
            }
            Button("取消", role: .cancel) {
                pendingProject = nil
            }
        } message: {
            if let project = pendingProject {
                let editable = appState.editableSessions(inProject: project.id)
                let count = editable.count
                let size = editable.reduce(Int64(0)) { $0 + $1.byteSize }
                Text("项目「\(project.name)」有 \(count) 个 Claude 会话可删除（约 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))）。\(projectActiveCount > 0 ? "其中 \(projectActiveCount) 个最近仍有活动，默认会跳过。" : "")其他来源的会话保持只读。只处理 \(PathDetector.abbreviate(project.path)) 下的会话，不会删除项目源码。")
            }
        }
        .confirmationDialog(
            "确认删除项目中的活跃会话？",
            isPresented: $confirmActiveProjectTrash,
            titleVisibility: .visible
        ) {
            Button("仍然删除全部会话", role: .destructive) {
                if let project = pendingProject {
                    appState.moveProjectToTrash(projectID: project.id, allowRecentlyActive: true)
                }
                pendingProject = nil
            }
            Button("取消", role: .cancel) { pendingProject = nil }
        } message: {
            Text("该项目有 \(projectActiveCount) 个会话可能仍被 Claude 写入。强制移动可能中断当前会话。")
        }
    }

    private func splitHandle(width: Binding<CGFloat>, range: ClosedRange<CGFloat>) -> some View {
        Rectangle()
            .fill(LibraryStyle.line)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            NSCursor.resizeLeftRight.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let origin = dragOrigin ?? min(width.wrappedValue, range.upperBound)
                                dragOrigin = origin
                                let next = origin + drag.translation.width
                                width.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
                            }
                            .onEnded { _ in dragOrigin = nil }
                    )
            }
            .zIndex(1)
    }

    private var projectTrashTitle: String {
        if let project = pendingProject {
            return "删除项目「\(project.name)」的全部会话？"
        }
        return "删除项目全部会话？"
    }

    private var projectActiveCount: Int {
        guard let project = pendingProject else { return 0 }
        return appState.editableSessions(inProject: project.id).filter(\.isRecentlyActive).count
    }

    private var selectionCanEdit: Bool {
        appState.selectedSessions.contains(where: \.canEditSource)
    }

    private func activeCount(in ids: [String]) -> Int {
        let idSet = Set(ids)
        return appState.sessions.filter { idSet.contains($0.id) && $0.isRecentlyActive }.count
    }

    @ViewBuilder
    private func projectContextMenu(for project: ProjectGroup) -> some View {
        let count = appState.sessionCount(inProject: project.id)
        let editable = appState.editableSessions(inProject: project.id)
        let editableCount = editable.count
        let editableSize = editable.reduce(Int64(0)) { $0 + $1.byteSize }
        let archivedCount = editable.filter(\.isArchived).count
        let activeCount = editableCount - archivedCount

        Button("查看该项目会话") {
            appState.page = .sessions
            appState.projectFilter = project.id
            if appState.filter == .trash { appState.filter = .all }
        }
        ProjectEditorMenu(path: project.path)
        Button("在 Finder 中打开项目目录") {
            appState.revealProjectFolder(projectID: project.id)
        }
        Divider()
        Menu("导出该项目全部会话") {
            Button("Markdown") { appState.exportProject(projectID: project.id, format: .markdown) }
            Button("JSON") { appState.exportProject(projectID: project.id, format: .json) }
            Button("Zip 打包") { appState.exportProject(projectID: project.id, format: .zipBundle) }
        }
        .disabled(count == 0)
        Divider()
        if activeCount > 0 {
            Button("归档该项目的 Claude 会话（\(activeCount)）") {
                appState.setArchived(projectID: project.id, archived: true)
            }
        }
        if archivedCount > 0 {
            Button("取消归档该项目会话（\(archivedCount)）") {
                appState.setArchived(projectID: project.id, archived: false)
            }
        }
        Divider()
        Button("删除该项目的 Claude 会话（\(editableCount) · \(ByteCountFormatter.string(fromByteCount: editableSize, countStyle: .file))）", role: .destructive) {
            pendingProject = project
            confirmProjectTrash = true
        }
        .disabled(editableCount == 0)
    }

    @ViewBuilder
    private var detail: some View {
        if appState.filter == .trash {
            EmptyPane(
                symbol: "trash",
                title: "回收站",
                message: "会话保留 \(settingsStore.settings.trashRetentionDays) 天。可在左侧恢复会话，永久删除后将无法找回。"
            )
        } else if appState.effectiveSelectionIDs.count > 1 {
            multiSelectDetail
        } else if let session = appState.selectedSession {
            VStack(spacing: 0) {
                if !tabs.isEmpty {
                    ReaderTabs(tabs: $tabs, active: session.id)
                }
                SessionDetailView(session: session, edit: { editing = session }) {
                    contextMenu(for: session)
                }
                .id(session.id)
            }
        } else {
            EmptyPane(
                symbol: "text.bubble",
                title: "选择会话",
                message: "从左侧选择会话阅读内容，或按 ⌘F 搜索。"
            )
        }
    }

    private var multiSelectDetail: some View {
        let items = appState.selectedSessions
        let total = items.reduce(Int64(0)) { $0 + $1.byteSize }
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("已选择 \(items.count) 个会话")
                    .font(.system(size: 21, weight: .semibold))
                Spacer()
                IconControl("清除选择", "xmark") { appState.clearSelection() }
            }
            Text("共 \(LibraryStyle.size(total))  ·  \(editableSelectionIDs.count) 个可编辑")
                .foregroundStyle(LibraryStyle.muted)
            HStack {
                Menu("批量导出") {
                    ForEach(ExportFormat.allCases) { format in
                        Button(format.label) { appState.exportSelection(format: format) }
                    }
                }
                .fixedSize()
                Menu("整理") {
                    Button("归档 Claude 会话") { appState.archiveSelection() }
                    Button("取消归档 Claude 会话") { appState.archiveSelection(archived: false) }
                    Divider()
                    Button("移入回收站…", role: .destructive) {
                        pendingTrashIDs = editableSelectionIDs
                        confirmTrash = true
                    }
                }
                .fixedSize()
                .disabled(!selectionCanEdit)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(items) { session in
                        HStack {
                            ProviderMark(provider: session.provider)
                            Text(session.displayTitle).lineLimit(1)
                            Spacer()
                            Text(session.formattedSize).foregroundStyle(LibraryStyle.muted)
                            IconControl("取消选中", "minus.circle") { appState.toggleSelection(session.id) }
                        }
                    }
                }
            }
        }
        .padding(26)
    }

    @ViewBuilder
    private func contextMenu(for session: SessionRecord) -> some View {
        Button("在新标签页中打开") {
            if let current = appState.selectedID, !tabs.contains(current) { tabs.append(current) }
            if !tabs.contains(session.id) { tabs.append(session.id) }
            appState.selectOnly(session.id)
        }
        Button("在独立窗口中打开") { openWindow(id: "reader", value: session.id) }
        if let path = session.cwd { ProjectEditorMenu(path: path) }
        Divider()
        Button("复制恢复命令") { appState.copyResume(session: session) }
        Button("在终端继续") { appState.openTerminal(session: session) }
        Button("在 Finder 中显示") { appState.reveal(session: session) }
        Divider()
        Button("导出 Markdown…") { appState.export(sessions: [session], format: .markdown) }
        Button("导出 JSON…") { appState.export(sessions: [session], format: .json) }
        Button("导出 Zip…") { appState.export(sessions: [session], format: .zipBundle) }
        Divider()
        Button(session.isPinned ? "取消置顶" : "置顶会话") {
            appState.togglePin(sessionID: session.id)
        }
        Button("编辑标签与备注…") { editing = session }
        Button(session.isFavorite ? "取消收藏" : "收藏") {
            appState.toggleFavorite(sessionID: session.id)
        }
        if session.canEditSource {
            Button(session.isArchived ? "取消归档" : "归档") {
                appState.setArchived(sessionID: session.id, archived: !session.isArchived)
            }
            Button("重命名…") {
                appState.selectOnly(session.id)
                renameText = session.displayTitle
                showRename = true
            }
            Divider()
            if appState.effectiveSelectionIDs.count > 1 {
                Button("删除选中的 Claude 会话", role: .destructive) {
                    pendingTrashIDs = editableSelectionIDs
                    confirmTrash = true
                }
                Button("导出选中 Zip…") { appState.exportSelection(format: .zipBundle) }
            } else {
                Button("移入回收站", role: .destructive) {
                    pendingTrashIDs = [session.id]
                    confirmTrash = true
                }
            }
        }
    }

    private var editableSelectionIDs: [String] {
        appState.selectedSessions.filter(\.canEditSource).map(\.id)
    }
}

// 隐藏系统标题栏后，保留顶部空白区的窗口拖动手势。
private struct TitleDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}
}
