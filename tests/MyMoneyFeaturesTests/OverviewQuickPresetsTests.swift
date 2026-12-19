import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("總覽：常用記帳選項快捷列")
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

    @Test("每次開啟預設收合，載入後依目前視角過濾常用記帳選項")
    func defaultsCollapsedAndFiltersByScope() async {
        let (model, _, _) = makeModel(presets: [sharedPreset, personalPreset])
        #expect(model.isQuickPresetsExpanded == false)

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

    @Test("標題筆數、管理按鈕文字與空狀態引導依目前視角與是否有選項切換")
    func headerManageAndEmptyStateCopy() async {
        let (emptyModel, _, _) = makeModel(presets: [])
        await emptyModel.load()
        #expect(emptyModel.quickPresetsHeaderTitle == "常用記帳選項 (0)")
        #expect(emptyModel.quickPresetsManageButtonTitle == "設定常用")
        #expect(emptyModel.quickPresetsEmptyMessage == "建立常用記帳選項（如早餐、加油、超市採買），日後一鍵帶入快速記帳")

        let (sharedOnlyModel, _, _) = makeModel(presets: [sharedPreset])
        await sharedOnlyModel.load()
        #expect(sharedOnlyModel.quickPresetsHeaderTitle == "常用記帳選項 (1)")
        #expect(sharedOnlyModel.quickPresetsManageButtonTitle == "管理常用")

        sharedOnlyModel.scope = .personal
        #expect(sharedOnlyModel.quickPresetsHeaderTitle == "常用記帳選項 (0)")
        #expect(sharedOnlyModel.quickPresetsManageButtonTitle == "設定常用")
        #expect(sharedOnlyModel.quickPresetsEmptyMessage == "目前「個人私帳」視角下無對應常用選項")

        let (personalOnlyModel, _, _) = makeModel(presets: [personalPreset])
        await personalOnlyModel.load()
        personalOnlyModel.scope = .household
        #expect(personalOnlyModel.quickPresetsEmptyMessage == "目前「家庭公帳」視角下無對應常用選項")
    }

    @Test("從總覽開啟管理常用 sheet 並新增／刪除選項後，總覽即時同步更新")
    func quickPresetsManagerSyncsBackToOverview() async throws {
        let (model, _, _) = makeModel(presets: [personalPreset])
        await model.load()

        let manager = try #require(model.makeQuickPresetsManager())
        await manager.load()
        let editor = manager.makeCreateEditor()
        editor.name = "家庭採買"
        editor.type = .expense
        editor.category = TransactionCategory("生活")
        editor.isShared = true
        editor.amountText = "500"
        let saved = await editor.save()
        #expect(saved)

        #expect(model.quickPresets.map(\.name) == ["早餐咖啡", "家庭採買"])
        model.scope = .household
        #expect(model.scopedQuickPresets.map(\.name) == ["家庭採買"])

        manager.requestDelete(personalPreset)
        await manager.confirmDelete()
        model.scope = .all
        #expect(model.scopedQuickPresets.map(\.name) == ["家庭採買"])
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
