/// 一個支出分類在當月的合計(不含「信用卡還款」,後端算好)。
public struct CategoryExpense: Hashable, Sendable {
    public let category: TransactionCategory
    public let total: Money

    public init(category: TransactionCategory, total: Money) {
        self.category = category
        self.total = total
    }
}

/// 收支趨勢的一個月：收入與支出合計(不含「信用卡還款」,後端算好)。
public struct MonthlySummary: Hashable, Sendable {
    public let month: CalendarMonth
    public let income: Money
    public let expense: Money

    public init(month: CalendarMonth, income: Money, expense: Money) {
        self.month = month
        self.income = income
        self.expense = expense
    }
}

/// 一位家庭成員當月的公帳代墊款：他記的家庭公帳支出合計。
public struct HouseholdShare: Hashable, Sendable {
    public let userID: UserID
    public let userName: String
    public let total: Money

    public init(userID: UserID, userName: String, total: Money) {
        self.userID = userID
        self.userName = userName
        self.total = total
    }
}

/// 統計(`/transactions/summary/*`)與預算額度(`/budgets`)。
public protocol StatisticsRepository: Sendable {
    /// 當月各支出分類的合計，依金額由大到小。
    func categoryExpenses(month: CalendarMonth, scope: ViewScope) async throws -> [CategoryExpense]

    /// 一整年每個月的收入與支出，依月份排序;沒有紀錄的月份不會出現。
    /// `excludingSystemCategories`:排除信用卡還款、內部轉帳、ATM提款、公帳代墊報銷(上游 `5414244`,統計頁的年度收支趨勢用);
    /// 總覽的當月淨收支全量加總，不排除(上游 `a09e923`)。
    func monthlySummaries(year: Int, scope: ViewScope, excludingSystemCategories: Bool) async throws -> [MonthlySummary]

    /// 當月每位家庭成員的公帳代墊款，由多到少;沒有家庭時是空的。不隨視角改變。
    func householdShares(month: CalendarMonth) async throws -> [HouseholdShare]

    /// 這個月份與視角的預算額度與每月總預算摘要(上游 ADR 0046):常駐預設沿用到每個月，
    /// 公帳與私帳兩層，全部視角是兩層相加。已花不含系統分類(後端算好)。
    func budgets(month: CalendarMonth, scope: ViewScope) async throws -> BudgetOverview

    /// 設定(新增或調整)常駐預算(`month: default`,每個月沿用;同時清掉這一層的單月覆寫)。
    func setBudget(_ amount: Money, for target: BudgetTarget, isShared: Bool) async throws

    /// 清除這一層(公帳或私帳)的預算，常駐與單月覆寫都清掉。
    func clearBudget(_ target: BudgetTarget, isShared: Bool) async throws
}

extension StatisticsRepository {
    /// 全量加總(不排除系統分類)。
    public func monthlySummaries(year: Int, scope: ViewScope) async throws -> [MonthlySummary] {
        try await monthlySummaries(year: year, scope: scope, excludingSystemCategories: false)
    }
}
