import Foundation
import MyMoneyDomain
import Observation

/// 預算清單的一列：一個支出分類的已花與預算額度。
public struct BudgetRow: Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        /// 沒有設定預算額度。
        case unset
        case normal
        /// 已花達到預算額度的 80% 以上，但還沒超支。
        case nearLimit
        case over(by: Money)
    }

    public let category: TransactionCategory
    public let budget: Budget?
    /// 已花：有預算額度時用後端的 `spent`,沒有時用這個視角的分類支出(都不含系統分類)。
    public let spent: Money

    public init(category: TransactionCategory, budget: Budget?, fallbackSpent: Money) {
        self.category = category
        self.budget = budget
        spent = budget?.spent ?? fallbackSpent
    }

    public var id: String { category.name }

    /// 超支用後端的 `over`;接近上限是已花達到預算額度的 80%(web 也是在前端算)。
    public var status: Status {
        guard let budget else { return .unset }
        if budget.isOver { return .over(by: spent - budget.amount) }
        return Self.isNearLimit(spent: spent, of: budget.amount) ? .nearLimit : .normal
    }

    /// 已花達到額度的 80%。
    static func isNearLimit(spent: Money, of amount: Money) -> Bool {
        spent.amount * 10 >= amount.amount * 8
    }
}

/// 分類預算的篩選(web 的四顆頁籤)。
public enum BudgetFilter: String, CaseIterable, Hashable, Sendable {
    case all
    case configured
    /// 超支或接近上限(80% 以上)。
    case alert
    case unset

    public var title: String {
        switch self {
        case .all: "全部分類"
        case .configured: "已設預算"
        case .alert: "超支／警戒"
        case .unset: "未設預算"
        }
    }

    func includes(_ row: BudgetRow) -> Bool {
        switch self {
        case .all: true
        case .configured: row.budget != nil
        case .alert: row.status == .nearLimit || { if case .over = row.status { true } else { false } }()
        case .unset: row.budget == nil
        }
    }
}

/// 預算管理的主數字。
public enum BudgetHero: Equatable, Sendable {
    /// 這個視角還沒有任何預算。
    case unset
    /// 本月剩餘可花。
    case remaining(Money)
    /// 已超支多少。
    case over(by: Money)
}

/// 預算管理(上游 ADR 0046、web 的 `/budgets`,#373、#374):從統計頁搬到總覽的功能入口(ADR-0013)。
/// 月份與視角決定看哪一份;預算是常駐預設，每個月沿用。數字都是後端算好的，只有 80% 警戒與百分比在這裡算(web 也是)。
@MainActor
@Observable
public final class BudgetsModel {
    public typealias Phase = LoadPhase

    public var month: CalendarMonth
    public var scope: ViewScope {
        didSet { scopeMemory.save(scope) }
    }
    public var filter: BudgetFilter = .all

    public private(set) var phase: Phase = .loading
    public private(set) var overview: BudgetOverview = .empty
    public private(set) var categoryExpenses: [CategoryExpense] = []

    @ObservationIgnored private let repository: any StatisticsRepository
    @ObservationIgnored private let context: SessionContext
    public var dataVersion: DataVersion { context.dataVersion }
    @ObservationIgnored private var freshness = LoadFreshness<Selection>()

    public struct Selection: Hashable, Sendable {
        public let month: CalendarMonth
        public let scope: ViewScope
    }

    public var reloadKey: ReloadKey<Selection> {
        ReloadKey(scope: Selection(month: month, scope: scope), version: dataVersion.value)
    }

    private var locale: Locale { context.locale }
    private var scopeMemory: ScopeMemory<ViewScope> { ScopeMemory(defaults: context.defaults, key: "budgets.scope") }

    public init(repository: any StatisticsRepository, context: SessionContext) {
        self.repository = repository
        self.context = context
        currentMonth = CalendarMonth(context.today())
        month = currentMonth
        scope = ScopeMemory<ViewScope>(defaults: context.defaults, key: "budgets.scope").load()
    }

    /// 個別參數的寫法(測試與預覽用),轉成 `SessionContext`。
    public convenience init(
        repository: any StatisticsRepository,
        dataVersion: DataVersion,
        defaults: UserDefaults = .standard,
        locale: Locale = .autoupdatingCurrent,
        today: @escaping () -> CalendarDay = { CalendarDay.today() }
    ) {
        self.init(repository: repository, context: SessionContext(dataVersion: dataVersion, defaults: defaults, locale: locale, today: today))
    }

    /// 建立時的本月(台灣時間);月份選擇器的上限是它與所選月份較晚的一個(可以往後看)。
    public let currentMonth: CalendarMonth

    /// 例如「2026年9月」。
    public var monthTitle: String { month.text(locale: locale) }

    public var summary: BudgetSummary { overview.summary }

    /// 全部 16 個支出分類，依固定順序;沒有預算的已花用這個視角的分類支出。
    public var rows: [BudgetRow] {
        BudgetEditorModel.categories.map { category in
            BudgetRow(
                category: category,
                budget: overview.budgets.first { $0.category == category },
                fallbackSpent: categoryExpenses.first { $0.category == category }?.total ?? .zero
            )
        }
    }

    public var filteredRows: [BudgetRow] { rows.filter(filter.includes) }

    /// 篩選的標題加數量，例如「已設預算 (2)」。
    public func title(for filter: BudgetFilter) -> String {
        "\(filter.title) (\(rows.filter(filter.includes).count))"
    }

    /// 篩選沒有項目時的說明。
    public var emptyFilterMessage: String {
        switch filter {
        case .all: "沒有支出分類"
        case .configured: "還沒有替任何分類設定預算"
        case .alert: "沒有分類達到 80% 或超支"
        case .unset: "所有分類都設定了預算"
        }
    }

    /// 主數字：本月剩餘可花，或超支多少;沒有預算是 `unset`。
    public var hero: BudgetHero {
        guard summary.effectiveTotal > .zero else { return .unset }
        return summary.isOver ? .over(by: summary.totalSpent - summary.effectiveTotal) : .remaining(summary.remaining)
    }

    /// 每月總預算的進度狀態(與分類同一套三段)。
    public var totalStatus: BudgetRow.Status {
        guard summary.effectiveTotal > .zero else { return .unset }
        if summary.isOver { return .over(by: summary.totalSpent - summary.effectiveTotal) }
        return BudgetRow.isNearLimit(spent: summary.totalSpent, of: summary.effectiveTotal) ? .nearLimit : .normal
    }

    /// 有效總預算依據：手動每月總預算或分類預算合計。
    public var basisText: String { summary.followsManualTotal ? "依每月總預算" : "依分類預算合計" }

    /// 「已花 $1,250 / $1,100(114%)」。
    public var usageText: String {
        "已花 \(summary.totalSpent.formatted()) / \(summary.effectiveTotal.formatted())(\(usagePercent)%)"
    }

    /// 已花佔有效總預算的百分比(四捨五入到整數，跟 web 一樣)。
    public var usagePercent: Int {
        guard summary.effectiveTotal > .zero else { return 0 }
        let ratio = (summary.totalSpent.amount / summary.effectiveTotal.amount * 100 as NSDecimalNumber).doubleValue
        return Int(ratio.rounded())
    }

    /// 進度條的比例(超過 1 卡在 1)。
    public var usageFraction: Double { min(Double(usagePercent) / 100, 1) }

    public func load() async {
        let key = reloadKey
        let (month, scope) = (month, scope)
        do {
            async let budgets = repository.budgets(month: month, scope: scope)
            async let expenses = repository.categoryExpenses(month: month, scope: scope)
            let (loadedBudgets, loadedExpenses) = try await (budgets, expenses)
            guard !Task.isCancelled, month == self.month, scope == self.scope else { return }
            overview = loadedBudgets
            categoryExpenses = loadedExpenses
            freshness.markLoaded(key)
            phase = .loaded
        } catch {
            guard !Task.isCancelled, month == self.month, scope == self.scope else { return }
            phase = .failure(error)
        }
    }

    public func refreshIfStale() async {
        guard freshness.isStale(reloadKey) else { return }
        await load()
    }

    /// 設定預算的 sheet(分類或每月總預算)。全部視角預設個人私帳、可以改;單一視角固定那一層(web 的 `openBudgetDialog`)。
    public func makeEditor(for target: BudgetTarget) -> BudgetEditorModel {
        BudgetEditorModel(
            target: target, overview: overview, scope: scope, repository: repository, dataVersion: dataVersion
        )
    }
}

/// 設定預算額度的 sheet(上游 ADR 0046):常駐預設、公帳或私帳一層、可以清除。
@MainActor
@Observable
public final class BudgetEditorModel: Submitting {
    /// 可以設定預算的是全部支出分類(16 種)。
    public static let categories = TransactionCategory.expenseCategories

    /// 分類預算時是所選的分類;每月總預算時不用。換分類時帶入那個分類這一層的額度。
    public var category: TransactionCategory {
        didSet { if oldValue != category { prefill() } }
    }
    /// 歸屬：家庭公帳是 `true`。換歸屬時帶入那一層的額度。
    public var isShared: Bool {
        didSet { if oldValue != isShared { prefill() } }
    }
    public var amountText = ""
    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    /// 每月總預算(不是分類預算)。
    public let isMonthlyTotal: Bool
    /// 只有全部視角可以選歸屬。
    public let canChooseOwnership: Bool

    @ObservationIgnored private let overview: BudgetOverview
    @ObservationIgnored private let scope: ViewScope
    @ObservationIgnored private let repository: any StatisticsRepository
    @ObservationIgnored private let dataVersion: DataVersion

    init(
        target: BudgetTarget, overview: BudgetOverview, scope: ViewScope, repository: any StatisticsRepository, dataVersion: DataVersion
    ) {
        switch target {
        case .category(let category):
            self.category = category
            isMonthlyTotal = false
        case .monthlyTotal:
            category = Self.categories[0]
            isMonthlyTotal = true
        }
        isShared = scope == .household
        canChooseOwnership = scope == .all
        self.overview = overview
        self.scope = scope
        self.repository = repository
        self.dataVersion = dataVersion
        prefill()
    }

    public var target: BudgetTarget { isMonthlyTotal ? .monthlyTotal : .category(category) }

    public var title: String { isMonthlyTotal ? "設定每月總預算" : "設定 \(category.name) 的預算" }

    /// 這一層目前的額度;沒有設是 0。
    private var existingAmount: Money {
        if isMonthlyTotal {
            return isShared ? overview.summary.sharedManualTotal : overview.summary.personalManualTotal
        }
        guard let budget = overview.budgets.first(where: { $0.category == category }) else { return .zero }
        return isShared ? budget.sharedAmount : budget.personalAmount
    }

    /// 這一層有預算時才能清除。
    public var canClear: Bool { existingAmount > .zero }

    /// 帶入這一層原本的額度;沒有時分類預設 5000、每月總預算預設 30000(跟 web 一樣)。
    private func prefill() {
        let existing = existingAmount
        amountText = existing > .zero ? "\(existing.amount)" : (isMonthlyTotal ? "30000" : "5000")
    }

    private var targetName: String { isMonthlyTotal ? "每月總預算" : "「\(category.name)」的" }

    /// 清除前的確認，例如「確定要清除「餐飲」的個人私帳預算嗎？」。
    public var clearConfirmation: String {
        let layer = OwnershipName.title(isShared: isShared)
        return isMonthlyTotal ? "確定要清除\(layer)的每月總預算嗎？" : "確定要清除\(targetName)\(layer)預算嗎？"
    }

    /// 儲存;成功時回傳 `true`(sheet 關閉)並遞增資料版本。接受任何正整數(parity 刻意偏離第 4 項)。
    public func save() async -> Bool {
        errorMessage = nil
        guard let amount = positiveAmount(amountText, label: "預算") else { return false }
        let (target, isShared) = (target, isShared)
        guard await submitting(failure: "預算設定失敗", {
            try await repository.setBudget(amount, for: target, isShared: isShared)
        }) != nil else { return false }
        dataVersion.bump()
        return true
    }

    /// 清除這一層的預算;成功時回傳 `true` 並遞增資料版本。
    public func clear() async -> Bool {
        errorMessage = nil
        let (target, isShared) = (target, isShared)
        guard await submitting(failure: "清除預算失敗", {
            try await repository.clearBudget(target, isShared: isShared)
        }) != nil else { return false }
        dataVersion.bump()
        return true
    }
}
