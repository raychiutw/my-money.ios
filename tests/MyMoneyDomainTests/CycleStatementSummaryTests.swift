import Foundation
import MyMoneyDomain
import Testing

@Suite("結帳週期摘要:刷卡、刷退折抵、週期淨消費(對齊上游:納入上期延入、扣除本期內延至下期,還款另列)")
struct CycleStatementSummaryTests {
    private let start = CalendarDay(year: 2026, month: 12, day: 16)

    private func tx(
        _ id: String, _ type: TransactionType, _ amount: Int, _ date: CalendarDay,
        category: TransactionCategory = .dining, billing: BillingStatus = .unbilled
    ) -> Transaction {
        Transaction(
            id: TransactionID(id), accountID: AccountID("card"), accountName: "卡", type: type, category: category,
            amount: Money(Decimal(amount)), note: id, date: date, isShared: false, recorderName: nil, billing: billing
        )
    }

    private func d(_ m: Int, _ day: Int) -> CalendarDay { CalendarDay(year: m == 1 ? 2027 : 2026, month: m, day: day) }

    /// prod fixture `transactions-cycle-current-with-prior-deferred` 的形狀:上期延入 300、本期一般 500、本期延至下期 200。
    @Test("上期延入計入、本期內延至下期不計入:淨消費 300 + 500 = 800")
    func priorDeferredCountsAndInRangeDeferredDoesNot() {
        let summary = CycleStatementSummary(transactions: [
            tx("in-range-deferred", .expense, 200, d(12, 22), billing: .deferred),
            tx("normal", .expense, 500, d(12, 20)),
            tx("prior", .expense, 300, d(12, 10), billing: .deferred),
        ], cycleStart: start)
        #expect(summary.purchaseTotal == Money(800))
        #expect(summary.purchaseCount == 2)
        #expect(summary.netSpending == Money(800))
        #expect(summary.deferredCount == 1)
    }

    @Test("刷退折抵從淨消費扣掉:刷卡 800、刷退 100 → 淨消費 700")
    func refundsReduceNet() {
        let summary = CycleStatementSummary(transactions: [
            tx("a", .expense, 800, d(12, 20)),
            tx("refund", .income, 100, d(12, 21), category: .other),
        ], cycleStart: start)
        #expect(summary.refundTotal == Money(100))
        #expect(summary.refundCount == 1)
        #expect(summary.netSpending == Money(700))
    }

    @Test("信用卡還款另列,不混入刷退與淨消費")
    func repaymentsAreSeparate() {
        let summary = CycleStatementSummary(transactions: [
            tx("a", .expense, 500, d(12, 20)),
            tx("pay", .income, 300, d(12, 21), category: .creditCardRepayment),
        ], cycleStart: start)
        #expect(summary.repaymentTotal == Money(300))
        #expect(summary.repaymentCount == 1)
        #expect(summary.refundTotal == .zero)
        #expect(summary.netSpending == Money(500))
    }

    @Test("已出帳的上期延入(歷史週期)也算;本期內已出帳的照常算")
    func billedRowsCount() {
        let summary = CycleStatementSummary(transactions: [
            tx("prior-billed", .expense, 300, d(12, 10), billing: .billed),
            tx("billed", .expense, 100, d(12, 18), billing: .billed),
        ], cycleStart: start)
        #expect(summary.netSpending == Money(400))
    }
}
