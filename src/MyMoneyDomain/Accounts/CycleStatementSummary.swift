import Foundation

/// 信用卡結帳週期明細頂端的語意摘要(上游 ADR 0051、「信用卡結帳週期明細彈窗」第 4 點):刷卡金額、刷退折抵、週期淨消費。
///
/// **來源是後端 `GET /transactions`(帶 `include_prior_deferred`)回的明細列**:後端沒有直接給刷卡、刷退、淨消費的欄位
/// (`/transactions/summary/range` 只有總收入、總支出與筆數,還款與延至下期都混在裡面),上游 web 也是由同一份明細列加總。
/// 這裡只做加總,納入哪些列(上期延入、該期實際出帳的延入款)由後端決定。
///
/// 週期淨消費 = 刷卡 − 刷退:納入上期延入款(日期早於週期起日),扣除本期區間內已標記延至下期的項目;
/// 「信用卡還款」另列,不混入淨消費。
public struct CycleStatementSummary: Equatable, Sendable {
    public let purchaseTotal: Money
    public let purchaseCount: Int
    public let refundTotal: Money
    public let refundCount: Int
    public let repaymentTotal: Money
    public let repaymentCount: Int
    /// 本期區間內標記延至下期、因此不計入淨消費的筆數。
    public let deferredCount: Int

    /// 週期淨消費(刷卡 − 刷退),與預計出帳金額一致。
    public var netSpending: Money { purchaseTotal - refundTotal }

    /// 本期區間內已標「延至下期」的項目:留在清單並標示,不計入本期淨消費(上游 CONTEXT「信用卡結帳週期明細彈窗」第 4 點)。
    /// 畫面標示與加總共用這一條,兩邊才不會不一致。
    public static func isDeferredWithinCycle(_ transaction: Transaction, cycleStart: CalendarDay) -> Bool {
        transaction.billing == .deferred && transaction.date >= cycleStart
    }

    public init(transactions: [Transaction], cycleStart: CalendarDay) {
        var purchaseTotal = Money.zero, refundTotal = Money.zero, repaymentTotal = Money.zero
        var purchaseCount = 0, refundCount = 0, repaymentCount = 0, deferredCount = 0
        for transaction in transactions {
            if transaction.category == .creditCardRepayment, transaction.type == .income {
                repaymentTotal = repaymentTotal + transaction.amount
                repaymentCount += 1
                continue
            }
            // 本期區間內已延至下期的項目:留在清單,但不算進本期淨消費。
            if Self.isDeferredWithinCycle(transaction, cycleStart: cycleStart) {
                deferredCount += 1
                continue
            }
            switch transaction.type {
            case .expense:
                purchaseTotal = purchaseTotal + transaction.amount
                purchaseCount += 1
            case .income:
                refundTotal = refundTotal + transaction.amount
                refundCount += 1
            }
        }
        self.purchaseTotal = purchaseTotal
        self.purchaseCount = purchaseCount
        self.refundTotal = refundTotal
        self.refundCount = refundCount
        self.repaymentTotal = repaymentTotal
        self.repaymentCount = repaymentCount
        self.deferredCount = deferredCount
    }
}
