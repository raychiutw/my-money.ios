import Foundation
/// 一位成員的家庭公帳代墊統計(`GET /households/advances`),全部由後端算好。
///
/// 只有從個人帳戶(個人私帳、私卡、個人現金錢包，`is_joint = 0`)付的家庭公帳支出才算代墊;
/// 由家庭共同基金直接付的是家庭直接開銷，不算。累計全部期間，不分月份。
public struct HouseholdAdvance: Hashable, Sendable, Identifiable {
    public let memberID: UserID
    public let memberName: String
    public let totalAdvanced: Money
    public let totalReimbursed: Money
    /// 待報銷:待報銷明細的淨額加總(上游 ADR 0027;支出減公帳退款)。**可以是負的**:退款比待報銷的支出多，叫「公帳待抵扣」。
    public let pendingReimbursement: Money
    public let advanceItems: [AdvanceItem]
    public private(set) var reimbursementItems: [ReimbursementItem]
    /// 已結清明細:已報銷(對得到是哪一次撥款)或已額外處理的代墊。
    public private(set) var settledItems: [SettledAdvanceItem]
    /// 累計撥款裡有對應到明細的部分(共同基金撥款結清的明細加總;已額外處理的不算)。
    public let linkedReimbursed: Money
    /// 累計撥款裡沒對應到任何明細的部分:家庭基金溢撥／預收款，不會吞掉之後新增的代墊。
    public let unlinkedReimbursed: Money
    /// 撥款報銷時可以收款的帳戶(後端 `b1382f4`):這位成員個人私帳的銀行存款帳戶和現金錢包。
    public let receivingAccounts: [ReceivingAccount]
    /// 已結清明細在後端的總筆數(上游 ADR 0051);舊的回應沒有時是 `nil`，畫面退回顯示已載入的筆數。
    public private(set) var settledTotal: Int?
    /// 後端說已結清還有更多(下一批要用目前已載入的筆數當位移再取)。
    public private(set) var settledHasMore: Bool
    /// 報銷單(撥款沖帳紀錄)在後端的總筆數(上游 ADR 0051);舊的回應沒有時是 `nil`。
    public private(set) var reimbursementTotal: Int?
    /// 後端說報銷單還有更多;跟已結清各自獨立。
    public private(set) var reimbursementHasMore: Bool

    public var id: UserID { memberID }

    /// 已結清明細的標題筆數:後端的總數;沒有時是已載入的筆數。
    public var settledCount: Int { settledTotal ?? settledItems.count }
    /// 報銷單的標題筆數:後端的總數;沒有時是已載入的筆數。
    public var reimbursementCount: Int { reimbursementTotal ?? reimbursementItems.count }

    /// 把「載入更多」取回的下一批接在後面(上游 ADR 0051):只取 `list` 那一份的明細與是否還有更多，依 ID 去重;
    /// 待報銷與其他統計維持原本的(後端的值，不在客戶端重算)。
    public func appendingHistory(_ list: AdvanceHistoryList, from page: HouseholdAdvance) -> HouseholdAdvance {
        var copy = self
        switch list {
        case .settled:
            let known = Set(settledItems.map(\.id))
            copy.settledItems += page.settledItems.filter { !known.contains($0.id) }
            copy.settledHasMore = page.settledHasMore
            copy.settledTotal = page.settledTotal ?? settledTotal
        case .reimbursement:
            let known = Set(reimbursementItems.map(\.id))
            copy.reimbursementItems += page.reimbursementItems.filter { !known.contains($0.id) }
            copy.reimbursementHasMore = page.reimbursementHasMore
            copy.reimbursementTotal = page.reimbursementTotal ?? reimbursementTotal
        }
        return copy
    }

    /// 待報銷為 0 且已無任何待報銷明細：已全數結清。
    /// 若待報銷淨額為 0（例如支出與退款剛好相抵）但仍有待報銷明細，不算已結清，仍可勾選結清或額外處理。
    public var isSettled: Bool { pendingReimbursement == .zero && advanceItems.isEmpty }

    /// 待報銷是負的:公帳退款比待報銷的支出多,留待之後的代墊自動沖抵(上游 ADR 0029),這時不能撥款報銷。
    public var isOffsetPending: Bool { pendingReimbursement < .zero }

    /// 結清這筆已結清明細的那一次撥款(報銷明細裡的那一筆);已額外處理的、或對不到時是 `nil`。
    public func reimbursementItem(settling settled: SettledAdvanceItem) -> ReimbursementItem? {
        guard case .reimbursed(let id) = settled.settlement else { return nil }
        return reimbursementItems.first { $0.id == id }
    }

    public init(
        memberID: UserID,
        memberName: String,
        totalAdvanced: Money,
        totalReimbursed: Money,
        pendingReimbursement: Money,
        advanceItems: [AdvanceItem],
        reimbursementItems: [ReimbursementItem],
        receivingAccounts: [ReceivingAccount] = [],
        settledItems: [SettledAdvanceItem] = [],
        linkedReimbursed: Money = .zero,
        unlinkedReimbursed: Money = .zero,
        settledTotal: Int? = nil,
        settledHasMore: Bool = false,
        reimbursementTotal: Int? = nil,
        reimbursementHasMore: Bool = false
    ) {
        self.settledTotal = settledTotal
        self.settledHasMore = settledHasMore
        self.reimbursementTotal = reimbursementTotal
        self.reimbursementHasMore = reimbursementHasMore
        self.settledItems = settledItems
        self.linkedReimbursed = linkedReimbursed
        self.unlinkedReimbursed = unlinkedReimbursed
        self.memberID = memberID
        self.memberName = memberName
        self.totalAdvanced = totalAdvanced
        self.totalReimbursed = totalReimbursed
        self.pendingReimbursement = pendingReimbursement
        self.advanceItems = advanceItems
        self.reimbursementItems = reimbursementItems
        self.receivingAccounts = receivingAccounts
    }
}

/// 代墊頁兩個分頁載入的歷史清單(上游 ADR 0051):已結清明細與報銷單各自有「還有更多」旗標，共用同一組位移參數。
public enum AdvanceHistoryList: Hashable, Sendable {
    case settled
    case reimbursement
}

/// 可收款帳戶：撥款報銷時，收款成員可以收款的個人私帳帳戶。
///
/// 後端只揭露名稱和類型，不含餘額，保護其他成員個人私帳的隱私。
public struct ReceivingAccount: Hashable, Sendable, Identifiable {
    public let id: AccountID
    public let name: String
    /// 只會是銀行存款帳戶或現金錢包。
    public let kind: AccountKind

    public init(id: AccountID, name: String, kind: AccountKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// 代墊明細的方向:成員用個人帳戶付的公帳支出,或個人帳戶收到的公帳退款／刷退(上游 ADR 0027:退款以負項抵扣待報銷總額)。
public enum AdvanceKind: Hashable, Sendable {
    case expense
    case refund
}

/// 一筆已結清的代墊明細怎麼結清的。
public enum AdvanceSettlement: Hashable, Sendable {
    /// 由某一次共同基金撥款報銷結清(報銷明細的 ID)。
    case reimbursed(TransactionID)
    /// 已額外處理(上游 `fe90634`):移出待報銷，沒有撥款流水、不動共同基金。
    case handledSeparately
}

public struct SettledAdvanceItem: Hashable, Sendable, Identifiable {
    public let item: AdvanceItem
    public let settlement: AdvanceSettlement

    public var id: TransactionID { item.id }

    public init(item: AdvanceItem, settlement: AdvanceSettlement) {
        self.item = item
        self.settlement = settlement
    }
}

/// 代墊明細的一筆：成員用個人帳戶付的家庭公帳支出(或收到的公帳退款)。
public struct AdvanceItem: Hashable, Sendable, Identifiable {
    public let id: TransactionID
    public let date: CalendarDay
    public let category: TransactionCategory
    public let note: String
    public let amount: Money
    /// 墊付的扣款帳戶;帳戶已刪除時後端補「個人帳戶」。
    public let accountName: String
    /// 扣款帳戶的類型;帳戶已刪除時是 `nil`。
    public let accountKind: AccountKind?
    /// 記錄時間(後端 `created_at`,#207);舊回應沒有時是 `nil`。
    public let recordedAt: Date?
    /// 支出或公帳退款;舊的回應沒有類型時是支出。
    public let kind: AdvanceKind
    /// 信用卡出帳狀態(上游 ADR 0029):只有扣款帳戶是信用卡時有;舊的回應沒有旗標時是未出帳。
    public let billing: BillingStatus?

    /// 對待報銷淨額的貢獻:支出為正、公帳退款為負(上游 ADR 0027)。
    public var signedAmount: Money { kind == .refund ? .zero - amount : amount }

    public init(
        id: TransactionID, date: CalendarDay, category: TransactionCategory, note: String, amount: Money,
        accountName: String, accountKind: AccountKind?, recordedAt: Date? = nil,
        kind: AdvanceKind = .expense, billing: BillingStatus? = nil
    ) {
        self.kind = kind
        self.billing = billing
        self.recordedAt = recordedAt
        self.id = id
        self.date = date
        self.category = category
        self.note = note
        self.amount = amount
        self.accountName = accountName
        self.accountKind = accountKind
    }
}

/// 報銷沖帳的方向(上游 `0a696ff`):正向由家庭共同基金撥款給成員,反向由成員本人從個人帳戶繳回家庭共同基金。
public enum ReimbursementDirection: String, Hashable, Sendable {
    /// 從家庭共同基金撥款報銷給成員。
    case disburse
    /// 成員繳回公帳收入／退款至家庭共同基金。
    case `return`
}

/// 報銷明細的一筆：從家庭共同基金撥回這位成員個人帳戶的款項,或成員繳回家庭共同基金的款項。
public struct ReimbursementItem: Hashable, Sendable, Identifiable {
    public let id: TransactionID
    public let date: CalendarDay
    public let amount: Money
    public let note: String
    /// 個人帳戶名稱;帳戶已刪除時後端補「個人帳戶」或「收款帳戶」。
    public let accountName: String
    /// 記錄時間(後端 `created_at`,#207);舊回應沒有時是 `nil`。
    public let recordedAt: Date?
    /// 個人帳戶的識別碼(後端 `account_id`,上游 `2fdc890`):編輯這筆紀錄要帶;舊回應沒有時是 `nil`(不能編輯,只能刪除)。
    public let accountID: AccountID?
    /// 沖帳方向(上游 `0a696ff`):舊回應沒有時預設正向撥款(`.disburse`)。
    public let direction: ReimbursementDirection

    /// 對累計淨撥款報銷額的貢獻:正向撥款為正、反向繳回為負。
    public var signedAmount: Money { direction == .return ? .zero - amount : amount }

    public init(
        id: TransactionID, date: CalendarDay, amount: Money, note: String, accountName: String, recordedAt: Date? = nil,
        accountID: AccountID? = nil, direction: ReimbursementDirection = .disburse
    ) {
        self.direction = direction
        self.accountID = accountID
        self.recordedAt = recordedAt
        self.id = id
        self.date = date
        self.amount = amount
        self.note = note
        self.accountName = accountName
    }
}

/// 雙向報銷沖帳(`POST /households/reimburse`,上游 `0a696ff`)。
///
/// 後端建立兩筆「公帳代墊報銷」系統收支明細,不算家庭消費:
/// - `.disburse`:`fromAccountID` 是家庭共同基金、`toAccountID` 是成員個人帳戶。
/// - `.return`:`fromAccountID` 是成員本人的個人帳戶、`toAccountID` 是家庭共同基金。
public struct Reimbursement: Hashable, Sendable {
    /// 目標成員。
    public let memberID: UserID
    /// 扣款帳戶(正向是家庭共同基金,反向是成員本人的個人帳戶)。
    public let fromAccountID: AccountID
    /// 收款帳戶(正向是成員個人帳戶,反向是家庭共同基金)。
    public let toAccountID: AccountID
    public let amount: Money
    /// 台灣時間的日期;一律送出，因為後端沒帶時用 UTC 的今天。
    public let date: CalendarDay
    public let note: String
    /// 勾選要結清的代墊明細(上游 `d0424df`);空的時候後端依時間順序把最早的未結清代墊對齊到這筆報銷。
    public let advanceIDs: [TransactionID]
    /// 沖帳方向(上游 `0a696ff`),預設正向撥款。
    public let direction: ReimbursementDirection

    public init(
        memberID: UserID, fromAccountID: AccountID, toAccountID: AccountID, amount: Money, date: CalendarDay, note: String,
        advanceIDs: [TransactionID] = [], direction: ReimbursementDirection = .disburse
    ) {
        self.direction = direction
        self.advanceIDs = advanceIDs
        self.memberID = memberID
        self.fromAccountID = fromAccountID
        self.toAccountID = toAccountID
        self.amount = amount
        self.date = date
        self.note = note
    }
}
