import Foundation

/// 每次只解析一个会话。不同平台对缓存及推理 Token 的口径不同。
struct UsageReader {
    typealias Object = [String: Any]
    private var model: String
    private let fallback: Date?
    private var lastTotal = TokenCounts()
    private var responses: [String: UsageSample] = [:]
    private var anonymous: [UsageSample] = []
    private var cumulative: [UsageSample] = []
    private var hasDetailedCodex = false
    private let iso = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(_ session: SessionRecord) {
        model = session.model ?? "未知模型"
        fallback = session.lastActivityAt ?? session.createdAt
    }

    var samples: [UsageSample] {
        // 同一 Codex 请求可能同时出现在逐次记录和累计快照里，优先逐次记录。
        let rows = anonymous + Array(responses.values) + (hasDetailedCodex ? [] : cumulative)
        return rows.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    private func date(_ value: Any?) -> Date? {
        if let text = value as? String {
            return fractional.date(from: text) ?? iso.date(from: text) ?? fallback
        }
        return SessionScanner.parseTimestamp(value) ?? fallback
    }

    private static func amount(_ object: Object) -> Double? {
        let value = (object["costUSD"] ?? object["cost_usd"] ?? object["cost"]) as? NSNumber
        if let usd = value?.doubleValue, usd.isFinite, usd >= 0 { return usd }
        if let ticks = object["costUsdTicks"] as? NSNumber, ticks.doubleValue >= 0 {
            return ticks.doubleValue / 10_000_000_000
        }
        return nil
    }

    private static func counts(_ usage: Object, inclusive: Bool) -> TokenCounts {
        func count(_ names: String...) -> Int {
            for name in names {
                if let value = usage[name] as? NSNumber { return max(0, min(1_000_000_000_000, value.intValue)) }
            }
            return 0
        }
        let input = count("input_tokens", "inputTokens", "prompt_tokens", "input")
        let read = count("cached_input_tokens", "cache_read_input_tokens", "cache_read_tokens", "cachedReadTokens")
        let write = count("cache_creation_input_tokens", "cache_write_input_tokens", "cacheCreationTokens")
        return TokenCounts(
            input: inclusive ? max(0, input - read - write) : input,
            read: read,
            write: write,
            output: count("output_tokens", "outputTokens", "completion_tokens", "output")
        )
    }

    private mutating func add(_ sample: UsageSample, key: String? = nil) {
        guard sample.tokens.total > 0 || (sample.reportedUSD ?? 0) > 0 else { return }
        if let key, !key.isEmpty {
            responses[key] = sample
        } else {
            anonymous.append(sample)
        }
    }

    mutating func consume(_ row: Object, provider: SessionProvider) {
        switch provider {
        case .claude:
            guard row["type"] as? String == "assistant", let message = row["message"] as? Object,
                  let usage = message["usage"] as? Object else { return }
            let sample = UsageSample(
                date: date(row["timestamp"]),
                model: message["model"] as? String ?? model,
                tokens: Self.counts(usage, inclusive: false),
                reportedUSD: Self.amount(row) ?? Self.amount(message) ?? Self.amount(usage)
            )
            // 多个文本块或工具块可能共享一次响应的用量，只保留最后一份。
            add(sample, key: message["id"] as? String ?? row["requestId"] as? String)
        case .codex:
            consumeCodex(row)
        case .antigravity:
            guard row["type"] as? String == "PLANNER_RESPONSE" else { return }
            model = row["model"] as? String ?? model
            add(UsageSample(
                date: date(row["created_at"]), model: model,
                tokens: Self.counts(row, inclusive: false), reportedUSD: Self.amount(row)
            ))
        case .opencode:
            guard row["role"] as? String == "assistant", let tokens = row["tokens"] as? Object else { return }
            let time = row["time"] as? Object
            let cache = tokens["cache"] as? Object ?? [:]
            var counts = Self.counts(tokens, inclusive: false)
            counts.read = max(0, cache["read"] as? Int ?? 0)
            counts.write = max(0, cache["write"] as? Int ?? 0)
            let reasoning = max(0, tokens["reasoning"] as? Int ?? 0)
            if (tokens["total"] as? Int) != counts.total { counts.output += reasoning }
            add(UsageSample(
                date: date(time?["completed"] ?? time?["created"]),
                model: row["modelID"] as? String ?? model, tokens: counts, reportedUSD: Self.amount(row)
            ))
        case .grok:
            guard let usage = row["usage"] as? Object else { return }
            add(UsageSample(
                date: date(row["timestamp"]), model: row["model_id"] as? String ?? model,
                tokens: Self.counts(usage, inclusive: true), reportedUSD: Self.amount(usage)
            ))
        }
    }

    private mutating func consumeCodex(_ row: Object) {
        guard let payload = row["payload"] as? Object else { return }
        let type = row["type"] as? String
        if type == "turn_context" {
            model = payload["model"] as? String ?? model
        } else if type == "token_usage_record", let usage = payload["usage"] as? Object {
            hasDetailedCodex = true
            add(UsageSample(
                date: date(row["timestamp"]), model: payload["model"] as? String ?? model,
                tokens: Self.counts(usage, inclusive: true), reportedUSD: Self.amount(payload)
            ), key: payload["response_id"] as? String)
        } else if payload["type"] as? String == "token_count",
                  let info = payload["info"] as? Object {
            let delta: TokenCounts
            if let snapshot = info["total_token_usage"] as? Object {
                let total = Self.counts(snapshot, inclusive: true)
                delta = total.delta(from: lastTotal)
                lastTotal = total
            } else if let last = info["last_token_usage"] as? Object {
                delta = Self.counts(last, inclusive: true)
            } else {
                return
            }
            if delta.total > 0 {
                cumulative.append(UsageSample(date: date(row["timestamp"]), model: model, tokens: delta))
            }
        }
    }

    mutating func loadGrok(_ url: URL) {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? Object else { return }
        let turns = root["turns"] as? [Object] ?? []
        let rows = turns.isEmpty ? [root["session"] as? Object ?? root] : turns
        var reader = self
        reader.anonymous = []
        for row in rows {
            let when = date(row["endedAt"] ?? root["updatedAt"])
            var models = row["modelUsage"] as? [String: Object] ?? [:]
            if models.isEmpty { models[row["primaryModelId"] as? String ?? model] = row }
            for (name, item) in models {
                reader.add(UsageSample(
                    date: when, model: name, tokens: Self.counts(item, inclusive: true),
                    reportedUSD: Self.amount(item) ?? (models.count == 1 ? Self.amount(row) : nil),
                    isAggregate: turns.isEmpty
                ))
            }
        }
        if !reader.anonymous.isEmpty { anonymous = reader.anonymous }
    }
}
