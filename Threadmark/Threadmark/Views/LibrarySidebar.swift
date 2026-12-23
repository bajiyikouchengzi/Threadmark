import SwiftUI

struct LibrarySidebar<ProjectMenu: View>: View {
    @EnvironmentObject private var appState: AppState
    @State private var showStorage = false
    @State private var showHidden = false
    @AppStorage("sidebar.sessions") private var sessionsExpanded = true
    @AppStorage("sidebar.projects") private var projectsExpanded = true
    @AppStorage("sidebar.tags") private var tagsExpanded = true
    @AppStorage("sidebar.sources") private var sourcesExpanded = true
    @ViewBuilder let projectMenu: (ProjectGroup) -> ProjectMenu

    var body: some View {
        let summary = appState.summary
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Text("Threadmark")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15))
                        .foregroundStyle(LibraryStyle.muted)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(QuietButtonStyle())
                .help("设置  ⌘,")
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.top, 38)
            .padding(.bottom, 12)
            Button { QuickSearchController.shared.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("快速搜索")
                    Spacer()
                    Text("⌘K").font(.caption.monospaced())
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .foregroundStyle(LibraryStyle.muted)
                .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            ScrollView {
                LazyVStack(spacing: 2) {
                    Text("工作台")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LibraryStyle.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                    destination("总览", symbol: "square.grid.2x2", page: .overview)
                    destination("用量与费用", symbol: "chart.bar.xaxis", page: .usage)
                    SearchShelf(library: appState.searches)
                    section("会话", expanded: $sessionsExpanded)
                    if sessionsExpanded {
                        ForEach(SessionFilter.allCases) { filter in
                            let count = filter == .trash ? appState.trashed.count : summary.filters[filter, default: 0]
                            row(
                                filter.label,
                                icon: .symbol(filter.symbol),
                                count: count,
                                selected: appState.filter == filter,
                                tint: filter == .favorites ? LibraryStyle.gold : LibraryStyle.muted
                            ) {
                                appState.filter = filter
                                if filter == .trash || filter == .all {
                                    appState.tagFilter = nil
                                    appState.projectFilter = nil
                                    appState.providerFilter = .all
                                }
                            }
                            .help(filter == .large ? "大于 1 MB 的会话" : filter.label)
                        }
                    }
                    if !appState.hiddenSessions.isEmpty {
                        row(
                            "已隐藏", icon: .symbol("eye.slash"),
                            count: appState.hiddenSessions.count, selected: false
                        ) { showHidden = true }
                    }
                    section("来源", expanded: $sourcesExpanded)
                    if sourcesExpanded {
                        ForEach(ProviderFilter.allCases) { item in
                            if let provider = item.provider {
                                row(
                                    provider.label,
                                    icon: .provider(provider),
                                    count: summary.providers[provider, default: 0],
                                    selected: appState.providerFilter == item
                                ) {
                                    if appState.filter == .trash { appState.filter = .all }
                                    appState.providerFilter = appState.providerFilter == item ? .all : item
                                }
                            }
                        }
                    }
                    if !summary.tagCounts.isEmpty {
                        section("标签", expanded: $tagsExpanded)
                        if tagsExpanded {
                            ForEach(summary.tagCounts.keys.sorted(), id: \.self) { tag in
                                row(
                                    tag,
                                    icon: .symbol("tag"),
                                    count: summary.tagCounts[tag, default: 0],
                                    selected: appState.tagFilter == tag
                                ) {
                                    if appState.filter == .trash { appState.filter = .all }
                                    appState.tagFilter = appState.tagFilter == tag ? nil : tag
                                }
                            }
                        }
                    }
                    if !summary.projects.isEmpty {
                        section("项目", expanded: $projectsExpanded)
                        if projectsExpanded {
                            ForEach(summary.projects) { project in
                                row(
                                    project.name,
                                    icon: .symbol("folder"),
                                    count: summary.projectCounts[project.id, default: 0],
                                    selected: appState.projectFilter == project.id,
                                    subtitle: PathDetector.abbreviate(project.path)
                                ) {
                                    if appState.filter == .trash { appState.filter = .all }
                                    appState.projectFilter = appState.projectFilter == project.id ? nil : project.id
                                }
                                .contextMenu { projectMenu(project) }
                                .help(project.path)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            Divider()
            Button { showStorage.toggle() } label: {
                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive")
                        Text("会话占用")
                        Spacer()
                        Text(LibraryStyle.size(summary.totalBytes))
                            .monospacedDigit()
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    storageBar(summary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle())
            .foregroundStyle(LibraryStyle.muted)
            .padding(.horizontal, 8)
            .frame(height: 64)
            .popover(isPresented: $showStorage, arrowEdge: .trailing) {
                storageDetails(summary)
            }
        }
        .background(LibraryStyle.sidebar)
        .sheet(isPresented: $showHidden) { HiddenSessionsView() }
    }

    private func destination(_ title: String, symbol: String, page: AppState.Page) -> some View {
        let active = appState.page == page
        return Button { appState.page = page } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 19)
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                if active { Circle().fill(LibraryStyle.accent).frame(width: 5, height: 5) }
            }
            .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.ink)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(active ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private enum RowIcon {
        case symbol(String)
        case provider(SessionProvider)
    }

    private func row(
        _ title: String,
        icon: RowIcon,
        count: Int,
        selected: Bool,
        tint: Color = LibraryStyle.muted,
        subtitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let selected = selected && appState.page == .sessions
        return Button {
            appState.page = .sessions
            action()
        } label: {
            HStack(spacing: 9) {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 19)
                        .foregroundStyle(selected ? LibraryStyle.accent : tint)
                case .provider(let provider):
                    ProviderMark(provider: provider, size: 17)
                        .frame(width: 19)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(LibraryStyle.faint)
                    }
                }
                Spacer(minLength: 0)
                Text(count.formatted())
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? LibraryStyle.accent : LibraryStyle.faint)
            }
            .padding(.horizontal, 10)
            .frame(height: subtitle == nil ? 32 : 46)
            .contentShape(Rectangle())
            .foregroundStyle(selected ? LibraryStyle.accent : LibraryStyle.ink)
            .background(selected ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func section(_ title: String, expanded: Binding<Bool>) -> some View {
        Button { expanded.wrappedValue.toggle() } label: {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
            }
            .foregroundStyle(LibraryStyle.faint)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.top, 9)
    }

    private func storageBar(_ summary: LibrarySummary) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(SessionProvider.allCases) { provider in
                    let bytes = summary.sizes[provider, default: 0]
                    let share = CGFloat(bytes) / CGFloat(max(1, summary.totalBytes))
                    Rectangle()
                        .fill(provider.tint)
                        .frame(width: proxy.size.width * share)
                }
            }
        }
        .frame(height: 6)
        .background(LibraryStyle.line)
        .clipShape(Capsule())
    }

    private func storageDetails(_ summary: LibrarySummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("会话占用").font(.headline)
            Text(LibraryStyle.size(summary.totalBytes)).font(.system(size: 24, weight: .semibold))
            storageBar(summary)
            ForEach(SessionProvider.allCases) { provider in
                HStack(spacing: 8) {
                    Circle().fill(provider.tint).frame(width: 8, height: 8)
                    ProviderMark(provider: provider, size: 16)
                    Text(provider.label)
                    Spacer()
                    Text("\(summary.providers[provider, default: 0]) 个")
                        .foregroundStyle(.secondary)
                    Text(LibraryStyle.size(summary.sizes[provider, default: 0]))
                        .frame(width: 84, alignment: .trailing)
                }
                .monospacedDigit()
            }
            Text("按已索引会话估算，不含回收站及索引自身。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 300)
    }
}

extension SessionFilter {
    var symbol: String {
        switch self {
        case .all: return "tray.full"
        case .favorites: return "star"
        case .active: return "bubble.left"
        case .archived: return "archivebox"
        case .large: return "externaldrive"
        case .trash: return "trash"
        }
    }
}
