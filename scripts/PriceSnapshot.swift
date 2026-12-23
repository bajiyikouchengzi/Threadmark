import Foundation

/// 用运行时同一解析器生成离线快照；参数为 LiteLLM 原始 JSON、上游日期和输出路径。
@main
struct PriceSnapshot {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4, let date = ISO8601DateFormatter().date(from: args[2]) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let raw = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let catalog = try PriceCatalog.parse(raw, source: .bundled, date: date)
        try catalog.write(to: URL(fileURLWithPath: args[3]))
        print("已打包 \(catalog.rates.count) 条模型单价")
    }
}
