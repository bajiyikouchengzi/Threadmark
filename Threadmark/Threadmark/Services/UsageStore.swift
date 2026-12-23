import Combine
import Foundation

struct UsageSnapshot: Sendable {
    let id = UUID()
    let today: Date
    let billing: BillingSettings
    let points: [UsagePoint]
    let prices: UsagePrices
    let projects: [String]
    let grid: ActivityGrid
    let weekTokens: Int
    let daily: [Date: UsageTotals]
    private var ranges: [String: Range<Int>] = [:]

    init(
        records: [SessionRecord],
        samples: [String: [UsageSample]],
        overrides: [String: ModelRate],
        mappings: [String: String],
        catalog: PriceCatalog,
        billing: BillingSettings,
        previous: UsageSnapshot? = nil,
        changed: Set<String> = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        today = calendar.startOfDay(for: now)
        self.billing = billing
        var rows: [UsagePoint] = []
        rows.reserveCapacity(previous?.points.count ?? 0)
        var paths = Set<String>()
        for record in records {
            if Task.isCancelled { break }
            let start = rows.count
            let project = record.projectID ?? "未关联项目"
            func point(_ sample: UsageSample) -> UsagePoint {
                UsagePoint(sessionID: record.id, provider: record.provider, project: project, sample: sample)
            }
            if let previous, !changed.contains(record.id), let range = previous.ranges[record.id] {
                // 只复用样本，项目路径和来源以本轮扫描为准，避免同时常驻两套历史用量。
                for old in previous.points[range] {
                    rows.append(point(old.sample))
                }
            } else if let items = samples[record.id] {
                rows.append(contentsOf: items.lazy.map(point))
            }
            if rows.count > start {
                ranges[record.id] = start..<rows.count
                paths.insert(project)
            }
        }
        projects = paths.sorted()
        points = rows
        prices = UsagePrices(
            points: rows, overrides: overrides, mappings: mappings, catalog: catalog, billing: billing
        )
        var daily: [Date: UsageTotals] = [:]
        var interval: DateInterval?
        for point in rows {
            if Task.isCancelled { break }
            guard let date = point.sample.date else { continue }
            // 同个会话的样本通常连续落在同一天，区间右端点属于次日。
            let day: Date
            if let current = interval, date >= current.start, date < current.end {
                day = current.start
            } else {
                interval = calendar.dateInterval(of: .day, for: date)
                day = interval?.start ?? calendar.startOfDay(for: date)
            }
            daily[day, default: UsageTotals()].add(point, rate: prices.rates[point.sample.model])
        }
        self.daily = daily
        grid = ActivityGrid(today: today, daily: daily, calendar: calendar)
        weekTokens = grid.days.suffix(7).reduce(0) { $0 + (daily[$1]?.tokens.total ?? 0) }
    }

    // 会话内按模型统计时只截取对应片段，无需再次遍历整个库。
    func report(for sessionID: String) -> UsageReport? {
        guard let range = ranges[sessionID] else { return nil }
        return UsageReport(
            points: Array(points[range]),
            filter: UsageFilter(period: .all, dimension: .model),
            prices: prices
        )
    }
}

@MainActor
final class UsageStore: ObservableObject {
    private static let priceKey = "usage.priceOverrides.v1"
    private static let mappingKey = "usage.priceMappings.v1"
    private static let billingKey = "usage.billing.v1"

    let library = PriceLibrary()
    private(set) var overrides: [String: ModelRate]
    private(set) var mappings: [String: String]
    private(set) var billing: BillingSettings
    @Published private(set) var snapshot: UsageSnapshot?
    private let index: IndexStore
    private var records: [SessionRecord] = []
    private var pending = Set<String>()
    private var refreshTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()

    init(index: IndexStore) {
        self.index = index
        func load<T: Decodable>(_ key: String) -> T? {
            guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        overrides = load(Self.priceKey) ?? [:]
        mappings = load(Self.mappingKey) ?? [:]
        billing = load(Self.billingKey) ?? BillingSettings()
        library.$catalog.dropFirst()
            .sink { [weak self] catalog in self?.recalculate(catalog: catalog) }
            .store(in: &subscriptions)
        let center = NotificationCenter.default
        center.publisher(for: .NSCalendarDayChanged)
            .merge(with: center.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.recalculate() }
            .store(in: &subscriptions)
    }

    func savePrices(_ values: [String: ModelRate], _ links: [String: String]) {
        guard let prices = try? JSONEncoder().encode(values),
              let targets = try? JSONEncoder().encode(links) else { return }
        UserDefaults.standard.set(prices, forKey: Self.priceKey)
        UserDefaults.standard.set(targets, forKey: Self.mappingKey)
        overrides = values
        mappings = links
        recalculate()
    }

    func saveBilling(_ settings: BillingSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.billingKey)
        billing = settings
        recalculate()
    }

    func reload(_ records: [SessionRecord], changed: Set<String> = []) {
        self.records = records
        pending.formUnion(changed)
        recalculate()
    }

    private func recalculate(catalog: PriceCatalog? = nil) {
        refreshTask?.cancel()
        let book = catalog ?? library.catalog
        // 更新期间若收到下一轮扫描，保留尚未提交的变更 ID，避免丢失中间批次。
        let worker = Task.detached(priority: .utility) {
            [records, snapshot, pending, index, overrides, mappings, billing] in
            let incoming = index.usageSamples(ids: snapshot == nil ? nil : pending)
            return UsageSnapshot(
                records: records, samples: incoming, overrides: overrides,
                mappings: mappings, catalog: book, billing: billing,
                previous: snapshot, changed: pending
            )
        }
        refreshTask = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            pending.removeAll()
            snapshot = result
        }
    }
}
