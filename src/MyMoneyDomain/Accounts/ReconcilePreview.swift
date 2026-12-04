import Foundation

/// 校準未出帳預覽(上游 `8ff5179`):按「校準未出帳」先看後端的唯讀試算，確認才寫入。
///
/// 摘要的數字全部是後端算好的(校準規則在後端:上游 ADR 0043、0045),iOS 不重算。明細沿用出帳預覽的 `StatementItem`,
/// `isInitiallyDeferred` 是這筆勾了延至下期;校準預覽是純檢視，不能切換。
public struct ReconcilePreview: Hashable, Sendable {
    /// 有設結帳日的卡才有的參考結算區間與上一個結帳日(歷史待歸入的分界)。
    public struct Period: Hashable, Sendable {
        public let start: CalendarDay
        public let end: CalendarDay
        public let previousStatement: CalendarDay?

        public init(start: CalendarDay, end: CalendarDay, previousStatement: CalendarDay?) {
            self.start = start
            self.end = end
            self.previousStatement = previousStatement
        }
    }

    /// 校準前後的帳面值與差額(差額是後端給的，負數是減少)。
    public struct Change: Hashable, Sendable {
        public let current: Money
        public let projected: Money
        public let difference: Money

        public init(current: Money, projected: Money, difference: Money) {
            self.current = current
            self.projected = projected
            self.difference = difference
        }
    }

    /// 沒設結帳日時是 `nil`。
    public let period: Period?
    /// 未出帳款。
    public let unbilled: Change
    /// 已出帳待繳款(歷史待歸入轉為已出帳、ADR 0045 重算後的值)。
    public let billed: Change
    /// 有沒有可校準的差異;沒有時畫面寫「帳目一致，無差額」,仍可確認。
    public let hasChanges: Bool
    /// 校準後仍未出帳的刷卡與刷退合計與筆數。
    public let expense: Money
    public let expenseCount: Int
    public let refund: Money
    public let refundCount: Int
    /// 其中勾了延至下期的筆數。
    public let deferredCount: Int
    /// 校準後未出帳的公帳(家庭代墊)與私帳拆解。
    public let sharedUnbilled: Money
    public let personalUnbilled: Money
    /// 公帳已由家庭報銷結清(轉列持卡人私帳)的筆數。
    public let reimbursedSharedCount: Int
    /// 歷史待歸入的淨額(確認校準後自動轉為已出帳)。
    public let priorSettleNet: Money
    /// 校準後仍未出帳的明細，由新到舊(後端的順序)。
    public let items: [StatementItem]
    /// 歷史待歸入:交易日在上一個結帳日(含)之前、沒勾延至下期的未出帳明細。
    public let priorItems: [StatementItem]

    public init(
        period: Period?, unbilled: Change, billed: Change, hasChanges: Bool,
        expense: Money, expenseCount: Int, refund: Money, refundCount: Int, deferredCount: Int,
        sharedUnbilled: Money, personalUnbilled: Money, reimbursedSharedCount: Int, priorSettleNet: Money,
        items: [StatementItem], priorItems: [StatementItem]
    ) {
        self.period = period
        self.unbilled = unbilled
        self.billed = billed
        self.hasChanges = hasChanges
        self.expense = expense
        self.expenseCount = expenseCount
        self.refund = refund
        self.refundCount = refundCount
        self.deferredCount = deferredCount
        self.sharedUnbilled = sharedUnbilled
        self.personalUnbilled = personalUnbilled
        self.reimbursedSharedCount = reimbursedSharedCount
        self.priorSettleNet = priorSettleNet
        self.items = items
        self.priorItems = priorItems
    }
}
