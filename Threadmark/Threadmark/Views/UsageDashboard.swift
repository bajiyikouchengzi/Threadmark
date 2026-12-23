import Charts
import SwiftUI

struct UsageDashboard: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var usage: UsageStore
    @Binding var filter: UsageFilter
    private enum Metric: String, CaseIterable {
        case tokens = "Token"
        case requests = "请求数"
        case hitRate = "命中率"
        case cost = "费用"

        func value(_ row: UsageTotals) -> Double {
            switch self {
            case .tokens: return Double(row.tokens.total)
            case .requests: return Double(row.requests)
            case .hitRate: return row.tokens.hitRate ?? -1
            case .cost: return row.cost
            }
        }
    }

    @State private var metricType = Metric.tokens
    @State private var hovered: Date?
    @State private var loading = true
    @State private var editPrices = false
    @State private var editBilling = false
    @State private var compareMagpie = false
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
                    Text("请求数按去重后的本地用量记录统计，不含未写入日志的后台调用和失败重试。日志金额优先，其余按单次请求的上下文档位估算，不代表实际账单。")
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
        .sheet(isPresented: $compareMagpie) {
            MagpieComparison(local: report.total, range: report.range, billing: billing)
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
                if filter.provider == .codex {
                    Button("Magpie 对账…") { compareMagpie = true }
                        .buttonStyle(ActionStyle())
                        .disabled(loading || filter.project != nil || filter.model != nil)
                        .help("选择全部模型、全部项目后，按当前时段对比 Magpie 请求 CSV")
                }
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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                metric(
                    "总 Token", tokens.total.compactTokens, "\(total.sessions.count) 个会话",
                    "square.stack.3d.up", LibraryStyle.accent
                )
                metric(
                    "请求数", total.requestLabel,
                    total.aggregates > 0 ? "另有 \(total.aggregates) 条汇总，次数未知" : "按有效用量记录去重",
                    "arrow.up.arrow.down", SessionProvider.codex.tint
                )
                metric(
                    "已计价费用", billing.cost(total),
                    "记录 \(billing.money(total.recorded)) · 估算 \(billing.money(total.estimated))",
                    billing.currency == .usd ? "dollarsign.circle" : "yensign.circle", LibraryStyle.gold
                )
                metric(
                    "普通输入", tokens.input.compactTokens, "输出 \(tokens.output.compactTokens)",
                    "text.alignleft", SessionProvider.codex.tint
                )
                metric(
                    "缓存 Token", (tokens.read + tokens.write).compactTokens,
                    "读 \(tokens.read.compactTokens) · 写 \(tokens.write.compactTokens)",
                    "cylinder", SessionProvider.opencode.tint
                )
                metric(
                    "缓存命中率", tokens.hitRateLabel, "缓存读取 / 全部输入",
                    "gauge.with.dots.needle.67percent", Color.teal
                )
                .help("缓存读取 ÷（普通输入 + 缓存读取 + 缓存写入），不含输出")
            }
            if total.tieredRequests > 0 {
                Label(
                    "长上下文计价 \(total.tieredRequests.formatted()) 次 · 相对基础价差额 \(billing.money(total.tierAdjustment))，已计入估算。",
                    systemImage: "chart.bar.xaxis"
                )
                .font(.callout)
                .foregroundStyle(LibraryStyle.muted)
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
                Picker("指标", selection: $metricType) {
                    ForEach(Metric.allCases, id: \.self) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 258)
            }
            let data = segments
            if data.isEmpty {
                Text("所选记录暂无可显示的\(metricType.rawValue)趋势")
                    .foregroundStyle(LibraryStyle.muted)
                    .frame(maxWidth: .infinity, minHeight: 162)
            } else {
                chart(data)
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
            switch metricType {
            case .requests:
                guard row.requests > 0 else { return [] }
                return [Segment(date: date, label: "请求数", value: Double(row.requests))]
            case .hitRate:
                guard let ratio = row.tokens.hitRate else { return [] }
                return [Segment(date: date, label: "缓存命中率", value: ratio * 100)]
            case .cost:
                guard row.pricedSamples > 0 else { return [] }
                return [
                    Segment(date: date, label: "日志记录", value: row.recorded * billing.conversion),
                    Segment(date: date, label: "参考估算", value: row.estimated * billing.conversion)
                ]
            case .tokens:
                return [
                    Segment(date: date, label: "输入", value: Double(row.tokens.input)),
                    Segment(date: date, label: "缓存", value: Double(row.tokens.read + row.tokens.write)),
                    Segment(date: date, label: "输出", value: Double(row.tokens.output))
                ]
            }
        }
    }

    private func hoverLabel(_ date: Date, _ item: UsageTotals) -> String {
        let stamp = date.formatted(date: .abbreviated, time: report.granularity == .hour ? .shortened : .omitted)
        let value: String
        switch metricType {
        case .cost: value = billing.cost(item)
        case .tokens: value = item.tokens.total.formatted() + " Token"
        case .requests: value = item.requestLabel + " 次请求"
        case .hitRate: value = item.tokens.hitRateLabel
        }
        return stamp + "  ·  " + value
    }

    private func axisLabel(_ number: Double) -> String {
        switch metricType {
        case .cost: return billing.displayAmount(number)
        case .hitRate: return number.formatted() + "%"
        case .requests: return number.formatted()
        case .tokens: return Int(number).compactTokens
        }
    }

    private func chart(_ data: [Segment]) -> some View {
        let range = report.range
        let start = range?.lowerBound ?? report.timeline.keys.min() ?? Date()
        let end = range?.upperBound ?? Calendar.current.date(
            byAdding: report.granularity,
            value: 1,
            to: report.timeline.keys.max() ?? start
        )!
        return Chart(data) { item in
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
                    AxisValueLabel { Text(axisLabel(number)) }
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
            return metricType.value($0.value) > metricType.value($1.value)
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
                columns("请求数", "命中率", "输入", "缓存", "输出", "总 Token", "费用 \(billing.currency.rawValue)")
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
        // 命中率是独立比例，不用各组命中率相加作为分母。
        let share = metricType == .hitRate ? value.tokens.hitRate ?? 0
            : metricType.value(value) / max(0.000001, metricType.value(report.total))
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
                value.requestLabel,
                value.tokens.hitRateLabel,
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

    private func columns(
        _ requests: String, _ hitRate: String, _ input: String, _ cache: String,
        _ output: String, _ total: String, _ amount: String
    ) -> some View {
        Group {
            Text(requests).frame(width: 50, alignment: .trailing)
            Text(hitRate).frame(width: 58, alignment: .trailing)
            Text(input).frame(width: 56, alignment: .trailing)
            Text(cache).frame(width: 56, alignment: .trailing)
            Text(output).frame(width: 56, alignment: .trailing)
            Text(total).fontWeight(.semibold).frame(width: 66, alignment: .trailing)
            Text(amount).frame(width: 76, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .monospacedDigit()
    }
}
