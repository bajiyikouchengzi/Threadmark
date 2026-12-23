import SwiftUI

struct SessionBrowser<RowMenu: View>: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var showErrors = false
    @State private var saving = false
    @State private var savedName = ""
    @State private var purgeTargets: [TrashedSession] = []
    @State private var restoreTarget: TrashedSession?
    @State private var confirmPurge = false

    let sessions: [SessionRecord]
    @ViewBuilder let rowMenu: (SessionRecord) -> RowMenu

    private var isTrash: Bool { appState.filter == .trash }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !isTrash {
                searchField
                filters
            }
            if isTrash {
                trashList
            } else if sessions.isEmpty {
                emptyList
            } else {
                rows
            }
            footer
        }
        .background(LibraryStyle.list)
        .onChange(of: appState.searchText) { appState.applySearch() }
        .onChange(of: appState.useFullTextSearch) { appState.applySearch() }
        .onChange(of: settingsStore.settings.enableFullTextSearch) {
            appState.useFullTextSearch = settingsStore.settings.enableFullTextSearch
            appState.applySearch()
        }
        .alert("保存常用搜索", isPresented: $saving) {
            TextField("名称", text: $savedName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                appState.searches.record(
                    appState.searchText, fullText: appState.useFullTextSearch,
                    name: savedName, filters: appState.searchFilters
                )
            }
            .disabled(savedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("保存关键词、全文开关以及当前来源、会话分类、标签和项目筛选。")
        }
        .sheet(isPresented: $appState.showAdvancedSearch) {
            AdvancedSearchView(
                draft: appState.searchQuery,
                bodyEnabled: settingsStore.settings.enableFullTextSearch
            ) { criteria in
                appState.searchText = criteria.serialized
                appState.rememberSearch()
            }
        }
        .confirmationDialog("永久删除 \(purgeTargets.count) 份会话备份？", isPresented: $confirmPurge, titleVisibility: .visible) {
            Button("永久删除", role: .destructive) { appState.purgeTrash(purgeTargets) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法再通过 Threadmark 恢复。不会删除原路径上的新文件。")
        }
        .alert("恢复到原客户端？", isPresented: Binding(
            get: { restoreTarget != nil },
            set: { if !$0 { restoreTarget = nil } }
        ), presenting: restoreTarget) { item in
            Button("取消", role: .cancel) {}
            Button("已退出客户端，恢复") { appState.restoreFromTrash(id: item.id) }
        } message: { item in
            Text("\(item.original.provider.label) · \(item.original.displayTitle)\n将恢复原文件或会话数据库记录。请先退出客户端，发生冲突会保留备份。")
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(appState.filter.label)
                .font(.system(size: 20, weight: .bold))
            Text((isTrash ? appState.trashed.count : sessions.count).formatted())
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(LibraryStyle.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(LibraryStyle.muted.opacity(0.09), in: Capsule())
            Spacer(minLength: 0)
            if !isTrash {
                IconControl("高级搜索  ⌘⇧F", "line.3.horizontal.decrease.circle") {
                    appState.showAdvancedSearch = true
                }
                IconControl("刷新索引  ⌘R", "arrow.clockwise") { appState.refresh() }
                    .disabled(appState.isScanning)
                Menu {
                    Picker("排序", selection: $appState.sort) {
                        ForEach(SessionSort.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("保存当前搜索…") { requestSave() }
                        .disabled(
                            (appState.searchText.isEmpty && appState.searchFilters == SearchFilters())
                                || !appState.searchQuery.pattern.valid
                        )
                    Button("全选当前列表") { appState.selectAllVisible() }
                    Button("导出当前列表为 ZIP…") {
                        appState.export(sessions: sessions, format: .zipBundle)
                    }
                    .disabled(sessions.isEmpty)
                    Button("重置筛选") { appState.resetFilters() }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 24, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(LibraryStyle.muted)
                .help("排序：\(appState.sort.label) · 列表操作")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 26)
        .padding(.bottom, 15)
    }

    private func requestSave() {
        savedName = appState.searchText.isEmpty ? appState.filter.label : appState.searchText
        saving = true
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button { searchFocused = true } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(LibraryStyle.faint)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .buttonStyle(.plain)
            .help("搜索会话  ⌥⌘F")
            TextField(appState.useFullTextSearch ? "搜索会话与正文" : "搜索标题、路径、标签或备注", text: $appState.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { appState.rememberSearch() }
                .onExitCommand {
                    appState.searchText = ""
                    searchFocused = false
                }
            if appState.searching {
                ProgressView().controlSize(.small)
            } else if !appState.searchText.isEmpty {
                IconControl("保存当前搜索", "bookmark") { requestSave() }
                    .disabled(!appState.searchQuery.pattern.valid)
                IconControl("清除搜索", "xmark.circle.fill") { appState.searchText = "" }
            } else if !searchFocused {
                Text("⌥⌘F").font(.system(size: 11)).foregroundStyle(LibraryStyle.faint)
            }
            Divider().frame(height: 14)
            let full = appState.searchQuery.scope.bodyOnly
                || (appState.searchQuery.scope == .all && appState.useFullTextSearch)
            Button {
                appState.useFullTextSearch.toggle()
            } label: {
                Text(appState.searchQuery.scope == .all ? "全文" : appState.searchQuery.scope.label)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .foregroundStyle(full ? LibraryStyle.accent : LibraryStyle.muted)
                    .background(full ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(!settingsStore.settings.enableFullTextSearch || appState.searchQuery.scope != .all)
            .help(settingsStore.settings.enableFullTextSearch ? "同时搜索已索引的正文" : "请先在设置中启用正文索引")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 35)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(searchFocused ? LibraryStyle.accent : LibraryStyle.line, lineWidth: 1)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var filters: some View {
        if appState.providerFilter != .all || appState.projectFilter != nil || appState.tagFilter != nil {
            HStack(spacing: 6) {
                if appState.providerFilter != .all {
                    chip(appState.providerFilter.label) { appState.providerFilter = .all }
                }
                if let tag = appState.tagFilter {
                    chip("#" + tag) { appState.tagFilter = nil }
                }
                if let project = appState.projectFilter {
                    chip(URL(fileURLWithPath: project).lastPathComponent) { appState.projectFilter = nil }
                        .help(project)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private func chip(_ label: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                Text(label).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 23)
            .foregroundStyle(LibraryStyle.accent)
            .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    Color.clear.frame(height: 0).id("list-start")
                    ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                        if let label = sectionTitle(at: index) {
                            Text(label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(LibraryStyle.faint)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.top, index == 0 ? 2 : 12)
                                .padding(.bottom, 5)
                        }
                        SessionRow(
                            session: session,
                            date: appState.sort == .created ? session.createdAt : session.lastActivityAt,
                            selected: appState.effectiveSelectionIDs.contains(session.id),
                            query: appState.searchQuery.text,
                            snippet: appState.searchSnippets[session.id]
                        )
                        .environment(\.searchPattern, appState.searchQuery.pattern)
                        .id(session.id)
                        .onTapGesture { select(session, at: index) }
                        .contextMenu { rowMenu(session) }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 12)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1, proxy: proxy) }
            .onKeyPress(.downArrow) { moveSelection(1, proxy: proxy) }
            .onChange(of: appState.selectedID, initial: true) { _, id in
                if let id, id != sessions.first?.id { proxy.scrollTo(id) }
            }
            .onChange(of: sessions.first?.id) {
                // 后台新消息改变排序时，不打断正在浏览历史记录的用户。
                if appState.selectedID == sessions.first?.id {
                    proxy.scrollTo("list-start", anchor: .top)
                }
            }
        }
    }

    private func sectionTitle(at index: Int) -> String? {
        if sessions[index].isPinned { return index == 0 ? "已置顶" : nil }
        let first = index == 0 || sessions[index - 1].isPinned
        let sort = appState.sort
        guard sort == .lastActivity || sort == .created else {
            return first ? "按\(sort.label)排序" : nil
        }
        func day(_ session: SessionRecord) -> Date? {
            let date = sort == .created ? session.createdAt : session.lastActivityAt
            return date.map { Calendar.current.startOfDay(for: $0) }
        }
        let current = day(sessions[index])
        if !first && current == day(sessions[index - 1]) { return nil }
        guard let current else { return "时间未知" }
        if Calendar.current.isDateInToday(current) { return "今天" }
        if Calendar.current.isDateInYesterday(current) { return "昨天" }
        return current.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
    }

    private func moveSelection(_ delta: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        let index = sessions.firstIndex { $0.id == appState.selectedID }
        let next = index.map { $0 + delta } ?? 0
        guard sessions.indices.contains(next) else { return .ignored }
        let session = sessions[next]
        appState.selectOnly(session.id)
        proxy.scrollTo(session.id)
        return .handled
    }

    private func select(_ session: SessionRecord, at index: Int) {
        appState.rememberSearch()
        searchFocused = false
        listFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            appState.toggleSelection(session.id)
        } else if flags.contains(.shift),
                  let anchor = appState.selectedID,
                  let from = sessions.firstIndex(where: { $0.id == anchor }) {
            let range = min(from, index)...max(from, index)
            appState.selectedIDs = Set(sessions[range].map(\.id))
            appState.selectedID = session.id
        } else {
            appState.selectOnly(session.id)
        }
    }

    private var emptyList: some View {
        VStack(spacing: 4) {
            if !appState.searchQuery.pattern.valid {
                EmptyPane(symbol: "exclamationmark.triangle", title: "正则表达式无效", message: "请检查语法，表达式最长 1024 字节。")
            } else if appState.isScanning {
                ProgressView().controlSize(.small)
                Text(appState.scanPhase).foregroundStyle(LibraryStyle.muted)
            } else {
                let missingIndex = appState.searchQuery.scope.bodyOnly && !settingsStore.settings.enableFullTextSearch
                EmptyPane(
                    symbol: "magnifyingglass",
                    title: missingIndex ? "正文索引已关闭" : "没有匹配的会话",
                    message: missingIndex ? "请在设置中启用全文索引并重新扫描。" : "试试其他关键词，或清除当前筛选条件。"
                )
                Button("清除筛选") { appState.resetFilters() }
                    .buttonStyle(ActionStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var trashList: some View {
        if appState.trashed.isEmpty {
            EmptyPane(symbol: "trash", title: "回收站为空", message: "移入回收站的会话会出现在这里。")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(appState.trashed) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ProviderMark(provider: item.original.provider)
                                Text(item.original.displayTitle).font(.headline).lineLimit(2)
                            }
                            if item.managed?.pending == true {
                                Text("操作中断 · 已保护备份，请在 Finder 检查").foregroundStyle(.orange)
                            }
                            Text(item.original.cwd ?? item.id)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack {
                                Text("删除于 \(item.trashedAt.formatted(date: .abbreviated, time: .omitted))")
                                Spacer()
                                Button("恢复") { restoreTarget = item }
                                IconControl("永久删除", "trash", tint: .red) { requestPurge(item) }
                            }
                            .disabled(item.managed?.pending == true)
                        }
                        .font(.caption)
                        .contextMenu {
                            Button("恢复") { restoreTarget = item }
                                .disabled(item.managed?.pending == true)
                            Button("在 Finder 查看备份") { NSWorkspace.shared.open(item.trashDirectory) }
                            Button("永久删除…", role: .destructive) { requestPurge(item) }
                                .disabled(item.managed?.pending == true)
                        }
                        Divider()
                    }
                }
                .padding(18)
            }
        }
    }

    private func requestPurge(_ item: TrashedSession?) {
        purgeTargets = item.map { [$0] } ?? appState.trashed
        confirmPurge = true
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                if isTrash {
                    Button("清空回收站…", role: .destructive) { requestPurge(nil) }
                        .disabled(appState.trashed.isEmpty)
                    if let message = appState.statusMessage {
                        Text(message).lineLimit(1).help(message)
                    }
                } else if appState.effectiveSelectionIDs.count > 1 {
                    Text("已选 \(appState.effectiveSelectionIDs.count) 项")
                    Spacer()
                    Button("全选") { appState.selectAllVisible() }
                    Button("清除") { appState.clearSelection() }
                } else if appState.isScanning {
                    ProgressView().controlSize(.small)
                    Text(appState.scanPhase)
                    Spacer()
                    if appState.scanTotal > 0 {
                        Text("\(appState.scanCurrent) / \(appState.scanTotal)").monospacedDigit()
                    }
                } else {
                    Image(systemName: "info.circle")
                    Text(appState.statusMessage ?? "本地索引")
                        .lineLimit(1)
                        .help(appState.statusMessage ?? "")
                }
                Spacer(minLength: 0)
                if !appState.lastErrors.isEmpty {
                    Button { showErrors = true } label: {
                        Label("\(appState.lastErrors.count)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(LibraryStyle.gold)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showErrors) {
                        ScrollView {
                            Text(appState.lastErrors.joined(separator: "\n\n"))
                                .textSelection(.enabled)
                                .padding(16)
                        }
                        .frame(width: 360, height: 240)
                    }
                }
            }
            .controlSize(.small)
            .font(.system(size: 11))
            .foregroundStyle(LibraryStyle.muted)
            .padding(.horizontal, 16)
            .frame(height: 64)
        }
    }
}

private struct SessionRow: View {
    let session: SessionRecord
    let date: Date?
    let selected: Bool
    let query: String
    let snippet: String?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                if session.isPinned {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(LibraryStyle.accent)
                }
                if session.isFavorite {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(LibraryStyle.gold)
                }
                MatchText(text: session.displayTitle, query: query)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? LibraryStyle.accent : LibraryStyle.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let notes = session.notes {
                    Image(systemName: "note.text")
                        .font(.caption)
                        .foregroundStyle(LibraryStyle.muted)
                        .help(notes)
                }
                if let date {
                    Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(LibraryStyle.faint)
                        .fixedSize()
                }
            }
            HStack(spacing: 5) {
                ProviderMark(provider: session.provider, size: 15)
                Text(session.provider.label)
                    .fontWeight(.medium)
                    .fixedSize()
                if session.isArchived {
                    Image(systemName: "archivebox").help("已归档")
                }
                if let project = session.projectName {
                    Text("·")
                    MatchText(text: project, query: query).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(session.formattedSize)
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(LibraryStyle.faint)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(LibraryStyle.muted)
            if let snippet {
                MatchText(text: snippet, query: query)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(LibraryStyle.muted)
            }
            if !session.tags.isEmpty {
                MatchText(text: session.tags.map { "#" + $0 }.joined(separator: "   "), query: query)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LibraryStyle.accent)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: (session.tags.isEmpty ? 67 : 89) + (snippet == nil ? 0 : 23))
        .contentShape(Rectangle())
        .background(
            selected ? LibraryStyle.selection : LibraryStyle.muted.opacity(hovering ? 0.07 : 0),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
