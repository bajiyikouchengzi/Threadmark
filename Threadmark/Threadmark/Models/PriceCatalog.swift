import Foundation

/// 所有单价统一为美元 / 百万 Token。快照仅包含公开模型名称和基础文本费率。
struct PriceCatalog: Codable, Sendable {
    enum Source: String, Codable, Sendable {
        case bundled
        case github
        case imported
    }

    let source: Source
    let updatedAt: Date
    let rates: [String: ModelRate]

    static let bundled: PriceCatalog = {
        guard let url = Bundle.main.url(forResource: "LiteLLM-prices", withExtension: "plist"),
              let catalog = try? load(url) else {
            return PriceCatalog(source: .bundled, updatedAt: .distantPast, rates: [:])
        }
        return catalog
    }()

    static let maxSize = 24 * 1024 * 1024

    enum CatalogError: LocalizedError {
        case invalid, tooLarge, incomplete, http(Int)

        var errorDescription: String? {
            switch self {
            case .invalid: return "没有可识别的 LiteLLM 文本单价，请检查 JSON 文件。"
            case .tooLarge: return "价格文件超过 24 MB，已停止更新。"
            case .incomplete: return "GitHub 返回的价格库不完整。"
            case .http(let status): return "价格库下载失败（HTTP \(status)）。"
            }
        }
    }

    static func parse(_ data: Data, source: Source, date: Date = Date()) throws -> PriceCatalog {
        guard data.count <= maxSize else { throw CatalogError.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CatalogError.invalid
        }
        var rates: [String: ModelRate] = [:]
        for (name, value) in object {
            guard !name.isEmpty, name.utf8.count <= 512, let fields = value as? [String: Any] else { continue }
            if let mode = fields["mode"] as? String, !["chat", "responses", "completion"].contains(mode) {
                continue
            }
            // 缺少单独的缓存费率时，按普通输入价估算；明确给出的 0 必须保留。
            func price(_ field: String, fallback: Double? = nil) -> Double? {
                guard let raw = fields[field] else { return fallback }
                guard let number = raw as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                let amount = number.doubleValue * 1_000_000
                return amount.isFinite && (0...1_000_000).contains(amount) ? amount : nil
            }
            guard let input = price("input_cost_per_token"),
                  let output = price("output_cost_per_token"),
                  let read = price("cache_read_input_token_cost", fallback: input),
                  let write = price("cache_creation_input_token_cost", fallback: input),
                  input + output + read + write > 0 else { continue }
            let key = name.lowercased()
            if rates[key] == nil || name == key {
                rates[key] = ModelRate(input: input, read: read, write: write, output: output)
            }
        }
        guard !rates.isEmpty else { throw CatalogError.invalid }
        if source == .github && rates.count < 100 { throw CatalogError.incomplete }
        return PriceCatalog(source: source, updatedAt: date, rates: rates)
    }

    func match(_ model: String) -> (name: String, rate: ModelRate)? {
        if let exact = lookup(model) { return exact }
        let identity = ModelIdentity(model)
        return identity.effort == nil ? nil : lookup(identity.base)
    }

    func rate(for model: String, mappings: [String: String]) -> ModelRate? {
        // 映射只指向价格库中的确切 ID。若目标被下架，不再悄悄套用其他渠道的价格。
        if let target = mappings[model] { return rates[target] }
        return match(model)?.rate
    }

    func billingName(
        _ model: String,
        overrides: [String: ModelRate],
        mappings: [String: String] = [:]
    ) -> String {
        let identity = ModelIdentity(model)
        // 已按完整 ID 定价的档位保持独立，避免升级后覆盖已有自定义价格。
        guard identity.effort != nil, overrides[model] == nil,
              mappings[model] == nil, lookup(model) == nil else { return model }
        return identity.base
    }

    /// 手动选价时优先显示自动命中项；多个搜索词需要全部出现。
    func candidates(for model: String, query: String) -> [String] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let bare = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let hint = terms.first.map(String.init) ?? bare
        let suggested = terms.isEmpty ? match(model)?.name : nil
        let keys = rates.keys.filter { key in terms.allSatisfy { key.contains($0) } }
        var groups = Array(repeating: [String](), count: 5)
        for key in keys.sorted() {
            if key == suggested { continue }
            if key == hint {
                groups[0].append(key)
            } else if key.hasSuffix("/" + hint) {
                groups[1].append(key)
            } else if key.hasPrefix(hint) {
                groups[2].append(key)
            } else if key.contains(hint) {
                groups[3].append(key)
            } else {
                groups[4].append(key)
            }
        }
        return (suggested.map { [$0] } ?? []) + groups.flatMap { $0 }
    }

    private func lookup(_ model: String) -> (name: String, rate: ModelRate)? {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = name.replacingOccurrences(of: #"-\d{4}-?\d{2}-?\d{2}$"#, with: "", options: .regularExpression)
        // 仅补全已知的官方命名空间，不从其他同名渠道中任意选价。
        let namespaces = [
            "claude": "anthropic", "gpt": "openai", "glm": "zai",
            "gemini": "gemini", "grok": "xai", "deepseek": "deepseek", "kimi": "moonshot"
        ]
        for version in name == base ? [name] : [name, base] {
            // 完整 ID 优先；逐层移除左侧代理前缀，先尝试保留上游渠道的专属报价。
            var key = version
            while true {
                if let rate = rates[key] { return (key, rate) }
                guard let separator = key.firstIndex(of: "/") else { break }
                key = String(key[key.index(after: separator)...])
            }
            guard let family = key.split(separator: "-").first else { continue }
            let namespace = family.hasPrefix("qwen") ? "dashscope" : namespaces[String(family)]
            guard let prefix = namespace else { continue }
            let alternate = "\(prefix)/\(key)"
            if let rate = rates[alternate] { return (alternate, rate) }
        }
        return nil
    }

    static func load(_ url: URL) throws -> PriceCatalog {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let book = try PropertyListDecoder().decode(Self.self, from: data)
        guard !book.rates.isEmpty, book.rates.values.allSatisfy({ rate in
            [rate.input, rate.read, rate.write, rate.output].allSatisfy { $0.isFinite && $0 >= 0 }
        }) else { throw CatalogError.invalid }
        return book
    }

    func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
