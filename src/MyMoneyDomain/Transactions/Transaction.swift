import Foundation
/// 交易記錄的 ID,由後端產生。
public struct TransactionID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 收入或支出。
public enum TransactionType: String, Hashable, Sendable {
    case income
    case expense
}

/// 交易記錄的分類。標準清單是支出 16 種、收入 8 種(上游 ADR-0009),外加 4 種系統專用的分類(「信用卡還款」等);
/// 機器人記帳或舊資料可能有清單以外的分類(例如「副業」),不遷移、照舊顯示,所以用字串保存。
public struct TransactionCategory: Hashable, Sendable {
    public let name: String

    public init(_ name: String) {
        self.name = name
    }

    public static let dining = TransactionCategory("餐飲")
    public static let salary = TransactionCategory("薪資")
    public static let other = TransactionCategory("其他")

    /// 信用卡扣款還款產生的交易記錄(銀行存款帳戶一筆支出、信用卡一筆收入);上游 ADR 0031 起可編輯(只改金額、日期、備註)與刪除(成對);統計的分類圓餅圖不含它。
    public static let creditCardRepayment = TransactionCategory("信用卡還款")

    /// 帳戶互轉(ATM 提款以外)產生的交易記錄，一筆支出一筆收入(`POST /accounts/transfer`)。
    public static let internalTransfer = TransactionCategory("內部轉帳")

    /// 從銀行存款帳戶轉到現金錢包的 ATM 提款。
    public static let atmWithdrawal = TransactionCategory("ATM提款")

    /// 從家庭共同基金撥款報銷代墊款(`POST /households/reimburse`)。
    public static let advanceReimbursement = TransactionCategory("公帳代墊報銷")

    /// 系統分類：後端受保護(PUT、DELETE 回 400),統計也都排除(`bd0507b`)。
    public static let systemCategories: Set<TransactionCategory> = [
        creditCardRepayment, internalTransfer, atmWithdrawal, advanceReimbursement,
    ]

    /// 支出的標準分類，順序與上游 `web/src/components/utils.ts` 的 `CATEGORIES.expense` 一致。
    public static let expenseCategories = [
        "餐飲", "交通", "汽機車輛", "居家水電", "數位訂閱", "購物", "生活", "娛樂",
        "美妝保養", "醫療", "教育", "寵物毛孩", "旅行度假", "社交人情", "保險稅費", "其他",
    ].map(TransactionCategory.init)

    /// 收入的標準分類，順序與上游 `CATEGORIES.income` 一致。
    public static let incomeCategories = [
        "薪資", "獎金", "投資", "兼職", "政府補貼", "禮金餽贈", "二手出清", "其他",
    ].map(TransactionCategory.init)
}

/// 視角：瀏覽交易記錄與統計時的範圍(GLOSSARY.md)。raw value 是後端的 `scope`。
public enum ViewScope: String, CaseIterable, Hashable, Sendable {
    /// 我的家庭公帳與個人私帳，加上家人的家庭公帳。
    case all
    /// 全家人的家庭公帳。
    case household
    /// 我記的所有交易記錄，包含家庭公帳與個人私帳。
    case personal
}

/// 家庭公帳的支付來源與報銷狀態(上游 `d0424df`):公帳不一定是共同基金付的，個人先墊付的要等共同基金撥款報銷。
/// 私帳沒有這個狀態;後端沒有給(舊的回應)時也是 `nil`，不誤判。
public enum HouseholdPayment: Hashable, Sendable {
    /// 家庭共同帳戶直接扣款(不是代墊)。
    case jointFund
    /// 個人私帳、私卡或現金墊付，還沒由共同基金撥款報銷。
    case advancePending
    /// 個人墊付，已由共同基金撥款報銷。
    case advanceReimbursed
    /// 個人墊付，已在家庭外處理掉、移出待報銷(上游 `fe90634` 的「已額外處理」):不動共同基金，沒有撥款流水。
    case advanceHandledSeparately
}

/// 信用卡消費的帳單狀態(上游 ADR 0020):後端的 `is_billed` 與 `defer_to_next_statement` 收成一個明確的型別。
/// 非信用卡的收支明細與舊的回應都是 `.unbilled`(畫面不標示)。
public enum BillingStatus: Hashable, Sendable {
    /// 還沒出帳(本期)。
    case unbilled
    /// 已出帳:算進已出帳待繳款。
    case billed
    /// 延至下期帳單:商家延遲請款、跨結帳日刷卡或跨期退款，本期出帳作業會跳過它。
    case deferred

    /// 後端的兩個旗標(0/1)轉成狀態:已出帳優先;沒出帳又延期才是延至下期(跟上游 web 的判斷一樣)。
    public init(isBilled: Bool, defersToNextStatement: Bool) {
        if isBilled {
            self = .billed
        } else if defersToNextStatement {
            self = .deferred
        } else {
            self = .unbilled
        }
    }
}

/// 交易記錄(Transaction)。
public struct Transaction: Hashable, Sendable, Identifiable {
    public let id: TransactionID
    public let accountID: AccountID
    public let accountName: String?
    public let type: TransactionType
    public let category: TransactionCategory
    public let amount: Money
    public let note: String
    public let date: CalendarDay

    /// 家庭公帳是 `true`,個人私帳是 `false`。
    public let isShared: Bool

    /// 記帳人的名稱。
    public let recorderName: String?

    /// 記帳人的 ID。用來判斷是不是自己記的：自己記的不顯示記帳人(#72)。
    public let recorderID: UserID?

    /// 信用卡消費的帳單狀態(上游 ADR 0020);其他收支明細是 `.unbilled`。
    public let billing: BillingStatus

    /// 記錄時間(後端 `created_at`,上游 718ace9、#207):建立當下由後端自動記下;沒有或看不懂時是 `nil`。顯示成台灣時間的 HH:mm。
    public let recordedAt: Date?

    /// 修改時間(後端 `updated_at`,上游 `b06d17c`、ADR 0035、#163):PUT 時由後端寫入;新建與歷史資料是 `nil`。
    public let updatedAt: Date?

    /// 家庭公帳的支付來源與報銷狀態(上游 `d0424df`);私帳或後端沒有給時是 `nil`。
    public let householdPayment: HouseholdPayment?

    /// 這一筆完成後該帳戶的餘額(後端 `account_balance_after`,上游 `31fb37f`、#262):後端沿帳戶完整的時間軸反推,iOS 只顯示、不推算。
    /// 只有銀行存款與現金錢包有;信用卡、他人的私人帳戶後端回 null,舊後端沒有這個欄位,都是 `nil`。
    public let balanceAfter: Money?

    public init(
        id: TransactionID,
        accountID: AccountID,
        accountName: String?,
        type: TransactionType,
        category: TransactionCategory,
        amount: Money,
        note: String,
        date: CalendarDay,
        isShared: Bool,
        recorderName: String?,
        recorderID: UserID? = nil,
        billing: BillingStatus = .unbilled,
        recordedAt: Date? = nil,
        householdPayment: HouseholdPayment? = nil,
        updatedAt: Date? = nil,
        balanceAfter: Money? = nil
    ) {
        self.balanceAfter = balanceAfter
        self.updatedAt = updatedAt
        self.recordedAt = recordedAt
        self.householdPayment = householdPayment
        self.id = id
        self.accountID = accountID
        self.accountName = accountName
        self.type = type
        self.category = category
        self.amount = amount
        self.note = note
        self.date = date
        self.isShared = isShared
        self.recorderName = recorderName
        self.recorderID = recorderID
        self.billing = billing
    }

    /// 系統內部成對產生的平帳或轉帳紀錄(4 種系統分類):上游 ADR 0031 起可編輯(帳戶、分類、收支方向鎖定)與刪除;後端無法配對的舊紀錄回 400。分類圓餅圖排除它。
    public var isSystemRecord: Bool {
        TransactionCategory.systemCategories.contains(category)
    }

    /// 可否「複製為新收支」(上游 `20285f4`):排除 4 種系統分類，與編輯權限獨立。
    public var canDuplicate: Bool {
        !isSystemRecord
    }
}

/// 記一筆時送出的內容。
public struct TransactionDraft: Hashable, Sendable {
    public var accountID: AccountID
    public var type: TransactionType
    public var category: TransactionCategory
    public var amount: Money
    public var note: String
    public var date: CalendarDay
    public var isShared: Bool
    /// 信用卡消費或刷退列入下期帳單(上游 ADR 0020);非信用卡一律 `false`。
    public var defersToNextStatement: Bool

    public init(
        accountID: AccountID,
        type: TransactionType,
        category: TransactionCategory,
        amount: Money,
        note: String,
        date: CalendarDay,
        isShared: Bool,
        defersToNextStatement: Bool = false
    ) {
        self.accountID = accountID
        self.type = type
        self.category = category
        self.amount = amount
        self.note = note
        self.date = date
        self.isShared = isShared
        self.defersToNextStatement = defersToNextStatement
    }
}
