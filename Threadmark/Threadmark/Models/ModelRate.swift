import Foundation

/// 输入、缓存读取、缓存写入和输出均为互斥计数，推理已包含在输出中。
struct TokenCounts: Codable, Equatable, Sendable {
    var input = 0
    var read = 0
    var write = 0
    var output = 0

    // 触发长上下文档位的输入包含缓存，输出和推理不参与阈值判断。
    var context: Int { input + read + write }
    var total: Int { context + output }
    var hitRate: Double? {
        context > 0 ? Double(read) / Double(context) : nil
    }

    var hitRateLabel: String {
        hitRate.map { String(format: "%.2f%%", $0 * 100) } ?? "—"
    }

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
    struct Tier: Codable, Equatable, Sendable {
        let above: Int
        let rate: ModelRate
    }

    var input: Double
    var read: Double
    var write: Double
    var output: Double

    // 兼容旧版单一费率。各档按阈值递增，命中时整次请求使用同一档。
    var tiers: [Tier]?

    func tier(for tokens: TokenCounts) -> Tier? {
        tiers?.last { tokens.context > $0.above }
    }

    func scaled(by factor: Double) -> ModelRate {
        ModelRate(
            input: input * factor, read: read * factor,
            write: write * factor, output: output * factor,
            tiers: tiers?.map { Tier(above: $0.above, rate: $0.rate.scaled(by: factor)) }
        )
    }

    func estimate(_ tokens: TokenCounts) -> Double {
        (tier(for: tokens)?.rate ?? self).flatCost(tokens)
    }

    func flatCost(_ tokens: TokenCounts) -> Double {
        let base = Double(tokens.input) * input + Double(tokens.output) * output
        let cache = Double(tokens.read) * read + Double(tokens.write) * write
        return (base + cache) / 1_000_000
    }
}
