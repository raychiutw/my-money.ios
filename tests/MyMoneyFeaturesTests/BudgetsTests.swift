import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 預算管理(上游 ADR 0046、web 的 `/budgets`,#373、#374):從統計頁搬到總覽的功能入口。
@MainActor
@Suite("預算管理")
struct BudgetsTests {
    private let september = CalendarMonth(year: 2026, month: 9)

    private func loaded(
        _ repository: InMemoryStatisticsRepository? = nil,
        scope: ViewScope = .all,
        dataVersion: DataVersion = DataVersion(),
        defaults: UserDefaults = .isolated()
    ) async -> (BudgetsModel, InMemoryStatisticsRepository) {
        let repository = repository ?? InMemoryStatisticsRepository.sample(month: september)
        let model = BudgetsModel(
            repository: repository, dataVersion: dataVersion, defaults: defaults,
            locale: Locale(identifier: "zh_Hant_TW"), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        model.scope = scope
        await model.load()
        return (model, repository)
    }

    @Test("月份預設本月(台灣時間),系統格式「2026年9月」;視角預設全部，選過的記住")
    func defaults() async {
        let defaults = UserDefaults.isolated()
        let (model, _) = await loaded(defaults: defaults)
        #expect(model.month == september)
        #expect(model.currentMonth == september)
        #expect(model.monthTitle == "2026年9月")

        model.scope = .household
        let again = BudgetsModel(
            repository: InMemoryStatisticsRepository.sample(month: september), dataVersion: DataVersion(), defaults: defaults,
            today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        #expect(again.scope == .household)
    }

    @Test("依所選的月份與視角查詢預算與這個視角的分類支出")
    func queries() async {
        let repository = InMemoryStatisticsRepository.sample(month: september)
        let model = BudgetsModel(
            repository: repository, dataVersion: DataVersion(), defaults: .isolated(), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        let december = CalendarMonth(year: 2026, month: 12)
        model.month = december
        model.scope = .personal

        await model.load()

        #expect(await repository.budgetQueries == [.init(month: december, scope: .personal)])
        #expect(await repository.categoryQueries == [.init(month: december, scope: .personal)])
    }

    @Test("列出全部 16 個支出分類，依固定順序;沒有預算的已花用這個視角的分類支出")
    func rows() async throws {
        let (model, _) = await loaded()

        #expect(model.rows.map(\.category) == TransactionCategory.expenseCategories)
        let rows = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.category.name, $0) })
        #expect(rows["餐飲"]?.status == .over(by: Money(20)))
        #expect(rows["購物"]?.status == .nearLimit)
        #expect(rows["交通"]?.status == .unset)
        #expect(rows["交通"]?.spent == Money(250))
        #expect(rows["寵物毛孩"]?.spent == .zero)
    }

    @Test("分類篩選：全部分類、已設預算、超支／警戒(80% 以上)、未設預算，各附數量")
    func filters() async {
        let (model, _) = await loaded()

        #expect(BudgetFilter.allCases.map { model.title(for: $0) } == ["全部分類 (16)", "已設預算 (2)", "超支／警戒 (2)", "未設預算 (14)"])
        #expect(model.filter == .all)
        model.filter = .alert
        #expect(model.filteredRows.map(\.category.name) == ["餐飲", "購物"])
        model.filter = .unset
        #expect(model.filteredRows.count == 14)
        #expect(!model.filteredRows.contains { $0.category == .dining })
    }

    @Test("篩選沒有項目時的說明")
    func emptyFilterMessage() async {
        let (model, _) = await loaded(InMemoryStatisticsRepository(
            expensesByScope: [:], summaries: [], shares: [], budgets: []
        ))
        model.filter = .configured
        #expect(model.filteredRows.isEmpty)
        #expect(model.emptyFilterMessage == "還沒有替任何分類設定預算")
        model.filter = .alert
        #expect(model.emptyFilterMessage == "沒有分類達到 80% 或超支")
    }

    @Test("總預算：依分類預算合計;已花超過時主數字是超支金額")
    func overTotal() async {
        let (model, _) = await loaded()

        #expect(model.summary.effectiveTotal == Money(1100))
        #expect(model.summary.totalSpent == Money(1250))
        #expect(model.hero == .over(by: Money(150)))
        #expect(model.totalStatus == .over(by: Money(150)))
        #expect(model.basisText == "依分類預算合計")
        #expect(model.usageText == "已花 $1,250 / $1,100(114%)")
    }

    @Test("有手動每月總預算而且不小於分類合計時依它;主數字是本月剩餘可花")
    func manualTotal() async {
        let repository = InMemoryStatisticsRepository(
            expensesByScope: [.all: [CategoryExpense(category: .dining, total: Money(250))]], summaries: [], shares: [],
            budgets: [Budget(category: .dining, amount: Money(1000), spent: Money(250), isOver: false)],
            personalMonthlyTotal: Money(30000)
        )
        let (model, _) = await loaded(repository)

        #expect(model.hero == .remaining(Money(29750)))
        #expect(model.totalStatus == .normal)
        #expect(model.basisText == "依每月總預算")
        #expect(model.usageText == "已花 $250 / $30,000(1%)")
    }

    @Test("這個視角沒有任何預算時：尚未設定")
    func noBudget() async {
        let (model, _) = await loaded(scope: .household)

        #expect(model.summary.effectiveTotal == .zero)
        #expect(model.hero == .unset)
        #expect(model.totalStatus == .unset)
        #expect(model.title(for: .configured) == "已設預算 (0)")
    }

    @Test("資料版本改變後重抓")
    func refreshesOnDataVersionChange() async {
        let dataVersion = DataVersion()
        let (model, repository) = await loaded(dataVersion: dataVersion)
        let fetches = await repository.budgetQueries.count

        await model.refreshIfStale()
        #expect(await repository.budgetQueries.count == fetches)

        dataVersion.bump()
        await model.refreshIfStale()
        #expect(await repository.budgetQueries.count > fetches)
    }

    @Test("載入失敗時顯示錯誤")
    func failure() async {
        let repository = InMemoryStatisticsRepository.sample(month: september)
        await repository.fail(with: .rejected("伺服器忙碌"))
        let (model, _) = await loaded(repository)

        #expect(model.phase == .failed("伺服器忙碌"))
    }

    @Test("已花未達 80% 時是正常", arguments: [(7999, BudgetRow.Status.normal), (8000, .nearLimit), (10000, .nearLimit)])
    func nearLimitThreshold(spent: Int, expected: BudgetRow.Status) {
        let row = BudgetRow(
            category: .dining,
            budget: Budget(category: .dining, amount: Money(10000), spent: Money(Decimal(spent)), isOver: false),
            fallbackSpent: .zero
        )

        #expect(row.status == expected)
    }
}

@MainActor
@Suite("設定預算額度(常駐、兩層、每月總預算、清除)")
struct BudgetEditorTests {
    private let september = CalendarMonth(year: 2026, month: 9)

    private func editor(
        for target: BudgetTarget, scope: ViewScope = .all, repository: InMemoryStatisticsRepository? = nil
    ) async -> (BudgetEditorModel, InMemoryStatisticsRepository, DataVersion) {
        let repository = repository ?? InMemoryStatisticsRepository.sample(month: september)
        let dataVersion = DataVersion()
        let model = BudgetsModel(
            repository: repository, dataVersion: dataVersion, defaults: .isolated(), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        model.scope = scope
        await model.load()
        return (model.makeEditor(for: target), repository, dataVersion)
    }

    @Test("全部視角：歸屬預設個人私帳、可以改;帶入這一層原本的額度，沒有時預設 5000;換歸屬時改帶那一層的")
    func allScopeLayers() async {
        let (editor, _, _) = await editor(for: .category(.dining))

        #expect(editor.title == "設定 餐飲 的預算")
        #expect(editor.canChooseOwnership)
        #expect(!editor.isShared)
        #expect(editor.amountText == "100")
        #expect(editor.canClear)

        editor.isShared = true
        #expect(editor.amountText == "5000")
        #expect(!editor.canClear, "家庭公帳這一層沒有預算，沒有東西可以清")
    }

    @Test("家庭公帳視角固定公帳、個人私帳視角固定私帳，不能改")
    func singleScopeFixesOwnership() async {
        let (household, _, _) = await editor(for: .category(.dining), scope: .household)
        #expect(household.isShared)
        #expect(!household.canChooseOwnership)

        let (personal, _, _) = await editor(for: .category(.dining), scope: .personal)
        #expect(!personal.isShared)
        #expect(!personal.canChooseOwnership)
    }

    @Test("換分類時帶入那個分類這一層的額度")
    func switchingCategory() async {
        let (editor, _, _) = await editor(for: .category(.dining))
        editor.category = TransactionCategory("購物")
        #expect(editor.title == "設定 購物 的預算")
        #expect(editor.amountText == "1000")
        editor.category = TransactionCategory("交通")
        #expect(editor.amountText == "5000")
        #expect(BudgetEditorModel.categories == TransactionCategory.expenseCategories)
    }

    @Test("每月總預算：標題「設定每月總預算」,沒有時預設 30000,沒有分類格")
    func monthlyTotal() async {
        let (editor, _, _) = await editor(for: .monthlyTotal)

        #expect(editor.title == "設定每月總預算")
        #expect(editor.isMonthlyTotal)
        #expect(editor.amountText == "30000")
        #expect(!editor.canClear)
    }

    @Test("金額要是正數", arguments: ["", "0", "-100", "abc", "1,000", "12.5"])
    func amountMustBePositive(amount: String) async {
        let (editor, repository, _) = await editor(for: .category(.dining))
        editor.amountText = amount

        #expect(!(await editor.save()))

        #expect(editor.errorMessage == "請輸入有效的預算")
        #expect(await repository.setBudgets.isEmpty)
    }

    @Test("儲存：設定所選分類這一層的常駐預算，成功後資料版本遞增")
    func save() async {
        let (editor, repository, dataVersion) = await editor(for: .category(.dining))
        editor.category = TransactionCategory("交通")
        editor.isShared = true
        editor.amountText = "3333"

        #expect(await editor.save())

        #expect(await repository.setBudgets == [.init(target: .category(TransactionCategory("交通")), amount: Money(3333), isShared: true)])
        #expect(dataVersion.value == 1)
    }

    @Test("儲存每月總預算")
    func saveMonthlyTotal() async {
        let (editor, repository, _) = await editor(for: .monthlyTotal)
        editor.amountText = "28000"

        #expect(await editor.save())

        #expect(await repository.setBudgets == [.init(target: .monthlyTotal, amount: Money(28000), isShared: false)])
    }

    @Test("清除這一層的預算，成功後資料版本遞增")
    func clear() async {
        let (editor, repository, dataVersion) = await editor(for: .category(.dining))

        #expect(editor.clearConfirmation == "確定要清除「餐飲」的個人私帳預算嗎？")
        #expect(await editor.clear())

        #expect(await repository.clearedBudgets == [.init(target: .category(.dining), isShared: false)])
        #expect(dataVersion.value == 1)
    }

    @Test("送出期間停用儲存與清除;後端拒絕時照顯示訊息")
    func submittingAndFailure() async {
        let repository = InMemoryStatisticsRepository.sample(month: september)
        let (editor, _, dataVersion) = await editor(for: .category(.dining), repository: repository)
        let gate = Gate()
        await repository.holdBudgetChanges(at: gate)

        let saving = Task { await editor.save() }
        await gate.waitUntilReached()
        #expect(editor.isSaving)
        await repository.fail(with: .rejected("權限不足"))
        await gate.open()

        #expect(!(await saving.value))
        #expect(!editor.isSaving)
        #expect(editor.errorMessage == "權限不足")
        #expect(dataVersion.value == 0)
    }
}
