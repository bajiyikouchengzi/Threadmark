import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var usage: UsageStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Text("总览").font(.system(size: 24, weight: .bold))
                    if state.isScanning {
                        ProgressView().controlSize(.small)
                        Text(state.scanPhase).font(.callout).foregroundStyle(LibraryStyle.muted)
                    }
                    Spacer()
                    Button { QuickSearchController.shared.toggle() } label: {
                        Label("快速搜索   ⌘K", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(ActionStyle())
                    IconControl("刷新索引", "arrow.clockwise") { state.refresh() }
                        .disabled(state.isScanning)
                }
                if let snapshot = usage.snapshot {
                    metrics(snapshot)
                    ActivityMap(snapshot: snapshot, grid: snapshot.grid)
                } else {
                    ProgressView("读取本地用量…")
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
                recent
            }
            .padding(.horizontal, 26)
            .padding(.top, 32)
            .padding(.bottom, 24)
        }
        .background(LibraryStyle.list)
    }

    private func metrics(_ snapshot: UsageSnapshot) -> some View {
        let today = snapshot.daily[snapshot.today]
        let tokens = snapshot.weekTokens
        let costHint = (today?.unpriced ?? 0) > 0
            ? "未计价 \((today?.unpriced ?? 0).compactTokens) Token"
            : "已记录 + 参考估算"
        return HStack(spacing: 12) {
            card(
                "今日 Token", today?.tokens.total.compactTokens ?? "—",
                "\(today?.sessions.count ?? 0) 个有用量的会话", "bolt.fill", LibraryStyle.accent
            ) {
                state.openUsage(day: snapshot.today)
            }
            card(
                "今日费用 · \(snapshot.billing.currency.rawValue)",
                today.map(snapshot.billing.cost) ?? "—", costHint, "banknote", SessionProvider.codex.tint
            ) {
                state.openUsage(day: snapshot.today)
            }
            card(
                "近 7 天 Token", tokens > 0 ? tokens.compactTokens : "—",
                "查看用量与费用", "chart.bar.fill", SessionProvider.opencode.tint
            ) {
                state.usageFilter = UsageFilter(period: .week)
                state.openUsage()
            }
            card(
                "全部会话", state.sessions.count.formatted(),
                "\(state.summary.projects.count) 个项目", "bubble.left.and.bubble.right.fill", LibraryStyle.gold
            ) {
                state.resetFilters()
                state.page = .sessions
            }
        }
    }

    private func card(
        _ title: String, _ value: String, _ note: String, _ symbol: String, _ color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(color)
                Text(value)
                    .font(.system(size: 25, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.55)
                Text(note).font(.caption).foregroundStyle(LibraryStyle.muted)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 14))
        .help(title + " · " + value + " · " + note)
    }

    private var recent: some View {
        VStack(spacing: 10) {
            HStack {
                Text("最近会话").font(.headline)
                Spacer()
                Button("查看全部  →") {
                    state.resetFilters()
                    state.page = .sessions
                }
                .buttonStyle(.plain)
                .foregroundStyle(LibraryStyle.accent)
            }
            .padding(.horizontal, 10)
            if state.summary.recent.isEmpty {
                EmptyPane(
                    symbol: "bubble.left.and.bubble.right",
                    title: state.isScanning ? "正在索引会话" : "暂无未归档会话",
                    message: "可在设置中检查数据源路径，或从侧栏查看已归档会话。"
                )
                .frame(maxWidth: .infinity, minHeight: 136)
            } else {
                VStack(spacing: 1) {
                    ForEach(state.summary.recent) { item in
                        Button {
                            state.openSearchResult(id: item.id, query: "")
                        } label: {
                            HStack(spacing: 12) {
                                ProviderMark(provider: item.provider, size: 21)
                                Text(item.displayTitle).fontWeight(.medium)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if item.isPinned { Image(systemName: "pin.fill").foregroundStyle(LibraryStyle.accent) }
                                Text(item.projectName ?? "未关联项目")
                                    .frame(width: 136, alignment: .leading)
                                    .truncationMode(.middle)
                                    .foregroundStyle(LibraryStyle.muted)
                                Group {
                                    if let date = item.lastActivityAt {
                                        Text(date.formatted(.relative(presentation: .named)))
                                    } else {
                                        Text("—")
                                    }
                                }
                                .font(.callout)
                                .frame(width: 100, alignment: .trailing)
                                .foregroundStyle(LibraryStyle.faint)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(LibraryStyle.faint)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 42)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(QuietButtonStyle())
                        .help(item.provider.label + " · " + item.displayTitle)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 16)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct ActivityMap: View {
    @EnvironmentObject private var state: AppState
    let snapshot: UsageSnapshot
    let grid: ActivityGrid
    @State private var hovered: Date?
    private let colors = [
        LibraryStyle.surface, LibraryStyle.accent.opacity(0.24), LibraryStyle.accent.opacity(0.48),
        LibraryStyle.accent.opacity(0.74), LibraryStyle.accent
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("用量热力图").font(.headline)
                Text("近一年 · \(grid.activeDays) 个活跃日")
                    .font(.callout).foregroundStyle(LibraryStyle.muted)
                Spacer()
                HStack(spacing: 4) {
                    Text("少")
                    ForEach(colors.indices, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2).fill(colors[level]).frame(width: 11, height: 11)
                    }
                    Text("多")
                }
                .font(.caption)
                .foregroundStyle(LibraryStyle.muted)
            }
            GeometryReader { proxy in
                let step = (proxy.size.width - 28) / CGFloat(ActivityGrid.weeks)
                let height = min(18, step)
                Canvas { context, _ in
                    for (column, month) in grid.months {
                        let label = Text("\(month)月").font(.system(size: 10)).foregroundColor(LibraryStyle.muted)
                        context.draw(label, at: CGPoint(x: 28 + CGFloat(column) * step, y: 7), anchor: .leading)
                    }
                    for (row, label) in [(0, "一"), (2, "三"), (4, "五"), (6, "日")] {
                        let text = Text(label).font(.system(size: 10)).foregroundColor(LibraryStyle.muted)
                        context.draw(text, at: CGPoint(x: 9, y: 19 + (CGFloat(row) + 0.5) * height))
                    }
                    for (i, date) in grid.days.enumerated() {
                        let rect = CGRect(
                            x: 28 + CGFloat(i / 7) * step, y: 18 + CGFloat(i % 7) * height,
                            width: step - 2, height: height - 2
                        )
                        let path = Path(roundedRect: rect, cornerRadius: 2)
                        let level = grid.level(snapshot.daily[date]?.tokens.total ?? 0)
                        context.fill(path, with: .color(colors[level]))
                        if date == hovered { context.stroke(path, with: .color(LibraryStyle.ink), lineWidth: 1) }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase {
                        hovered = day(at: point, step: step, height: height)
                    } else {
                        hovered = nil
                    }
                }
                .onTapGesture { point in
                    if let date = day(at: point, step: step, height: height), snapshot.daily[date] != nil {
                        state.openUsage(day: date)
                    }
                }
                .accessibilityLabel("近一年有 \(grid.activeDays) 个用量活跃日")
            }
            .aspectRatio(6.25, contentMode: .fit)
            .frame(maxHeight: 148, alignment: .top)
            Text(caption)
                .lineLimit(1)
                .font(.callout.monospacedDigit())
                .foregroundStyle(LibraryStyle.muted)
        }
        .padding(20)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 14))
    }

    private func day(at point: CGPoint, step: CGFloat, height: CGFloat) -> Date? {
        guard point.x >= 28, point.y >= 18, point.y < 18 + height * 7 else { return nil }
        let index = Int((point.x - 28) / step) * 7 + Int((point.y - 18) / height)
        return grid.days.indices.contains(index) ? grid.days[index] : nil
    }

    private var caption: String {
        guard let hovered else { return "按每日 Token 着色 · 悬停查看用量，点击活跃日查看模型明细" }
        let stamp = hovered.formatted(date: .abbreviated, time: .omitted)
        guard let row = snapshot.daily[hovered] else { return stamp + "  ·  暂无用量记录" }
        return "\(stamp)  ·  \(row.sessions.count) 个会话  ·  \(row.tokens.total.formatted()) Token  ·  \(snapshot.billing.cost(row))"
    }
}
