import AppKit
import XCTest
@testable import Threadmark

@MainActor
final class QuickSearchFocusTests: XCTestCase {
    func testPanelAcceptsTypingWithoutClickAfterOpenAndReopen() async throws {
        let controller = QuickSearchController()
        let state = AppState(settingsStore: SettingsStore())
        controller.attach(state) {}

        for input in ["首次输入", "Reopen"] {
            // 模拟从应用内打开，等宿主完成前台切换，避免上一次关闭的激活事件抢走焦点。
            NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<100 where !NSApp.isActive {
                try await Task.sleep(for: .milliseconds(20))
            }
            controller.toggle()
            let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? SearchPanel }.first(where: \.isVisible))
            defer { panel.orderOut(nil) }

            // 只等待窗口布局，不替用户点击或指定第一响应者。
            for _ in 0..<100 where !(panel.firstResponder is NSTextView) {
                try await Task.sleep(for: .milliseconds(20))
            }
            let field = try XCTUnwrap(panel.searchField)
            let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
            XCTAssertTrue(editor === field.currentEditor())
            XCTAssertEqual(field.stringValue, "")
            editor.insertText(input, replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(240))
            XCTAssertEqual(field.stringValue, input)
            XCTAssertTrue(panel.firstResponder === editor)

            let escape = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
            ))
            panel.sendEvent(escape)
            XCTAssertFalse(panel.isVisible)
        }
    }
}
