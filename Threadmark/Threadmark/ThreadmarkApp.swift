import SwiftUI
import AppKit
import UserNotifications

@main
struct ThreadmarkApp: App {
    @ObservedObject private var updates = UpdateService.shared
    @StateObject private var settingsStore: SettingsStore
    @StateObject private var appState: AppState
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let settings = SettingsStore()
        _settingsStore = StateObject(wrappedValue: settings)
        _appState = StateObject(wrappedValue: AppState(settingsStore: settings))
    }

    var body: some Scene {
        Window("Threadmark", id: "library") {
            LibraryWindow()
                .environmentObject(appState)
                .environmentObject(settingsStore)
                .frame(minWidth: 920, minHeight: 580)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1230, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                if updates.available {
                    Button("检查更新…") { updates.check() }
                        .disabled(!updates.canCheck)
                }
            }
            CommandMenu("会话") {
                Button("快速搜索…") { QuickSearchController.shared.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("高级搜索…") {
                    if appState.filter == .trash { appState.filter = .all }
                    appState.page = .sessions
                    appState.showAdvancedSearch = true
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("总览") { appState.page = .overview }
                    .keyboardShortcut("1", modifiers: .command)
                Button("会话列表") { appState.page = .sessions }
                    .keyboardShortcut("2", modifiers: .command)
                Button("用量与费用") { appState.openUsage() }
                    .keyboardShortcut("3", modifiers: .command)
                Button("刷新索引") { appState.refresh() }
                    .keyboardShortcut("r", modifiers: [.command])
                Divider()
                Button("导出选中为 Markdown…") {
                    if let s = appState.selectedSession {
                        appState.export(sessions: [s], format: .markdown)
                    }
                }
                .disabled(appState.page != .sessions || appState.selectedSession == nil)
            }
        }

        WindowGroup("会话", id: "reader", for: String.self) { $id in
            ReaderWindow(id: id)
                .environmentObject(appState)
                .environmentObject(settingsStore)
        }
        .defaultSize(width: 780, height: 800)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(settingsStore)
                .frame(width: 640, height: 596)
        }
    }
}

private struct LibraryWindow: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var state: AppState

    var body: some View {
        MainWindowView()
            .onAppear {
                QuickSearchController.shared.attach(state) { openWindow(id: "library") }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        let dock = defaults.object(forKey: "desktop.dock") as? Bool ?? true
        NSApp.setActivationPolicy(dock ? .regular : .accessory)
        AppTheme(rawValue: defaults.string(forKey: "desktop.theme") ?? "")?.apply()
        if NSClassFromString("XCTestCase") == nil {
            UNUserNotificationCenter.current().delegate = self
            UpdateService.shared.start()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 只有真正注册成功的快捷键才能在关窗后唤回应用。
        !QuickSearchController.shared.hasGlobalShortcut
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            // Create a new main window if user clicks Dock icon with no windows.
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                return true
            }
        }
        return true
    }
}
