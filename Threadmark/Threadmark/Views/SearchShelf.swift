import SwiftUI

struct SearchShelf: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var library: SearchLibrary
    @AppStorage("sidebar.saved") private var expanded = true

    var body: some View {
        HStack(spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack {
                    Text("常用搜索").font(.system(size: 11, weight: .semibold))
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                if library.recent.isEmpty { Text("暂无搜索历史") }
                ForEach(library.recent) { entry in
                    Button(entry.name) { state.repeatSearch(entry) }
                }
                Divider()
                Button("清空历史记录") { library.clearRecent() }.disabled(library.recent.isEmpty)
            } label: {
                Image(systemName: "clock.arrow.circlepath").frame(width: 20, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("最近搜索")
            IconControl("高级搜索  ⌘⇧F", "plus") {
                if state.filter == .trash { state.filter = .all }
                state.page = .sessions
                state.showAdvancedSearch = true
            }
        }
        .foregroundStyle(LibraryStyle.muted)
        .padding(.horizontal, 10)
        .padding(.top, 9)
        if expanded {
            if library.saved.isEmpty {
                Text("搜索后点书签保存条件")
                    .font(.caption)
                    .foregroundStyle(LibraryStyle.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
            }
            ForEach(library.saved) { entry in
                Button { state.repeatSearch(entry) } label: {
                    Label(entry.name, systemImage: "bookmark")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle())
                .help(entry.query)
                .contextMenu {
                    Button("删除常用搜索", role: .destructive) { library.remove(entry) }
                }
            }
        }
    }
}
