import Foundation

/// 周一到周日按列排列，保留本周未来日期的空位。用日历运算跨越夏令时。
struct ActivityGrid {
    static let weeks = 53
    let days: [Date]
    let months: [Int: Int]
    let activeDays: Int
    private let thresholds: [Int]

    init(today: Date, daily: [Date: UsageTotals], calendar: Calendar) {
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let count = (Self.weeks - 1) * 7 + weekday + 1
        var labels: [Int: Int] = [:]
        var dates: [Date] = []
        var values: [Int] = []
        for index in 0..<count {
            let day = calendar.date(byAdding: .day, value: index + 1 - count, to: today)!
            dates.append(day)
            if index % 7 == 0, calendar.component(.day, from: day) <= 7, index / 7 < Self.weeks - 1 {
                labels[index / 7] = calendar.component(.month, from: day)
            }
            if let tokens = daily[day]?.tokens.total, tokens > 0 {
                values.append(tokens)
            }
        }
        days = dates
        months = labels
        activeDays = values.count
        // 以活跃日的四分位数划档，避免单个超长会话淹没其他日期。
        values.sort()
        thresholds = values.isEmpty ? [] : (1...3).map { values[($0 * values.count - 1) / 4] }
    }

    func level(_ tokens: Int) -> Int {
        guard tokens > 0 else { return 0 }
        return 1 + thresholds.filter { tokens > $0 }.count
    }
}

extension Int {
    var compactTokens: String {
        formatted(.number.notation(.compactName).precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))
    }
}
