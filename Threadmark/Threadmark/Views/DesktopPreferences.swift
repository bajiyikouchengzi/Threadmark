import ServiceManagement
import SwiftUI
import UserNotifications

struct DesktopPreferences: View {
    @AppStorage("desktop.dock") private var dock = true
    @AppStorage("desktop.theme") private var theme = AppTheme.system
    @AppStorage("desktop.terminal") private var terminal = TerminalChoice.terminal
    @AppStorage("desktop.editor") private var editor = ProjectEditor.code
    @AppStorage(DesktopAlerts.key) private var notifications = false
    @AppStorage(SearchShortcut.defaultsKey) private var shortcut = SearchShortcut.optionSpace.rawValue
    @AppStorage(KeyCombination.storage) private var combination = Data()
    @ObservedObject private var quickSearch = QuickSearchController.shared
    @State private var login = SMAppService.mainApp.status
    @State private var error = ""
    @State private var automatic = UpdateService.shared.automatic

    var body: some View {
        Form {
            Section("系统与外观") {
                Picker("主题", selection: $theme) {
                    ForEach(AppTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .onChange(of: theme) { theme.apply() }
                Toggle("登录时自动启动", isOn: Binding(
                    get: { login == .enabled || login == .requiresApproval },
                    set: changeLogin
                ))
                if login == .requiresApproval {
                    Button("在系统设置中允许启动") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("在 Dock 中显示", isOn: $dock)
                    .onChange(of: dock) {
                        NSApp.setActivationPolicy(dock ? .regular : .accessory)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                Toggle("通知中心 · 重建索引和导出完成", isOn: Binding(
                    get: { notifications },
                    set: changeNotifications
                ))
                if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.callout) }
            }
            Section("全局快捷搜索") {
                HStack {
                    Picker("唤出快捷键", selection: Binding(get: { shortcut }, set: selectShortcut)) {
                        ForEach(SearchShortcut.allCases, id: \.self) { option in
                            Text(option == .custom ? KeyCombination.saved?.label ?? "自定义" : option.rawValue)
                                .tag(option.rawValue)
                        }
                    }
                    ShortcutRecorder { combo in
                        guard let data = try? JSONEncoder().encode(combo) else { return }
                        let old = combination
                        combination = data
                        selectShortcut(SearchShortcut.custom.rawValue)
                        if quickSearch.registrationError != nil { combination = old }
                    }
                    .frame(width: 112, height: 26)
                }
                Text(quickSearch.registrationError ?? "⌘、⌃ 或 ⌥ 配合字母、数字或空格，可附加 ⇧。Esc 取消录制。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("快捷键启用时，关闭窗口后仍可唤出快速搜索。完全退出请按 ⌘Q。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("开发工具") {
                Picker("继续会话时使用", selection: $terminal) {
                    ForEach(TerminalChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("首选编辑器", selection: $editor) {
                    ForEach(ProjectEditor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Text(terminal == .warp ? "Warp 打开项目目录，恢复命令需手动粘贴执行。" : "首次调用终端可能需要允许自动化权限。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("应用更新") {
                if UpdateService.shared.available {
                    Toggle("自动检查并下载签名更新", isOn: $automatic)
                        .onChange(of: automatic) { UpdateService.shared.automatic = automatic }
                    Button("立即检查更新…") { UpdateService.shared.check() }
                } else {
                    Text("本地构建未配置签名更新源，不会联网检查版本。").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status
        }
    }

    private func selectShortcut(_ value: String) {
        guard let option = SearchShortcut(rawValue: value) else { return }
        quickSearch.register(option)
        if quickSearch.registrationError == nil { shortcut = value }
    }

    private func changeLogin(_ enabled: Bool) {
        error = ""
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch let failure {
            error = "登录项设置失败：" + failure.localizedDescription
        }
        login = SMAppService.mainApp.status
    }

    private func changeNotifications(_ enabled: Bool) {
        error = ""
        guard enabled else {
            notifications = false
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            notifications = (try? await center.requestAuthorization(options: [.alert])) == true
            if !notifications { error = "请在系统设置 → 通知中允许 Threadmark 发送通知。" }
        }
    }
}

struct ReadingPreferences: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("reader.font") private var font = ReaderFont.system
    @AppStorage("reader.size") private var size = 14.0
    @AppStorage("reader.spacing") private var spacing = 4.0
    @AppStorage("search.history") private var history = true

    var body: some View {
        Form {
            Section("消息排版") {
                Picker("字体", selection: $font) {
                    ForEach(ReaderFont.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Stepper("字号 · \(Int(size)) pt", value: $size, in: 11...24)
                Stepper("行距 · \(Int(spacing)) pt", value: $spacing, in: 0...16)
                Text("阅读预览 · Threadmark\n按 ⌘F 在当前会话查找，点击代码标题可以折叠。")
                    .font(.system(size: size, design: font.design))
                    .lineSpacing(spacing)
                Button("恢复默认排版") {
                    font = .system
                    size = 14
                    spacing = 4
                }
            }
            Section("搜索记录") {
                Toggle("在本机保存最近 20 次搜索", isOn: $history)
                    .onChange(of: history) {
                        if !history { state.searches.clearRecent() }
                    }
                Button("清空最近搜索") { state.searches.clearRecent() }
                Text("回车、应用条件或打开搜索结果时记录。关闭即清空历史，不删除手动保存的常用搜索。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
