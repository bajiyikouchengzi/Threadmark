import XCTest
@testable import Threadmark

final class WorkflowTests: XCTestCase {
    private func record() throws -> SessionRecord {
        let input = """
        {
          "id": "codex:test", "provider": "codex", "title": "修复上传接口",
          "projectName": "Nova Studio", "cwd": "/tmp/Nova Studio", "model": "cpa/gpt-5.4-high",
          "isFavorite": true, "gitBranch": "work/items", "tags": ["开发"]
        }
        """
        var item = try JSONDecoder().decode(SessionRecord.self, from: Data(input.utf8))
        item.notes = "检查登录"
        item.isPinned = true
        return item
    }

    private func turn(_ role: String, _ text: String) -> TranscriptTurn {
        TranscriptTurn(role: role, text: text, timestamp: nil)
    }

    func testAdvancedSearchCombinesFieldsAndLiteralText() throws {
        let item = try record()
        let query = SessionQuery(#"provider:Codex project:"Nova Studio" tag:开发 is:favorite model:gpt is:pinned 修复上传"#)
        XCTAssertEqual(query.text, "修复上传")
        XCTAssertTrue(query.matches(item, bodyHit: false))
        XCTAssertEqual(SessionQuery(query.serialized), query)
        XCTAssertFalse(SessionQuery("is:archived").matches(item, bodyHit: true))
        XCTAssertFalse(SessionQuery("provider:claude 修复").matches(item, bodyHit: true))
        XCTAssertFalse(SessionQuery("tag:开").matches(item, bodyHit: false))
        XCTAssertTrue(SessionQuery("in:notes 登录").matches(item, bodyHit: false))
        XCTAssertFalse(SessionQuery("in:title 登录").matches(item, bodyHit: true))
        XCTAssertTrue(SessionQuery("in:body foo_%bar").matches(item, bodyHit: true))
        XCTAssertFalse(SessionQuery("in:body 上传").matches(item, bodyHit: false))
        XCTAssertFalse(SessionQuery("in:notes 搜索").needsBody)
        XCTAssertFalse(SessionQuery("is:favorite").needsBody)
    }

    func testPlainSymbolsInvalidConditionsAndQuotesSurvive() {
        let value = "https://host/foo_%bar   a:b provider:unknown from:2026-02-30"
        XCTAssertEqual(SessionQuery(value).text, value)
        var query = SessionQuery("foo   bar")
        query.tag = "a \"b\""
        query.project = "/tmp/a b"
        XCTAssertEqual(SessionQuery(query.serialized), query)
    }

    func testDateBoundsIncludeWholeLastDay() throws {
        let query = SessionQuery("from:2026-04-05 to:2026-04-05")
        let day = try XCTUnwrap(query.from)
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day))
        var item = try record()
        XCTAssertFalse(query.matches(item, bodyHit: false))
        item.createdAt = day
        XCTAssertTrue(query.matches(item, bodyHit: false))
        item.lastActivityAt = tomorrow.addingTimeInterval(-1)
        XCTAssertTrue(query.matches(item, bodyHit: false))
        item.lastActivityAt = tomorrow
        XCTAssertFalse(query.matches(item, bodyHit: false))
        item.lastActivityAt = day.addingTimeInterval(-1)
        XCTAssertFalse(query.matches(item, bodyHit: false))
    }

    func testReadingMarkSurvivesReloadAndTranscriptChanges() throws {
        let rows = [turn("user", "一"), turn("assistant", "私密正文"), turn("user", "三")]
        let mark = ReadingMark(index: 1, turn: rows[1])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = OverlayStore(url: file)
        XCTAssertTrue(store.update("codex:a") {
            $0.readingMark = mark
            $0.tags = ["收藏"]
        })
        let loaded = OverlayStore(url: file).overlay(for: "codex:a")
        XCTAssertEqual(loaded.readingMark, mark)
        XCTAssertEqual(loaded.tags, ["收藏"])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("私密正文"))
        XCTAssertEqual(mark.resolve(in: rows), 1)
        XCTAssertEqual(mark.resolve(in: [turn("user", "新消息")] + rows), 2)
        XCTAssertNil(mark.resolve(in: [rows[0], rows[2]]))
        XCTAssertNil(mark.resolve(in: []))
    }

    func testLocateMatchesAcrossTurnsAndFullTranscript() throws {
        let rows = [turn("user", "片段 foo"), turn("assistant", "bar"), turn("user", "片段")]
        XCTAssertEqual(ConversationReading.hits(in: rows, query: "片段"), [0, 2])
        XCTAssertEqual(ConversationReading.hits(in: rows, query: "Foo bar"), [0, 1])
        XCTAssertTrue(ConversationReading.hits(in: rows, query: "").isEmpty)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let input = """
        {"type":"user","content":"开头"}
        {"type":"tool","content":"\(String(repeating: "a", count: 1_100_000))"}
        {"type":"assistant","content":"结尾"}
        """
        try input.write(to: file, atomically: true, encoding: .utf8)
        var item = try record()
        item.provider = .claude
        item.transcriptURL = file
        XCTAssertEqual(ConversationReading.turns(item, complete: false).map(\.text), ["开头"])
        XCTAssertEqual(ConversationReading.turns(item, complete: true).map(\.text), ["开头", "结尾"])
    }

    func testOutlineSummarizesAroundMatchesInLongMessages() {
        let text = String(repeating: "普通说明", count: 900) + "SwiftUI 核心指标"
        let summary = ConversationReading.summary(text, keyword: "swiftui")
        XCTAssertTrue(summary.hasPrefix("…"))
        XCTAssertTrue(summary.contains("SwiftUI"))
        XCTAssertFalse(ConversationReading.summary(text, keyword: "").contains("SwiftUI"))
        XCTAssertEqual(ConversationReading.summary("简短提问", keyword: "简短"), "简短提问")
    }

    func testHandoffContainsOnlyRequestedVisibleContext() throws {
        let item = try record()
        let rows = [
            turn("user", "上轮"), turn("assistant", "上轮答案"),
            turn("user", "本轮"), turn("tool", "私密输出"), turn("assistant", "第一段"),
            turn("assistant", "第二段"), turn("system", "内部内容")
        ]
        let context = ContextHandoff(session: item, turns: rows, target: .claude, rounds: 1, includeProject: false)
        XCTAssertTrue(context.truncated)
        XCTAssertEqual(context.count, 3)
        XCTAssertTrue(context.text.contains("Codex → Claude"))
        XCTAssertTrue(context.text.contains("本轮"))
        XCTAssertTrue(context.text.contains("第一段"))
        XCTAssertTrue(context.text.contains("第二段"))
        for excluded in ["上轮", "私密输出", "内部内容", "检查登录", "Nova Studio", "work/items", "codex:test"] {
            XCTAssertFalse(context.text.contains(excluded))
        }
        let short = ContextHandoff(
            session: item, turns: rows, target: .opencode, rounds: 5, includeProject: true, limit: 2
        )
        XCTAssertTrue(short.truncated)
        XCTAssertTrue(short.text.contains("二段"))
        XCTAssertFalse(short.text.contains("第一段"))
        XCTAssertTrue(short.text.contains("work/items"))
        XCTAssertFalse(short.text.contains("/tmp/"))
    }

    func testHandoffStartsNewToolWithQuotedProjectOnly() {
        XCTAssertEqual(ContextHandoff.command(target: .codex, directory: nil), "codex")
        XCTAssertEqual(ContextHandoff.command(target: .antigravity, directory: "/a b"), "cd '/a b' && agy")
        XCTAssertNil(ContextHandoff.command(target: .opencode, directory: "relative"))
        XCTAssertNil(ContextHandoff.command(target: .claude, directory: "/a\nb"))
        XCTAssertEqual(
            ContextHandoff.command(target: .grok, directory: "/tmp/a'b"),
            "cd '/tmp/a'\\''b' && grok"
        )
    }
}
