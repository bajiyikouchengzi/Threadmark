import CryptoKit
import Foundation

/// 仅保存序号和不可逆的短指纹，避免在本地整理文件中另存一份正文。
struct ReadingMark: Codable, Hashable, Sendable {
    let index: Int
    private let fingerprint: Data

    init(index: Int, turn: TranscriptTurn) {
        self.index = index
        let header = turn.role + "\n" + (turn.timestamp ?? "") + "\n"
        var bytes = Data(header.utf8)
        bytes.append(contentsOf: turn.text.utf8.prefix(512))
        fingerprint = Data(SHA256.hash(data: bytes).prefix(16))
    }

    func resolve(in turns: [TranscriptTurn]) -> Int? {
        // 正常追加时直接命中；日志前段被删改时，再按指纹寻找原消息。
        if turns.indices.contains(index), Self(index: index, turn: turns[index]) == self { return index }
        return turns.indices.first { Self(index: index, turn: turns[$0]) == self }
    }
}

enum ConversationReading {
    static func turns(_ session: SessionRecord, complete: Bool) -> [TranscriptTurn] {
        let rows = complete
            ? TranscriptStream.allTurns(session)
            : TranscriptText.turns(for: session, maxBytes: 1_024 * 1_024)
        return rows.filter {
            ($0.role == "user" || $0.role == "assistant")
                && !$0.text.isEmpty && !$0.text.hasPrefix("Base directory for this skill")
        }
    }

    static func summary(_ text: String, keyword: String) -> String {
        // 长消息的匹配词可能远在开头之后，大纲直接展示命中附近的文字。
        guard !keyword.isEmpty,
              let match = text.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return TranscriptText.summarize(String(text.prefix(200)))
        }
        let start = text.index(match.lowerBound, offsetBy: -12, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = start == text.startIndex ? "" : "…"
        return prefix + TranscriptText.summarize(String(text[start...].prefix(200)))
    }

    static func hits(in turns: [TranscriptTurn], pattern: SearchPattern, role: String?) -> [Int] {
        guard pattern.valid, !pattern.text.isEmpty else { return [] }
        if !pattern.regex && !pattern.sensitive && role == nil {
            return hits(in: turns, query: pattern.text)
        }
        var result: [Int] = []
        for (index, turn) in turns.enumerated() {
            if Task.isCancelled { break }
            if let role, role != turn.role { continue }
            if pattern.first(in: turn.text) != nil { result.append(index) }
        }
        return result
    }

    static func hits(in turns: [TranscriptTurn], query: String) -> [Int] {
        guard !query.isEmpty else { return [] }
        let exact = turns.indices.filter { turns[$0].text.localizedCaseInsensitiveContains(query) }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard exact.isEmpty, terms.count > 1 else { return exact }
        // FTS 的多个词可能分布在不同轮次；没有连续命中时仍然可以逐条定位。
        return turns.indices.filter { index in
            terms.contains { turns[index].text.localizedCaseInsensitiveContains($0) }
        }
    }
}
