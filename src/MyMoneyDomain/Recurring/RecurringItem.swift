import Foundation

/// 週期收支項目的 ID,由後端產生。
public struct RecurringItemID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 週期收支的週期。raw value 是後端的 `cycle`;順序跟 web 的選單一樣(每週在最前面)。
public enum RecurringCycle: String, CaseIterable, Hashable, Sendable {
    /// 每週(上游 `e4555a7`):`day_of_cycle` 是星期幾(1 = 週一 … 7 = 週日),沒有繳費月份。
    case weekly
    case monthly
    case bimonthly
    case quarterly
    case semiannual
    case annual

    /// 可選的繳費月份(`month_of_cycle`，上游 ADR 0012):從哪一個月開始算，之後每隔一期扣款一次。
    /// 每週與月繳固定 1;雙月繳 1–2(單數月、雙數月);季繳 1–3;半年繳 1–6;年繳 1–12。
    public var monthChoices: [Int] { Array(1...months) }

    /// 切換週期時的月份:不在新週期範圍內就重設為第一項(1)，範圍內的保留(跟 web 的 `handleCycleChange` 一樣)。
    public func clampedMonth(_ month: Int) -> Int {
        monthChoices.contains(month) ? month : monthChoices[0]
    }

    /// 可選的扣款日或入帳日：每週是星期幾 1～7,其他是每月 1～31 號。
    public var dayChoices: [Int] { self == .weekly ? Array(1...7) : Array(1...31) }

    /// 切換週期時的日期：不在範圍內就重設為 1(每週是週一，跟 web 一樣),範圍內的保留。
    public func clampedDay(_ day: Int) -> Int {
        dayChoices.contains(day) ? day : 1
    }

    /// 繳費月份之間隔幾個月(每週當成 1,只用來排月份，每週沒有月份)。
    public var months: Int {
        switch self {
        case .weekly, .monthly: 1
        case .bimonthly: 2
        case .quarterly: 3
        case .semiannual: 6
        case .annual: 12
        }
    }

    /// 換算每月平均的除數(後端與 web 的 `CYCLE_MONTHS`):每週是 0.25,也就是每週金額 × 4。
    public var monthsPerPeriod: Decimal {
        self == .weekly ? Decimal(string: "0.25")! : Decimal(months)
    }
}

/// 週期收支(RecurringItem):只是提醒與估算，**不會**自動產生交易記錄。
/// 上游 ADR 0016 起有歸屬(家庭公帳或個人私帳)，視角是「全部」或「家庭公帳」時也包含家人建立的家庭公帳項目。
public struct RecurringItem: Hashable, Sendable, Identifiable {
    public let id: RecurringItemID
    public let name: String
    public let type: TransactionType
    /// 標準分類(上游 `a90d2b7`);舊資料沒有這個欄位時預設「其他」。
    public let category: TransactionCategory
    /// 每期金額。
    public let amount: Money
    public let cycle: RecurringCycle
    /// 扣款日或入帳日(1 到 31)。
    public let dayOfCycle: Int
    /// 繳費月份(`month_of_cycle`):月繳是 1;舊資料沒有這個欄位時也是 1(見 `RecurringCycle.monthChoices`)。
    public let monthOfCycle: Int
    /// 關聯帳戶;沒有指定時是 `nil`。
    public let accountID: AccountID?
    public let accountName: String?
    /// 歸屬(後端 `is_shared`):家庭公帳是 `true`，個人私帳是 `false`;舊資料沒有這個欄位時是個人私帳。
    public let isShared: Bool
    /// 建立者(後端 `user_id`、`user_name`):判斷能不能改、畫面寫「建立者・歸屬」。不知道時是 `nil`。
    public let ownerID: UserID?
    public let ownerName: String?

    public init(
        id: RecurringItemID,
        name: String,
        type: TransactionType,
        category: TransactionCategory = .other,
        amount: Money,
        cycle: RecurringCycle,
        dayOfCycle: Int,
        monthOfCycle: Int = 1,
        accountID: AccountID?,
        accountName: String?,
        isShared: Bool = false,
        ownerID: UserID? = nil,
        ownerName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.category = category
        self.amount = amount
        self.cycle = cycle
        self.dayOfCycle = dayOfCycle
        self.monthOfCycle = monthOfCycle
        self.accountID = accountID
        self.accountName = accountName
        self.isShared = isShared
        self.ownerID = ownerID
        self.ownerName = ownerName
    }

    /// 分攤平滑：每期金額平均到每個月(跟 web 一樣是 `amount / 月數`;每週是 × 4)。
    public var monthlyAmortization: Money {
        Money(amount.amount / cycle.monthsPerPeriod)
    }
}

/// 新增或編輯週期收支時送出的內容。
public struct RecurringDraft: Hashable, Sendable {
    public let name: String
    public let type: TransactionType
    public let category: TransactionCategory
    public let amount: Money
    public let cycle: RecurringCycle
    public let dayOfCycle: Int
    public let monthOfCycle: Int
    public let accountID: AccountID?
    /// 歸屬(後端 `is_shared`，上游 ADR 0016):家庭公帳是 `true`。
    public let isShared: Bool

    public init(
        name: String, type: TransactionType, category: TransactionCategory = .other, amount: Money, cycle: RecurringCycle,
        dayOfCycle: Int, monthOfCycle: Int = 1, accountID: AccountID?, isShared: Bool = false
    ) {
        self.name = name
        self.type = type
        self.category = category
        self.amount = amount
        self.cycle = cycle
        self.dayOfCycle = dayOfCycle
        self.monthOfCycle = monthOfCycle
        self.accountID = accountID
        self.isShared = isShared
    }
}

/// 週期支出與週期收入各自的分攤平滑合計(後端算好的 `GET /recurring/amortize`)。
public struct RecurringAmortization: Hashable, Sendable {
    public let monthlyExpense: Money
    public let monthlyIncome: Money
    /// 本月已繳的週期支出份額、已入帳的週期收入份額(上游 ADR 0047,後端算好)。
    public let settledMonthlyExpense: Money
    public let settledMonthlyIncome: Money
    /// 每一項的本期已繳狀態;舊的回應沒有時是空的。
    public let settlements: [RecurringItemID: RecurringSettlement]
    /// 一年內週期準備金池(上游 ADR 0047、0048);舊的回應沒有時是 `nil`。
    public let pool: RecurringReservePool?

    public init(
        monthlyExpense: Money, monthlyIncome: Money, settledMonthlyExpense: Money = .zero, settledMonthlyIncome: Money = .zero,
        settlements: [RecurringItemID: RecurringSettlement] = [:], pool: RecurringReservePool? = nil
    ) {
        self.monthlyExpense = monthlyExpense
        self.monthlyIncome = monthlyIncome
        self.settledMonthlyExpense = settledMonthlyExpense
        self.settledMonthlyIncome = settledMonthlyIncome
        self.settlements = settlements
        self.pool = pool
    }

    public static let zero = RecurringAmortization(monthlyExpense: .zero, monthlyIncome: .zero)
}

/// 一項週期收支的本期已繳狀態(上游 ADR 0047):後端依記帳自動比對或手動標記判斷。
public struct RecurringSettlement: Hashable, Sendable {
    /// 已繳是怎麼判斷的。
    public enum Source: String, Sendable {
        /// 記帳自動比對到同名的收支明細。
        case transaction
        /// 手動標記本期已繳。
        case manual
    }

    /// 本期(長週期是本期區間、每週是本月)已繳清。
    public let isSettled: Bool
    public let source: Source?
    /// 本期已繳金額(每週項目本月只繳了一部分時小於每月平均)。
    public let settledAmount: Money
    /// 後端的換算每月平均(`monthly_share`)。
    public let monthlyShare: Money
    /// 本月預留(上游 `38216c8` 的 `base_remaining_monthly_share`):扣除已繳後、尚未加不足平攤的基本預留;舊的回應沒有時是 `nil`。
    public let baseRemainingMonthlyShare: Money?
    /// 本月待預留(扣除已繳、加上追補);舊的回應沒有時是 `nil`。
    public let remainingMonthlyShare: Money?
    /// 長週期項目的準備金(上游 ADR 0047、0048);每月與每週項目、舊的回應是 `nil`。
    public let sinkingFund: RecurringSinkingFund?

    public init(
        isSettled: Bool, source: Source?, settledAmount: Money, monthlyShare: Money, baseRemainingMonthlyShare: Money? = nil,
        remainingMonthlyShare: Money? = nil, sinkingFund: RecurringSinkingFund? = nil
    ) {
        self.isSettled = isSettled
        self.source = source
        self.settledAmount = settledAmount
        self.monthlyShare = monthlyShare
        self.baseRemainingMonthlyShare = baseRemainingMonthlyShare
        self.remainingMonthlyShare = remainingMonthlyShare
        self.sinkingFund = sinkingFund
    }
}

/// 長週期項目(雙月、季、半年、年)的準備金(上游 ADR 0047、0048),全部由後端算好。
public struct RecurringSinkingFund: Hashable, Sendable {
    /// 本期已累積的月數與應留準備金。
    public let accumulatedMonths: Int
    public let accumulatedFund: Money
    /// 前期應留卻沒留到的缺口，與往後平攤到每月的追補額、剩幾個月到期。
    public let shortfall: Money
    public let catchupMonthlyAdd: Money
    public let remainingMonthsToDue: Int

    public init(accumulatedMonths: Int, accumulatedFund: Money, shortfall: Money, catchupMonthlyAdd: Money, remainingMonthsToDue: Int) {
        self.accumulatedMonths = accumulatedMonths
        self.accumulatedFund = accumulatedFund
        self.shortfall = shortfall
        self.catchupMonthlyAdd = catchupMonthlyAdd
        self.remainingMonthsToDue = remainingMonthsToDue
    }
}

/// 一年內週期準備金池(上游 ADR 0047、0048、`38216c8`),全部由後端算好。
public struct RecurringReservePool: Hashable, Sendable {
    /// 本月預留(`base_remaining_monthly_expense`):週期支出每月平均扣掉本月已繳，尚未加不足平攤。
    public let baseRemainingMonthlyExpense: Money
    /// 本月待預留(`remaining_monthly_expense`):本月預留加上不足平攤。
    public let remainingMonthlyExpense: Money
    public let catchupMonthlyAdd: Money
    /// 長週期項目到這個月應留的準備金合計。
    public let accumulatedSinkingFund: Money
    /// 預留金帳戶實際已存與缺口。
    public let actualReserveBalance: Money
    public let reserveShortfall: Money
    /// 一年內週期支出總額、已繳、尚待支付。
    public let annualTotalExpense: Money
    public let annualSettledExpense: Money
    public let annualRemainingExpense: Money

    public init(
        baseRemainingMonthlyExpense: Money? = nil, remainingMonthlyExpense: Money, catchupMonthlyAdd: Money,
        accumulatedSinkingFund: Money, actualReserveBalance: Money, reserveShortfall: Money,
        annualTotalExpense: Money, annualSettledExpense: Money, annualRemainingExpense: Money
    ) {
        self.baseRemainingMonthlyExpense = baseRemainingMonthlyExpense
            ?? Money(max(.zero, remainingMonthlyExpense.amount - catchupMonthlyAdd.amount))
        self.remainingMonthlyExpense = remainingMonthlyExpense
        self.catchupMonthlyAdd = catchupMonthlyAdd
        self.accumulatedSinkingFund = accumulatedSinkingFund
        self.actualReserveBalance = actualReserveBalance
        self.reserveShortfall = reserveShortfall
        self.annualTotalExpense = annualTotalExpense
        self.annualSettledExpense = annualSettledExpense
        self.annualRemainingExpense = annualRemainingExpense
    }
}

/// 週期收支(`/recurring`)。
public protocol RecurringRepository: Sendable {
    /// 這個視角的週期收支，帶上關聯帳戶的名稱與建立者:全部是我建立的加上家人的家庭公帳;
    /// 家庭公帳是全家人的家庭公帳項目;個人私帳是我建立的個人私帳項目(上游 ADR 0016)。
    func items(scope: ViewScope) async throws -> [RecurringItem]

    /// 這個視角的分攤平滑合計。
    func amortization(scope: ViewScope) async throws -> RecurringAmortization

    func create(_ draft: RecurringDraft) async throws

    func update(_ id: RecurringItemID, with draft: RecurringDraft) async throws

    func delete(_ id: RecurringItemID) async throws

    /// 標記或取消這一項在這個月份的本期已繳(上游 ADR 0047);後端同步把預測當月那一筆也標成已繳。
    func setSettled(_ settled: Bool, for item: RecurringItem, month: CalendarMonth) async throws

    /// 自己的週期收支的 CSV(`GET /export/recurring`,UTF-8 加 BOM),原樣回傳。
    func exportCSV() async throws -> Data
}
