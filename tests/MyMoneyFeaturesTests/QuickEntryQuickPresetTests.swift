import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("記一筆：常用記帳選項套用、預填啟動與順手存為常用")
struct QuickEntryQuickPresetTests {
    private let today = CalendarDay(year: 2026, month: 12, day: 19)

    private func makeModel(
        accounts: [Account] = SampleAccounts.all + [.bank(SampleAccounts.meiJointFund)],
        presets: [QuickEntryPreset] = [],
        recurring: [RecurringItem] = [],
        memory: AccountMemory? = nil
    ) -> (
        model: QuickEntryModel,
        transactions: InMemoryTransactionRepository,
        presetsRepo: InMemoryQuickEntryPresetRepository,
        accountsRepo: InMemoryAccountRepository,
        dataVersion: DataVersion
    ) {
        let transactions = InMemoryTransactionRepository(transactions: [])
        let presetsRepo = InMemoryQuickEntryPresetRepository(presets: presets)
        let accountsRepo = InMemoryAccountRepository(accounts: accounts, summary: .zero)
        let dataVersion = DataVersion()
        let model = QuickEntryModel(
            transactions: transactions,
            accounts: accountsRepo,
            recurring: InMemoryRecurringRepository(items: recurring),
            quickPresets: presetsRepo,
            dataVersion: dataVersion,
            accountMemory: memory,
            today: { today }
        )
        return (model, transactions, presetsRepo, accountsRepo, dataVersion)
    }

    @Test("載入全部常用記帳選項，失敗時靜默回空不擋記帳")
    func loadsAllQuickPresetsAndSilentlyHandlesError() async {
        let preset = QuickEntryPreset(
            id: QuickEntryPresetID("p1"),
            name: "早餐咖啡",
            type: .expense,
            category: .dining,
            amount: Money(65),
            note: "美式",
            isShared: false,
            accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name
        )
        let (model, _, presetsRepo, _, _) = makeModel(presets: [preset])

        await model.loadQuickPresets()
        #expect(model.quickPresets == [preset])

        await presetsRepo.failList(with: RepositoryError.unreadableResponse)
        await model.loadQuickPresets()
        #expect(model.quickPresets.isEmpty)
        #expect(model.errorMessage == nil)
    }

    @Test("套用常用記帳選項：帶入欄位、鎖定分類、重置週期選取、備註空時取名稱")
    func applyQuickPresetPopulatesAndLocksCategory() async {
        let recurringItem = RecurringItem(
            id: RecurringItemID("r1"),
            name: "房租",
            type: .expense,
            category: TransactionCategory("居家水電"),
            amount: Money(12000),
            cycle: .monthly,
            dayOfCycle: 5,
            accountID: nil,
            accountName: nil
        )
        let preset = QuickEntryPreset(
            id: QuickEntryPresetID("p1"),
            name: "兼職收入",
            type: .income,
            category: TransactionCategory("兼職"),
            amount: Money(3500),
            note: "   ",
            isShared: false,
            accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name
        )
        let (model, _, _, _, _) = makeModel(presets: [preset], recurring: [recurringItem])
        await model.prepare()
        await model.loadRecurringPresets()
        model.selectedPresetID = recurringItem.id
        model.note = "麥當勞" // 觸發推薦
        #expect(model.recommendation != nil)

        let beforeFocusToken = model.amountFocusToken
        model.applyQuickPreset(preset)

        #expect(model.type == .income)
        #expect(model.category == TransactionCategory("兼職"))
        #expect(model.isCategoryChosen)
        #expect(model.recommendation == nil)
        #expect(!model.isShared)
        #expect(model.note == "兼職收入")
        #expect(model.amountText == "3500")
        #expect(model.accountID == SampleAccounts.savings.id)
        #expect(model.selectedPresetID == nil)
        #expect(model.activeQuickPresetID == preset.id)
        #expect(model.amountFocusToken == beforeFocusToken)

        // 分類已鎖定：之後改備註不再覆蓋分類
        model.note = "公司薪水"
        #expect(model.category == TransactionCategory("兼職"))
        #expect(model.recommendation == nil)
    }

    @Test("套用未設金額的常用選項時清空金額並觸發對焦金額欄")
    func applyPresetWithoutAmountClearsAndFocusesAmount() async {
        let preset = QuickEntryPreset(
            id: QuickEntryPresetID("p-no-amount"),
            name: "超市採買",
            type: .expense,
            category: TransactionCategory("生活"),
            amount: nil,
            note: "全聯",
            isShared: true,
            accountID: SampleAccounts.meiJointFund.id,
            accountName: SampleAccounts.meiJointFund.name
        )
        let (model, _, _, _, _) = makeModel(presets: [preset])
        await model.prepare()
        model.amountText = "999"
        let beforeToken = model.amountFocusToken

        model.applyQuickPreset(preset)

        #expect(model.amountText == "")
        #expect(model.amountFocusToken == beforeToken + 1)
        #expect(model.accountID == SampleAccounts.meiJointFund.id)
    }

    @Test("套用未綁定帳戶或經家庭公用帳戶防線過濾無效的選項時清空帳戶且不沿用 AccountMemory")
    func applyPresetWithNilOrBlockedAccountClearsAccountWithoutMemoryFallback() async {
        let suite = "QuickPresetAccount-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        memory.remember(SampleAccounts.savings.id)

        let unbound = QuickEntryPreset(
            id: QuickEntryPresetID("p-unbound"),
            name: "停車費",
            type: .expense,
            category: TransactionCategory("交通"),
            amount: Money(50),
            note: "",
            isShared: true,
            accountID: nil
        )
        // 私帳卻綁了家庭公用帳戶：須被 JointAccountGuard 過濾掉
        let blockedJoint = QuickEntryPreset(
            id: QuickEntryPresetID("p-joint-blocked"),
            name: "私帳咖啡",
            type: .expense,
            category: .dining,
            amount: Money(80),
            note: "",
            isShared: false,
            accountID: SampleAccounts.meiJointFund.id
        )
        let (model, _, _, _, _) = makeModel(presets: [unbound, blockedJoint], memory: memory)
        await model.prepare()
        model.startNewEntry()
        #expect(model.accountID == SampleAccounts.savings.id)

        model.applyQuickPreset(unbound)
        #expect(model.accountID == nil)
        await model.prepare()
        #expect(model.accountID == nil, "不應在重新 prepare 時被 AccountMemory 補回")

        model.accountID = SampleAccounts.savings.id
        model.applyQuickPreset(blockedJoint)
        #expect(model.accountID == nil)
        #expect(model.accountNotice == nil)
    }

    @Test("以預設草稿啟動新增模式不被 AccountMemory 覆蓋，且在帳戶載入後驗證防線")
    func preparePrefillDoesNotGetOverwrittenByAccountMemory() async {
        let suite = "QuickPresetPrefill-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        memory.remember(SampleAccounts.savings.id)

        let preset = QuickEntryPreset(
            id: QuickEntryPresetID("p-overview"),
            name: "通勤",
            type: .expense,
            category: TransactionCategory("交通"),
            amount: nil,
            note: "捷運",
            isShared: false,
            accountID: SampleAccounts.meiJointFund.id // 私帳綁公帳，載入後應被清空
        )
        let (model, _, _, _, _) = makeModel(presets: [preset], memory: memory)

        // 模擬從總覽點選（尚未載入帳戶）
        model.preparePreset(preset)
        model.startNewEntry()
        await model.prepare()

        #expect(model.type == .expense)
        #expect(model.category == TransactionCategory("交通"))
        #expect(model.isCategoryChosen)
        #expect(!model.isShared)
        #expect(model.note == "捷運")
        #expect(model.amountText == "")
        #expect(model.accountID == nil, "私帳綁公帳應被過濾清空，且不被 AccountMemory 覆蓋")
        #expect(model.activeQuickPresetID == preset.id)

        // 下一次正常開啟記一筆則恢復沿用 AccountMemory
        model.startNewEntry()
        await model.prepare()
        #expect(model.accountID == SampleAccounts.savings.id)
        #expect(!model.isCategoryChosen)
        #expect(model.activeQuickPresetID == nil)
    }

    @Test("開啟「同時存為常用記帳選項」送出交易成功後順手建立範本，失敗靜默不影響主記帳")
    func saveAsQuickPresetCreatesTemplateAndSilentlyIgnoresFailure() async {
        let (model, transactions, presetsRepo, _, _) = makeModel()
        await model.prepare()
        model.startNewEntry()
        #expect(!model.saveAsQuickPreset)

        model.accountID = SampleAccounts.savings.id
        model.amountText = "120"
        model.note = "牛肉麵"
        model.category = .dining
        model.isShared = false
        model.saveAsQuickPreset = true

        #expect(await model.save())
        #expect(await transactions.createdDrafts.count == 1)
        let createdDrafts = await presetsRepo.createdDrafts
        #expect(createdDrafts.count == 1)
        #expect(createdDrafts.first == QuickEntryPresetDraft(
            name: "牛肉麵",
            type: .expense,
            category: .dining,
            amount: Money(120),
            note: "牛肉麵",
            isShared: false,
            accountID: SampleAccounts.savings.id
        ))
        #expect(model.quickPresets.count == 1)
        #expect(!model.saveAsQuickPreset)

        // 備註為空時名稱改取分類名，且建立範本失敗不影響主記帳
        await presetsRepo.failCreate(with: RepositoryError.rejected("伺服器忙碌"))
        model.accountID = SampleAccounts.savings.id
        model.amountText = "50"
        model.note = ""
        model.saveAsQuickPreset = true

        #expect(await model.save())
        #expect(await transactions.createdDrafts.count == 2)
        #expect(model.errorMessage == nil)
        #expect(!model.saveAsQuickPreset)
    }

    @Test("從總覽點選未設金額的常用選項預填時，觸發對焦金額欄；已設金額則不觸發")
    func preparePresetFocusesAmountOnlyWhenAmountIsMissing() {
        let noAmount = QuickEntryPreset(
            id: QuickEntryPresetID("p-no-amount"),
            name: "超市採買",
            type: .expense,
            category: .dining,
            amount: nil,
            note: "全聯",
            isShared: true,
            accountID: SampleAccounts.savings.id
        )
        let withAmount = QuickEntryPreset(
            id: QuickEntryPresetID("p-with-amount"),
            name: "早餐咖啡",
            type: .expense,
            category: .dining,
            amount: Money(65),
            note: "美式",
            isShared: false,
            accountID: SampleAccounts.savings.id
        )
        let (model, _, _, _, _) = makeModel(presets: [noAmount, withAmount])
        let initialToken = model.amountFocusToken

        model.preparePreset(withAmount)
        #expect(model.amountFocusToken == initialToken, "已設金額的常用選項不遞增對焦 token")

        model.preparePreset(noAmount)
        #expect(model.amountFocusToken == initialToken + 1, "未設金額的常用選項應遞增對焦 token")
    }

    @Test("從記一筆管理常用記帳選項後，遞增 DataVersion 讓總覽頁同步更新")
    func managingQuickPresetsFromQuickEntryBumpsDataVersion() async throws {
        let (model, _, _, _, dataVersion) = makeModel()
        let initialVersion = dataVersion.value

        let manager = try #require(model.makeQuickPresetsManager())
        let editor = manager.makeCreateEditor()
        editor.name = "午餐便當"
        editor.amountText = "110"
        #expect(await editor.save())

        #expect(model.quickPresets.map(\.name) == ["午餐便當"])
        #expect(dataVersion.value == initialVersion + 1, "管理常用選項異動後必須遞增 dataVersion 通知總覽頁重載")
    }
}
