import Foundation
import MyMoneyDomain

/// 不連網路的統計與預算額度：資料由測試決定，並記下每一次查詢。
///
/// 分類支出依視角各給一份;視角的篩選是後端的規則，這裡不模擬(ADR-0001)。
public actor InMemoryStatisticsRepository: StatisticsRepository {
    /// UI 測試的骨架屏要停留夠久(#204 核對):主要的讀取先等這麼久。每次查詢各自 sleep,不用 `Gate`(它的取消會放行所有等待者)。
    private var loadDelay: Duration?

    public func setLoadDelay(_ delay: Duration?) {
        loadDelay = delay
    }

    public struct CategoryQuery: Hashable, Sendable {
        public let month: CalendarMonth
        public let scope: ViewScope

        public init(month: CalendarMonth, scope: ViewScope) {
            self.month = month
            self.scope = scope
        }
    }

    public struct MonthlyQuery: Hashable, Sendable {
        public let year: Int
        public let scope: ViewScope
        /// 有沒有排除系統移轉分類(上游 `5414244`)。
        public let excludingSystemCategories: Bool

        public init(year: Int, scope: ViewScope, excludingSystemCategories: Bool = false) {
            self.year = year
            self.scope = scope
            self.excludingSystemCategories = excludingSystemCategories
        }
    }

    public struct BudgetQuery: Hashable, Sendable {
        public let month: CalendarMonth
        public let scope: ViewScope

        public init(month: CalendarMonth, scope: ViewScope) {
            self.month = month
            self.scope = scope
        }
    }

    public struct SetBudget: Hashable, Sendable {
        public let target: BudgetTarget
        public let amount: Money
        public let isShared: Bool

        public init(target: BudgetTarget, amount: Money, isShared: Bool) {
            self.target = target
            self.amount = amount
            self.isShared = isShared
        }
    }

    public struct ClearedBudget: Hashable, Sendable {
        public let target: BudgetTarget
        public let isShared: Bool

        public init(target: BudgetTarget, isShared: Bool) {
            self.target = target
            self.isShared = isShared
        }
    }

    private let expensesByScope: [ViewScope: [CategoryExpense]]
    private let summaries: [MonthlySummary]
    private let shares: [HouseholdShare]
    /// 兩層的常駐預算(上游 ADR 0046):私帳與公帳各一份，分類或每月總預算。
    private var personalBudgets: [BudgetTarget: Money] = [:]
    private var sharedBudgets: [BudgetTarget: Money] = [:]
    /// 建構時指定的已花(覆蓋依分類支出算的值)。
    private var spentOverrides: [TransactionCategory: Money] = [:]
    /// 送出期間停住(畫面 model 測試觀察「設定中」的狀態)。
    private var setGate: Gate?
    private var failure: RepositoryError?
    /// 只讓家庭的公帳代墊統計失敗(總覽的「家庭」入口獨立失敗，#178);其他查詢照常。
    private var sharesFailure: RepositoryError?
    /// 有設定時，收支趨勢改從這些收支明細算(UI 測試記一筆之後，總覽的當月淨收支才會變)。
    private let transactions: InMemoryTransactionRepository?

    public private(set) var categoryQueries: [CategoryQuery] = []
    public private(set) var monthlyQueries: [MonthlyQuery] = []
    public private(set) var shareQueries: [CalendarMonth] = []
    public private(set) var budgetQueries: [BudgetQuery] = []
    public private(set) var setBudgets: [SetBudget] = []
    public private(set) var clearedBudgets: [ClearedBudget] = []

    public init(
        expensesByScope: [ViewScope: [CategoryExpense]],
        summaries: [MonthlySummary],
        shares: [HouseholdShare],
        budgets: [Budget],
        sharedBudgets: [Budget] = [],
        personalMonthlyTotal: Money? = nil,
        transactions: InMemoryTransactionRepository? = nil
    ) {
        self.expensesByScope = expensesByScope
        self.summaries = summaries
        self.shares = shares
        for budget in budgets {
            personalBudgets[.category(budget.category)] = budget.amount
            spentOverrides[budget.category] = budget.spent
        }
        for budget in sharedBudgets {
            self.sharedBudgets[.category(budget.category)] = budget.amount
            spentOverrides[budget.category] = budget.spent
        }
        if let personalMonthlyTotal { personalBudgets[.monthlyTotal] = personalMonthlyTotal }
        self.transactions = transactions
    }

    /// 以台灣時間的本月產生(給 `-uiTesting` 的 composition root 用);收支趨勢從 `transactions` 算。
    public static func sampleForToday(transactions: InMemoryTransactionRepository) -> InMemoryStatisticsRepository {
        sample(month: CalendarMonth(CalendarDay.today()), transactions: transactions)
    }

    /// 截圖巡覽用(`-uiTestingManyCategories`):15 種支出分類有支出，圓餅圖才看得到「最多 8 塊、其餘併成灰色」(#100)。
    /// 留一種(寵物毛孩)沒有支出。
    /// 金額由大到小，交錯有專屬色與沒有專屬色的分類;其他跟 `sample` 一樣。
    public static func sampleWithEveryCategoryForToday(transactions: InMemoryTransactionRepository) -> InMemoryStatisticsRepository {
        sampleWithEveryCategory(month: CalendarMonth(CalendarDay.today()), transactions: transactions)
    }

    static func sampleWithEveryCategory(
        month: CalendarMonth, transactions: InMemoryTransactionRepository? = nil
    ) -> InMemoryStatisticsRepository {
        let order = [
            "購物", "保險稅費", "餐飲", "居家水電", "交通", "數位訂閱", "汽機車輛", "生活",
            "社交人情", "娛樂", "旅行度假", "醫療", "美妝保養", "教育", "其他",
        ]
        let spending = order.enumerated().map { index, name in
            CategoryExpense(category: TransactionCategory(name), total: Money(Decimal(9000 - index * 500)))
        }
        return sample(month: month, transactions: transactions, spending: spending)
    }

    /// 我記的:購物 880、交通 250、餐飲 120;家庭視角只有餐飲 120。
    /// 預算額度：餐飲 100(超支)、購物 1000(接近上限)。公帳代墊款：小明 6000、小美 4000。
    public static func sample(
        month: CalendarMonth, shares: [HouseholdShare]? = nil, transactions: InMemoryTransactionRepository? = nil,
        spending: [CategoryExpense]? = nil
    ) -> InMemoryStatisticsRepository {
        let mine = spending ?? [
            CategoryExpense(category: TransactionCategory("購物"), total: Money(880)),
            CategoryExpense(category: TransactionCategory("交通"), total: Money(250)),
            CategoryExpense(category: .dining, total: Money(120)),
        ]
        return InMemoryStatisticsRepository(
            expensesByScope: [.all: mine, .personal: mine, .household: [CategoryExpense(category: .dining, total: Money(120))]],
            summaries: [MonthlySummary(month: month, income: Money(45000), expense: Money(1250))],
            shares: shares ?? [
                HouseholdShare(userID: UserID("sample-ming"), userName: "小明", total: Money(6000)),
                HouseholdShare(userID: UserID("sample-mei"), userName: "小美", total: Money(4000)),
            ],
            budgets: [
                Budget(category: .dining, amount: Money(100), spent: Money(120), isOver: true),
                Budget(category: TransactionCategory("購物"), amount: Money(1000), spent: Money(880), isOver: false),
            ],
            transactions: transactions
        )
    }

    public func categoryExpenses(month: CalendarMonth, scope: ViewScope) async throws -> [CategoryExpense] {
        categoryQueries.append(CategoryQuery(month: month, scope: scope))
        if let failure { throw failure }
        return expensesByScope[scope] ?? []
    }

    /// 排除系統分類是後端的規則，這裡不模擬，只記下查詢。
    public func monthlySummaries(year: Int, scope: ViewScope, excludingSystemCategories: Bool) async throws -> [MonthlySummary] {
        if let loadDelay { try await Task.sleep(for: loadDelay) }
        monthlyQueries.append(MonthlyQuery(year: year, scope: scope, excludingSystemCategories: excludingSystemCategories))
        if let failure { throw failure }
        if let transactions { return await transactions.monthlySummaries(year: year) }
        return summaries.filter { $0.month.year == year }
    }

    public func householdShares(month: CalendarMonth) async throws -> [HouseholdShare] {
        shareQueries.append(month)
        if let failure { throw failure }
        if let sharesFailure { throw sharesFailure }
        return shares
    }

    /// 跟後端一樣依視角組合兩層(上游 ADR 0046,測試用的替身):公帳視角只看公帳層、私帳視角只看私帳層、全部是兩層相加;
    /// 已花用建構時指定的值，沒有就用這個視角的分類支出;有效總預算是手動總預算與分類合計取大者。
    public func budgets(month: CalendarMonth, scope: ViewScope) async throws -> BudgetOverview {
        if let loadDelay { try await Task.sleep(for: loadDelay) }
        budgetQueries.append(BudgetQuery(month: month, scope: scope))
        if let failure { throw failure }
        func amount(_ target: BudgetTarget) -> (personal: Money, shared: Money, total: Money) {
            let personal = scope == .household ? .zero : personalBudgets[target] ?? .zero
            let shared = scope == .personal ? .zero : sharedBudgets[target] ?? .zero
            return (personalBudgets[target] ?? .zero, sharedBudgets[target] ?? .zero, personal + shared)
        }
        let spending = expensesByScope[scope] ?? []
        let budgets = TransactionCategory.expenseCategories.compactMap { category -> Budget? in
            let layers = amount(.category(category))
            guard layers.total > .zero else { return nil }
            let spent = spentOverrides[category] ?? spending.first { $0.category == category }?.total ?? .zero
            return Budget(
                category: category, amount: layers.total, spent: spent, isOver: spent > layers.total,
                personalAmount: layers.personal, sharedAmount: layers.shared
            )
        }
        let total = amount(.monthlyTotal)
        let categorySum = budgets.reduce(Money.zero) { $0 + $1.amount }
        let effective = max(total.total, categorySum)
        let spent = spending.reduce(Money.zero) { $0 + $1.total }
        return BudgetOverview(budgets: budgets, summary: BudgetSummary(
            manualTotal: total.total, personalManualTotal: total.personal, sharedManualTotal: total.shared,
            categoryBudgetSum: categorySum, effectiveTotal: effective, totalSpent: spent,
            remaining: max(.zero, effective - spent), isOver: effective > .zero && spent > effective
        ))
    }

    /// 跟後端一樣新增或調整這一層的常駐預算。
    public func setBudget(_ amount: Money, for target: BudgetTarget, isShared: Bool) async throws {
        if let setGate { await setGate.pass() }
        if let failure { throw failure }
        setBudgets.append(SetBudget(target: target, amount: amount, isShared: isShared))
        if isShared { sharedBudgets[target] = amount } else { personalBudgets[target] = amount }
        if case .category(let category) = target { spentOverrides[category] = nil }
    }

    public func clearBudget(_ target: BudgetTarget, isShared: Bool) async throws {
        if let setGate { await setGate.pass() }
        if let failure { throw failure }
        clearedBudgets.append(ClearedBudget(target: target, isShared: isShared))
        if isShared { sharedBudgets[target] = nil } else { personalBudgets[target] = nil }
    }

    /// 之後的設定與清除先停在這個 gate。
    public func holdBudgetChanges(at gate: Gate?) {
        setGate = gate
    }

    /// 之後的請求都以這個錯誤失敗。
    public func fail(with error: RepositoryError) {
        failure = error
    }

    /// 之後只有公帳代墊統計(`householdShares`)以這個錯誤失敗。
    public func failHouseholdShares(with error: RepositoryError) {
        sharesFailure = error
    }
}
