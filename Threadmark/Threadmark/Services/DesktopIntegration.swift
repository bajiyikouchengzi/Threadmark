import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

enum AppTheme: String, CaseIterable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum DesktopAlerts {
    static let key = "desktop.notifications"

    static func post(_ text: String) {
        guard UserDefaults.standard.bool(forKey: key), NSClassFromString("XCTestCase") == nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Threadmark"
        content.body = text
        // 不包含会话标题、正文或文件路径，避免锁屏泄露私人信息。
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

enum TerminalChoice: String, CaseIterable {
    case terminal = "Terminal"
    case iterm = "iTerm2"
    case warp = "Warp"
    case ghostty = "Ghostty"

    static var selected: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "desktop.terminal") ?? "") ?? .terminal
    }

    var bundleID: String {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iterm: return "com.googlecode.iterm2"
        case .warp: return "dev.warp.Warp-Stable"
        case .ghostty: return "com.mitchellh.ghostty"
        }
    }

    var script: String? {
        let body: String
        switch self {
        case .terminal:
            body = "do script commandText"
        case .iterm:
            body = """
            set targetWindow to (create window with default profile)
            tell current session of targetWindow to write text commandText
            """
        case .ghostty:
            body = """
            set config to new surface configuration
            set initial input of config to commandText & return
            new window with configuration config
            """
        case .warp: return nil
        }
        // AppleScript 代码固定，路径和会话 ID 只通过 argv 传入。
        return """
        on run argv
          set commandText to item 1 of argv
          tell application id "\(bundleID)"
            activate
            \(body)
          end tell
        end run
        """
    }

    static func warpURL(directory: String?) -> URL? {
        var url = URLComponents(string: "warp://action/new_window")
        if let directory, !directory.isEmpty {
            url?.queryItems = [URLQueryItem(name: "path", value: directory)]
        }
        return url?.url
    }

    @MainActor
    func launch(command: String, directory: String?, handoff: Bool = false) async -> String {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return "未找到 \(rawValue)，请安装或在设置中切换终端。"
        }
        guard command.rangeOfCharacter(from: .controlCharacters) == nil else {
            return "目录或会话标识包含控制字符，未执行命令。"
        }
        if let directory, !directory.isEmpty {
            var isDirectory: ObjCBool = false
            guard directory.hasPrefix("/"),
                  FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return "项目目录不可用，请手动选择工作目录。" }
        }
        do {
            if self == .warp {
                // Warp 的窗口链接仅接受目录；跨平台接续时保留已审阅的上下文剪贴板。
                guard let url = Self.warpURL(directory: directory) else { return "目录链接无效。" }
                if !handoff {
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setString(command, forType: .string) else { return "复制命令失败。" }
                }
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                if handoff {
                    return "请在 Warp 启动 \(command.components(separatedBy: " && ").last ?? "") 后，再将上下文粘贴到对话框。"
                }
                return "已打开 Warp，恢复命令已复制，请在终端粘贴执行。"
            }
            guard let script else { return "终端不支持该操作。" }
            let success = try await Task.detached {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script, command]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            }.value
            guard success else { return "\(rawValue) 打开失败，请检查自动化权限和终端版本。" }
            return handoff ? "已打开 \(rawValue)，请在目标工具的新对话中粘贴。" : "已打开 \(rawValue)"
        } catch {
            return error.localizedDescription
        }
    }
}

enum ProjectEditor: String, CaseIterable {
    case code = "VS Code"
    case cursor = "Cursor"
    case zed = "Zed"

    var bundleID: String {
        switch self {
        case .code: return "com.microsoft.VSCode"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .zed: return "dev.zed.Zed"
        }
    }

    @MainActor
    func open(_ path: String) async -> String {
        var folder: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &folder),
              folder.boolValue else { return "项目目录不可用。" }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return "未找到 \(rawValue)，请检查安装位置。"
        }
        do {
            _ = try await NSWorkspace.shared.open(
                [URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: app, configuration: .init()
            )
            return "已用 \(rawValue) 打开项目"
        } catch {
            return error.localizedDescription
        }
    }
}

struct ProjectEditorMenu: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("desktop.editor") private var preferred = ProjectEditor.code
    let path: String

    var body: some View {
        Menu("在编辑器中打开项目") {
            ForEach([preferred] + ProjectEditor.allCases.filter { $0 != preferred }, id: \.self) { editor in
                Button(editor.rawValue + (editor == preferred ? "（首选）" : "")) {
                    Task { state.statusMessage = await editor.open(path) }
                }
            }
        }
    }
}
