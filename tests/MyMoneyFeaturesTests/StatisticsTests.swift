import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("統計與預算")
struct StatisticsTests {
    private let september = CalendarMonth(year: 2026, month: 9)

    private func loaded(
        _ repository: InMemoryStatisticsRepository? = nil,
        scope: ViewScope = .all,
        dataVersion: DataVersion = DataVersion()
    ) async -> (StatisticsModel, InMemoryStatisticsRepository) {
        let repository = repository ?? InMemoryStatisticsRepository.sample(month: september)
        let model = StatisticsModel(
            repository: repository, dataVersion: dataVersion, defaults: UserDefaults.isolated(), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        model.scope = scope
        await model.load()
        return (model, repository)
    }

    private func share(_ name: String, _ total: Int) -> HouseholdShare {
        HouseholdShare(userID: UserID(name), userName: name, total: Money(Decimal(total)))
    }

    @Test("本月固定是建立時的台灣時間本月，切換月份不影響(月份選擇器的上限用它)")
    func currentMonthStaysWhileSwitching() {
        let model = StatisticsModel(
            repository: InMemoryStatisticsRepository.sample(month: september), dataVersion: DataVersion(),
            defaults: UserDefaults.isolated(),
            today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        model.month = model.month.previous.previous

        #expect(model.currentMonth == september)
        #expect(model.month == CalendarMonth(year: 2026, month: 7))
    }

    @Test("月份預設本月(台灣時間),視角預設全部")
    func defaults() {
        let model = StatisticsModel(
            repository: InMemoryStatisticsRepository.sample(month: september), dataVersion: DataVersion(),
            defaults: UserDefaults.isolated(),
            today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )

        #expect(model.month == september)
        #expect(model.scope == .all)
    }

    /// 系統依地區的格式(DESIGN.md「日期」),跟 DatePicker 的「2026年9月29日」一致，不再是「2026 年 9 月」。
    @Test("月份與年份用系統格式：「2026年9月」「2026年」")
    func monthAndYearTitles() async throws {
        let model = StatisticsModel(
            repository: InMemoryStatisticsRepository.sample(month: september), dataVersion: DataVersion(),
            defaults: UserDefaults.isolated(),
            locale: Locale(identifier: "zh_Hant_TW"), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        await model.load()

        #expect(model.monthTitle == "2026年9月")
        #expect(model.yearTitle == "2026年")

        model.month = CalendarMonth(year: 2027, month: 1)
        #expect(model.monthTitle == "2027年1月")
        #expect(model.yearTitle == "2027年")
    }

    /// 統計頁最上面是超大的當月支出(#120):標題帶月份，切換月份跟著變;數字是環圈各分類的後端合計。
    @Test("主數字的標題是「N月支出」，跟著所選月份;數字是各分類支出的合計")
    func expenseHero() async {
        let model = StatisticsModel(
            repository: InMemoryStatisticsRepository.sample(month: september), dataVersion: DataVersion(),
            defaults: UserDefaults.isolated(),
            locale: Locale(identifier: "zh_Hant_TW"), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        await model.load()

        #expect(model.expenseTitle == "9月支出")
        #expect(model.totalCategoryExpense == model.categoryExpenses.reduce(.zero) { $0 + $1.total })
        model.month = CalendarMonth(year: 2027, month: 1)
        #expect(model.expenseTitle == "1月支出")
    }

    /// web 的收支趨勢永遠是今年(parity 刻意偏離第 12 項)。
    @Test("依所選的月份與視角查詢;收支趨勢帶入所選月份的年份")
    func queries() async {
        let repository = InMemoryStatisticsRepository.sample(month: september)
        let model = StatisticsModel(
            repository: repository, dataVersion: DataVersion(), defaults: UserDefaults.isolated(), today: { CalendarDay(year: 2026, month: 9, day: 28) }
        )
        model.month = CalendarMonth(year: 2025, month: 12)
        model.scope = .household

        await model.load()

        let december = CalendarMonth(year: 2025, month: 12)
        #expect(await repository.categoryQueries == [.init(month: december, scope: .household)])
        // 年度收支趨勢排除系統移轉分類(上游 `5414244`、#372);總覽的當月淨收支不排除(OverviewTests)。
        #expect(await repository.monthlyQueries == [.init(year: 2025, scope: .household, excludingSystemCategories: true)])
        #expect(await repository.shareQueries == [december])
        #expect(await repository.budgetQueries.isEmpty, "預算搬到預算管理(#373),統計頁不再抓")
    }

    @Test("支出分類的合計")
    func categoryTotal() async {
        let (model, _) = await loaded()

        #expect(model.categoryExpenses.map(\.category.name) == ["購物", "交通", "餐飲"])
        #expect(model.totalCategoryExpense == Money(1250))
    }

    /// web 一次列出 8 個支出分類(parity 刻意偏離第 50 項)。
    @Test("公帳代墊款只在家庭或全部視角、而且有資料時顯示", arguments: [
        (ViewScope.all, true), (.household, true), (.personal, false),
    ])
    func householdSharesVisibility(scope: ViewScope, visible: Bool) async {
        let (model, _) = await loaded(scope: scope)

        #expect(model.showsHouseholdShares == visible)
    }

    @Test("沒有公帳代墊款時不顯示")
    func householdSharesHiddenWithoutData() async {
        let (model, _) = await loaded(InMemoryStatisticsRepository.sample(month: september, shares: []))

        #expect(!model.showsHouseholdShares)
    }

    @Test("當月家庭公帳總額與每人的佔比(1 位小數)")
    func householdShareRatios() async {
        let (model, _) = await loaded()

        #expect(model.householdTotal == Money(10000))
        #expect(model.householdShares.map(model.ratioText) == ["60.0%", "40.0%"])
    }

    @Test("剛好兩人：6,000 對 4,000,每人應負擔 5,000,少付的轉 1,000 給多付的")
    func settlementForTwo() {
        let settlement = StatisticsModel.settlement(for: [share("小明", 6000), share("小美", 4000)])

        #expect(settlement == Settlement(perPerson: Money(5000), transfer: .init(from: "小美", to: "小明", amount: Money(1000))))
    }

    @Test("兩人的公帳代墊款一樣多時不用轉帳;不是剛好兩人時沒有分攤建議")
    func settlementEdgeCases() {
        #expect(StatisticsModel.settlement(for: [share("小明", 3000), share("小美", 3000)])
            == Settlement(perPerson: Money(3000), transfer: nil))
        #expect(StatisticsModel.settlement(for: [share("小明", 3000)]) == nil)
        #expect(StatisticsModel.settlement(for: [share("小明", 3000), share("小美", 2000), share("阿公", 1000)]) == nil)
    }

    @Test("應負擔與轉帳金額四捨五入到整數")
    func settlementRounding() {
        let settlement = StatisticsModel.settlement(for: [share("小明", 1001), share("小美", 0)])

        #expect(settlement == Settlement(perPerson: Money(501), transfer: .init(from: "小美", to: "小明", amount: Money(501))))
    }

    @Test("資料版本改變後重抓")
    func refreshesOnDataVersionChange() async {
        let dataVersion = DataVersion()
        let (model, repository) = await loaded(dataVersion: dataVersion)
        let fetches = await repository.shareQueries.count

        await model.refreshIfStale()
        #expect(await repository.shareQueries.count == fetches)

        dataVersion.bump()
        await model.refreshIfStale()
        #expect(await repository.shareQueries.count > fetches)
    }
}
