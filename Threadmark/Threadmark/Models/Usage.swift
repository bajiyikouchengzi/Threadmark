import Foundation

/// 输入、缓存读取、缓存写入和输出均为互斥计数，推理已包含在输出中。
struct TokenCounts: Codable, Equatable, Sendable {
    var input = 0
    var read = 0
    var write = 0
    var output = 0

    var total: Int { input + read + write + output }

    static func += (lhs: inout Self, rhs: Self) {
        lhs.input += rhs.input
        lhs.read += rhs.read
        lhs.write += rhs.write
        lhs.output += rhs.output
    }

    func delta(from previous: Self) -> Self {
        guard total >= previous.total else { return self }
        return Self(
            input: max(0, input - previous.input),
            read: max(0, read - previous.read),
            write: max(0, write - previous.write),
            output: max(0, output - previous.output)
        )
    }
}

struct UsageSample: Codable, Equatable, Sendable {
    var date: Date?
    var model: String
    var tokens: TokenCounts
    var reportedUSD: Double?
}

/// 某些客户端把推理档位写在模型 ID 末尾。保留渠道、版本和产品变体（如 max、build、free）。
struct ModelIdentity {
    let base: String
    let effort: String?

    init(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = #"-(?:tiered-)?(minimal|low|medium|high|xhigh)$"#
        let family = #"^(?:(?:gemini|claude|gpt|glm|grok|deepseek|kimi)-.+|qwen.+|o[134](?:-.+)?)$"#
        guard let bare = name.split(separator: "/").last,
              let range = bare.range(of: suffix, options: [.regularExpression, .caseInsensitive]),
              bare[..<range.lowerBound].range(of: family, options: [.regularExpression, .caseInsensitive]) != nil else {
            base = name
            effort = nil
            return
        }
        base = String(name[..<range.lowerBound])
        effort = String(name[range].dropFirst()).lowercased()
    }
}

struct ModelRate: Codable, Equatable, Sendable {
    var input: Double
    var read: Double
    var write: Double
    var output: Double

    func estimate(_ tokens: TokenCounts) -> Double {
        let base = Double(tokens.input) * input + Double(tokens.output) * output
        let cache = Double(tokens.read) * read + Double(tokens.write) * write
        return (base + cache) / 1_000_000
    }
}

struct UsagePoint: Sendable {
    let sessionID: String
    let provider: SessionProvider
    let project: String
    let sample: UsageSample
}

struct UsageTotals {
    var tokens = TokenCounts()
    var recorded: Double = 0
    var estimated: Double = 0
    var unpriced = 0
    var pricedSamples = 0
    var sessions = Set<String>()

    var cost: Double { recorded + estimated }

    mutating func add(_ point: UsagePoint, rate: ModelRate?) {
        let sample = point.sample
        tokens += sample.tokens
        sessions.insert(point.sessionID)
        if let amount = sample.reportedUSD {
            recorded += amount
        } else if let rate {
            estimated += rate.estimate(sample.tokens)
        } else {
            unpriced += sample.tokens.total
            return
        }
        pricedSamples += 1
    }
}

enum UsagePeriod: String, CaseIterable {
    case today = "今天"
    case week = "近 7 天"
    case month = "近 30 天"
    case quarter = "近 90 天"
    case all = "全部时间"
    case custom = "自定义"
}

enum UsageDimension: String, CaseIterable {
    case provider = "平台"
    case model = "模型"
    case project = "项目"
    case day = "时间"
}

struct UsageFilter: Equatable {
    var provider: SessionProvider?
    var model: String?
    var project: String?
    var period: UsagePeriod = .month
    var start = Date().addingTimeInterval(-29 * 86_400)
    var end = Date()
    var dimension: UsageDimension = .provider

    func range(now: Date, calendar: Calendar) -> Range<Date>? {
        if period == .all { return nil }
        let today = calendar.startOfDay(for: now)
        let last = period == .custom ? calendar.startOfDay(for: end) : today
        let days: Int
        switch period {
        case .today: days = 1
        case .week: days = 7
        case .month: days = 30
        case .quarter: days = 90
        default: days = 1
        }
        let first = period == .custom ? calendar.startOfDay(for: start)
            : calendar.date(byAdding: .day, value: 1 - days, to: today)!
        return first..<max(first, calendar.date(byAdding: .day, value: 1, to: last)!)
    }
}

struct UsageReport {
    private(set) var models: [String] = []
    var total = UsageTotals()
    var timeline: [Date: UsageTotals] = [:]
    var groups: [String: UsageTotals] = [:]
    var granularity: Calendar.Component = .day
    var range: Range<Date>?

    init(
        points: [UsagePoint],
        filter: UsageFilter,
        overrides: [String: ModelRate],
        mappings: [String: String] = [:],
        catalog: PriceCatalog = .bundled,
        billing: BillingSettings = BillingSettings(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let prices = UsagePrices(
            points: points, overrides: overrides, mappings: mappings, catalog: catalog, billing: billing
        )
        self.init(points: points, filter: filter, prices: prices, now: now, calendar: calendar)
    }

    init(
        points: [UsagePoint],
        filter: UsageFilter,
        prices: UsagePrices,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        range = filter.range(now: now, calendar: calendar)
        let first = range?.lowerBound ?? points.compactMap(\.sample.date).min() ?? now
        let last = range?.upperBound ?? points.compactMap(\.sample.date).max() ?? now
        // 从热力图进入的单日视图也按小时拆分，避免只显示一根柱。
        if filter.period == .today || (filter.period == .custom && calendar.isDate(filter.start, inSameDayAs: filter.end)) {
            granularity = .hour
        }
        if last.timeIntervalSince(first) > 92 * 86_400 { granularity = .month }
        let dateFormat = DateFormatter()
        dateFormat.calendar = calendar
        dateFormat.timeZone = calendar.timeZone
        dateFormat.dateFormat = granularity == .month ? "yyyy-MM" : granularity == .hour ? "HH:00" : "yyyy-MM-dd"
        models = Set(prices.names.values).sorted()
        for point in points {
            if Task.isCancelled { return }
            let name = prices.names[point.sample.model] ?? point.sample.model
            if let provider = filter.provider, provider != point.provider { continue }
            if let model = filter.model, model != name { continue }
            if let project = filter.project, project != point.project { continue }
            if let range, point.sample.date.map(range.contains) != true { continue }
            let rate = prices.rates[point.sample.model]
            total.add(point, rate: rate)
            let bucket = point.sample.date.flatMap { calendar.dateInterval(of: granularity, for: $0)?.start }
            if let bucket { timeline[bucket, default: UsageTotals()].add(point, rate: rate) }
            let group: String
            switch filter.dimension {
            case .provider: group = point.provider.label
            case .model: group = name
            case .project: group = point.project
            case .day: group = bucket.map(dateFormat.string(from:)) ?? "未知时间"
            }
            groups[group, default: UsageTotals()].add(point, rate: rate)
        }
    }
}
