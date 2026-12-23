import SwiftUI
import UniformTypeIdentifiers

struct MagpieComparison: View {
    @Environment(\.dismiss) private var dismiss
    let local: UsageTotals
    let range: Range<Date>?
    let billing: BillingSettings
    @State private var comparison: MagpieUsage?
    @State private var loading = false
    @State private var error: String?

    private var period: String {
        guard let range else { return "全部时间" }
        let start = range.lowerBound.formatted(date: .numeric, time: .omitted)
        let end = range.upperBound.addingTimeInterval(-1).formatted(date: .numeric, time: .omitted)
        return start == end ? start : "\(start) – \(end)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Codex · Magpie 对账").font(.title2.bold())
                Spacer()
                Text(period).foregroundStyle(.secondary)
            }
            Text("请在 Magpie 选择相同日期、全部用途并导出请求 CSV。这里只汇总文件内对应时段的 Codex 请求，不会写入会话库或叠加到本地费用。")
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
            if let comparison {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 11) {
                    GridRow {
                        Text("统计来源").gridColumnAlignment(.leading)
                        Text("请求数")
                        Text("Token")
                        Text("命中率")
                        Text("费用 · \(billing.currency.rawValue)")
                    }
                    .foregroundStyle(.secondary)
                    Divider()
                    GridRow {
                        Text("本地会话")
                        Text(local.requestLabel)
                        Text(local.tokens.total.formatted())
                        Text(local.tokens.hitRateLabel)
                        Text(billing.cost(local))
                    }
                    row("Magpie 总计", comparison.total).fontWeight(.semibold)
                    Divider()
                    ForEach(comparison.groups.keys.sorted(), id: \.self) { key in
                        if let group = comparison.groups[key] { row(key, group) }
                    }
                }
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
                Text("Magpie 含 \(comparison.cancelled) 次取消、\(comparison.failed) 次失败。已排除 \(comparison.retries) 条转交重试记录。本地仅统计有用量的请求。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if comparison.unpriced > 0 {
                    Text("CSV 有 \(comparison.unpriced) 条用量缺少金额，未计入费用。")
                        .foregroundStyle(LibraryStyle.gold)
                }
            }
            if let error { Text(error).foregroundStyle(LibraryStyle.gold) }
            HStack {
                Button("选择 Magpie CSV…", action: chooseFile).disabled(loading)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 568)
        .background(LibraryStyle.list)
    }

    private func row(_ name: String, _ group: MagpieUsage.Group) -> some View {
        GridRow {
            Text(name)
            Text(group.requests.formatted())
            Text(group.tokens.total.formatted())
            Text(group.tokens.hitRateLabel)
            Text(billing.money(group.cost))
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        comparison = nil
        error = nil
        loading = true
        Task {
            defer { loading = false }
            do {
                comparison = try await Task.detached(priority: .userInitiated) { [range] in
                    try MagpieUsage.read(file, range: range)
                }.value
            } catch MagpieUsage.ImportError.empty {
                self.error = "文件中没有该时段的 Codex 请求。"
            } catch MagpieUsage.ImportError.tooLarge {
                self.error = "文件超过 32 MB，请缩小导出时间范围。"
            } catch {
                self.error = "读取失败，请使用 Magpie 导出的完整请求 CSV。"
            }
        }
    }
}
