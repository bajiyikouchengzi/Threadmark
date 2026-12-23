import SwiftUI

struct SessionUsageView: View {
    @EnvironmentObject private var usage: UsageStore
    @State private var report: UsageReport?
    @State private var loading = true
    let id: String

    var body: some View {
        Group {
            if loading {
                ProgressView().controlSize(.small)
            } else if let report, let billing = usage.snapshot?.billing {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(report.total, billing: billing)
                        Text("按模型").font(.headline)
                        let groups = report.groups.sorted { $0.value.tokens.total > $1.value.tokens.total }
                        ForEach(groups, id: \.key) { name, totals in
                            model(name, totals: totals, billing: billing)
                        }
                        Text("包含本会话全部已索引用量，不受统计页筛选影响。日志金额优先，估算使用当前单价和渠道倍率。")
                            .font(.callout)
                            .foregroundStyle(LibraryStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(22)
                }
            } else {
                EmptyPane(
                    symbol: "chart.bar.xaxis",
                    title: "暂无用量记录",
                    message: "只统计本地日志中明确记录的用量，不根据对话长度推算。"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: usage.snapshot?.id) {
            guard let snapshot = usage.snapshot else { return }
            let result = await Task.detached(priority: .userInitiated) { [id] in
                snapshot.report(for: id)
            }.value
            guard !Task.isCancelled else { return }
            report = result
            loading = false
        }
    }

    private func summary(_ row: UsageTotals, billing: BillingSettings) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("总 Token")
                Spacer()
                Text("已计价费用 · " + billing.currency.rawValue)
            }
            .font(.callout).foregroundStyle(LibraryStyle.muted)
            HStack {
                Text(row.tokens.total.formatted())
                Spacer()
                Text(billing.cost(row)).foregroundStyle(LibraryStyle.accent)
            }
            .font(.system(size: 21, weight: .semibold, design: .rounded))
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            Divider()
            item("请求数", row.requestLabel)
            item("缓存命中率", row.tokens.hitRateLabel)
            if row.aggregates > 0 {
                item("未计次数的汇总", row.aggregates.formatted() + " 条")
            }
            item("普通输入", row.tokens.input.formatted())
            item("缓存读取", row.tokens.read.formatted())
            item("缓存写入", row.tokens.write.formatted())
            item("输出", row.tokens.output.formatted())
            Divider()
            item("日志记录", billing.money(row.recorded))
            item("参考估算", billing.money(row.estimated))
            if row.tieredRequests > 0 {
                item("长上下文计价", row.tieredRequests.formatted() + " 次")
                item("阶梯差额（已包含）", billing.money(row.tierAdjustment))
            }
            if row.unpriced > 0 {
                item("未计价", row.unpriced.formatted() + " Token")
                    .foregroundStyle(LibraryStyle.gold)
            }
        }
        .padding(16)
        .background(LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func item(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }

    private func model(_ name: String, totals: UsageTotals, billing: BillingSettings) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(name)
                Spacer()
                Text(billing.cost(totals)).monospacedDigit()
            }
            let tokens = totals.tokens
            Text("请求数 \(totals.requestLabel) · 缓存命中率 \(tokens.hitRateLabel)")
            Text("\(tokens.total.formatted()) Token · 输入 \(tokens.input.formatted()) · 输出 \(tokens.output.formatted())")
            Text("缓存读 \(tokens.read.formatted()) · 写 \(tokens.write.formatted())")
            if totals.unpriced > 0 {
                Text("\(totals.unpriced.formatted()) Token 未计价").foregroundStyle(LibraryStyle.gold)
            }
            Divider()
        }
        .font(.callout)
    }
}
