import SwiftUI

struct ConversationReader: View {
    @EnvironmentObject private var state: AppState
    let session: SessionRecord
    let global: SessionQuery
    @Binding var finding: Bool
    @FocusState private var focused: Bool
    @State private var local = SessionQuery()
    @State private var applied = SearchPattern("")
    private var criteria: SessionQuery { finding ? local : global }
    private var query: String { criteria.text }

    @State private var turns: [TranscriptTurn] = []
    @State private var hits: [Int] = []
    @State private var hitIndex = 0
    @State private var visible: Int?
    @State private var pending: ReadingMark?
    @State private var loading = true
    @State private var complete = false
    @State private var requestFull = false
    @State private var jumpToEnd = false
    @State private var outline = false
    @State private var outlineHit: Int?
    @State private var outlineKeyword = ""
    @State private var loadedVersion: Version?

    private struct Version: Equatable {
        let date: Date?
        let revision: Int
    }

    private struct LoadKey: Equatable {
        let version: Version
        let full: Bool
        let criteria: SessionQuery
        let finding: Bool
    }

    private var loadKey: LoadKey {
        LoadKey(
            version: Version(date: session.lastActivityAt, revision: state.previewRevision),
            full: requestFull || !query.isEmpty,
            criteria: criteria,
            finding: finding
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if finding { findBar(proxy) }
                toolbar(proxy)
                if loading && turns.isEmpty {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if turns.isEmpty {
                    EmptyPane(
                        symbol: "text.bubble",
                        title: "暂无可读消息",
                        message: session.parseError ?? "当前日志没有可预览的用户消息或助手回复。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(turns.indices, id: \.self) { index in
                                MessageView(turn: turns[index], provider: session.provider, pattern: highlight(index))
                                    .id(index)
                                    .onGeometryChange(for: Bool.self) { geometry in
                                        // 追踪穿过视口顶端的消息，包含上方的消息间距，兼容原生滚动条拖动。
                                        let rect = geometry.frame(in: .named(session.id))
                                        return rect.minY <= 24 && rect.maxY > 0
                                    } action: { atTop in
                                        if atTop { visible = index }
                                    }
                            }
                        }
                        .padding(24)
                        if !complete && !loading {
                            Button("读取完整对话") { requestFull = true }
                                .buttonStyle(ActionStyle())
                                .padding(.bottom, 16)
                        }
                    }
                    .coordinateSpace(name: session.id)
                }
            }
            .task(id: loadKey) { await load(loadKey, proxy: proxy) }
            .onChange(of: visible) { _, index in
                guard !loading, !state.searching, !finding, query.isEmpty,
                      let index, turns.indices.contains(index) else { return }
                pending = ReadingMark(index: index, turn: turns[index])
            }
            .task(id: pending) {
                guard pending != nil else { return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { save() }
            }
            .onDisappear { save() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                save()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func save() {
        guard let pending else { return }
        state.saveReadingMark(pending.index == 0 ? nil : pending, for: session.id)
    }

    private func highlight(_ index: Int) -> SearchPattern {
        if outlineHit == index && !outlineKeyword.isEmpty { return SearchPattern(outlineKeyword) }
        guard hits.contains(index) else { return SearchPattern("") }
        if applied.regex || applied.sensitive || applied.first(in: turns[index].text) != nil { return applied }
        let term = applied.text.split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .first(where: turns[index].text.localizedCaseInsensitiveContains)
        return SearchPattern(term ?? "")
    }

    private func findBar(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            TextField("在当前会话中查找", text: $local.text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit { moveHit(1, proxy: proxy) }
                .onExitCommand { finding = false }
            Toggle("Aa", isOn: $local.sensitive).help("区分大小写")
            Toggle(".*", isOn: $local.regex).help("正则表达式")
            Picker("角色", selection: $local.scope) {
                Text("全部").tag(SessionQuery.Scope.all)
                Text("我").tag(SessionQuery.Scope.user)
                Text("助手").tag(SessionQuery.Scope.assistant)
            }
            .labelsHidden()
            .frame(width: 64)
            IconControl("关闭查找", "xmark") { finding = false }
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(LibraryStyle.list)
    }

    private func toolbar(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 4) {
            Button {
                if !complete { requestFull = true }
                outline = true
            } label: {
                Label("对话大纲", systemImage: "list.bullet.indent")
                    .padding(.horizontal, 6)
                    .frame(height: 26)
            }
            .buttonStyle(QuietButtonStyle())
            .foregroundStyle(LibraryStyle.accent)
            .popover(isPresented: $outline, arrowEdge: .bottom) {
                ConversationOutline(turns: turns, current: visible, loading: loading) { index, keyword in
                    outline = false
                    outlineHit = index
                    outlineKeyword = keyword
                    proxy.scrollTo(index, anchor: .top)
                }
            }
            Spacer(minLength: 0)
            if loading {
                ProgressView().controlSize(.small)
            } else if !query.isEmpty {
                Text(!applied.valid ? "正则无效" : hits.isEmpty ? "无匹配" : "\(hitIndex + 1) / \(hits.count)")
                IconControl("上一条命中", "chevron.up") { moveHit(-1, proxy: proxy) }
                IconControl("下一条命中", "chevron.down") { moveHit(1, proxy: proxy) }
            } else if !turns.isEmpty {
                Text("\((visible ?? 0) + 1) / \(turns.count)\(complete ? "" : "+")")
            }
            IconControl("回到开头", "arrow.up.to.line") { proxy.scrollTo(0, anchor: .top) }
                .disabled(turns.isEmpty || loading)
            IconControl("到最后一条消息", "arrow.down.to.line") {
                if complete {
                    proxy.scrollTo(turns.count - 1, anchor: .bottom)
                } else {
                    jumpToEnd = true
                    requestFull = true
                }
            }
            .disabled(loading || (complete && turns.isEmpty))
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(LibraryStyle.muted)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(LibraryStyle.list)
    }

    private func moveHit(_ offset: Int, proxy: ScrollViewProxy) {
        guard !hits.isEmpty else { return }
        outlineHit = nil
        hitIndex = (hitIndex + offset + hits.count) % hits.count
        proxy.scrollTo(hits[hitIndex], anchor: .top)
    }

    private func load(_ key: LoadKey, proxy: ScrollViewProxy) async {
        loading = true
        if key.finding {
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
        }
        let pattern = key.criteria.pattern
        let saved = pending ?? state.readingMark(for: session.id)
        let cached = loadedVersion == key.version ? turns : nil
        let compressed = session.transcriptURL?.pathExtension == "zst"
        let readAll = key.full || complete || session.provider == .opencode
            || (!compressed && session.byteSize <= 1_024 * 1_024)
        let reuse = cached != nil && (complete || !readAll)
        let worker = Task.detached(priority: .userInitiated) { [session] in
            var full = readAll
            var rows = reuse ? (cached ?? []) : ConversationReading.turns(session, complete: full)
            // 长会话的进度可能在预览范围以外，必须读取完整日志才能判定消息是否失效。
            if !full && (rows.isEmpty || (saved != nil && saved?.resolve(in: rows) == nil)) {
                full = true
                rows = ConversationReading.turns(session, complete: true)
            }
            let hits = ConversationReading.hits(in: rows, pattern: pattern, role: key.criteria.scope.role)
            return (rows, full, hits, saved?.resolve(in: rows))
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return }
        let previous = visible
        let wasSearching = !hits.isEmpty
        turns = result.0
        complete = result.1
        applied = pattern
        hits = result.2
        hitIndex = 0
        outlineHit = nil
        loadedVersion = key.version
        // 切换到正文搜索时优先定位命中；清除搜索后恢复原进度，不把搜索跳转写入历史。
        let target = hits.first ?? result.3 ?? (wasSearching ? 0 : previous ?? 0)
        if !turns.isEmpty {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if jumpToEnd {
                loading = false
                proxy.scrollTo(turns.count - 1, anchor: .bottom)
                jumpToEnd = false
            } else if turns.indices.contains(target) {
                proxy.scrollTo(target, anchor: .top)
                // 首次排版和 Markdown 高度变化不是用户滚动，不覆盖持久进度。
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
            }
        }
        loading = false
    }
}

private struct ConversationOutline: View {
    let turns: [TranscriptTurn]
    let current: Int?
    let loading: Bool
    let jump: (Int, String) -> Void
    @State private var keyword = ""
    @State private var questionsOnly = true

    var body: some View {
        let rows = turns.indices.filter {
            (!questionsOnly || turns[$0].role == "user")
                && (keyword.isEmpty || turns[$0].text.localizedCaseInsensitiveContains(keyword))
        }
        VStack(spacing: 12) {
            HStack {
                Text("对话大纲").font(.headline)
                Text(rows.count.formatted()).foregroundStyle(.secondary)
                Spacer()
                Toggle("只看提问", isOn: $questionsOnly).toggleStyle(.checkbox)
            }
            TextField("在本次对话中查找", text: $keyword)
                .textFieldStyle(.roundedBorder)
            if loading {
                ProgressView("读取完整对话…").frame(maxHeight: .infinity)
            } else if rows.isEmpty {
                Text("没有匹配消息").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(rows, id: \.self) { index in
                                Button { jump(index, keyword) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text("\(index + 1)").monospacedDigit().foregroundStyle(LibraryStyle.faint)
                                        Image(systemName: turns[index].role == "user" ? "person" : "bubble.left")
                                            .foregroundStyle(LibraryStyle.accent)
                                        MatchText(
                                            text: ConversationReading.summary(turns[index].text, keyword: keyword),
                                            query: keyword
                                        )
                                            .lineLimit(2)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(8)
                                    .contentShape(Rectangle())
                                    .background(
                                        current == index ? LibraryStyle.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 7)
                                    )
                                }
                                .buttonStyle(QuietButtonStyle())
                                .id(index)
                            }
                        }
                    }
                    .onAppear {
                        if let current, let nearest = rows.last(where: { $0 <= current }) {
                            proxy.scrollTo(nearest, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360, height: 380)
    }
}
