import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("總覽：工具列「＋」長按的常用記帳選項(依視角過濾)")
struct OverviewQuickPresetsTests {
    private let today = CalendarDay(year: 2026, month: 12, day: 19)

    private let sharedPreset = QuickEntryPreset(
        id: QuickEntryPresetID("p-shared"),
        name: "超市採買",
        type: .expense,
        category: TransactionCategory("生活"),
        amount: nil,
        note: "",
        isShared: true,
        accountID: nil,
        accountName: nil,
        sortOrder: 0
    )

    private let personalPreset = QuickEntryPreset(
        id: QuickEntryPresetID("p-personal"),
        name: "早餐咖啡",
        type: .expense,
        category: .dining,
        amount: Money(65),
        note: "超商美式",
        isShared: false,
        accountID: SampleAccounts.savings.id,
        accountName: SampleAccounts.savings.name,
        sortOrder: 1
    )

    private func makeModel(
        presets: [QuickEntryPreset] = [],
        dataVersion: DataVersion = DataVersion(),
        defaults: UserDefaults = UserDefaults.isolated()
    ) -> (model: OverviewModel, presetsRepo: InMemoryQuickEntryPresetRepository, dataVersion: DataVersion) {
        let presetsRepo = InMemoryQuickEntryPresetRepository(presets: presets)
        let model = OverviewModel(
            accounts: InMemoryAccountRepository.sample(),
            transactions: InMemoryTransactionRepository(transactions: []),
            statistics: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            goals: InMemorySavingsGoalRepository.sample(),
            quickPresets: presetsRepo,
            context: SessionContext(dataVersion: dataVersion, defaults: defaults, today: { today })
        )
        return (model, presetsRepo, dataVersion)
    }

    @Test("載入後依目前視角過濾常用記帳選項")
    func filtersByScope() async {
        let (model, _, _) = makeModel(presets: [sharedPreset, personalPreset])

        await model.load()
        #expect(model.scope == .all)
        #expect(model.scopedQuickPresets == [sharedPreset, personalPreset])

        model.scope = .household
        #expect(model.scopedQuickPresets == [sharedPreset])

        model.scope = .personal
        #expect(model.scopedQuickPresets == [personalPreset])
    }

    @Test("只切視角不重抓常用選項，資料版本變動才重抓；載入失敗不影響總覽且下次可重試")
    func selectiveRefetchAndFailureResilience() async {
        let (model, presetsRepo, dataVersion) = makeModel(presets: [sharedPreset])
        await presetsRepo.failList(with: RepositoryError.unreadableResponse)

        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.quickPresets.isEmpty)
        #expect(await presetsRepo.fetchCount == 1)

        await presetsRepo.recover()
        model.scope = .household
        await model.refreshIfStale()
        #expect(await presetsRepo.fetchCount == 2)
        #expect(model.scopedQuickPresets == [sharedPreset])

        // 已載入過且資料版本沒變：切視角不重抓
        model.scope = .personal
        await model.refreshIfStale()
        #expect(await presetsRepo.fetchCount == 2)
        #expect(model.scopedQuickPresets.isEmpty)

        // 資料版本變動（例如新增／存為常用選項）：重抓
        dataVersion.bump()
        await model.refreshIfStale()
        #expect(await presetsRepo.fetchCount == 3)
    }

    @Test("MainScreens 將 QuickEntryPresetRepository 注入 OverviewModel，點選後由 QuickEntryModel 預填且日期重設為今天")
    func mainScreensWiresQuickPresetsToOverviewAndQuickEntry() async {
        let presetsRepo = InMemoryQuickEntryPresetRepository(presets: [sharedPreset, personalPreset])
        let defaults = UserDefaults.isolated()
        let screens = MainScreens(
            currentUser: UserID("u1"),
            accountRepository: InMemoryAccountRepository.sample(),
            transactionRepository: InMemoryTransactionRepository(transactions: []),
            recurringRepository: InMemoryRecurringRepository(items: []),
            quickEntryPresetRepository: presetsRepo,
            savingsGoalRepository: InMemorySavingsGoalRepository.sample(),
            statisticsRepository: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            forecastRepository: InMemoryForecastRepository.sample(today: today),
            householdRepository: InMemoryHouseholdRepository(household: nil),
            botRepository: InMemoryBotRepository(bindings: []),
            accountSecurityRepository: InMemoryAccountSecurityRepository(sessions: []),
            passkeyRepository: InMemoryPasskeyRepository(passkeys: []),
            personalAccessTokenRepository: InMemoryPersonalAccessTokenRepository(),
            defaults: defaults
        )

        #expect(screens.overview.supportsQuickPresets)
        await screens.overview.load()
        #expect(screens.overview.scopedQuickPresets == [sharedPreset, personalPreset])

        // 模擬之前記帳日期停在過去、且 AccountMemory 記有其他帳戶
        screens.quickEntry.date = CalendarDay(year: 2020, month: 1, day: 1)
        AccountMemory(defaults: defaults, userID: UserID("u1"), purpose: .quickEntry).remember(SampleAccounts.card.id)

        screens.quickEntry.preparePreset(personalPreset)
        screens.quickEntry.startNewEntry()
        await screens.quickEntry.prepare()

        #expect(screens.quickEntry.date == CalendarDay.today())
        #expect(screens.quickEntry.type == .expense)
        #expect(screens.quickEntry.category == .dining)
        #expect(screens.quickEntry.amountText == "65")
        #expect(screens.quickEntry.note == "超商美式")
        #expect(screens.quickEntry.isShared == false)
        #expect(screens.quickEntry.accountID == SampleAccounts.savings.id)
        #expect(screens.quickEntry.activeQuickPresetID == personalPreset.id)
    }
}
