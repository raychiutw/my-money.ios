import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 記一筆的「帶入週期項目」(上游 2631757,上游 CONTEXT「Recurring Preset Selection」,#361)。
@MainActor
@Suite("記一筆帶入週期項目")
struct RecurringPresetTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let transactions = InMemoryTransactionRepository(transactions: [])

    private func model(recurring: InMemoryRecurringRepository = .sample(includesFamilyEntries: true)) async -> QuickEntryModel {
        let model = QuickEntryModel(
            transactions: transactions,
            accounts: InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero),
            recurring: recurring,
            dataVersion: DataVersion(),
            today: { today }
        )
        model.startNewEntry()
        await model.prepare()
        await model.loadRecurringPresets()
        return model
    }

    @Test("候選依類型篩選，包含私帳與家人的公帳;選項是「[公帳]／[私帳] 名稱 (金額)」")
    func candidatesFilteredByType() async {
        let entry = await model()

        #expect(entry.presetCandidates.map(\.name) == ["房租", "年繳保費", "網路費"])
        #expect(entry.presetCandidates.map(\.presetLabel) == [
            "[公帳] 房租 ($12,000)", "[私帳] 年繳保費 ($24,000)", "[公帳] 網路費 ($899)",
        ])
        #expect(entry.presetTitle == "帶入週期支出項目(選填)")

        entry.type = .income
        #expect(entry.presetCandidates.map(\.name) == ["薪水"])
        #expect(entry.presetTitle == "帶入週期收入項目(選填)")
    }

    @Test("選了週期項目帶入金額、備註與該項目的有效標準分類並清除推薦提示;不預選帳戶、歸屬，日期不動")
    func selectingFillsAmountAndNote() async {
        let entry = await model()
        entry.isShared = false
        entry.note = "星巴克"
        #expect(entry.categoryHintText == "智慧推薦為【餐飲】")

        entry.selectedPresetID = RecurringItemID("sample-rent")

        #expect(entry.amountText == "12000")
        #expect(entry.note == "房租")
        #expect(entry.category == TransactionCategory("居家水電"))
        #expect(entry.categoryHintText == nil, "套用週期項目設定的標準分類時清除推薦提示")
        #expect(entry.accountID == nil, "項目有關聯帳戶也不預選(顯式帳戶原則)")
        #expect(entry.isShared == false, "公帳項目也不改歸屬")
        #expect(entry.date == today)
    }

    @Test("週期項目設定的標準分類與詞庫不同時，優先套用週期項目的分類；無有效標準分類時回退依備註推薦")
    func prefersValidRecurringCategoryAndFallsBackWhenInvalid() async {
        let customValid = RecurringItem(
            id: RecurringItemID("custom-valid"), name: "房租", type: .expense, category: TransactionCategory("生活"),
            amount: Money(12000), cycle: .monthly, dayOfCycle: 5, accountID: nil, accountName: nil
        )
        let invalidCategory = RecurringItem(
            id: RecurringItemID("invalid-cat"), name: "房租", type: .expense, category: TransactionCategory("舊自訂分類"),
            amount: Money(12000), cycle: .monthly, dayOfCycle: 5, accountID: nil, accountName: nil
        )
        let mismatchedCategory = RecurringItem(
            id: RecurringItemID("mismatch-cat"), name: "Netflix", type: .expense, category: .salary,
            amount: Money(390), cycle: .monthly, dayOfCycle: 10, accountID: nil, accountName: nil
        )
        let entry = await model(recurring: InMemoryRecurringRepository(items: [customValid, invalidCategory, mismatchedCategory]))

        entry.selectedPresetID = customValid.id
        #expect(entry.category == TransactionCategory("生活"), "優先套用週期項目的有效標準分類，而非詞庫推薦的居家水電")
        #expect(entry.categoryHintText == nil)

        entry.selectedPresetID = invalidCategory.id
        #expect(entry.category == TransactionCategory("居家水電"), "無有效標準分類時回退依備註推薦")
        #expect(entry.categoryHintText == "智慧推薦為【居家水電】")

        entry.selectedPresetID = mismatchedCategory.id
        #expect(entry.category == TransactionCategory("數位訂閱"), "跨類型無效分類也回退依備註推薦")
        #expect(entry.categoryHintText == "智慧推薦為【數位訂閱】")
    }

    @Test("歷史異常的項目(私帳記在公用帳戶,上游 308ad99 之前建立的)也只帶入金額與備註:不帶帳戶、不動歸屬,不會一鍵記錯(#388)")
    func anomalousPresetDoesNotBringTheJointAccount() async {
        let joint = Account.bank(SampleAccounts.meiJointFund)
        let anomaly = RecurringItem(
            id: RecurringItemID("anomaly"), name: "共同基金扣的私帳", type: .expense, amount: Money(900), cycle: .monthly,
            dayOfCycle: 3, accountID: joint.id, accountName: joint.name, isShared: false
        )
        let entry = QuickEntryModel(
            transactions: transactions,
            accounts: InMemoryAccountRepository(accounts: SampleAccounts.all + [joint], summary: .zero),
            recurring: InMemoryRecurringRepository(items: [anomaly]), dataVersion: DataVersion(), today: { today }
        )
        entry.startNewEntry()
        await entry.prepare()
        await entry.loadRecurringPresets()
        entry.isShared = false

        entry.selectedPresetID = anomaly.id

        #expect(entry.amountText == "900")
        #expect(entry.note == "共同基金扣的私帳")
        #expect(entry.accountID == nil, "不帶入公用帳戶")
        #expect(entry.accountNotice == nil, "沒有清空什麼,不用提示")
        #expect(!entry.selectableAccounts.map(\.id).contains(joint.id), "私帳的清單照舊不列公用帳戶")
    }

    @Test("手動選過分類，帶入週期項目不覆蓋分類")
    func manualCategoryNotOverridden() async {
        let entry = await model()
        entry.chooseCategory(TransactionCategory("交通"))

        entry.selectedPresetID = RecurringItemID("sample-rent")

        #expect(entry.note == "房租")
        #expect(entry.category == TransactionCategory("交通"))
        #expect(entry.categoryHintText == nil)
    }

    @Test("備註原本就等於項目名稱時，選了週期項目仍套用該項目的標準分類並清除推薦提示")
    func selectingWithSameNoteStillAppliesCategory() async {
        let entry = await model()
        entry.note = "房租"
        // 切到收入再切回支出:分類重設為餐飲、推薦清掉，備註仍是「房租」。
        entry.type = .income
        entry.type = .expense
        #expect(entry.category == .dining)

        entry.selectedPresetID = RecurringItemID("sample-rent")

        #expect(entry.category == TransactionCategory("居家水電"))
        #expect(entry.categoryHintText == nil)
    }

    @Test("有週期項目但沒有目前類型的，不顯示選單")
    func noCandidatesOfCurrentType() async throws {
        let expenses = try await InMemoryRecurringRepository.sample().items(scope: .all).filter { $0.type == .expense }
        let entry = await model(recurring: InMemoryRecurringRepository(items: expenses))
        #expect(!entry.presetCandidates.isEmpty)

        entry.type = .income

        #expect(entry.presetCandidates.isEmpty)
    }

    @Test("編輯收支明細不顯示選單")
    func editorHasNoCandidates() async {
        let editor = TransactionEditorModel(
            editing: Transaction(
                id: TransactionID("rent"), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name,
                type: .expense, category: TransactionCategory("居家水電"), amount: Money(12000), note: "房租", date: today,
                isShared: true, recorderName: "小明", recordedAt: nil
            ),
            transactions: transactions, accounts: InMemoryAccountRepository.sample(), dataVersion: DataVersion()
        )
        await editor.prepare()
        await editor.loadRecurringPresets()

        #expect(editor.presetCandidates.isEmpty)
    }

    @Test("選回「不套用」保留已填的金額與備註;之後仍可自由修改")
    func clearingKeepsFilledFields() async {
        let entry = await model()
        entry.selectedPresetID = RecurringItemID("sample-rent")
        entry.amountText = "11500"

        entry.selectedPresetID = nil

        #expect(entry.amountText == "11500")
        #expect(entry.note == "房租")
    }

    @Test("切換支出／收入時選單重設為「不套用」")
    func switchingTypeResetsSelection() async {
        let entry = await model()
        entry.selectedPresetID = RecurringItemID("sample-rent")

        entry.type = .income

        #expect(entry.selectedPresetID == nil)
    }

    @Test("送出成功與重新打開都重設為「不套用」;送出的收支只是一般收支")
    func resetsAfterSaveAndReopen() async throws {
        let entry = await model()
        entry.selectedPresetID = RecurringItemID("sample-rent")
        entry.accountID = SampleAccounts.savings.id
        #expect(await entry.save())
        #expect(entry.selectedPresetID == nil)
        let draft = try #require(await transactions.createdDrafts.last)
        #expect(draft.amount == Money(12000))
        #expect(draft.note == "房租")

        entry.selectedPresetID = RecurringItemID("sample-insurance")
        entry.startNewEntry()
        #expect(entry.selectedPresetID == nil)
    }

    @Test("週期項目載入失敗時沒有候選，記一筆照常可用")
    func loadFailureLeavesNoCandidates() async {
        let recurring = InMemoryRecurringRepository.sample()
        await recurring.fail(with: .unreadableResponse)
        let entry = await model(recurring: recurring)

        #expect(entry.presetCandidates.isEmpty)
        entry.accountID = SampleAccounts.savings.id
        entry.amountText = "80"
        #expect(await entry.save())
    }
}
