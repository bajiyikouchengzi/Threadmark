import SwiftUI

struct TrashRequest: Identifiable {
    let id = UUID()
    let records: [SessionRecord]
    var project: String?
}

struct TrashReview: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false
    let request: TrashRequest

    var body: some View {
        let records = request.records
        let active = records.filter(\.isRecentlyActive).count
        let groups = Dictionary(grouping: records, by: \.provider)
        VStack(alignment: .leading, spacing: 15) {
            Label("确认移入回收站", systemImage: "trash").font(.title2.bold())
            if let project = request.project {
                Text(project).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            let bytes = records.reduce(Int64(0)) { $0 + $1.byteSize }
            Text("将处理 \(records.count) 个会话 · 索引估算 \(LibraryStyle.size(bytes))")
            HStack(spacing: 12) {
                ForEach(SessionProvider.allCases) { provider in
                    if let items = groups[provider] {
                        HStack(spacing: 4) {
                            ProviderMark(provider: provider, size: 16)
                            Text("\(provider.label) \(items.count)")
                        }
                    }
                }
            }
            .font(.callout)
            if groups[.grok] != nil || groups[.antigravity] != nil {
                Text("Grok 会移动完整会话目录；Antigravity 包括同 ID 的 brain 目录与会话容器。")
                    .foregroundStyle(.secondary).font(.callout)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(records) { record in
                        HStack {
                            ProviderMark(provider: record.provider)
                            Text(record.displayTitle).lineLimit(1).help(record.displayTitle)
                            Spacer()
                            if record.isRecentlyActive {
                                Text("活跃 · 跳过").foregroundStyle(.orange)
                            }
                        }
                        let path = record.metaURL?.path ?? record.transcriptURL?.path
                            ?? record.containerURL?.path ?? record.id
                        Text(path)
                            .help(path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(height: 128)
            Divider()
            Text("这会移除原客户端的本地记录，不只是隐藏。逐条备份、校验并处理；活跃、关联或无法确认归属的会话将跳过。不同会话独立提交。")
            Text("Claude 按设置自动清理；其他平台的备份只手动清理。共享数据库发生迁移后可能需要人工恢复。请先备份重要数据。")
                .foregroundStyle(.secondary)
            Toggle("我已退出相关客户端，并确认处理以上本地记录", isOn: $acknowledged)
                .toggleStyle(.checkbox)
            HStack {
                Button("仅在 Threadmark 隐藏") {
                    state.setHidden(records, hidden: true)
                    dismiss()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("移入回收站", role: .destructive) {
                    state.moveToTrash(records)
                    dismiss()
                }
                .disabled(!acknowledged || records.count == active || state.managingSources)
            }
        }
        .padding(24)
        .frame(width: 570)
    }
}

struct HiddenSessionsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("已隐藏的会话").font(.title2.bold())
            Text("隐藏不会移动原文件或改变费用统计。这里仅列出当前数据源内的隐藏记录。")
                .foregroundStyle(.secondary)
            List(state.hiddenSessions) { record in
                HStack {
                    ProviderMark(provider: record.provider)
                    VStack(alignment: .leading) {
                        Text(record.displayTitle).lineLimit(1)
                        Text(record.cwd ?? record.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("取消隐藏") { state.setHidden([record], hidden: false) }
                }
            }
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 520, height: 410)
    }
}
