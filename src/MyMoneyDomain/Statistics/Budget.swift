/// 預算額度(Budget,上游 ADR 0046):一個支出分類每月的支出上限。
/// 分家庭公帳與個人私帳兩層：公帳預算全家共用、任何成員都能調整;私帳預算只有本人看得到。
/// 設定一次就是常駐預設，每個月沿用;可以清除。這裡是某個月份、某個視角下的結果(全部視角是兩層相加)。
public struct Budget: Hashable, Sendable {
    public let category: TransactionCategory
    /// 這個視角的預算額度(全部視角是公帳加私帳)。
    public let amount: Money
    /// 已花：這個視角當月該分類的日常消費，不含系統分類(後端算好)。
    public let spent: Money
    /// 超支：已花超過預算額度(後端算好)。
    public let isOver: Bool
    /// 個人私帳這一層的額度;沒有設是 0。
    public let personalAmount: Money
    /// 家庭公帳這一層的額度;沒有設是 0。
    public let sharedAmount: Money

    public init(
        category: TransactionCategory, amount: Money, spent: Money, isOver: Bool,
        personalAmount: Money? = nil, sharedAmount: Money = .zero
    ) {
        self.category = category
        self.amount = amount
        self.spent = spent
        self.isOver = isOver
        self.personalAmount = personalAmount ?? amount
        self.sharedAmount = sharedAmount
    }
}

/// 每月總預算的摘要(上游 ADR 0046 的 `summary`),全部由後端算好。
public struct BudgetSummary: Hashable, Sendable {
    /// 手動設定的每月總預算(這個視角);沒設是 0。
    public let manualTotal: Money
    /// 個人私帳、家庭公帳兩層各自手動設定的每月總預算。
    public let personalManualTotal: Money
    public let sharedManualTotal: Money
    /// 各分類預算的合計。
    public let categoryBudgetSum: Money
    /// 每月有效總預算：手動總預算與分類預算合計取大者。
    public let effectiveTotal: Money
    /// 本月日常消費已花(不含系統分類)。
    public let totalSpent: Money
    /// 本月剩餘可花(最小 0)。
    public let remaining: Money
    /// 已花超過有效總預算。
    public let isOver: Bool

    public init(
        manualTotal: Money = .zero, personalManualTotal: Money = .zero, sharedManualTotal: Money = .zero,
        categoryBudgetSum: Money, effectiveTotal: Money, totalSpent: Money, remaining: Money, isOver: Bool
    ) {
        self.manualTotal = manualTotal
        self.personalManualTotal = personalManualTotal
        self.sharedManualTotal = sharedManualTotal
        self.categoryBudgetSum = categoryBudgetSum
        self.effectiveTotal = effectiveTotal
        self.totalSpent = totalSpent
        self.remaining = remaining
        self.isOver = isOver
    }

    /// 有效總預算是依手動總預算(手動總預算不小於分類合計);否則依分類預算合計。
    public var followsManualTotal: Bool { manualTotal > .zero && manualTotal >= categoryBudgetSum }

    public static let zero = BudgetSummary(categoryBudgetSum: .zero, effectiveTotal: .zero, totalSpent: .zero, remaining: .zero, isOver: false)
}

/// 某個月份、某個視角的預算：各分類的預算額度加每月總預算摘要。
public struct BudgetOverview: Hashable, Sendable {
    public let budgets: [Budget]
    public let summary: BudgetSummary

    public init(budgets: [Budget], summary: BudgetSummary) {
        self.budgets = budgets
        self.summary = summary
    }

    public static let empty = BudgetOverview(budgets: [], summary: .zero)
}

/// 要設定或清除的預算：某個支出分類，或每月總預算。
public enum BudgetTarget: Hashable, Sendable {
    case category(TransactionCategory)
    /// 每月總預算(後端的虛擬分類 `__TOTAL__`,只在翻譯層出現)。
    case monthlyTotal
}
