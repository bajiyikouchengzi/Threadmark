import SwiftUI

/// 独立窗口只共享索引和整理信息，不改变主窗口的搜索、选中项或批量操作范围。
struct ReaderWindow: View {
    @EnvironmentObject private var state: AppState
    @State private var editing: SessionRecord?
    let id: String?

    var body: some View {
        let item = state.sessions.first { $0.id == id }
        Group {
            if let item {
                SessionDetailView(standalone: true, session: item, edit: { editing = item }) {
                    Button("在 Finder 中显示") { state.reveal(session: item) }
                    if let folder = item.cwd { ProjectEditorMenu(path: folder) }
                    Button("复制恢复命令") { state.copyResume(session: item) }
                }
                .id(item.id)
            } else {
                EmptyPane(symbol: "text.bubble", title: "会话不可用", message: "请在主窗口检查索引或回收站。")
            }
        }
        .environmentObject(state.usage)
        .navigationTitle(item?.displayTitle ?? "Threadmark")
        .frame(minWidth: 440, minHeight: 440)
        .background(LibraryStyle.paper)
        .foregroundStyle(LibraryStyle.ink)
        .sheet(item: $editing) { AnnotationEditor(session: $0) }
    }
}

struct ReaderTabs: View {
    @EnvironmentObject private var state: AppState
    @Binding var tabs: [String]
    let active: String

    private var ids: [String] { tabs.contains(active) ? tabs : tabs + [active] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(ids, id: \.self) { id in
                        if let item = state.sessions.first(where: { $0.id == id }) {
                            HStack(spacing: 4) {
                                Button { select(id) } label: {
                                    HStack(spacing: 6) {
                                        ProviderMark(provider: item.provider, size: 15)
                                        Text(item.displayTitle)
                                            .lineLimit(1)
                                            .frame(maxWidth: 120, alignment: .leading)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(item.displayTitle)
                                IconControl("关闭标签页", "xmark") { close(id) }
                            }
                            .font(.callout)
                            .padding(.leading, 9)
                            .foregroundStyle(active == id ? LibraryStyle.accent : LibraryStyle.muted)
                            .background(active == id ? LibraryStyle.selection : LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 7))
                            .id(id)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 38)
            .padding(.top, 22)
            .background(LibraryStyle.list)
            .onChange(of: active, initial: true) { proxy.scrollTo(active) }
        }
    }

    private func select(_ id: String) {
        if !state.visibleSessions.contains(where: { $0.id == id }) { state.resetFilters() }
        state.selectOnly(id)
    }

    private func close(_ id: String) {
        let remaining = ids.filter { $0 != id }
        tabs = remaining.count > 1 ? remaining : []
        if id == active, let next = remaining.last { select(next) }
    }
}
