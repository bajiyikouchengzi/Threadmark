import SwiftUI

struct AnnotationEditor: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var tags: String
    @State private var notes: String
    @State private var saveFailed = false
    let session: SessionRecord

    init(session: SessionRecord) {
        self.session = session
        _tags = State(initialValue: session.tags.joined(separator: "，"))
        _notes = State(initialValue: session.notes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("标签与备注").font(.title2.bold())
            Text(session.displayTitle)
                .foregroundStyle(LibraryStyle.muted)
                .lineLimit(1)
            Divider()
            Text("标签").font(.headline)
            TextField("用逗号分隔，例如：重构，待跟进", text: $tags)
                .textFieldStyle(.roundedBorder)
            if !appState.summary.tagCounts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(appState.summary.tagCounts.keys.sorted(), id: \.self) { tag in
                            let values = SessionOverlay.normalizedTags(tags)
                            let active = values.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                            Button {
                                let remaining = values.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
                                tags = (active ? remaining : values + [tag]).joined(separator: "，")
                            } label: {
                                Label(tag, systemImage: active ? "checkmark" : "plus")
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .background(active ? LibraryStyle.selection : LibraryStyle.surface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Text("备注").font(.headline)
            TextEditor(text: $notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 134)
                .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(LibraryStyle.line) }
            Text(saveFailed ? "保存失败，请检查本地数据目录。" : "仅保存在本机，不会写回原始会话。")
                .foregroundStyle(saveFailed ? Color.red : LibraryStyle.muted)
                .font(.callout)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if appState.saveAnnotations(sessionID: session.id, tags: tags, notes: notes) {
                        dismiss()
                    } else {
                        saveFailed = true
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 470)
        .background(LibraryStyle.list)
    }
}
