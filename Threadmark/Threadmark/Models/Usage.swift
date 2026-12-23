import Foundation

struct UsageSample: Codable, Equatable, Sendable {
    var date: Date?
    var model: String
    var tokens: TokenCounts
    var reportedUSD: Double?
    // 仅有整段汇总时不能将其当作一次超长请求。
    var isAggregate: Bool?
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
    var requests = 0
    var aggregates = 0
    var tieredRequests = 0
    var tierAdjustment: Double = 0
    var sessions = Set<String>()

    var requestLabel: String {
        if aggregates == 0 { return requests.formatted() }
        return requests == 0 ? "—" : "≥ " + requests.formatted()
    }

    var cost: Double { recorded + estimated }

    mutating func add(_ point: UsagePoint, rate: ModelRate?) {
        let sample = point.sample
        tokens += sample.tokens
        sessions.insert(point.sessionID)
        // 请求数不依赖价格命中；整段汇总保留用量，不虚构请求。
        if sample.isAggregate == true {
            aggregates += 1
        } else {
            requests += 1
        }
        if let amount = sample.reportedUSD {
            recorded += amount
        } else if let rate {
            let base = rate.flatCost(sample.tokens)
            if sample.isAggregate != true, let tier = rate.tier(for: sample.tokens) {
                let actual = tier.rate.flatCost(sample.tokens)
                estimated += actual
                tierAdjustment += actual - base
                tieredRequests += 1
            } else {
                estimated += base
            }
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
