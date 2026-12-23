import SwiftUI
import UniformTypeIdentifiers

struct HandoffView: View {
    @Environment(\.dismiss) private var dismiss
    let session: SessionRecord
    @State private var target: SessionProvider
    @State private var rounds = 5
    @State private var includeProject = true
    @State private var turns: [TranscriptTurn] = []
    @State private var loading = true
    @State private var original = ""
    @State private var draft = ""
    @State private var count = 0
    @State private var clipped = false
    @State private var message = ""
    @State private var confirmReset = false

    init(session: SessionRecord) {
        self.session = session
        _target = State(initialValue: session.provider == .codex ? .claude : .codex)
    }

    private var changed: Bool { draft != original }
    private var disabled: Bool {
        loading || turns.isEmpty || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("跨平台接续").font(.title2.bold())
                Spacer()
                IconControl("关闭", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 10) {
                ProviderMark(provider: session.provider)
                Text(session.provider.label)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("目标平台", selection: $target) {
                    ForEach(SessionProvider.allCases.filter { $0 != session.provider }) { item in
                        Text(item.label).tag(item)
                    }
                }
                .labelsHidden()
                .frame(width: 138)
                Spacer()
                Picker("范围", selection: $rounds) {
                    ForEach([1, 5, 10, 30], id: \.self) { Text("最近 \($0) 轮").tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
                Toggle("项目名和分支", isOn: $includeProject).toggleStyle(.checkbox)
            }
            .disabled(loading || changed)
            HStack {
                Text("上下文预览").font(.headline)
                if !loading && !turns.isEmpty {
                    Text("\(count) 条消息 · \(draft.count.formatted()) 字符\(clipped ? " · 有省略" : "")")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if changed {
                    Button("放弃编辑并重置") { confirmReset = true }
                }
            }
            if loading {
                ProgressView("读取可见对话…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if turns.isEmpty {
                EmptyPane(symbol: "text.bubble", title: "暂无可接续内容", message: "当前会话没有可读取的用户提问或助手回复。")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $draft)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(LibraryStyle.line))
            }
            Text("请先检查并移除敏感内容，可直接编辑上方文本。仅复制或保存预览，不自动发送。打开目标工具后，请在其对话输入框粘贴，勿粘贴到 Shell。")
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(LibraryStyle.accent)
            }
            HStack {
                Button("保存 Markdown…") { save() }
                Spacer()
                Button("复制上下文") { copy() }
                Button("复制并打开 \(target.label)") { launch() }
                    .buttonStyle(.borderedProminent)
                    .help(ContextHandoff.command(target: target, directory: session.cwd) ?? "请检查项目路径")
            }
            .disabled(disabled)
        }
        .padding(22)
        .frame(width: 640, height: 540)
        .background(LibraryStyle.list)
        .task {
            let worker = Task.detached(priority: .userInitiated) { [session] in
                ConversationReading.turns(session, complete: true)
            }
            let rows = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            turns = rows
            regenerate()
            loading = false
        }
        .onChange(of: target) { regenerate() }
        .onChange(of: rounds) { regenerate() }
        .onChange(of: includeProject) { regenerate() }
        .onChange(of: draft) { message = "" }
        .confirmationDialog("放弃对预览的修改？", isPresented: $confirmReset) {
            Button("重置", role: .destructive) { regenerate() }
            Button("取消", role: .cancel) {}
        }
    }

    private func regenerate() {
        let context = ContextHandoff(
            session: session, turns: turns, target: target,
            rounds: rounds, includeProject: includeProject
        )
        original = context.text
        draft = context.text
        count = context.count
        clipped = context.truncated
        message = ""
    }

    @discardableResult
    private func copy() -> Bool {
        NSPasteboard.general.clearContents()
        let success = NSPasteboard.general.setString(draft, forType: .string)
        message = success ? "已复制，请在 \(target.label) 的新对话中粘贴。" : "复制失败，请重试。"
        return success
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Threadmark-\(target.label).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try draft.write(to: url, atomically: true, encoding: .utf8)
            message = "已保存到 " + PathDetector.abbreviate(url.path)
        } catch {
            message = error.localizedDescription
        }
    }

    private func launch() {
        guard let command = ContextHandoff.command(target: target, directory: session.cwd) else {
            message = "项目路径无效，请复制上下文后手动打开目标工具。"
            return
        }
        guard copy() else { return }
        Task {
            message = await TerminalChoice.selected.launch(command: command, directory: session.cwd, handoff: true)
        }
    }
}
