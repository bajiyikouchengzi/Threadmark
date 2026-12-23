import SwiftUI

struct SessionDetailView<Actions: View>: View {
    @EnvironmentObject private var appState: AppState
    private enum DetailTab: String, CaseIterable {
        case conversation = "会话内容"
        case usage = "用量"
        case info = "详细信息"
    }

    @State private var selectedTab: DetailTab = .conversation
    @State private var handoff = false
    @State private var find = false
    var standalone = false
    @State private var copied = false

    let session: SessionRecord
    let edit: () -> Void
    @ViewBuilder let actions: () -> Actions

    private var criteria: SessionQuery {
        guard !standalone, appState.searchQuery.needsBody,
              appState.searchSnippets[session.id] != nil else { return SessionQuery() }
        return appState.searchQuery
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch selectedTab {
            case .conversation: ConversationReader(session: session, global: criteria, finding: $find)
            case .usage: SessionUsageView(id: session.id)
            case .info: info
            }
            Divider()
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $handoff) {
            HandoffView(session: session)
        }
        .onChange(of: appState.searchText) {
            if !standalone && !appState.searchText.isEmpty { selectedTab = .conversation }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { copied = false }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 5) {
                ProviderMark(provider: session.provider, size: 22)
                Text(session.provider.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !session.canEditSource {
                    ViewThatFits(in: .horizontal) {
                        Text("本机整理").fixedSize()
                        Image(systemName: "tag")
                    }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LibraryStyle.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 5))
                        .help("标题和归档仅本机生效；移入回收站会处理真实来源数据")
                }
                Spacer(minLength: 0)
                IconControl("会话内查找  ⌘F", "magnifyingglass") {
                    selectedTab = .conversation
                    find = true
                }
                .keyboardShortcut("f", modifiers: .command)
                IconControl(
                    session.isPinned ? "取消置顶" : "置顶会话",
                    session.isPinned ? "pin.fill" : "pin",
                    tint: session.isPinned ? LibraryStyle.accent : LibraryStyle.muted
                ) {
                    appState.togglePin(sessionID: session.id)
                }
                IconControl(
                    session.isFavorite ? "取消收藏" : "收藏",
                    session.isFavorite ? "star.fill" : "star",
                    tint: session.isFavorite ? LibraryStyle.gold : LibraryStyle.muted
                ) {
                    appState.toggleFavorite(sessionID: session.id)
                }
                Menu {
                    ForEach(ExportFormat.allCases) { format in
                        Button(format.label) { appState.export(sessions: [session], format: format) }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 26, height: 28)
                }
                .fixedSize()
                .help("导出会话")
                Menu(content: actions) {
                    Image(systemName: "ellipsis")
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("更多操作")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .foregroundStyle(LibraryStyle.muted)
            .font(.system(size: 15))
            .fixedSize(horizontal: false, vertical: true)
            MatchText(text: session.displayTitle, query: standalone ? "" : appState.searchQuery.text)
                .environment(\.searchPattern, appState.searchQuery.pattern)
                .font(.system(size: 22, weight: .bold))
                .lineLimit(2)
                .lineSpacing(3)
                .textSelection(.enabled)
                .help(session.displayTitle)
            HStack(spacing: 7) {
                if let name = session.projectName {
                    Image(systemName: "folder")
                    Text(name).lineLimit(1).truncationMode(.middle)
                        .help(session.cwd ?? name)
                }
                if let date = session.lastActivityAt {
                    if session.projectName != nil { Text("·") }
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            .foregroundStyle(LibraryStyle.muted)
            .font(.system(size: 12))
            HStack(spacing: 14) {
                ForEach(DetailTab.allCases, id: \.self) { tab($0) }
                Spacer(minLength: 0)
                Button(action: edit) {
                    ViewThatFits(in: .horizontal) {
                        Label("标签与备注", systemImage: session.notes == nil ? "tag" : "note.text").fixedSize()
                        Image(systemName: session.notes == nil ? "tag" : "note.text")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(LibraryStyle.accent)
                    .padding(.horizontal, 5)
                    .frame(height: 26)
                }
                .buttonStyle(QuietButtonStyle())
                .help("标签与备注")
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
    }

    private func tab(_ item: DetailTab) -> some View {
        let active = selectedTab == item
        return Button { selectedTab = item } label: {
            Text(item.rawValue)
                .fixedSize()
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted)
                .frame(height: 36)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if active {
                        Capsule().fill(LibraryStyle.accent).frame(height: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var info: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                field("标签", session.tags.isEmpty ? nil : session.tags.joined(separator: " · "))
                field("备注", session.notes)
                field("会话 ID", session.nativeSessionID)
                field("来源", session.originLabel)
                let model = session.model.map(ModelIdentity.init)
                field("模型", model?.base)
                field("推理强度", session.effort ?? model?.effort)
                field("项目路径", session.cwd)
                field("Git 分支", session.gitBranch)
                Divider()
                field("创建时间", session.createdAt?.formatted(date: .abbreviated, time: .standard))
                field("最近活动", session.lastActivityAt?.formatted(date: .abbreviated, time: .standard))
                field("会话大小", session.formattedSize)
                field("采样消息", session.messageCount.map(String.init))
                field("完成轮次", session.completedTurns.map(String.init))
                field("归档状态", session.isArchived ? "已归档" : "未归档")
                Divider()
                field("元数据", session.metaURL?.path)
                field("消息日志", session.transcriptURL?.path)
                field("数据容器", session.containerURL?.path)
                field("读取提示", session.parseError)
            }
            .textSelection(.enabled)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(label)
                    .foregroundStyle(LibraryStyle.muted)
                    .frame(width: 74, alignment: .leading)
                Text(value).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            IconControl("在 Finder 中显示", "folder") { appState.reveal(session: session) }
            Button { handoff = true } label: {
                ViewThatFits(in: .horizontal) {
                    Label("跨平台接续", systemImage: "arrow.triangle.branch").fixedSize()
                    Label("接续", systemImage: "arrow.triangle.branch").fixedSize()
                }
            }
            .buttonStyle(ActionStyle())
            .help("跨平台接续 · 预览并复制上下文")
            .accessibilityLabel("跨平台接续")
            Spacer(minLength: 0)
            Button {
                appState.copyResume(session: session)
                copied = true
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label(copied ? "已复制" : "复制命令", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .fixedSize()
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
            }
            .buttonStyle(ActionStyle())
            .accessibilityLabel(copied ? "已复制" : "复制恢复命令")
            .help(ResumeAction.command(for: session))
            Button {
                appState.openTerminal(session: session)
            } label: {
                Label("在终端继续", systemImage: "terminal").fixedSize()
            }
            .buttonStyle(ActionStyle(primary: true))
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }
}

struct MessageView: View {
    let turn: TranscriptTurn
    let provider: SessionProvider
    let pattern: SearchPattern
    @State private var expanded = false
    @State private var copied = false
    @State private var hovering = false

    private var isUser: Bool { turn.role == "user" }

    var body: some View {
        let prefix = turn.text.prefix(1_801)
        let lines = prefix.split(separator: "\n", maxSplits: 30, omittingEmptySubsequences: false)
        let long = prefix.count > 1_800 || lines.count > 30
        let matched = !pattern.text.isEmpty
        let preview = long && !expanded && !matched
            ? String(lines.prefix(20).joined(separator: "\n").prefix(800))
            : turn.text
        VStack(alignment: isUser ? .trailing : .leading, spacing: 7) {
            HStack(spacing: 8) {
                if isUser {
                    Spacer(minLength: 0)
                    copyButton
                    timestamp
                    Text("我").font(.system(size: 13, weight: .semibold))
                    Image(systemName: "person.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(LibraryStyle.accent)
                        .frame(width: 26, height: 26)
                        .background(LibraryStyle.selection, in: Circle())
                } else {
                    ProviderMark(provider: provider, size: 19)
                        .frame(width: 26, height: 26)
                        .background(provider.tint.opacity(0.11), in: Circle())
                    Text(provider.label).font(.system(size: 13, weight: .semibold))
                    timestamp
                    Spacer(minLength: 0)
                    copyButton
                }
            }

            MessageMarkdown(source: preview, pattern: pattern)
                .padding(.horizontal, isUser ? 14 : 0)
                .padding(.vertical, isUser ? 11 : 0)
                .background {
                    if isUser {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 14,
                            bottomLeadingRadius: 14,
                            bottomTrailingRadius: 14,
                            topTrailingRadius: 4
                        )
                        .fill(LibraryStyle.selection)
                    }
                }
                .padding(.leading, 34)
                .padding(.trailing, isUser ? 34 : 0)
            if long && !matched {
                Button(expanded ? "收起" : "展开消息") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .foregroundStyle(LibraryStyle.accent)
                    .padding(.horizontal, 34)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { copied = false }
        }
    }

    @ViewBuilder
    private var timestamp: some View {
        if let date = SessionScanner.parseTimestamp(turn.timestamp) {
            Text(date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(LibraryStyle.faint)
        }
    }

    private var copyButton: some View {
        IconControl(copied ? "已复制" : "复制消息", copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(turn.text, forType: .string)
            copied = true
        }
        .opacity(hovering || copied ? 1 : 0)
    }
}
