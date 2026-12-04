import Foundation
import MyMoneyDomain

/// `GET /accounts/:id/reconcile-preview`(上游 `8ff5179`)。外層是 camelCase(計算型 endpoint),明細是 snake_case 的資料表欄位
/// (旗標 0/1)。`card`、`displayText`、`statementDate`、`priorSettleCount` 不解碼:畫面用自己的區間格式，筆數就是明細的數量。
struct ReconcilePreviewDTO: Decodable {
    struct ItemDTO: Decodable {
        let id: String
        let amount: Decimal
        let isShared: Int
        let type: String
        let category: String
        let note: String?
        let date: String
        let deferToNextStatement: Int
        /// 家庭報銷關聯:`null` 還沒報銷,`EXTERNAL_SETTLED` 是已額外處理,其他是撥款流水的 ID。
        let reimbursementID: String?

        enum CodingKeys: String, CodingKey {
            case id, amount, type, category, note, date
            case isShared = "is_shared"
            case deferToNextStatement = "defer_to_next_statement"
            case reimbursementID = "reimbursement_id"
        }

        /// 看不懂的類型整份失敗(摘要的合計是後端把它算進去的，不默默少一筆)。
        func item() throws -> StatementItem {
            guard let day = CalendarDay(iso: date) else { throw RepositoryError.unreadableResponse }
            let kind: StatementItem.Kind
            switch type {
            case "expense": kind = .expense
            case "income": kind = .refund
            default: throw RepositoryError.unreadableResponse
            }
            let shared = isShared == 1
            return StatementItem(
                id: TransactionID(id), kind: kind, amount: Money(amount), date: day, category: TransactionCategory(category),
                note: note ?? "", isShared: shared, householdPayment: shared ? ReimbursementMarker(reimbursementID).payment : nil,
                isPriorDeferred: false, isInitiallyDeferred: deferToNextStatement == 1
            )
        }
    }

    let hasStatementDay: Bool
    let startDate: String?
    let endDate: String?
    let prevStatementDate: String?
    let currentUnbilled: Decimal
    let projectedUnbilled: Decimal
    let unbilledDiff: Decimal
    let currentBalance: Decimal
    let projectedBalance: Decimal
    let balanceDiff: Decimal
    let hasChanges: Bool
    let totalExpense: Decimal
    let totalRefund: Decimal
    let expenseCount: Int
    let refundCount: Int
    let deferredCount: Int
    let unbilledSharedDebt: Decimal
    let unbilledPersonalDebt: Decimal
    let reimbursedSharedCount: Int
    let priorSettleNet: Decimal
    let unbilledTransactions: [ItemDTO]
    let priorToSettleTransactions: [ItemDTO]

    func preview() throws -> ReconcilePreview {
        // 結算區間只在有結帳日、起訖都讀得懂時才有;`balance` 一詞兩義，信用卡是已出帳待繳款。
        let period: ReconcilePreview.Period? = if hasStatementDay,
            let start = startDate.flatMap(CalendarDay.init(iso:)), let end = endDate.flatMap(CalendarDay.init(iso:)) {
            ReconcilePreview.Period(start: start, end: end, previousStatement: prevStatementDate.flatMap(CalendarDay.init(iso:)))
        } else {
            nil
        }
        return ReconcilePreview(
            period: period,
            unbilled: .init(current: Money(currentUnbilled), projected: Money(projectedUnbilled), difference: Money(unbilledDiff)),
            billed: .init(current: Money(currentBalance), projected: Money(projectedBalance), difference: Money(balanceDiff)),
            hasChanges: hasChanges,
            expense: Money(totalExpense), expenseCount: expenseCount, refund: Money(totalRefund), refundCount: refundCount,
            deferredCount: deferredCount,
            sharedUnbilled: Money(unbilledSharedDebt), personalUnbilled: Money(unbilledPersonalDebt),
            reimbursedSharedCount: reimbursedSharedCount, priorSettleNet: Money(priorSettleNet),
            items: try unbilledTransactions.map { try $0.item() },
            priorItems: try priorToSettleTransactions.map { try $0.item() }
        )
    }
}
