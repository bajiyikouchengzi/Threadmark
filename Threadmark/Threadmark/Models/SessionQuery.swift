import Foundation

/// 搜索框与全局面板共用语法。只消费已识别的条件，普通代码和路径仍按原文搜索。
struct SessionQuery: Equatable, Sendable {
    enum Scope: String, CaseIterable, Sendable {
        case all, title, body, notes, user, assistant

        var role: String? { self == .user || self == .assistant ? rawValue : nil }
        var bodyOnly: Bool { self == .body || role != nil }

        var label: String {
            switch self {
            case .all: return "全部字段"
            case .title: return "会话标题"
            case .body: return "对话正文"
            case .notes: return "备注"
            case .user: return "我的消息"
            case .assistant: return "助手回复"
            }
        }
    }

    enum Flag: String, CaseIterable, Sendable {
        case pinned, favorite, archived, active, noted

        var label: String {
            switch self {
            case .pinned: return "置顶"
            case .favorite: return "收藏"
            case .archived: return "已归档"
            case .active: return "未归档"
            case .noted: return "有备注"
            }
        }

        func matches(_ record: SessionRecord) -> Bool {
            switch self {
            case .pinned: return record.isPinned
            case .favorite: return record.isFavorite
            case .archived: return record.isArchived
            case .active: return !record.isArchived
            case .noted: return record.notes?.isEmpty == false
            }
        }
    }

    var text = ""
    var sensitive = false
    var regex = false
    var pattern: SearchPattern { SearchPattern(text, sensitive: sensitive, regex: regex) }
    var provider: SessionProvider?
    var project = ""
    var model = ""
    var tag = ""
    var flags = Set<Flag>()
    var scope: Scope = .all
    var from: Date?
    var to: Date?

    private static let expression = try! NSRegularExpression(
        pattern: #"(?<!\S)(provider|project|model|tag|is|in|from|to|case|regex):("(?:\\.|[^"\\])*"|[^\s"]+)(?!\S)"#,
        options: .caseInsensitive
    )

    private static func dateFormatter() -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        return format
    }

    init(_ input: String = "") {
        // 分隔符之后全部视作正文，允许表达式本身包含类似 model: 的片段。
        let split = input.hasPrefix("regex:yes ") || input.contains(" regex:yes ") ? input.range(of: " -- ") : nil
        let source = (split.map { String(input[..<$0.lowerBound]) } ?? input) as NSString
        let range = NSRange(location: 0, length: source.length)
        var end = 0
        var parts: [String] = []
        for match in Self.expression.matches(in: source as String, range: range) {
            let key = source.substring(with: match.range(at: 1)).lowercased()
            let token = source.substring(with: match.range(at: 2))
            let value = token.hasPrefix("\"")
                ? try? JSONDecoder().decode(String.self, from: Data(token.utf8))
                : token
            guard let value, !value.isEmpty, accept(key, value) else { continue }
            parts.append(source.substring(with: NSRange(location: end, length: match.range.location - end)))
            end = NSMaxRange(match.range)
        }
        parts.append(source.substring(from: end))
        if let split { parts.append(String(input[split.upperBound...])) }
        text = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private mutating func accept(_ key: String, _ value: String) -> Bool {
        switch key {
        case "provider":
            guard let item = SessionProvider(rawValue: value.lowercased()) else { return false }
            provider = item
        case "case" where value == "yes": sensitive = true
        case "regex" where value == "yes": regex = true
        case "project": project = value
        case "tag": tag = value
        case "model": model = value
        case "in":
            guard let item = Scope(rawValue: value.lowercased()) else { return false }
            scope = item
        case "is":
            guard let flag = Flag(rawValue: value.lowercased()) else { return false }
            flags.insert(flag)
        case "from", "to":
            let format = Self.dateFormatter()
            guard let date = format.date(from: value), format.string(from: date) == value else { return false }
            if key == "from" {
                from = date
            } else {
                to = date
            }
        default: return false
        }
        return true
    }

    var serialized: String {
        var parts: [String] = []
        if let provider { parts.append("provider:" + provider.rawValue) }
        if scope != .all { parts.append("in:" + scope.rawValue) }
        for (key, value) in [("project", project), ("model", model), ("tag", tag)] {
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if name.contains(where: \.isWhitespace) || name.contains("\"") {
                if let data = try? JSONEncoder().encode(name) {
                    parts.append(key + ":" + String(decoding: data, as: UTF8.self))
                }
            } else {
                parts.append(key + ":" + name)
            }
        }
        if let from { parts.append("from:" + Self.dateFormatter().string(from: from)) }
        if let to { parts.append("to:" + Self.dateFormatter().string(from: to)) }
        for flag in Flag.allCases where flags.contains(flag) {
            parts.append("is:" + flag.rawValue)
        }
        if sensitive { parts.append("case:yes") }
        if regex { parts.append("regex:yes") }
        if !text.isEmpty {
            if regex { parts.append("--") }
            parts.append(text)
        }
        return parts.joined(separator: " ")
    }

    var needsBody: Bool { !text.isEmpty && (scope == .all || scope.bodyOnly) }

    func matches(_ record: SessionRecord, bodyHit: Bool, compiled: SearchPattern? = nil) -> Bool {
        if let provider, provider != record.provider { return false }
        if !project.isEmpty, record.cwd?.localizedCaseInsensitiveContains(project) != true,
           record.projectName?.localizedCaseInsensitiveContains(project) != true { return false }
        if !model.isEmpty, record.model?.localizedCaseInsensitiveContains(model) != true { return false }
        if !tag.isEmpty, !record.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            return false
        }
        if from != nil || to != nil {
            guard let date = record.lastActivityAt ?? record.createdAt else { return false }
            if let from, date < from { return false }
            if let to, Calendar.current.compare(date, to: to, toGranularity: .day) == .orderedDescending {
                return false
            }
        }
        guard flags.allSatisfy({ $0.matches(record) }) else { return false }
        guard !text.isEmpty else { return true }
        let matcher = compiled ?? pattern
        func contains(_ value: String?) -> Bool {
            guard let value else { return false }
            return matcher.first(in: value) != nil
        }
        switch scope {
        case .body, .user, .assistant: return bodyHit
        case .title: return contains(record.title)
        case .notes: return contains(record.notes)
        case .all:
            return bodyHit || contains(record.title) || contains(record.id) || contains(record.cwd)
                || contains(record.projectName) || contains(record.notes) || record.tags.contains(where: contains)
        }
    }
}
