import Foundation

/// 一次查询只编译一次表达式。正文筛选、消息跳转与高亮使用相同的大小写规则。
struct SearchPattern: Sendable, Equatable {
    let text: String
    let sensitive: Bool
    let regex: Bool
    private let expression: NSRegularExpression?

    init(_ text: String, sensitive: Bool = false, regex: Bool = false) {
        self.text = text
        self.sensitive = sensitive
        self.regex = regex
        expression = regex && !text.isEmpty && text.utf8.count <= 1024
            ? try? NSRegularExpression(pattern: text, options: sensitive ? [] : [.caseInsensitive])
            : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.sensitive == rhs.sensitive && lhs.regex == rhs.regex
    }

    var valid: Bool { !regex || text.isEmpty || expression != nil }

    func first(in value: String) -> Range<String.Index>? {
        if !regex {
            return value.range(of: text, options: sensitive ? [] : [.caseInsensitive, .diacriticInsensitive])
        }
        return ranges(in: value, limit: 1).first
    }

    func ranges(in value: String, limit: Int = 500) -> [Range<String.Index>] {
        guard !text.isEmpty, valid else { return [] }
        var result: [Range<String.Index>] = []
        if let expression {
            // ICU 回溯时定期中断；不让单条异常长消息或已取消的搜索占住后台线程。
            let deadline = ContinuousClock.now + .milliseconds(40)
            expression.enumerateMatches(
                in: value, options: [.reportProgress], range: NSRange(value.startIndex..., in: value)
            ) { match, _, stop in
                if Task.isCancelled || ContinuousClock.now > deadline {
                    stop.pointee = true
                    return
                }
                if let match, match.range.length > 0, let range = Range(match.range, in: value) {
                    result.append(range)
                    if result.count >= limit { stop.pointee = true }
                }
            }
        } else {
            var start = value.startIndex
            let options: String.CompareOptions = sensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
            while start < value.endIndex, result.count < limit,
                  let range = value.range(of: text, options: options, range: start..<value.endIndex),
                  range.upperBound > start {
                result.append(range)
                start = range.upperBound
            }
        }
        return result
    }
}

struct SearchFilters: Codable, Equatable {
    var section = SessionFilter.all.rawValue
    var provider = ProviderFilter.all.rawValue
    var project: String?
    var tag: String?
}

struct SearchEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    let query: String
    let fullText: Bool
    var filters: SearchFilters?
}

@MainActor
final class SearchLibrary: ObservableObject {
    @Published private(set) var saved: [SearchEntry]
    @Published private(set) var recent: [SearchEntry]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load(_ key: String) -> [SearchEntry] {
            guard let data = defaults.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([SearchEntry].self, from: data)) ?? []
        }
        saved = load("search.saved")
        recent = load("search.recent")
    }

    func record(
        _ input: String,
        fullText: Bool,
        name: String? = nil,
        filters: SearchFilters? = nil
    ) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty || (name != nil && filters != nil && filters != SearchFilters()),
              SessionQuery(query).pattern.valid else { return }
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let item = SearchEntry(
            name: title.isEmpty ? query : title,
            query: query, fullText: fullText, filters: filters
        )
        if name != nil {
            saved.removeAll { $0.query == query && $0.fullText == fullText && $0.filters == filters }
            saved.insert(item, at: 0)
            defaults.set(try? JSONEncoder().encode(saved), forKey: "search.saved")
        } else if defaults.object(forKey: "search.history") as? Bool != false {
            recent.removeAll { $0.query == query && $0.fullText == fullText }
            recent = [item] + recent.prefix(19)
            defaults.set(try? JSONEncoder().encode(recent), forKey: "search.recent")
        }
    }

    func remove(_ entry: SearchEntry) {
        saved.removeAll { $0.id == entry.id }
        defaults.set(try? JSONEncoder().encode(saved), forKey: "search.saved")
    }

    func clearRecent() {
        recent = []
        defaults.removeObject(forKey: "search.recent")
    }
}
