import Foundation

struct BillingSettings: Codable, Equatable, Sendable {
    enum Currency: String, Codable, CaseIterable {
        case usd = "USD"
        case cny = "CNY"
    }

    var currency: Currency = .usd
    var yuanPerDollar: Double?
    var multipliers: [String: Double] = [:]

    static func channel(_ model: String) -> String? {
        guard let slash = model.firstIndex(of: "/"), slash != model.startIndex else { return nil }
        return String(model[..<slash]).lowercased()
    }

    // 倍率只作用于估算，取原始 ID 最外层渠道，不叠加上游命名空间。
    func adjusted(_ rate: ModelRate?, model: String) -> ModelRate? {
        guard let rate, let channel = Self.channel(model),
              let factor = multipliers[channel] else { return rate }
        return ModelRate(
            input: rate.input * factor,
            read: rate.read * factor,
            write: rate.write * factor,
            output: rate.output * factor
        )
    }

    var conversion: Double {
        currency == .cny ? yuanPerDollar ?? 1 : 1
    }

    func money(_ dollars: Double) -> String {
        displayAmount(dollars * conversion)
    }

    func displayAmount(_ value: Double) -> String {
        let symbol = currency == .usd ? "$" : "¥"
        return symbol + String(format: value != 0 && value < 0.01 ? "%.5f" : "%.2f", value)
    }

    func cost(_ totals: UsageTotals) -> String {
        totals.pricedSamples == 0 ? "未计价" : money(totals.cost)
    }

    static func parseRate(_ text: String, allowZero: Bool = false) -> Double? {
        guard let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              number.isFinite, (0...1_000_000).contains(number),
              allowZero || number > 0 else { return nil }
        return number
    }
}

/// 同一原始型号只查价一次，统计分组、会话详情和每日汇总使用同一份解析结果。
struct UsagePrices: Sendable {
    var names: [String: String] = [:]
    var rates: [String: ModelRate] = [:]

    init(
        points: [UsagePoint],
        overrides: [String: ModelRate],
        mappings: [String: String],
        catalog: PriceCatalog,
        billing: BillingSettings
    ) {
        for raw in Set(points.lazy.map(\.sample.model)) {
            let name = catalog.billingName(raw, overrides: overrides, mappings: mappings)
            names[raw] = name
            let rate = overrides[name] ?? catalog.rate(for: name, mappings: mappings)
            rates[raw] = billing.adjusted(rate, model: raw)
        }
    }
}
