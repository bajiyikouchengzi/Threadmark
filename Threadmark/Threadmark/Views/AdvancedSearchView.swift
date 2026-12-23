import SwiftUI

struct AdvancedSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: SessionQuery
    let bodyEnabled: Bool
    let apply: (SessionQuery) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("高级搜索").font(.title2.bold())
            TextField("关键词或连续的正文片段", text: $draft.text)
                .textFieldStyle(.roundedBorder)
            Picker("搜索范围", selection: $draft.scope) {
                ForEach(SessionQuery.Scope.allCases, id: \.self) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            HStack {
                Toggle("区分大小写", isOn: $draft.sensitive)
                Toggle("正则表达式", isOn: $draft.regex)
                if !draft.pattern.valid { Text("正则无效或过长").foregroundStyle(.red) }
            }
            .toggleStyle(.checkbox)
            if !bodyEnabled {
                Text("正文索引已关闭，请先在设置中启用。").foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("来源")
                    Picker("来源", selection: $draft.provider) {
                        Text("全部平台").tag(nil as SessionProvider?)
                        ForEach(SessionProvider.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("项目")
                    TextField("项目名或路径片段", text: $draft.project)
                }
                GridRow {
                    Text("模型")
                    TextField("会话模型名片段，如 gpt", text: $draft.model)
                }
                GridRow {
                    Text("标签")
                    TextField("完整标签名", text: $draft.tag)
                }
                GridRow {
                    Text("最近活动")
                    HStack(spacing: 10) {
                        date("从", value: $draft.from)
                        date("到", value: $draft.to)
                    }
                }
            }
            HStack(spacing: 10) {
                ForEach(SessionQuery.Flag.allCases, id: \.self) { flag in
                    Toggle(flag.label, isOn: Binding(
                        get: { draft.flags.contains(flag) },
                        set: { enabled in
                            if enabled {
                                if flag == .active { draft.flags.remove(.archived) }
                                if flag == .archived { draft.flags.remove(.active) }
                                draft.flags.insert(flag)
                            } else {
                                draft.flags.remove(flag)
                            }
                        }
                    ))
                }
            }
            .toggleStyle(.checkbox)
            Text("条件同时生效，并保留左侧筛选。快速搜索也可使用：\nprovider:codex is:pinned project:demo 修复")
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Divider()
            HStack {
                Button("清除条件") { draft = SessionQuery() }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    apply(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(22)
        .frame(width: 544)
    }

    private var valid: Bool {
        if !draft.pattern.valid || (draft.scope.bodyOnly && !bodyEnabled) { return false }
        if let from = draft.from, let to = draft.to {
            return Calendar.current.compare(from, to: to, toGranularity: .day) != .orderedDescending
        }
        return true
    }

    private func date(_ title: String, value: Binding<Date?>) -> some View {
        HStack(spacing: 4) {
            Toggle(title, isOn: Binding(
                get: { value.wrappedValue != nil },
                set: { value.wrappedValue = $0 ? Date() : nil }
            ))
            .toggleStyle(.checkbox)
            DatePicker(title, selection: Binding(
                get: { value.wrappedValue ?? Date() },
                set: { value.wrappedValue = $0 }
            ), displayedComponents: .date)
            .labelsHidden()
            .disabled(value.wrappedValue == nil)
        }
    }
}
