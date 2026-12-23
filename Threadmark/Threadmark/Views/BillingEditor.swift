import SwiftUI

struct BillingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var currency: BillingSettings.Currency
    @State private var exchange: String
    @State private var factors: [String: String]
    private let channels: [String]
    let save: (BillingSettings) -> Void

    init(settings: BillingSettings, models: [String], save: @escaping (BillingSettings) -> Void) {
        self.save = save
        _currency = State(initialValue: settings.currency)
        _exchange = State(initialValue: settings.yuanPerDollar.map { String($0) } ?? "")
        _factors = State(initialValue: settings.multipliers.mapValues { String($0) })
        channels = Set(models.compactMap(BillingSettings.channel)).union(settings.multipliers.keys).sorted()
    }

    private var result: BillingSettings? {
        let rate = BillingSettings.parseRate(exchange)
        guard rate != nil || (currency == .usd && exchange.isEmpty) else { return nil }
        var values: [String: Double] = [:]
        for (key, text) in factors where !text.isEmpty {
            guard let factor = BillingSettings.parseRate(text, allowZero: true) else { return nil }
            if factor != 1 { values[key] = factor }
        }
        return BillingSettings(currency: currency, yuanPerDollar: rate, multipliers: values)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("计费设置").font(.title2.bold())
            HStack {
                Text("显示货币")
                Spacer()
                Picker("显示货币", selection: $currency) {
                    Text("美元 USD").tag(BillingSettings.Currency.usd)
                    Text("人民币 CNY").tag(BillingSettings.Currency.cny)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            HStack {
                Text("手动汇率")
                Spacer()
                Text("1 USD  =")
                TextField("输入汇率", text: $exchange)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 104)
                Text("CNY")
            }
            Text("仅换算显示金额。模型单价和日志金额仍以美元保存，不联网查询汇率。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            Text("渠道倍率").font(.headline)
            Text("按最外层前缀识别，如 cpa/openai/gpt-5.4 使用 cpa/ 的倍率。仅调整估算费用，含映射和自定义单价，不调整日志金额。留空按 1 倍计。")
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if channels.isEmpty {
                Text("用量记录中暂无带渠道前缀的模型。").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(channels, id: \.self) { channel in
                            HStack {
                                Text(channel + "/").lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("×").foregroundStyle(.secondary)
                                TextField("1", text: Binding(
                                    get: { factors[channel] ?? "" },
                                    set: { factors[channel] = $0 }
                                ))
                                .multilineTextAlignment(.trailing)
                                .frame(width: 104)
                            }
                        }
                    }
                    .padding(3)
                }
                .frame(height: min(190, CGFloat(channels.count) * 36))
            }
            if result == nil {
                Text("汇率须大于 0，倍率须不小于 0，均不得超过 1,000,000。")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            Divider()
            HStack {
                Button("重置倍率") { factors = [:] }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let result else { return }
                    save(result)
                    dismiss()
                }
                .disabled(result == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 486)
    }
}
