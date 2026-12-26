import Foundation

/// 信用卡的結帳週期(上游 ADR 0051、「信用卡結帳週期明細彈窗」):上次結帳日隔天到下次結帳日。
///
/// 結帳日當天歸入以該日結束的週期;結帳日大於當月天數時夾到月底(例如 31 號在 2 月是 28 日)。
/// 沒設結帳日的卡退回自然月。這只是「顯示範圍的選擇」,金額與納入規則(上期延入、延至下期)都由後端回答。
public struct StatementCycle: Hashable, Sendable {
    /// 週期在哪個月結束(自然月就是那個月)。
    private let endMonth: CalendarMonth
    /// 結帳日(1…31);`nil` 是自然月。
    public let statementDay: Int?

    private init(endMonth: CalendarMonth, statementDay: Int?) {
        self.endMonth = endMonth
        self.statementDay = statementDay
    }

    /// 沒設結帳日:以自然月顯示。
    public var isNaturalMonth: Bool { statementDay == nil }

    /// 週期第一天(含)。
    public var start: CalendarDay {
        guard let statementDay else { return CalendarDay(year: endMonth.year, month: endMonth.month, day: 1) }
        return Self.statementDate(in: endMonth.previous, day: statementDay).addingDays(1)
    }

    /// 週期最後一天(含),也就是結帳日。
    public var end: CalendarDay {
        Self.statementDate(in: endMonth, day: statementDay ?? 31)
    }

    /// 前一期。
    public var previous: StatementCycle { StatementCycle(endMonth: endMonth.previous, statementDay: statementDay) }

    /// 後一期(呼叫端負責不超過進行中的週期)。
    public var next: StatementCycle { StatementCycle(endMonth: endMonth.next, statementDay: statementDay) }

    /// `today` 所在的進行中週期。
    public static func current(on today: CalendarDay, statementDay: Int?) -> StatementCycle {
        let month = CalendarMonth(today)
        guard let statementDay else { return StatementCycle(endMonth: month, statementDay: nil) }
        let endsThisMonth = today <= statementDate(in: month, day: statementDay)
        return StatementCycle(endMonth: endsThisMonth ? month : month.next, statementDay: statementDay)
    }

    private static func statementDate(in month: CalendarMonth, day: Int) -> CalendarDay {
        CalendarDay(year: month.year, month: month.month, day: min(max(day, 1), month.dayCount))
    }
}
