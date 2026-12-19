import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("總覽:淨可用餘額的組成、數字磚的明細與功能入口格(#178)")
struct OverviewEntriesTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let defaults: UserDefaults

    init() {
        let suite = "OverviewEntriesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    /// 後端算好的資金指標:現金 1,500、活存帳戶 50,000、待繳 20,000 + 8,500、週期支出每月平均 14,000、每月預留 5,200。
    private var summary: BalanceSummary {
        BalanceSummary(
            cashTotal: Money(1500), bankBalanceTotal: Money(50000), billedDebtTotal: Money(20000), unbilledDebtTotal: Money(8500),
            availableBalance: Money(23000), monthlyAmortization: Money(14000), monthlySavingsReserve: Money(5200),
            disposableCash: Money(3800)
        )
    }

    private struct Sources {
        var accounts: InMemoryAccountRepository
        var transactions: InMemoryTransactionRepository
        var statistics: InMemoryStatisticsRepository
        var goals: InMemorySavingsGoalRepository
        var forecast: InMemoryForecastRepository?
    }

    private func sources() -> Sources {
        Sources(
            accounts: InMemoryAccountRepository(accounts: [.cash(SampleAccounts.wallet)] + SampleAccounts.all, summary: summary),
            transactions: InMemoryTransactionRepository(transactions: SampleTransactions.make(today: today)),
            statistics: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            goals: .sample(),
            forecast: .sample(today: today)
        )
    }

    private func model(_ sources: Sources) -> OverviewModel {
        OverviewModel(
            accounts: sources.accounts, transactions: sources.transactions, statistics: sources.statistics, goals: sources.goals,
            forecast: sources.forecast, dataVersion: DataVersion(), defaults: defaults, today: { today },
            locale: Locale(identifier: "zh_Hant_TW")
        )
    }

    private func loaded(_ sources: Sources? = nil) async -> OverviewModel {
        let overview = model(sources ?? self.sources())
        await overview.load()
        return overview
    }

    private func entry(_ destination: OverviewEntry.Destination, in overview: OverviewModel) throws -> OverviewEntry {
        try #require(overview.entries.first { $0.destination == destination })
    }

    // MARK: 淨可用餘額的組成

    @Test("入口格數只有一個來源:骨架與真實畫面都用它(#201)")
    func entryCountHasOneSource() async {
        let overview = await loaded()
        #expect(OverviewEntry.Destination.allCases.count == overview.entries.count)
        #expect(OverviewEntry.Destination.allCases.count == 4)
    }

    @Test("淨可用餘額底下一行組成:現金＋活存帳戶−信用卡待繳,全是後端的值;載入前沒有")
    func composition() async {
        let overview = model(sources())
        #expect(overview.compositionText == nil)

        await overview.load()

        #expect(overview.compositionText == "現金 $1,500 ＋ 活存帳戶 $50,000 − 信用卡待繳 $28,500")
        #expect(overview.compositionSpokenText == "現金 1,500 元，加活存帳戶 50,000 元，減信用卡待繳 28,500 元")
        #expect(overview.compositionParts == ["現金 $1,500", "＋ 活存帳戶 $50,000", "− 信用卡待繳 $28,500"], "放不下時一段一行")
    }

    // MARK: 數字磚的兩行明細

    @Test("可支配現金的組成照後端：有預留金帳戶、不足平攤與剩餘預算時多列這些項目(扣掉的項目都列出來，主數字才對得上)")
    func disposableCompositionWithReserveAndBudget() async throws {
        var sources = sources()
        sources.accounts = InMemoryAccountRepository(
            accounts: [.cash(SampleAccounts.wallet)] + SampleAccounts.all,
            summary: BalanceSummary(
                cashTotal: Money(1500), bankBalanceTotal: Money(50000), mainBankBalanceTotal: Money(42000), reserveBalanceTotal: Money(8000),
                billedDebtTotal: Money(20000), unbilledDebtTotal: Money(8500), availableBalance: Money(23000),
                monthlyAmortization: Money(14000), baseRecurringReserveThisMonth: Money(9000), catchupMonthlyAdd: Money(3500),
                recurringReserveThisMonth: Money(12500), monthlySavingsReserve: Money(5200),
                monthlyBudget: Money(10000), monthSpent: Money(7000), remainingBudget: Money(3000), disposableCash: Money(-5700)
            )
        )
        let overview = await loaded(sources)

        let tile = try #require(overview.summaryTiles.first)
        #expect(tile.details == ["預留金 $8,000", "本月預留 $9,000", "不足平攤 $3,500", "目標預留 $5,200", "預算剩餘 $3,000"])
        #expect(tile.spokenDetails == "預留金帳戶 8,000 元，週期支出本月預留 9,000 元，不足平攤 3,500 元，儲蓄目標每月預留 5,200 元，本月剩餘預算 3,000 元")
    }

    @Test("可支配現金:本月預留與目標預留(不足平攤為 0 時不列);當月淨收支:收入與支出;信用卡待繳:張數與最近的繳款日")
    func tileDetails() async {
        let overview = await loaded()

        let tiles = overview.summaryTiles
        #expect(tiles.map(\.details) == [
            ["本月預留 $14,000", "目標預留 $5,200"],
            ["收入 +$45,000", "支出 −$1,250"],
            ["2 張卡", "最近 5 日繳"],
        ])
        #expect(tiles.map(\.spokenDetails) == [
            "週期支出本月預留 14,000 元，儲蓄目標每月預留 5,200 元",
            "收入 45,000 元，支出 1,250 元",
            "2 張信用卡，最近 5 日繳款",
        ])
    }

    @Test("最近的繳款日從今天算起:今天(含)以後最小的那一天;都過了就是下個月最小的那一天")
    func nearestDueDay() async {
        let overview = model(sources())
        // 今天是 28 號:繳款日 5 與 20 都過了，下個月的 5 日最近。
        await overview.load()
        #expect(overview.summaryTiles[2].details.last == "最近 5 日繳")

        // 換成 6 號:5 日過了、20 日最近。
        let source = sources()
        let early = OverviewModel(
            accounts: source.accounts, transactions: source.transactions, statistics: source.statistics, goals: source.goals,
            dataVersion: DataVersion(), defaults: defaults, today: { CalendarDay(year: 2026, month: 9, day: 6) },
            locale: Locale(identifier: "zh_Hant_TW")
        )
        await early.load()
        #expect(early.summaryTiles[2].details.last == "最近 20 日繳")
    }

    @Test("沒有信用卡時:信用卡待繳磚寫「沒有信用卡」，沒有繳款日那行;沒有設定繳款日只寫張數")
    func tileDetailsWithoutCards() async {
        var empty = sources()
        empty.accounts = InMemoryAccountRepository(accounts: [.bank(SampleAccounts.savings)], summary: .zero)
        let overview = await loaded(empty)
        #expect(overview.summaryTiles[2].details == ["沒有信用卡"])

        var noDueDay = sources()
        let card = CreditCard(
            id: AccountID("no-due-day"), name: "沒有繳款日", colorHex: "#FFD4A0", billedDebt: Money(100), unbilledDebt: .zero,
            creditLimit: nil, statementDay: nil, paymentDueDay: nil
        )
        noDueDay.accounts = InMemoryAccountRepository(accounts: [.creditCard(card)], summary: summary)
        let withoutDay = await loaded(noDueDay)
        #expect(withoutDay.summaryTiles[2].details == ["1 張卡"])
    }

    // MARK: 功能入口

    @Test("入口 4 格(tab 已有的功能不放;預算管理從統計頁搬來，ADR-0013),順序:週期收支、儲蓄目標、現金流預測、預算管理")
    func entryOrder() async {
        let overview = await loaded()

        #expect(overview.entries.map(\.destination) == [.recurring, .goals, .forecast, .budgets])
        #expect(overview.entries.map(\.title) == ["週期收支", "儲蓄目標", "現金流預測", "預算管理"])
        #expect(Set(overview.entries.map(\.symbolName)).count == 4, "每個入口一個不同的圖示")
    }

    @Test("預算管理：超支時寫超支金額、用警示色;還有剩寫剩餘;這個視角沒有預算寫「尚未設定」")
    func budgetsEntry() async throws {
        let over = await loaded()
        let overEntry = try entry(.budgets, in: over)
        #expect(overEntry.value == "超支 $150")
        #expect(overEntry.isWarning)
        #expect(overEntry.spokenText == "預算管理，本月超支 150 元")

        var withTotal = sources()
        withTotal.statistics = InMemoryStatisticsRepository(
            expensesByScope: [.all: [CategoryExpense(category: .dining, total: Money(250))]], summaries: [], shares: [],
            budgets: [Budget(category: .dining, amount: Money(1000), spent: Money(250), isOver: false)]
        )
        let remaining = try entry(.budgets, in: await loaded(withTotal))
        #expect(remaining.value == "剩餘 $750")
        #expect(!remaining.isWarning)
        #expect(remaining.spokenText == "預算管理，本月剩餘 750 元")

        var none = sources()
        none.statistics = InMemoryStatisticsRepository(expensesByScope: [:], summaries: [], shares: [], budgets: [])
        #expect(try entry(.budgets, in: await loaded(none)).value == "尚未設定")
    }

    @Test("每格一個關鍵數字,都來自既有的後端值")
    func entryValues() async {
        let overview = await loaded()

        #expect(overview.entries.map(\.value) == [
            "每月平均 $14,000",
            "已存 $4,000・2.5%",
            "最低 $53,440・10月5日",
            "超支 $150",
        ])
    }

    @Test("VoiceOver 念「名稱,關鍵數字」,金額念成「X 元」;沒有數字時只念名稱")
    func entrySpokenText() async throws {
        let overview = await loaded()

        #expect(try entry(.recurring, in: overview).spokenText == "週期收支，\(Terms.expenseAmortization) 14,000 元")
        #expect(try entry(.forecast, in: overview).spokenText == "現金流預測，最低 53,440 元，10月5日")

        var missing = sources()
        missing.forecast = nil
        let withoutForecast = await loaded(missing)
        #expect(try entry(.forecast, in: withoutForecast).spokenText == "現金流預測")
    }

    // MARK: 每一項獨立失敗

    @Test("儲蓄目標載入失敗:只有那一格沒有數字")
    func goalsFailure() async throws {
        let failing = sources()
        await failing.goals.fail(with: .rejected("壞了"))
        let overview = await loaded(failing)

        #expect(overview.phase == .loaded)
        #expect(try entry(.goals, in: overview).value == nil)
        #expect(try entry(.recurring, in: overview).value == "每月平均 $14,000")
        #expect(try entry(.forecast, in: overview).value != nil)
    }

    @Test("預測載入失敗:只有那一格沒有數字(走勢圖也沒有)")
    func forecastFailure() async throws {
        let failing = sources()
        await failing.forecast?.fail(with: .rejected("壞了"))
        let overview = await loaded(failing)

        #expect(overview.phase == .loaded)
        #expect(try entry(.forecast, in: overview).value == nil)
        #expect(overview.forecastTrend == nil)
        #expect(try entry(.goals, in: overview).value == "已存 $4,000・2.5%")
    }

    @Test("儲蓄目標還沒有任何目標時寫「尚無目標」")
    func noGoals() async throws {
        var none = sources()
        none.goals = InMemorySavingsGoalRepository(goals: [])
        #expect(try entry(.goals, in: await loaded(none)).value == "尚無目標")
    }

    // MARK: 不再載入只給被移除入口用的資料

    @Test("首頁不再查本月收支明細筆數,也不再查家庭公帳代墊")
    func noLongerLoadsDataForRemovedEntries() async {
        let source = sources()
        let overview = model(source)

        await overview.load()

        #expect(await source.transactions.queries.isEmpty, "本月筆數只給「記帳」入口用,入口移除後不該再查")
        #expect(await source.statistics.shareQueries.isEmpty, "公帳代墊只給「家庭」入口用,入口移除後不該再查")
    }

    @Test("現金流預測會透支時用警示色")
    func forecastWarning() async throws {
        let negative = CashFlowForecast(
            dailyBalances: [DailyBalance(date: today, balance: Money(-15000))], minBalance: Money(-15000),
            minDate: CalendarDay(year: 2026, month: 10, day: 11), willOverdraft: true, events: []
        )
        var custom = sources()
        custom.forecast = InMemoryForecastRepository(forecast: negative) { amount in
            PurchaseCheck(amount: amount, verdict: .danger, minBalance: .zero, affectedGoalNames: [])
        }
        let forecast = try entry(.forecast, in: await loaded(custom))
        #expect(forecast.isWarning)
        #expect(forecast.value == "最低 −$15,000・10月11日")
        #expect(try !entry(.goals, in: await loaded()).isWarning)
    }
}
