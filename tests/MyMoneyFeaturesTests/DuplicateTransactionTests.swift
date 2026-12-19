import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("複製為新收支（上游 20285f4）")
struct DuplicateTransactionTests {
    private let today = CalendarDay(year: 2026, month: 12, day: 19)
    private let pastDay = CalendarDay(year: 2026, month: 11, day: 5)

    private func makeQuickEntry(
        accounts: [Account] = SampleAccounts.all + [.bank(SampleAccounts.meiJointFund)],
        presets: [QuickEntryPreset] = [],
        recurring: [RecurringItem] = [],
        memory: AccountMemory? = nil
    ) -> QuickEntryModel {
        QuickEntryModel(
            transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository(accounts: accounts, summary: .zero),
            recurring: InMemoryRecurringRepository(items: recurring),
            quickPresets: InMemoryQuickEntryPresetRepository(presets: presets),
            dataVersion: DataVersion(),
            accountMemory: memory,
            today: { today }
        )
    }

    @Test("複製既有收支：預填類型、分類（鎖定且清除推薦）、金額、備註、歸屬；重設日期為今天、關閉延至下期並清除週期與常用狀態")
    func prepareDuplicatePrefillsAndResetsTransientState() async {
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
        let quickPreset = QuickEntryPreset(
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
        let model = makeQuickEntry(presets: [quickPreset], recurring: [recurringItem])
        await model.prepare()
        await model.loadRecurringPresets()

        // 先模擬表單上有殘留狀態：套用常用選項、週期項目、勾選延至下期與順手存為常用、觸發推薦
        model.applyQuickPreset(quickPreset)
        model.selectedPresetID = recurringItem.id
        model.accountID = SampleAccounts.card.id
        model.defersToNextStatement = true
        model.saveAsQuickPreset = true

        let source = Transaction(
            id: TransactionID("tx-old"),
            accountID: SampleAccounts.card.id,
            accountName: SampleAccounts.card.name,
            type: .expense,
            category: TransactionCategory("購物"),
            amount: Money(880),
            note: "耳機",
            date: pastDay,
            isShared: false,
            recorderName: "小明",
            billing: .deferred
        )

        #expect(model.prepareDuplicate(source))
        model.startNewEntry()
        await model.prepare()

        #expect(model.type == .expense)
        #expect(model.category == TransactionCategory("購物"))
        #expect(model.isCategoryChosen)
        #expect(model.recommendation == nil)
        #expect(model.amountText == "880")
        #expect(model.note == "耳機")
        #expect(!model.isShared)
        #expect(model.date == today)
        #expect(!model.defersToNextStatement)
        #expect(model.selectedPresetID == nil)
        #expect(model.activeQuickPresetID == nil)
        #expect(!model.saveAsQuickPreset)
        #expect(model.accountID == SampleAccounts.card.id)

        // 分類已鎖定：之後改備註不再覆蓋分類也不顯示推薦
        model.note = "麥當勞午餐"
        #expect(model.category == TransactionCategory("購物"))
        #expect(model.recommendation == nil)
    }

    @Test("系統分類不可複製：回傳 false 且不動表單既有狀態")
    func prepareDuplicateIgnoresSystemRecords() async {
        let model = makeQuickEntry()
        await model.prepare()
        model.amountText = "250"
        model.note = "原本的備註"

        for category in TransactionCategory.systemCategories {
            let systemTx = Transaction(
                id: TransactionID("sys-\(category.name)"),
                accountID: SampleAccounts.savings.id,
                accountName: SampleAccounts.savings.name,
                type: .expense,
                category: category,
                amount: Money(5000),
                note: "系統紀錄",
                date: pastDay,
                isShared: true,
                recorderName: "小明"
            )
            #expect(!model.prepareDuplicate(systemTx))
        }

        #expect(model.amountText == "250")
        #expect(model.note == "原本的備註")
    }

    @Test("原帳戶不可用或違反家庭公用帳戶防線時清空帳戶，且不被 AccountMemory 覆蓋")
    func prepareDuplicateClearsUnavailableOrGuardedAccountWithoutMemoryFallback() async {
        let suite = "DuplicateAccountGuard-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        memory.remember(SampleAccounts.savings.id)

        // 情境 A：帳戶清單尚未載入時就呼叫複製，原帳戶是他人私帳（不在可用清單內）
        let unavailableSource = Transaction(
            id: TransactionID("tx-other-account"),
            accountID: AccountID("others-private-account"),
            accountName: "小美的私帳",
            type: .expense,
            category: .dining,
            amount: Money(320),
            note: "晚餐-水煎包",
            date: pastDay,
            isShared: true,
            recorderName: "小美",
            recorderID: UserID("mei")
        )
        let modelA = makeQuickEntry(memory: memory)
        #expect(modelA.prepareDuplicate(unavailableSource))
        modelA.startNewEntry()
        await modelA.prepare()

        #expect(modelA.accountID == nil, "原帳戶不在可用清單內應清空，且不被 AccountMemory 補回")
        #expect(modelA.note == "晚餐-水煎包")
        #expect(modelA.amountText == "320")

        // 情境 B：帳戶清單已載入，歷史異常（個人私帳記在家庭公用帳戶）須被 JointAccountGuard 過濾清空
        let guardedSource = Transaction(
            id: TransactionID("tx-joint-personal"),
            accountID: SampleAccounts.meiJointFund.id,
            accountName: SampleAccounts.meiJointFund.name,
            type: .expense,
            category: .dining,
            amount: Money(150),
            note: "歷史異常私帳",
            date: pastDay,
            isShared: false,
            recorderName: "小明"
        )
        let modelB = makeQuickEntry(memory: memory)
        await modelB.prepare()
        #expect(modelB.prepareDuplicate(guardedSource))
        modelB.startNewEntry()
        await modelB.prepare()

        #expect(modelB.accountID == nil, "個人私帳不可選家庭公用帳戶，應清空且不被 AccountMemory 覆蓋")
        #expect(modelB.accountNotice == nil)
    }

    @Test("複製舊自訂分類的收支時，表單分類清單保留該分類供顯示")
    func prepareDuplicateKeepsLegacyCategoryInCategoriesList() async {
        let legacy = Transaction(
            id: TransactionID("tx-legacy"),
            accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name,
            type: .income,
            category: TransactionCategory("副業"),
            amount: Money(4000),
            note: "接案",
            date: pastDay,
            isShared: false,
            recorderName: "小明"
        )
        let model = makeQuickEntry()
        await model.prepare()

        #expect(model.prepareDuplicate(legacy))
        #expect(model.category == TransactionCategory("副業"))
        #expect(model.categories.contains(TransactionCategory("副業")))
    }

    @Test("收支明細列選單顯示規則：可編輯或可複製即顯示 ⋯；他人記的家庭公帳不可編輯但可複製，系統紀錄不可複製")
    func rowMenuVisibilityCombinesModifyAndDuplicate() {
        let me = UserID("me")
        let mei = UserID("mei")
        let memberList = TransactionsModel(
            repository: InMemoryTransactionRepository(transactions: []),
            dataVersion: DataVersion(),
            currentUser: me,
            permissions: PermissionsModel(userID: me, role: .member),
            today: { today }
        )

        func tx(_ id: String, category: TransactionCategory, recorderID: UserID, shared: Bool = true) -> Transaction {
            Transaction(
                id: TransactionID(id),
                accountID: SampleAccounts.savings.id,
                accountName: SampleAccounts.savings.name,
                type: .expense,
                category: category,
                amount: Money(200),
                note: id,
                date: today,
                isShared: shared,
                recorderName: recorderID == me ? "小明" : "小美",
                recorderID: recorderID
            )
        }

        let othersSharedNormal = tx("others-shared", category: .dining, recorderID: mei)
        #expect(!memberList.canModify(othersSharedNormal))
        #expect(othersSharedNormal.canDuplicate)
        #expect(memberList.hasRowMenu(for: othersSharedNormal))
        #expect(memberList.lockReason(for: othersSharedNormal) != nil)

        let othersSharedSystem = tx("others-system", category: .creditCardRepayment, recorderID: mei)
        #expect(!memberList.canModify(othersSharedSystem))
        #expect(!othersSharedSystem.canDuplicate)
        #expect(!memberList.hasRowMenu(for: othersSharedSystem))

        let ownNormal = tx("own-normal", category: .dining, recorderID: me)
        #expect(memberList.canModify(ownNormal))
        #expect(ownNormal.canDuplicate)
        #expect(memberList.hasRowMenu(for: ownNormal))

        let ownSystem = tx("own-system", category: .internalTransfer, recorderID: me)
        #expect(memberList.canModify(ownSystem))
        #expect(!ownSystem.canDuplicate)
        #expect(memberList.hasRowMenu(for: ownSystem))
    }

    @Test("編輯表單入口：非系統分類可複製，系統分類與新增模式不顯示編輯表單複製按鈕")
    func editorCanDuplicateMatchesNonSystemRecord() {
        let normal = Transaction(
            id: TransactionID("tx-normal"),
            accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name,
            type: .expense,
            category: .dining,
            amount: Money(120),
            note: "午餐",
            date: today,
            isShared: true,
            recorderName: "小明"
        )
        let system = Transaction(
            id: TransactionID("tx-system"),
            accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name,
            type: .expense,
            category: .atmWithdrawal,
            amount: Money(1000),
            note: "提款",
            date: today,
            isShared: false,
            recorderName: "小明"
        )
        let normalEditor = TransactionEditorModel(
            editing: normal,
            transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository.sample(),
            dataVersion: DataVersion()
        )
        let systemEditor = TransactionEditorModel(
            editing: system,
            transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository.sample(),
            dataVersion: DataVersion()
        )
        let quickEntry = makeQuickEntry()

        #expect(normalEditor.canDuplicate)
        #expect(!systemEditor.canDuplicate)
        #expect(!quickEntry.canDuplicate)
    }
}
