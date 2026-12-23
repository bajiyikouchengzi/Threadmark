import AppKit
import Carbon.HIToolbox
import SwiftUI

enum SearchShortcut: String, CaseIterable {
    case optionSpace = "⌥ ⇧ Space"
    case commandK = "⌘ ⇧ K"
    case custom = "自定义"
    case disabled = "关闭"

    var key: UInt32 { UInt32(self == .commandK ? kVK_ANSI_K : kVK_Space) }
    var modifiers: UInt32 { UInt32(shiftKey | (self == .commandK ? cmdKey : optionKey)) }
    static let defaultsKey = "quickSearchShortcut"
}

final class SearchPanel: NSPanel {
    weak var searchField: NSTextField?

    func focusSearchField() {
        guard let field = searchField, field.window === self, field.currentEditor() == nil else { return }
        makeFirstResponder(field)
    }

    override func becomeKey() {
        super.becomeKey()
        focusSearchField()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static let moveSelection = Notification.Name("SessionSearchMoveSelection")

    override func sendEvent(_ event: NSEvent) {
        // 文本编辑器会优先消费方向键。输入法选词时仍交给系统处理。
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           event.keyCode == kVK_UpArrow || event.keyCode == kVK_DownArrow {
            NotificationCenter.default.post(
                name: Self.moveSelection,
                object: event.keyCode == kVK_UpArrow ? -1 : 1
            )
            return
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }
}

@MainActor
final class QuickSearchController: ObservableObject {
    @Published private(set) var registrationError: String?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var panel: SearchPanel?
    private var priorApplication: NSRunningApplication?
    private weak var state: AppState?
    private var showWindow: (() -> Void)?
    private static let signature: OSType = 0x43534D51
    static let shared = QuickSearchController()

    func attach(_ state: AppState, open: @escaping () -> Void) {
        self.state = state
        showWindow = open
        let key = UserDefaults.standard.string(forKey: SearchShortcut.defaultsKey) ?? ""
        register(SearchShortcut(rawValue: key) ?? .optionSpace)
    }

    private var registered: (UInt32, UInt32)?
    var hasGlobalShortcut: Bool { hotKey != nil }

    func register(_ shortcut: SearchShortcut) {
        registrationError = nil
        guard NSClassFromString("XCTestCase") == nil else { return }
        if shortcut == .disabled {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            registered = nil
            return
        }
        let custom = shortcut == .custom ? KeyCombination.saved : nil
        if shortcut == .custom && custom == nil {
            registrationError = "请先录制组合键。"
            return
        }
        let key = custom?.key ?? shortcut.key
        let flags = custom?.flags ?? shortcut.modifiers
        if let registered, registered == (key, flags) { return }

        // 仅注册一个组合键，不监听或记录用户在其他应用中的按键。
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                guard let event,
                      GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &key
                      ) == noErr,
                      key.signature == 0x43534D51, key.id == 1 else { return OSStatus(eventNotHandledErr) }
                Task { @MainActor in QuickSearchController.shared.toggle() }
                return noErr
            }, 1, &type, nil, &handler)
            guard status == noErr else {
                registrationError = "系统快捷键服务不可用。"
                return
            }
        }
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(key, flags, identifier, GetApplicationEventTarget(), 0, &next)
        guard status == noErr else {
            registrationError = "组合键已被占用或不可用，请换一个。"
            return
        }
        // 新组合注册成功后再释放旧键，冲突时保留原来的入口。
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = next
        registered = (key, flags)
    }

    private func dismiss() {
        panel?.orderOut(nil)
        if NSApp.isActive { priorApplication?.activate(options: []) }
        priorApplication = nil
    }

    func toggle() {
        if let panel, panel.isVisible {
            dismiss()
            return
        }
        guard let state else { return }
        priorApplication = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        let panel = self.panel ?? SearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 438),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.searchField = nil
        panel.contentView = NSHostingView(rootView: QuickSearchView(
            close: { [weak self] in self?.dismiss() },
            open: { [weak self, weak panel] record, query in
                panel?.orderOut(nil)
                self?.priorApplication = nil
                state.openSearchResult(id: record.id, query: query)
                self?.showWindow?()
                NSApp.activate(ignoringOtherApps: true)
            }
        ).environmentObject(state))
        let frame = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.visibleFrame
        if let frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 320, y: frame.midY - 165))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        panel.focusSearchField()
        if !panel.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

/// SwiftUI 的 onAppear 可能早于面板取得键盘焦点。窗口与输入框分别就绪时都尝试一次，
/// 不在结果刷新时重新抢焦点或打断输入法组词。
struct QuickSearchInput: NSViewRepresentable {
    @Binding var text: String
    let submit: () -> Void
    let cancel: () -> Void

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let panel = window as? SearchPanel else { return }
            panel.searchField = self
            panel.initialFirstResponder = self
            if panel.isKeyWindow { panel.focusSearchField() }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QuickSearchInput

        init(_ parent: QuickSearchInput) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 20)
        field.placeholderString = "搜索会话、正文、标签或备注"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil && field.stringValue != text { field.stringValue = text }
    }
}

private struct QuickSearchView: View {
    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var rows: [SessionRecord] = []
    @State private var snippets: [String: String] = [:]
    @State private var selection = 0
    @State private var searching = false
    let close: () -> Void
    let open: (SessionRecord, String) -> Void

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let criteria = SessionQuery(term)
        let keyword = criteria.text
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(LibraryStyle.accent)
                QuickSearchInput(text: $query, submit: choose, cancel: close)
                    .frame(height: 28)
                    .onReceive(NotificationCenter.default.publisher(for: SearchPanel.moveSelection)) { event in
                        guard let offset = event.object as? Int, !rows.isEmpty else { return }
                        selection = min(rows.count - 1, max(0, selection + offset))
                    }
                if searching { ProgressView().controlSize(.small) }
                IconControl("关闭", "xmark.circle.fill", action: close)
            }
            .font(.system(size: 20))
            .padding(18)
            Divider()
            if rows.isEmpty {
                EmptyPane(
                    symbol: "text.magnifyingglass",
                    title: !criteria.pattern.valid ? "正则表达式无效" : searching ? "正在搜索" : "没有匹配会话",
                    message: state.settingsStore.settings.enableFullTextSearch ? "可输入连续的正文片段" : "正文索引已关闭"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, record in
                                Button {
                                    if !searching { open(record, term) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ProviderMark(provider: record.provider, size: 21)
                                        VStack(alignment: .leading, spacing: 4) {
                                            MatchText(text: record.displayTitle, query: keyword).font(.headline)
                                            MatchText(
                                                text: snippets[record.id] ?? record.cwd ?? record.provider.label,
                                                query: keyword
                                            )
                                            .font(.callout)
                                            .foregroundStyle(LibraryStyle.muted)
                                        }
                                        .lineLimit(1)
                                        Spacer()
                                        if index == selection { Image(systemName: "return") }
                                    }
                                    .padding(10)
                                    .contentShape(Rectangle())
                                    .background(index == selection ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
                                }
                                .buttonStyle(QuietButtonStyle())
                                .id(index)
                            }
                        }
                        .padding(9)
                    }
                    .onChange(of: selection) { proxy.scrollTo(selection) }
                    .onChange(of: rows.first?.id) { proxy.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            HStack {
                Text(term.isEmpty ? "最近会话 · 支持 provider:codex tag:工作" : "匹配 \(rows.count) 个会话")
                Spacer()
                Text("↑ ↓ 选择     ↩ 打开     Esc 关闭")
            }
            .font(.callout)
            .foregroundStyle(LibraryStyle.muted)
            .padding(.horizontal, 18)
            .frame(height: 36)
        }
        .environment(\.searchPattern, criteria.pattern)
        .frame(width: 640, height: 438)
        .foregroundStyle(LibraryStyle.ink)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 18))
        .task(id: SearchKey(term: term, revision: state.indexRevision)) {
            searching = true
            if !term.isEmpty { try? await Task.sleep(for: .milliseconds(140)) }
            guard !Task.isCancelled else { return }
            let result = await state.lookup(term, includeBody: true)
            guard !Task.isCancelled else { return }
            selection = 0
            rows = term.isEmpty ? Array(result.sessions.prefix(20)) : result.sessions
            snippets = result.snippets
            searching = false
        }
    }

    private struct SearchKey: Equatable {
        let term: String
        let revision: Int
    }

    private func choose() {
        guard !searching, rows.indices.contains(selection) else { return }
        open(rows[selection], term)
    }
}
