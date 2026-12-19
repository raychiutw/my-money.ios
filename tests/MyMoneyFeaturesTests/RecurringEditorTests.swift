import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("週期收支的新增與編輯")
struct RecurringEditorTests {
    private let repository = InMemoryRecurringRepository.sample()
    private let dataVersion = DataVersion()

    private func adding() async -> RecurringEditorModel {
        let editor = RecurringEditorModel(
            adding: (), repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        await editor.prepare()
        return editor
    }

    @Test("新增的預設值：週期支出、每月、1 號、關聯帳戶是「無特定帳戶」(上游 ADR 0011 的選填欄位，#110)")
    func defaults() async {
        let editor = await adding()

        #expect(editor.title == "新增週期收支")
        #expect(editor.type == .expense)
        #expect(editor.cycle == .monthly)
        #expect(editor.dayOfCycle == 1)
        #expect(editor.accountID == nil, "不該自動綁第一個資產帳戶")
    }

    @Test("繳費月份的選項依週期變:月繳沒有、雙月繳 2 個、季繳 3 個、半年繳 6 個、年繳 12 個(文字照上游 web)")
    func monthOptionsFollowTheCycle() async {
        let editor = await adding()
        #expect(editor.monthOptions.isEmpty, "月繳不顯示月份欄位")

        editor.cycle = .bimonthly
        #expect(editor.monthOptions.map(\.value) == [1, 2])
        #expect(editor.monthOptions.map(\.title) == ["單數月（1、3、5、7、9、11月）", "雙數月（2、4、6、8、10、12月）"])

        editor.cycle = .quarterly
        #expect(editor.monthOptions.map(\.title) == ["1、4、7、10 月", "2、5、8、11 月", "3、6、9、12 月"])

        editor.cycle = .semiannual
        #expect(editor.monthOptions.map(\.title) == ["1、7 月", "2、8 月", "3、9 月", "4、10 月", "5、11 月", "6、12 月"])

        editor.cycle = .annual
        #expect(editor.monthOptions.count == 12)
        #expect(editor.monthOptions.first?.title == "每年 1 月" && editor.monthOptions.last?.title == "每年 12 月")
    }

    @Test("切換週期時月份超出新範圍就重設為第一項，範圍內的保留;月繳一律 1")
    func switchingTheCycleResetsAnOutOfRangeMonth() async {
        let editor = await adding()
        editor.cycle = .annual
        editor.monthOfCycle = 11

        editor.cycle = .semiannual
        #expect(editor.monthOfCycle == 1, "11 月不在半年繳的 1–6 範圍內")

        editor.monthOfCycle = 3
        editor.cycle = .quarterly
        #expect(editor.monthOfCycle == 3, "3 在季繳的範圍內，保留")

        editor.cycle = .bimonthly
        #expect(editor.monthOfCycle == 1)

        editor.cycle = .annual
        editor.monthOfCycle = 7
        editor.cycle = .monthly
        #expect(editor.monthOfCycle == 1)
    }

    @Test("新增時送出繳費月份;月繳送 1")
    func savingSendsTheMonth() async {
        let editor = await adding()
        editor.name = "保險費"
        editor.amountText = "3000"
        editor.cycle = .quarterly
        editor.monthOfCycle = 2

        #expect(await editor.save())
        #expect(await repository.createdDrafts.last?.monthOfCycle == 2)

        let monthly = await adding()
        monthly.name = "房租"
        monthly.amountText = "12000"
        #expect(await monthly.save())
        #expect(await repository.createdDrafts.last?.monthOfCycle == 1)
    }

    @Test("編輯既有項目:原本的月份如實還原，儲存後不變")
    func editingRestoresTheMonth() async {
        let quarterly = RecurringItem(
            id: RecurringItemID("sample-insurance-q"), name: "保險費", type: .expense, amount: Money(3000), cycle: .quarterly,
            dayOfCycle: 5, monthOfCycle: 2, accountID: nil, accountName: nil
        )
        let editor = RecurringEditorModel(
            editing: quarterly, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )

        #expect(editor.cycle == .quarterly)
        #expect(editor.monthOfCycle == 2)
        #expect(await editor.save())
        #expect(await repository.updatedDrafts[quarterly.id]?.monthOfCycle == 2)
    }

    @Test("關聯帳戶是選填:可以選特定帳戶，也可以改回「無特定帳戶」，不選也能儲存")
    func accountIsOptional() async {
        let editor = await adding()
        editor.name = "房租"
        editor.amountText = "12000"

        editor.accountID = SampleAccounts.card.id
        editor.accountID = nil

        #expect(await editor.save())
        #expect(await repository.createdDrafts.last?.accountID == nil)
    }

    @Test("資產帳戶載入之前就選了關聯帳戶時，選擇會保留", .timeLimit(.minutes(1)))
    func prepareKeepsEarlyChoice() async {
        let gate = Gate()
        let editor = RecurringEditorModel(
            adding: (), repository: repository, accounts: InMemoryAccountRepository.sample(gate: gate), dataVersion: dataVersion
        )

        let preparing = Task { await editor.prepare() }
        await gate.waitUntilReached()
        editor.accountID = SampleAccounts.card.id
        await gate.open()
        await preparing.value

        #expect(editor.accountID == SampleAccounts.card.id)
    }

    @Test("名稱必填")
    func nameIsRequired() async {
        let editor = await adding()
        editor.amountText = "500"

        #expect(!(await editor.save()))

        #expect(editor.errorMessage == "請填寫項目名稱")
    }

    @Test("金額要是正數", arguments: ["", "0", "abc", "1,000", "12.5"])
    func amountMustBePositive(amount: String) async {
        let editor = await adding()
        editor.name = "網路費"
        editor.amountText = amount

        #expect(!(await editor.save()))

        #expect(editor.errorMessage == "請輸入有效的每期金額")
    }

    // MARK: 每週(上游 `e4555a7`)

    @Test("週期選項最前面是「每週」,跟 web 的順序一樣")
    func weeklyIsFirstCycle() {
        #expect(RecurringCycle.allCases.first == .weekly)
        #expect(RecurringCycle.weekly.pickerLabel == "每週")
    }

    @Test("切到每週:沒有月份欄位;日期改成星期幾(扣款星期／入帳星期),超出 1～7 的重設為週一")
    func switchingToWeekly() async {
        let editor = await adding()
        editor.dayOfCycle = 25
        editor.cycle = .weekly

        #expect(editor.monthOptions.isEmpty)
        #expect(editor.dayOfCycle == 1)
        #expect(editor.dayTitle == "扣款星期")
        #expect(editor.dayOptions.map(\.title) == ["每週一", "每週二", "每週三", "每週四", "每週五", "每週六", "每週日"])
        editor.type = .income
        #expect(editor.dayTitle == "入帳星期")
    }

    @Test("在 1～7 之內切到每週保留原日期;從每週切回每月保留;每月的日期選項是 1～31 號")
    func weeklyKeepsDayInRange() async {
        let editor = await adding()
        editor.dayOfCycle = 5
        editor.cycle = .weekly
        #expect(editor.dayOfCycle == 5)
        editor.cycle = .monthly
        #expect(editor.dayOfCycle == 5)
        #expect(editor.dayTitle == "扣款日")
        #expect(editor.dayOptions.count == 31)
        #expect(editor.dayOptions.first?.title == "1 號")
    }

    @Test("儲存每週項目:送 cycle weekly、星期幾、月份 1")
    func saveWeekly() async {
        let editor = await adding()
        editor.name = "早餐"
        editor.amountText = "700"
        editor.cycle = .weekly
        editor.dayOfCycle = 5

        #expect(await editor.save())

        #expect(await repository.createdDrafts == [RecurringDraft(
            name: "早餐", type: .expense, category: .dining, amount: Money(700), cycle: .weekly, dayOfCycle: 5, monthOfCycle: 1, accountID: nil
        )])
    }

    @Test("新增成功後資料版本遞增;可以不指定關聯帳戶")
    func createWithoutAccount() async {
        let editor = await adding()
        editor.name = "  網路費  "
        editor.amountText = "899"
        editor.cycle = .quarterly
        editor.dayOfCycle = 12
        editor.accountID = nil

        #expect(await editor.save())

        #expect(await repository.createdDrafts == [RecurringDraft(
            name: "網路費", type: .expense, amount: Money(899), cycle: .quarterly, dayOfCycle: 12, accountID: nil
        )])
        #expect(dataVersion.value == 1)
    }

    @Test("編輯時帶入原值，儲存時 PUT 原本的項目")
    func editing() async {
        let salary = InMemoryRecurringRepository.sampleItems[2]
        let editor = RecurringEditorModel(
            editing: salary, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        await editor.prepare()

        #expect(editor.title == "編輯週期收支")
        #expect(editor.name == "薪水")
        #expect(editor.type == .income)
        #expect(editor.amountText == "45000")
        #expect(editor.dayOfCycle == 25)

        editor.amountText = "46000"
        #expect(await editor.save())

        #expect(await repository.updatedDrafts[salary.id]?.amount == Money(46000))
        #expect(dataVersion.value == 1)
    }

    // MARK: 歸屬(上游 ADR 0016、#154)

    private func addingWithJointAccount(sharedByDefault: Bool = false) async -> RecurringEditorModel {
        let accounts = InMemoryAccountRepository(
            accounts: SampleAccounts.all + [.bank(SampleAccounts.meiJointFund)], summary: SampleAccounts.summary
        )
        let editor = RecurringEditorModel(
            adding: (), sharedByDefault: sharedByDefault, repository: repository, accounts: accounts, dataVersion: dataVersion
        )
        await editor.prepare()
        return editor
    }

    @Test("新增的歸屬預設:家庭公帳視角 → 家庭公帳，其他視角 → 個人私帳")
    func ownershipDefaultFollowsTheScope() async {
        #expect(await addingWithJointAccount(sharedByDefault: false).isShared == false)
        #expect(await addingWithJointAccount(sharedByDefault: true).isShared == true)
    }

    @Test("選了家庭公帳的帳戶就帶入家庭公帳，個人帳戶帶入個人私帳;選「無特定帳戶」不動;之後仍可手動改")
    func ownershipFollowsTheChosenAccount() async {
        let editor = await addingWithJointAccount()

        editor.accountID = SampleAccounts.meiJointFund.id
        #expect(editor.isShared, "家庭公帳的帳戶 → 家庭公帳")

        editor.accountID = nil
        #expect(editor.isShared, "選「無特定帳戶」不動歸屬")

        editor.accountID = SampleAccounts.savings.id
        #expect(!editor.isShared, "個人帳戶 → 個人私帳")

        editor.isShared = true
        #expect(editor.isShared, "選完帳戶之後仍可手動改")
        editor.accountID = SampleAccounts.card.id
        #expect(!editor.isShared, "手動改過之後再換帳戶，仍依帳戶重新帶入(與 web 的 onChange 一致)")
    }

    @Test("編輯既有項目時一開始是它目前的歸屬，不被帳戶蓋掉")
    func editingKeepsTheItemsOwnership() async {
        let shared = RecurringItem(
            id: RecurringItemID("x"), name: "網路費", type: .expense, amount: Money(899), cycle: .monthly, dayOfCycle: 12,
            accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name, isShared: true
        )
        let editor = RecurringEditorModel(
            editing: shared, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        await editor.prepare()

        #expect(editor.isShared, "個人帳戶綁的家庭公帳項目，開啟編輯時不能被改成個人私帳")
    }

    @Test("儲存時草稿帶歸屬")
    func savedDraftCarriesOwnership() async throws {
        let editor = await addingWithJointAccount()
        editor.name = "網路費"
        editor.amountText = "899"
        editor.accountID = SampleAccounts.meiJointFund.id

        #expect(await editor.save())

        let draft = try #require(await repository.createdDrafts.last)
        #expect(draft.isShared)
        #expect(draft.accountID == SampleAccounts.meiJointFund.id)
    }

    @Test("後端的 403 原文顯示(個人私帳項目僅限建立者本人修改)")
    func forbiddenMessageIsShownVerbatim() async {
        await repository.fail(with: .rejected("權限不足：個人私帳週期項目僅限建立者本人修改"))
        let editor = await adding()
        editor.name = "x"
        editor.amountText = "100"

        #expect(await editor.save() == false)
        #expect(editor.errorMessage == "權限不足：個人私帳週期項目僅限建立者本人修改")
    }

    // MARK: 家庭公用帳戶禁止記私帳(上游 308ad99、#260、#261,#388)

    private let jointFund = Account.bank(SampleAccounts.meiJointFund)
    private var withJoint: [Account] { SampleAccounts.all + [jointFund] }

    private func adding(accounts: [Account], sharedByDefault: Bool = false) async -> RecurringEditorModel {
        let editor = RecurringEditorModel(
            adding: (), sharedByDefault: sharedByDefault, repository: repository,
            accounts: InMemoryAccountRepository(accounts: accounts, summary: .zero), dataVersion: dataVersion
        )
        await editor.prepare()
        return editor
    }

    private func item(on account: Account, shared: Bool) -> RecurringItem {
        RecurringItem(
            id: RecurringItemID("joint-rent"), name: "歷史房租", type: .expense, amount: Money(12000), cycle: .monthly,
            dayOfCycle: 5, accountID: account.id, accountName: account.name, isShared: shared
        )
    }

    private func editing(_ item: RecurringItem, accounts: [Account]) async -> RecurringEditorModel {
        let editor = RecurringEditorModel(
            editing: item, repository: repository, accounts: InMemoryAccountRepository(accounts: accounts, summary: .zero),
            dataVersion: dataVersion
        )
        await editor.prepare()
        return editor
    }

    @Test("歸屬選家庭公帳:關聯帳戶清單是完整的;選個人私帳:公用帳戶不列")
    func personalHidesJointAccounts() async {
        let editor = await adding(accounts: withJoint, sharedByDefault: true)
        #expect(editor.selectableAccounts.map(\.id) == withJoint.map(\.id))

        editor.isShared = false
        #expect(!editor.selectableAccounts.map(\.id).contains(jointFund.id))
        #expect(editor.selectableAccounts.map(\.id) == SampleAccounts.all.map(\.id))
    }

    @Test("已選公用帳戶再切到私帳:帳戶清空(回到「無特定帳戶」)並提示;重新選個人帳戶或改回公帳,提示消失")
    func switchingToPersonalClearsAJointAccount() async {
        let editor = await adding(accounts: withJoint)
        editor.accountID = jointFund.id
        #expect(editor.isShared, "選了公用帳戶歸屬自動是家庭公帳(既有行為,上游 ADR 0016)")

        editor.isShared = false

        #expect(editor.accountID == nil)
        #expect(editor.accountNotice == "家庭公用帳戶不能記個人私帳，請改選個人帳戶或改記家庭公帳")

        editor.accountID = SampleAccounts.savings.id
        #expect(editor.accountNotice == nil)

        editor.isShared = true
        editor.accountID = nil
        #expect(editor.accountNotice == nil)
    }

    @Test("選公用帳戶自動帶成家庭公帳、選個人帳戶自動帶成個人私帳的既有行為不變,而且不會誤清空或誤提示")
    func ownershipFollowingTheAccountIsUnchanged() async {
        let editor = await adding(accounts: withJoint)

        editor.accountID = SampleAccounts.savings.id
        #expect(!editor.isShared)
        #expect(editor.accountNotice == nil)

        editor.accountID = jointFund.id
        #expect(editor.isShared)
        #expect(editor.accountID == jointFund.id)
        #expect(editor.accountNotice == nil)
    }

    @Test("歷史異常:私帳記在公用帳戶的週期收支,打開時帳戶清空並提示,不自動遷移改寫")
    func historicalAnomalyIsClearedWithANotice() async {
        let editor = await editing(item(on: jointFund, shared: false), accounts: withJoint)

        #expect(editor.accountID == nil)
        #expect(editor.accountNotice != nil)
        #expect(!editor.isShared, "歸屬維持原本的私帳,不替他改成公帳")
    }

    @Test("歷史異常的兩種修正:改選個人帳戶;或改成家庭公帳(公用帳戶可選)。關聯帳戶是選填,清空後儲存成「無特定帳戶」也合法")
    func historicalAnomalyCanBeFixed() async {
        let personal = await editing(item(on: jointFund, shared: false), accounts: withJoint)
        personal.accountID = SampleAccounts.savings.id
        #expect(await personal.save())

        let shared = await editing(item(on: jointFund, shared: false), accounts: withJoint)
        shared.isShared = true
        shared.accountID = jointFund.id
        #expect(shared.accountNotice == nil)
        #expect(await shared.save())

        let noAccount = await editing(item(on: jointFund, shared: false), accounts: withJoint)
        #expect(await noAccount.save(), "週期收支的關聯帳戶是選填(上游 ADR 0011);和記帳不同,清空後可以存成「無特定帳戶」")
    }

    @Test("沒有異常的不受影響:公帳記在公用帳戶、私帳記在個人帳戶,帳戶原樣、沒有提示")
    func normalItemsAreUntouched() async {
        let sharedOnJoint = await editing(item(on: jointFund, shared: true), accounts: withJoint)
        #expect(sharedOnJoint.accountID == jointFund.id)
        #expect(sharedOnJoint.accountNotice == nil)

        let personalOnPersonal = await editing(item(on: .bank(SampleAccounts.savings), shared: false), accounts: withJoint)
        #expect(personalOnPersonal.accountID == SampleAccounts.savings.id)
        #expect(personalOnPersonal.accountNotice == nil)
    }

    @Test("記住的關聯帳戶是公用帳戶、新增時歸屬是私帳:不帶入")
    func recalledJointAccountIsNotUsedForPersonal() async {
        let suite = "RecurringJointMemory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .recurring)
        memory.remember(jointFund.id)

        let personal = RecurringEditorModel(
            adding: (), sharedByDefault: false, repository: repository,
            accounts: InMemoryAccountRepository(accounts: withJoint, summary: .zero), dataVersion: dataVersion, accountMemory: memory
        )
        await personal.prepare()
        #expect(personal.accountID == nil, "私帳不帶入公用帳戶")
        #expect(personal.accountNotice == nil, "沒有清空什麼,不用提示")

        let shared = RecurringEditorModel(
            adding: (), sharedByDefault: true, repository: repository,
            accounts: InMemoryAccountRepository(accounts: withJoint, summary: .zero), dataVersion: dataVersion, accountMemory: memory
        )
        await shared.prepare()
        #expect(shared.accountID == jointFund.id)
    }

    // MARK: 標準分類與詞庫智慧推薦(上游 `a90d2b7`,#398)

    @Test("新增的預設分類是「其他」,選項隨收支類型切換")
    func defaultCategoryAndChoices() async {
        let editor = await adding()

        #expect(editor.category == .other)
        #expect(editor.categories == TransactionCategory.expenseCategories)
        #expect(editor.categoryHintText == nil)
        #expect(!editor.isCategoryChosen)
    }

    @Test("輸入名稱未手動改過分類時，依詞庫自動推薦並提示；無命中時清除提示且保留目前分類")
    func nameTriggersLexiconRecommendation() async {
        let editor = await adding()

        editor.name = "Netflix 月費"
        #expect(editor.category == TransactionCategory("數位訂閱"))
        #expect(editor.categoryHintText == "智慧推薦為【數位訂閱】")

        editor.name = "房租"
        #expect(editor.category == TransactionCategory("居家水電"))
        #expect(editor.categoryHintText == "智慧推薦為【居家水電】")

        editor.name = "未知項目"
        #expect(editor.category == TransactionCategory("居家水電"), "沒命中時保留目前分類")
        #expect(editor.categoryHintText == nil)
    }

    @Test("手動選過分類即鎖定，清掉推薦提示，後續修改名稱不再覆蓋")
    func manualCategoryChoiceLocksRecommendation() async {
        let editor = await adding()
        editor.name = "Netflix 月費"
        #expect(editor.categoryHintText == "智慧推薦為【數位訂閱】")

        editor.chooseCategory(TransactionCategory("娛樂"))
        #expect(editor.category == TransactionCategory("娛樂"))
        #expect(editor.isCategoryChosen)
        #expect(editor.categoryHintText == nil)

        editor.name = "房租"
        #expect(editor.category == TransactionCategory("娛樂"), "手動選過後不再被名稱推薦覆蓋")
        #expect(editor.categoryHintText == nil)
    }

    @Test("切換支出／收入解除鎖定並重跑詞庫推薦；無推薦時收入預設「薪資」、支出預設「其他」")
    func switchingTypeRerunsRecommendationOrDefaults() async {
        let editor = await adding()
        editor.chooseCategory(TransactionCategory("娛樂"))

        // 空白名稱切到收入 -> 預設「薪資」、無提示
        editor.type = .income
        #expect(!editor.isCategoryChosen)
        #expect(editor.categories == TransactionCategory.incomeCategories)
        #expect(editor.category == .salary)
        #expect(editor.categoryHintText == nil)

        // 輸入收入關鍵字「每月股息」再切到支出 -> 無支出詞庫命中 -> 預設「其他」
        editor.name = "每月股息"
        #expect(editor.category == TransactionCategory("投資"))
        #expect(editor.categoryHintText == "智慧推薦為【投資】")

        editor.type = .expense
        #expect(editor.category == .other)
        #expect(editor.categoryHintText == nil)

        // 切回收入 -> 重新命中「投資」並顯示推薦提示
        editor.type = .income
        #expect(editor.category == TransactionCategory("投資"))
        #expect(editor.categoryHintText == "智慧推薦為【投資】")
    }

    @Test("編輯既有項目開啟時鎖定原分類；無效分類回退「其他」")
    func editingLocksOriginalCategoryAndFallsBackWhenInvalid() async {
        let validItem = RecurringItem(
            id: RecurringItemID("edit-valid"), name: "房租", type: .expense, category: TransactionCategory("生活"),
            amount: Money(12000), cycle: .monthly, dayOfCycle: 5, accountID: nil, accountName: nil
        )
        let editor = RecurringEditorModel(
            editing: validItem, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        #expect(editor.category == TransactionCategory("生活"))
        #expect(editor.isCategoryChosen)
        #expect(editor.categoryHintText == nil)

        editor.name = "Netflix"
        #expect(editor.category == TransactionCategory("生活"), "編輯開啟時已鎖定，改名不覆蓋")

        let invalidItem = RecurringItem(
            id: RecurringItemID("edit-invalid"), name: "舊項目", type: .expense, category: TransactionCategory("舊自訂分類"),
            amount: Money(500), cycle: .monthly, dayOfCycle: 1, accountID: nil, accountName: nil
        )
        let fallbackEditor = RecurringEditorModel(
            editing: invalidItem, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        #expect(fallbackEditor.category == .other)
        #expect(fallbackEditor.isCategoryChosen)
    }

    @Test("新增與編輯儲存時皆送出選擇的標準分類")
    func saveSendsSelectedCategory() async throws {
        let editor = await adding()
        editor.name = "Netflix 月費"
        editor.amountText = "390"
        #expect(await editor.save())
        #expect(await repository.createdDrafts.last?.category == TransactionCategory("數位訂閱"))

        let existing = RecurringItem(
            id: RecurringItemID("cat-update"), name: "房租", type: .expense, category: .other,
            amount: Money(12000), cycle: .monthly, dayOfCycle: 5, accountID: nil, accountName: nil
        )
        let editModel = RecurringEditorModel(
            editing: existing, repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        editModel.chooseCategory(TransactionCategory("居家水電"))
        #expect(await editModel.save())
        #expect(await repository.updatedDrafts[existing.id]?.category == TransactionCategory("居家水電"))
    }
}
