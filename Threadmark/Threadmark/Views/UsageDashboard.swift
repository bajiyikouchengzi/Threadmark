import Charts
import SwiftUI

struct UsageDashboard: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var usage: UsageStore
    @Binding var filter: UsageFilter
    @State private var byCost = false
    @State private var hovered: Date?
    @State private var loading = true
    @State private var editPrices = false
    @State private var editBilling = false
    @State private var report = UsageReport(points: [], filter: UsageFilter(), overrides: [:])

    private struct ReportKey: Equatable {
        let snapshot: UUID?
        let filter: UsageFilter
    }

    private var models: [String] { report.models }
    private var projects: [String] { usage.snapshot?.projects ?? [] }
    private var billing: BillingSettings { usage.snapshot?.billing ?? usage.billing }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if loading && report.groups.isEmpty {
                        ProgressView("读取本地用量…").frame(maxWidth: .infinity, minHeight: 260)
                    } else if report.groups.isEmpty {
                        EmptyPane(
                            symbol: "chart.bar.xaxis",
                            title: appState.isScanning ? "正在统计会话用量" : "当前范围没有用量记录",
                            message: "只统计日志里有明确用量的记录，不从字符数猜测 Token。"
                        )
                        .frame(maxWidth: .infinity, minHeight: 220)
                        Button("查看全部时间") {
                            filter = UsageFilter(period: .all)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        metrics
                        trend
                        breakdown
                    }
                    Text("仅统计本地可读的用量记录。优先使用日志返回的美元金额，其余按参考价估算。订阅、阶梯价格、工具费用与折扣可能产生差异，结果不是账单。")
                        .font(.callout)
                        .foregroundStyle(LibraryStyle.muted)
                        .lineSpacing(3)
                }
                .padding(24)
            }
        }
        .background(LibraryStyle.list)
        .task(id: ReportKey(snapshot: usage.snapshot?.id, filter: filter)) {
            guard let snapshot = usage.snapshot else { return }
            await recalculate(snapshot)
        }
        .sheet(isPresented: $editPrices) {
            PriceEditor(
                library: usage.library, models: models,
                overrides: usage.overrides, mappings: usage.mappings, save: usage.savePrices
            )
        }
        .sheet(isPresented: $editBilling) {
            BillingEditor(settings: usage.billing, models: models, save: usage.saveBilling)
        }
    }

    private func recalculate(_ snapshot: UsageSnapshot) async {
        loading = true
        let worker = Task.detached(priority: .userInitiated) { [filter] in
            UsageReport(points: snapshot.points, filter: filter, prices: snapshot.prices)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return }
        report = result
        loading = false
        // 更新价格库或撤销旧档位的自定义价后，尽量保留原来的模型筛选。
        if let project = filter.project, !projects.contains(project) { filter.project = nil }
        if let selected = filter.model, !models.contains(selected) {
            let base = ModelIdentity(selected).base
            filter.model = models.contains(base) ? base : nil
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Text("用量与费用").font(.system(size: 23, weight: .bold))
                if appState.isScanning || loading { ProgressView().controlSize(.small) }
                Spacer()
                Button { editBilling = true } label: {
                    Label("计费设置 · \(billing.currency.rawValue)", systemImage: "banknote")
                }
                .buttonStyle(ActionStyle())
                Button { editPrices = true } label: {
                    Label("模型单价", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(ActionStyle())
                .help("更新 LiteLLM、映射模型或编辑单价")
                IconControl("刷新数据", "arrow.clockwise") { appState.refresh() }
                    .disabled(appState.isScanning)
                IconControl("返回会话", "xmark") { appState.page = .sessions }
            }
            HStack(spacing: 12) {
                Picker("时间", selection: $filter.period) {
                    ForEach(UsagePeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("平台", selection: $filter.provider) {
                    Text("全部平台").tag(nil as SessionProvider?)
                    ForEach(SessionProvider.allCases) { Text($0.label).tag(Optional($0)) }
                }
                Picker("模型", selection: $filter.model) {
                    Text("全部模型").tag(nil as String?)
                    ForEach(models, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("项目", selection: $filter.project) {
                    Text("全部项目").tag(nil as String?)
                    ForEach(projects, id: \.self) { Text(PathDetector.abbreviate($0)).tag(Optional($0)) }
                }
                IconControl("重置筛选", "arrow.counterclockwise") { filter = UsageFilter() }
            }
            .labelsHidden()
            .lineLimit(1)
            .truncationMode(.middle)
            if filter.period == .custom {
                HStack {
                    DatePicker("开始", selection: $filter.start, in: ...filter.end, displayedComponents: .date)
                    DatePicker("结束", selection: $filter.end, in: filter.start..., displayedComponents: .date)
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 29)
        .padding(.bottom, 18)
        .background(LibraryStyle.paper)
    }

    private var metrics: some View {
        let total = report.total
        let tokens = total.tokens
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                metric(
                    "总 Token", tokens.total.compactTokens, "\(total.sessions.count) 个会话",
                    "square.stack.3d.up", LibraryStyle.accent
                )
                metric(
                    "普通输入", tokens.input.compactTokens, "输出 \(tokens.output.compactTokens)",
                    "arrow.left.arrow.right", SessionProvider.codex.tint
                )
                metric(
                    "缓存 Token", (tokens.read + tokens.write).compactTokens,
                    "读 \(tokens.read.compactTokens) · 写 \(tokens.write.compactTokens)",
                    "cylinder", SessionProvider.opencode.tint
                )
                metric(
                    "已计价费用", billing.cost(total),
                    "记录 \(billing.money(total.recorded)) · 估算 \(billing.money(total.estimated))",
                    billing.currency == .usd ? "dollarsign.circle" : "yensign.circle", LibraryStyle.gold
                )
            }
            if total.unpriced > 0 {
                Label("另有 \(total.unpriced.formatted()) Token 缺少单价，未计入费用。可在「模型单价」中映射到价格库。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(LibraryStyle.muted)
            }
        }
    }

    private func metric(_ name: String, _ value: String, _ note: String, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(name, systemImage: symbol)
                .foregroundStyle(color)
                .font(.system(size: 12, weight: .medium))
            Text(value)
                .font(.system(size: 23, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(height: 28)
                .minimumScaleFactor(0.55)
            Text(note).font(.system(size: 11)).foregroundStyle(LibraryStyle.muted)
                .minimumScaleFactor(0.7)
                .help(note)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private var trend: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("使用趋势").font(.headline)
                if let hovered, let item = report.timeline[hovered] {
                    Text(hoverLabel(hovered, item))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(LibraryStyle.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer()
                Picker("指标", selection: $byCost) {
                    Text("Token").tag(false)
                    Text("费用 \(billing.currency.rawValue)").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 164)
            }
            if byCost && report.total.pricedSamples == 0 {
                Text("所选记录暂无费用或单价")
                    .foregroundStyle(LibraryStyle.muted)
                    .frame(maxWidth: .infinity, minHeight: 162)
            } else {
                chart
            }
        }
        .padding(18)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private struct Segment: Identifiable {
        let date: Date
        let label: String
        let value: Double
        var id: String { "\(date.timeIntervalSince1970):\(label)" }
    }

    private var segments: [Segment] {
        report.timeline.keys.sorted().flatMap { date -> [Segment] in
            guard let row = report.timeline[date] else { return [] }
            if byCost {
                return [
                    Segment(date: date, label: "日志记录", value: row.recorded * billing.conversion),
                    Segment(date: date, label: "参考估算", value: row.estimated * billing.conversion)
                ]
            }
            return [
                Segment(date: date, label: "输入", value: Double(row.tokens.input)),
                Segment(date: date, label: "缓存", value: Double(row.tokens.read + row.tokens.write)),
                Segment(date: date, label: "输出", value: Double(row.tokens.output))
            ]
        }
    }

    private func hoverLabel(_ date: Date, _ item: UsageTotals) -> String {
        let stamp = date.formatted(date: .abbreviated, time: report.granularity == .hour ? .shortened : .omitted)
        let value = byCost ? billing.cost(item) : item.tokens.total.formatted() + " Token"
        return stamp + "  ·  " + value
    }

    private var chart: some View {
        let range = report.range
        let start = range?.lowerBound ?? report.timeline.keys.min() ?? Date()
        let end = range?.upperBound ?? Calendar.current.date(
            byAdding: report.granularity,
            value: 1,
            to: report.timeline.keys.max() ?? start
        )!
        return Chart(segments) { item in
            BarMark(
                x: .value("日期", item.date, unit: report.granularity),
                y: .value("用量", item.value)
            )
            .foregroundStyle(by: .value("类型", item.label))
            .cornerRadius(3)
        }
        .chartForegroundStyleScale(range: [LibraryStyle.accent, Color.teal, LibraryStyle.gold])
        .chartXScale(domain: start...max(start, end))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(LibraryStyle.line)
                if let number = value.as(Double.self) {
                    AxisValueLabel { Text(byCost ? billing.displayAmount(number) : Int(number).compactTokens) }
                }
            }
        }
        .chartLegend(position: .bottom, alignment: .leading, spacing: 12)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame,
                              let date: Date = proxy.value(atX: location.x - geometry[frame].minX) else {
                            hovered = nil
                            return
                        }
                        hovered = Calendar.current.dateInterval(of: report.granularity, for: date)?.start
                    }
            }
        }
        .frame(height: 198)
    }

    private var breakdown: some View {
        let groups = report.groups.sorted {
            if filter.dimension == .day { return $0.key > $1.key }
            return byCost ? $0.value.cost > $1.value.cost : $0.value.tokens.total > $1.value.tokens.total
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("用量明细").font(.headline)
                Spacer()
                Picker("维度", selection: $filter.dimension) {
                    ForEach(UsageDimension.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 250)
            }
            HStack {
                Text(filter.dimension.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                columns("输入", "缓存", "输出", "总 Token", "费用 \(billing.currency.rawValue)")
            }
            .foregroundStyle(LibraryStyle.muted)
            .font(.caption)
            LazyVStack(spacing: 10) {
                ForEach(groups, id: \.key) { name, value in
                    Divider()
                    groupRow(name, value)
                }
            }
        }
        .padding(18)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func groupRow(_ name: String, _ value: UsageTotals) -> some View {
        let provider = SessionProvider.allCases.first { $0.label == name }
        let share = byCost ? value.cost / max(0.000001, report.total.cost)
            : Double(value.tokens.total) / Double(max(report.total.tokens.total, 1))
        return HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let provider, filter.dimension == .provider { ProviderMark(provider: provider) }
                    Text(filter.dimension == .project ? PathDetector.abbreviate(name) : name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                }
                GeometryReader { proxy in
                    Capsule().fill(LibraryStyle.surface)
                    Capsule().fill(provider?.tint ?? LibraryStyle.accent)
                        .frame(width: proxy.size.width * min(1, share))
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            columns(
                value.tokens.input.compactTokens,
                (value.tokens.read + value.tokens.write).compactTokens,
                value.tokens.output.compactTokens,
                value.tokens.total.compactTokens,
                billing.cost(value)
            )
        }
        .font(.system(size: 12))
        .help("\(name) · \(value.tokens.total.formatted()) Token · 记录 \(billing.money(value.recorded))，估算 \(billing.money(value.estimated))，未计价 \(value.unpriced) Token")
    }

    private func columns(_ input: String, _ cache: String, _ output: String, _ total: String, _ amount: String) -> some View {
        Group {
            Text(input).frame(width: 68, alignment: .trailing)
            Text(cache).frame(width: 68, alignment: .trailing)
            Text(output).frame(width: 68, alignment: .trailing)
            Text(total).fontWeight(.semibold).frame(width: 85, alignment: .trailing)
            Text(amount).frame(width: 85, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .monospacedDigit()
    }
}
