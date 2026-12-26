import Foundation
import MyMoneyDomain
import Testing

@Suite("結帳週期(上游 ADR 0051:上次結帳日隔天到下次結帳日)")
struct StatementCycleTests {
    private func day(_ y: Int, _ m: Int, _ d: Int) -> CalendarDay { CalendarDay(year: y, month: m, day: d) }

    @Test("今天 12/20、結帳日 15 號:進行中週期是 12/16 到 1/15")
    func currentCycleAfterStatementDay() {
        let cycle = StatementCycle.current(on: day(2026, 12, 20), statementDay: 15)
        #expect(cycle.start == day(2026, 12, 16))
        #expect(cycle.end == day(2027, 1, 15))
        #expect(!cycle.isNaturalMonth)
    }

    @Test("結帳日當天歸入以該日結束的週期;隔天才進下一期")
    func statementDayBelongsToEndingCycle() {
        let onDay = StatementCycle.current(on: day(2026, 12, 15), statementDay: 15)
        #expect(onDay.start == day(2026, 11, 16))
        #expect(onDay.end == day(2026, 12, 15))
        let nextDay = StatementCycle.current(on: day(2026, 12, 16), statementDay: 15)
        #expect(nextDay.start == day(2026, 12, 16))
        #expect(nextDay.end == day(2027, 1, 15))
    }

    @Test("結帳日大於當月天數時夾到月底(31 號:2 月是 28 日,閏年 29 日)")
    func clampsToMonthEnd() {
        let feb = StatementCycle.current(on: day(2027, 2, 10), statementDay: 31)
        #expect(feb.start == day(2027, 2, 1))
        #expect(feb.end == day(2027, 2, 28))
        let leap = StatementCycle.current(on: day(2028, 2, 29), statementDay: 31)
        #expect(leap.end == day(2028, 2, 29))
        let mar = StatementCycle.current(on: day(2027, 3, 1), statementDay: 31)
        #expect(mar.start == day(2027, 3, 1))
        #expect(mar.end == day(2027, 3, 31))
    }

    @Test("上一期與下一期互為反向,跨年也接得上")
    func previousAndNext() {
        let cycle = StatementCycle.current(on: day(2027, 1, 10), statementDay: 15)
        let previous = cycle.previous
        #expect(previous.start == day(2026, 11, 16))
        #expect(previous.end == day(2026, 12, 15))
        #expect(previous.next == cycle)
        #expect(previous.end.addingDays(1) == cycle.start)
    }

    @Test("沒設結帳日退回自然月")
    func naturalMonthFallback() {
        let cycle = StatementCycle.current(on: day(2026, 12, 20), statementDay: nil)
        #expect(cycle.isNaturalMonth)
        #expect(cycle.start == day(2026, 12, 1))
        #expect(cycle.end == day(2026, 12, 31))
        #expect(cycle.previous.end == day(2026, 11, 30))
        #expect(cycle.previous.next == cycle)
    }
}
