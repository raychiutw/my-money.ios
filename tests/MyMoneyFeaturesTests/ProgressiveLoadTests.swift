import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 首頁載入慢的對策:次要資料(預測、待報銷總額)很慢時,核心區塊先顯示,次要資料回來再補上,不整頁等最慢的那一支。
/// 起因:prod 實測 `/forecast` 單次後端耗時曾到 34.8 秒,總覽原本要等它才離開載入中。
@MainActor
@Suite("首頁載入:核心區塊先顯示,次要資料後補")
struct ProgressiveLoadTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)

    /// 輪詢等到條件成立(核心區塊在別的任務套用,沒有可等的事件);最多 3 秒。
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("總覽:預測還沒回來時,帳戶與數字已經顯示;預測回來才補上走勢", .timeLimit(.minutes(1)))
    func overviewShowsCoreBlocksBeforeTheForecast() async {
        let forecast = InMemoryForecastRepository.sample(today: today)
        let gate = Gate()
        await forecast.holdLoading(with: gate)
        let suite = "ProgressiveLoadTests-\(UUID().uuidString)"
        let overview = OverviewModel(
            accounts: InMemoryAccountRepository.sample(),
            transactions: InMemoryTransactionRepository(transactions: SampleTransactions.make(today: today)),
            statistics: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            goals: InMemorySavingsGoalRepository.sample(),
            forecast: forecast,
            dataVersion: DataVersion(), defaults: UserDefaults(suiteName: suite)!, today: { today },
            locale: Locale(identifier: "zh_Hant_TW")
        )

        let load = Task { await overview.load() }
        await gate.waitUntilReached()
        let showed = await eventually { overview.phase == .loaded }

        #expect(showed, "預測卡住時,總覽仍停在載入中")
        #expect(overview.forecast == nil)
        #expect(!overview.bankAccounts.isEmpty)

        await gate.open()
        await load.value
        #expect(overview.forecast?.dailyBalances.count == ForecastHorizon.days)
    }

    @Test("帳戶頁(公帳範圍):待報銷總額還沒回來時,帳戶已經顯示;回來才補上橫幅", .timeLimit(.minutes(1)))
    func accountsShowAccountsBeforePendingAdvances() async {
        let households = InMemoryHouseholdRepository.sample(
            advances: [InMemoryHouseholdRepository.myPendingAdvance, InMemoryHouseholdRepository.meiPendingAdvance]
        )
        let gate = Gate()
        await households.holdAdvances(with: gate)
        let model = AccountsModel(
            repository: InMemoryAccountRepository.sample(), dataVersion: DataVersion(), households: households,
            defaults: UserDefaults.isolated()
        )
        model.scope = .household

        let load = Task { await model.load() }
        await gate.waitUntilReached()
        let showed = await eventually { model.phase == .loaded }

        #expect(showed, "待報銷總額卡住時,帳戶頁仍停在載入中")
        #expect(model.pendingAdvanceTotal == nil)
        // 核心區塊顯示的同時就要標記「這個範圍已載入」:橫幅依這個標記判斷,晚寫會讓報銷總額補上時橫幅仍被判定不顯示;
        // 也不該因為次要資料還沒回來就再開一次載入。
        let again = Task { await model.refreshIfStale() }

        await gate.open()
        await again.value
        await load.value
        #expect(await households.advancesCallCount == 1, "次要資料還沒回來時又開了第二次載入")
        #expect(model.pendingAdvanceTotal == Money(850))
        #expect(model.showsPendingAdvanceBanner, "報銷總額補上後橫幅要顯示(橫幅依載入範圍的標記判斷,標記必須在補上之前就寫好)")
    }

    @Test("總覽:預測還沒回來時載入被取消(切 tab),下次回到畫面會再補抓,不會一直缺預測", .timeLimit(.minutes(1)))
    func cancelledSecondaryLoadIsRetriedOnReturn() async {
        let forecast = InMemoryForecastRepository.sample(today: today)
        let gate = Gate()
        await forecast.holdLoading(with: gate)
        let suite = "ProgressiveLoadTests-\(UUID().uuidString)"
        let overview = OverviewModel(
            accounts: InMemoryAccountRepository.sample(),
            transactions: InMemoryTransactionRepository(transactions: SampleTransactions.make(today: today)),
            statistics: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            goals: InMemorySavingsGoalRepository.sample(),
            forecast: forecast,
            dataVersion: DataVersion(), defaults: UserDefaults(suiteName: suite)!, today: { today },
            locale: Locale(identifier: "zh_Hant_TW")
        )

        let load = Task { await overview.refreshIfStale() }
        await gate.waitUntilReached()
        _ = await eventually { overview.phase == .loaded }
        load.cancel()
        await load.value
        #expect(overview.forecast == nil)

        await gate.open()
        await overview.refreshIfStale()

        #expect(overview.forecast != nil, "被取消後回到畫面沒有補抓預測")
    }
}
