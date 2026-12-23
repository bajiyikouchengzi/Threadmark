import XCTest
import SwiftUI
@testable import Threadmark

final class ReadingTests: XCTestCase {
    func testLegacyOverlayAndLocalOrganization() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("overlay.json")
        let json = #"{"codex:a":{"isFavorite":true,"tags":["旧标签"]}}"#
        try Data(json.utf8).write(to: url)
        let store = OverlayStore(url: url)
        XCTAssertEqual(store.overlay(for: "codex:a").tags, ["旧标签"])
        XCTAssertTrue(store.update("codex:a") {
            $0.tags = SessionOverlay.normalizedTags(" Swift，排查,swift、 ;测试 ")
            $0.notes = "检查返回结果"
            $0.isPinned = true
        })
        let record = try JSONDecoder().decode(
            SessionRecord.self,
            from: Data(#"{"id":"codex:a","provider":"codex"}"#.utf8)
        )
        let loaded = OverlayStore(url: url).overlay(for: record.id).applying(to: record)
        XCTAssertEqual(loaded.tags, ["Swift", "排查", "测试"])
        XCTAssertTrue(loaded.isFavorite)
        XCTAssertTrue(loaded.isPinned)
        XCTAssertFalse(loaded.canEditSource)
        XCTAssertTrue(loaded.matchesAnnotation("返回"))
        XCTAssertTrue(loaded.matchesAnnotation("SWIFT"))
        XCTAssertEqual(LibrarySummary(sessions: [loaded]).tagCounts["排查"], 1)
        XCTAssertFalse(ExportService.renderMarkdown(loaded).contains("检查返回结果"))
    }

    func testMarkdownBlocksAndCodeText() throws {
        let source = """
        ## 标题

        1. **重要** 和 `片段`
        2. 第二项

        > 引用

        ```swift
        let value = 42 // 注释
        ```

        | 列名 | 值 |
        | --- | --- |
        | 一 | 二 |
        """
        let blocks = MarkdownBlock.parse(source)
        XCTAssertEqual(blocks.count, 6)
        guard blocks.count == 6,
              case .paragraph(_, 2, _, _, _) = blocks[0],
              case .paragraph(let rich, _, "1.", _, _) = blocks[1],
              case .paragraph(_, _, _, _, true) = blocks[3],
              case .code(let code, "swift") = blocks[4],
              case .table(let table) = blocks[5] else {
            return XCTFail("Markdown 块解析顺序不正确")
        }
        XCTAssertEqual(String(rich.characters), "重要 和 片段")
        XCTAssertEqual(table.count, 2)
        XCTAssertTrue(code.contains("let value = 42"))
        let colored = CodeHighlight.render(code, language: "swift")
        XCTAssertEqual(String(colored.characters), code)
        XCTAssertGreaterThanOrEqual(colored.runs.filter { $0.foregroundColor != nil }.count, 3)
    }

    func testUnsafeLinksAndPlainCodeFallback() {
        let blocks = MarkdownBlock.parse("[example](file:///tmp/secret)")
        guard case .paragraph(let text, _, _, _, _) = blocks.first else {
            return XCTFail("缺少链接文本")
        }
        XCTAssertNil(text.link)
        let raw = "let a = 1"
        XCTAssertEqual(CodeHighlight.render(raw, language: "text"), AttributedString(raw))
    }
}
