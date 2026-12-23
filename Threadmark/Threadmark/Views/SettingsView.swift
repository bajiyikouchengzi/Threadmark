import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var tab: SettingsTab = .system
    @State private var confirmReset = false

    private enum SettingsTab: String, CaseIterable {
        case system = "通用"
        case reading = "阅读与搜索"
        case sources = "数据源"
        case index = "索引与回收站"
        case about = "关于"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: $tab) {
                ForEach(SettingsTab.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 524)
            .padding(.vertical, 18)
            Divider()
            if tab == .system {
                DesktopPreferences()
            } else if tab == .reading {
                ReadingPreferences()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if tab == .sources { sources }
                        if tab == .index { indexSettings }
                        if tab == .about { about }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack(spacing: 12) {
                if tab == .sources {
                    Button("自动检测路径") {
                        settingsStore.redetectPaths()
                        appState.refresh()
                    }
                    .help("恢复默认路径并启用所有数据源")
                } else if tab == .index {
                    Button("恢复默认设置…") { confirmReset = true }
                }
                Spacer()
                if tab == .sources || tab == .index {
                    Text(appState.isScanning ? appState.scanPhase : "设置自动保存，重新扫描后更新索引")
                        .font(.caption)
                        .foregroundStyle(LibraryStyle.muted)
                        .lineLimit(1)
                    Button("重新扫描") { appState.refresh() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(appState.isScanning)
                } else {
                    Button("在 Finder 中显示应用数据") {
                        NSWorkspace.shared.open(AppPaths.supportRoot)
                    }
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 56)
        }
        .background(LibraryStyle.list)
        .foregroundStyle(LibraryStyle.ink)
        .tint(LibraryStyle.accent)
        .confirmationDialog("恢复数据源与索引默认设置并重新扫描？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认设置") {
                settingsStore.resetToDefaults()
                appState.refresh()
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var sources: some View {
        group("Claude", symbol: "bubble.left.and.bubble.right") {
            pathRow(.claude, label: "Claude Code", path: $settingsStore.settings.claudeConfigDir)
            pathRow(.claude, label: "Claude Desktop", path: $settingsStore.settings.claudeDesktopSupportDir)
            Toggle("同时扫描 Claude 与 Claude-3p", isOn: $settingsStore.settings.scanBothDesktopVariants)
                .toggleStyle(.checkbox)
                .font(.callout)
        }

        group("其他来源", symbol: "externaldrive") {
            pathRow(
                .codex,
                path: $settingsStore.settings.codexHome,
                enabled: $settingsStore.settings.scanCodex
            )
            pathRow(
                .grok,
                path: $settingsStore.settings.grokHome,
                enabled: $settingsStore.settings.scanGrok
            )
            pathRow(
                .opencode,
                path: $settingsStore.settings.openCodeDatabase,
                enabled: $settingsStore.settings.scanOpenCode, isFile: true
            )
            pathRow(
                .antigravity,
                path: $settingsStore.settings.antigravityHome,
                enabled: $settingsStore.settings.scanAntigravity
            )
            hint("OpenCode 选择数据库文件；Antigravity 选择 ~/.gemini 合并三个客户端，或指定单个客户端目录。")
        }

        DisclosureGroup("检查数据源路径") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathDetector.existenceSummary(settings: settingsStore.settings), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(line.hasPrefix("✓") ? LibraryStyle.muted : LibraryStyle.gold)
                        .textSelection(.enabled)
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var indexSettings: some View {
        group("增量索引", symbol: "arrow.triangle.2.circlepath") {
            HStack {
                Toggle("实时监听文件变化", isOn: $settingsStore.settings.watchForChanges)
                    .toggleStyle(.switch)
                    .onChange(of: settingsStore.settings.watchForChanges) { appState.refresh() }
                Spacer()
                Button("重建索引") { appState.refresh(rebuild: true) }
                    .disabled(appState.isScanning)
            }
            hint("自动合并短时间内的文件变化。普通刷新只更新变化的内容；重建索引会重新读取所有会话。")
        }
        group("正文搜索", symbol: "magnifyingglass") {
            Toggle("建立全文索引", isOn: $settingsStore.settings.enableFullTextSearch)
                .toggleStyle(.switch)
            hint("可搜索的会话文本保存在本机 SQLite 索引中。关闭后重新扫描，可清除正文索引。")
            Divider()
            Toggle("索引完整对话（含可解压的 Codex 日志）", isOn: $settingsStore.settings.indexEntireConversation)
                .disabled(!settingsStore.settings.enableFullTextSearch)
            Stepper(
                value: $settingsStore.settings.fullTextMaxBytesPerSession,
                in: 200_000...10_000_000,
                step: 200_000
            ) {
                HStack {
                    Text("单个会话读取上限")
                    Spacer()
                    Text(LibraryStyle.size(Int64(settingsStore.settings.fullTextMaxBytesPerSession)))
                        .monospacedDigit()
                }
            }
            .disabled(!settingsStore.settings.enableFullTextSearch || settingsStore.settings.indexEntireConversation)
        }

        group("回收站", symbol: "trash") {
            Stepper(value: $settingsStore.settings.trashRetentionDays, in: 1...90) {
                HStack {
                    Text("会话保留时间")
                    Spacer()
                    Text("\(settingsStore.settings.trashRetentionDays) 天").monospacedDigit()
                }
            }
            hint("仅 Claude 新备份按此期限自动清理。旧版备份和其他平台的备份只手动清理，永久删除后无法恢复。")
        }
    }

    private var about: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 94, height: 94)
            Text("Threadmark").font(.system(size: 23, weight: .bold))
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")")
                .foregroundStyle(LibraryStyle.muted)
            Text("整理和检索本地编程会话。会话索引保留在本机。\n这是独立工具，并非各数据来源的官方应用。")
                .multilineTextAlignment(.center)
                .lineSpacing(5)
                .padding(.top, 8)
            Link("品牌图标 · Lobe Icons (MIT)", destination: URL(string: "https://github.com/lobehub/lobe-icons")!)
                .font(.callout)
            Text(PathDetector.abbreviate(AppPaths.supportRoot.path))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LibraryStyle.muted)
                .textSelection(.enabled)
        }
        .padding(.top, 30)
        .frame(maxWidth: .infinity)
    }

    private func group<Content: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(LibraryStyle.accent)
            content()
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(LibraryStyle.line)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(LibraryStyle.muted)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func pathRow(
        _ provider: SessionProvider,
        label: String? = nil,
        path: Binding<String>,
        enabled: Binding<Bool>? = nil,
        isFile: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                if let enabled {
                    Toggle(provider.label, isOn: enabled)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }
                ProviderMark(provider: provider, size: 16)
                Text(label ?? provider.label)
            }
            .frame(width: 140, alignment: .leading)
            TextField(isFile ? "数据库文件" : "数据目录", text: path)
                .textFieldStyle(.roundedBorder)
                .help(path.wrappedValue)
                .disabled(enabled?.wrappedValue == false)
            Button("选择…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = isFile
                panel.canChooseDirectories = !isFile
                panel.allowsMultipleSelection = false
                panel.prompt = "选择"
                if panel.runModal() == .OK, let url = panel.url {
                    path.wrappedValue = PathDetector.abbreviate(url.path)
                }
            }
            .disabled(enabled?.wrappedValue == false)
        }
    }
}
