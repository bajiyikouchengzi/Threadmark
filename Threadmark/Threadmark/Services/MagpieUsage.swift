import Foundation
import TabularData

/// 只保留对账需要的统计值，不将 CSV 中的账号、主机或请求内容写入索引。
struct MagpieUsage: Sendable {
    enum ImportError: Error {
        case invalid, tooLarge, empty
    }

    struct Group: Sendable {
        var tokens = TokenCounts()
        var requests = 0
        var cost = 0.0

        mutating func add(_ usage: TokenCounts, usd: Double) {
            tokens += usage
            requests += 1
            cost += usd
        }
    }

    private(set) var total = Group()
    private(set) var groups: [String: Group] = [:]
    private(set) var cancelled = 0
    private(set) var failed = 0
    private(set) var retries = 0
    private(set) var unpriced = 0

    static func read(_ url: URL, range: Range<Date>?) throws -> MagpieUsage {
        let limit = 32 * 1024 * 1024
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true else { throw ImportError.invalid }
        guard let size = info.fileSize, size <= limit else { throw ImportError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit else {
            throw ImportError.tooLarge
        }
        return try parse(data, range: range)
    }

    static func parse(_ data: Data, range: Range<Date>?) throws -> MagpieUsage {
        let fields = [
            "time", "agent", "model", "kind", "status", "rejected", "handed_on",
            "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens", "cost_usd"
        ]
        let types = Dictionary(uniqueKeysWithValues: fields.map { ($0, CSVType.string) })
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data(data.dropFirst(3)) : data
        let table = try DataFrame(csvData: bytes, columns: fields, types: types)
        guard Set(fields).isSubset(of: Set(table.columns.map(\.name))) else { throw ImportError.invalid }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var report = MagpieUsage()
        for row in table.rows {
            func text(_ key: String) -> String { row[key] as? String ?? "" }
            func count(_ key: String) throws -> Int {
                guard let number = Int(text(key)), (0...1_000_000_000_000).contains(number) else {
                    throw ImportError.invalid
                }
                return number
            }
            guard text("agent").lowercased() == "codex" else { continue }
            guard let time = iso.date(from: text("time")) ?? fractional.date(from: text("time")),
                  let rejected = Bool(text("rejected").lowercased()),
                  let forwarded = Bool(text("handed_on").lowercased()) else { throw ImportError.invalid }
            if rejected || range?.contains(time) == false { continue }
            // 已转交的失败尝试与最终请求属于同一次调用，不能重复累计。
            if forwarded {
                report.retries += 1
                continue
            }
            let amount = text("cost_usd")
            guard let status = Int(text("status")), let cost = Double(amount.isEmpty ? "0" : amount),
                  cost.isFinite, (0...1_000_000).contains(cost) else { throw ImportError.invalid }
            let tokens = try TokenCounts(
                input: count("input_tokens"), read: count("cache_read_tokens"),
                write: count("cache_write_tokens"), output: count("output_tokens")
            )
            if amount.isEmpty && tokens.total > 0 { report.unpriced += 1 }
            if status == 499 {
                report.cancelled += 1
            } else if !(200..<300).contains(status) {
                report.failed += 1
            }
            let group: String
            switch text("kind") {
            case "composer_predictions": group = "输入预测"
            case "ambient_suggestions": group = "后台建议"
            case "thread_title": group = "标题生成"
            case "" where text("model").hasPrefix("gpt-image-"): group = "图片生成"
            case "": group = "常规请求"
            default: group = "其他用途"
            }
            report.total.add(tokens, usd: cost)
            report.groups[group, default: Group()].add(tokens, usd: cost)
        }
        guard report.total.requests > 0 else { throw ImportError.empty }
        return report
    }
}
