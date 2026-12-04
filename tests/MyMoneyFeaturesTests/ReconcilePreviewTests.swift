import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 校準未出帳先預覽再確認(上游 `8ff5179`、#380):唯讀預覽 sheet,確認才呼叫校準。
@MainActor
@Suite("校準未出帳預覽")
struct ReconcilePreviewTests {
    private let dataVersion = DataVersion()
    private let today = CalendarDay(year: 2026, month: 12, day: 5)

    private func item(
        _ id: String, _ kind: StatementItem.Kind = .expense, amount: Decimal, day: Int, month: Int = 11, note: String,
        shared: HouseholdPayment? = nil, deferred: Bool = false
    ) -> StatementItem {
        StatementItem(
            id: TransactionID(id), kind: kind, amount: Money(amount), date: CalendarDay(year: 2026, month: month, day: day),
            category: TransactionCategory("購物"), note: note, isShared: shared != nil, householdPayment: shared,
            isPriorDeferred: false, isInitiallyDeferred: deferred
        )
    }

    /// 錄下來的 `accounts-reconcile-preview.json` 的內容。
    private var sample: ReconcilePreview {
        ReconcilePreview(
            period: .init(
                start: CalendarDay(year: 2026, month: 10, day: 16), end: CalendarDay(year: 2026, month: 11, day: 15),
                previousStatement: CalendarDay(year: 2026, month: 10, day: 15)
            ),
            unbilled: .init(current: Money(4200), projected: Money(2200), difference: Money(-2000)),
            billed: .init(current: Money(16380), projected: Money(2000), difference: Money(-14380)),
            hasChanges: true, expense: Money(2500), expenseCount: 3, refund: Money(300), refundCount: 1, deferredCount: 1,
            sharedUnbilled: Money(800), personalUnbilled: Money(1400), reimbursedSharedCount: 1, priorSettleNet: Money(2000),
            items: [
                item("t1", amount: 1200, day: 1, month: 12, note: "午餐"),
                item("t2", amount: 500, day: 28, note: "延後", deferred: true),
                item("t3", .refund, amount: 300, day: 25, note: "刷退"),
                item("t4", amount: 800, day: 20, note: "日用品", shared: .advancePending),
                item("t5", amount: 450, day: 18, note: "已報銷", shared: .advanceReimbursed),
            ],
            priorItems: [item("t6", amount: 2000, day: 10, month: 10, note: "歷史")]
        )
    }

    private func loaded(
        _ preview: ReconcilePreview? = nil, card: CreditCard = SampleAccounts.card, repository: InMemoryAccountRepository? = nil
    ) async -> (ReconcilePreviewModel, InMemoryAccountRepository) {
        let repository = repository ?? InMemoryAccountRepository.sample()
        await repository.setReconcilePreview(preview ?? sample, for: card.id)
        let model = detail(card, repository: repository).makeReconcilePreview(locale: Locale(identifier: "zh_Hant_TW"))!
        await model.load()
        return (model, repository)
    }

    private func detail(_ card: CreditCard, repository: InMemoryAccountRepository) -> CreditCardDetailModel {
        CreditCardDetailModel(
            card: card, bankAccounts: [SampleAccounts.savings], loadedVersion: dataVersion.value, scope: .all,
            repository: repository, dataVersion: dataVersion, today: { today }
        )
    }

    @Test("打開時載入後端的預覽;摘要:校準後未出帳淨額與筆數、有差異時寫校準前後與差額")
    func summary() async {
        let (model, repository) = await loaded()

        #expect(await repository.reconcilePreviewFetchCount == 1)
        #expect(model.periodText == "10月16日 ～ 11月15日")
        #expect(model.netTitle == "校準後未出帳淨額(5 筆)")
        #expect(model.netAmount == Money(2200))
        #expect(model.statusText == "偵測到可校準差異")
        #expect(model.changeRows == [
            ReconcileChangeRow(title: "未出帳款", current: Money(4200), projected: Money(2200), difference: Money(-2000)),
            ReconcileChangeRow(title: "已出帳待繳款", current: Money(16380), projected: Money(2000), difference: Money(-14380)),
        ])
    }

    @Test("刷卡與刷退各自的金額與筆數、延至下期的筆數;公私拆解與家庭已報銷的筆數")
    func composition() async {
        let (model, _) = await loaded()

        #expect(model.expenseTitle == "刷卡金額(3 筆)")
        #expect(model.refundTitle == "刷退折抵(1 筆)")
        #expect(model.deferredNote == "含 1 筆延至下期")
        #expect(model.preview?.sharedUnbilled == Money(800))
        #expect(model.reimbursedNote == "含 1 筆公帳已由家庭報銷結清")
    }

    @Test("明細膠囊:延至下期、公帳的報銷狀態、私帳;歷史待歸入另一區,標示確認後歸入已出帳與上期結帳日")
    func itemsAndPriorSection() async throws {
        let (model, _) = await loaded()

        #expect(model.itemBadgeText(model.items[0]) == "個人私帳")
        #expect(model.itemBadgeText(model.items[1]) == "延至下期・個人私帳")
        #expect(model.itemBadgeText(model.items[3]) == "家庭公帳・待報銷")
        #expect(model.itemBadgeText(model.items[4]) == "家庭公帳・已撥款")
        #expect(model.priorItems.map(\.note) == ["歷史"])
        #expect(model.priorTitle == "確認校準後將自動歸入已出帳(1 筆，淨額 $2,000)")
        #expect(model.priorNote == "日期在上期結帳日 10月15日(含)之前、沒勾「延至下期」的款項，確認校準後自動轉為已出帳")
    }

    @Test("帳目一致:寫「帳目一致，無差額」,沒有差額列,仍可確認")
    func noDifference() async {
        let unchanged = ReconcilePreview(
            period: nil, unbilled: .init(current: Money(650), projected: Money(650), difference: .zero),
            billed: .init(current: .zero, projected: .zero, difference: .zero), hasChanges: false,
            expense: Money(650), expenseCount: 1, refund: .zero, refundCount: 0, deferredCount: 0,
            sharedUnbilled: .zero, personalUnbilled: Money(650), reimbursedSharedCount: 0, priorSettleNet: .zero,
            items: [item("x", amount: 650, day: 2, month: 12, note: "晚餐")], priorItems: []
        )
        let (model, _) = await loaded(unchanged)

        #expect(model.statusText == "帳目一致，無差額")
        #expect(model.changeRows.isEmpty)
        #expect(model.periodText == nil, "沒設結帳日沒有結算區間")
        #expect(model.priorTitle == nil, "沒有歷史待歸入就沒有那一區")
        #expect(model.deferredNote == nil)
        #expect(model.reimbursedNote == nil)
        #expect(model.canConfirm)
    }

    @Test("確認校準:送出期間不能再按,成功回傳後端的訊息、資料版本遞增", .timeLimit(.minutes(1)))
    func confirm() async {
        let gate = Gate()
        let repository = InMemoryAccountRepository.sample(gate: gate)
        await repository.setReconcilePreview(sample, for: SampleAccounts.card.id)
        let model = detail(SampleAccounts.card, repository: repository).makeReconcilePreview()!
        let loading = Task { await model.load() }
        await gate.waitUntilReached()
        await gate.open()
        await loading.value

        let submitting = Task { await model.submit() }
        await gate.waitUntilReached()
        #expect(model.isSaving)
        #expect(!model.canConfirm)
        await gate.open()
        let message = await submitting.value

        #expect(message == "已自動校準「iOS 測試信用卡」未出帳金額為 NT$ 3,500")
        #expect(await repository.reconciledIDs == [SampleAccounts.card.id])
        #expect(dataVersion.value == 1)
    }

    @Test("只是打開預覽、關閉:不送校準,資料版本不變")
    func closingDoesNotReconcile() async {
        let (_, repository) = await loaded()

        #expect(await repository.reconciledIDs.isEmpty)
        #expect(dataVersion.value == 0)
    }

    @Test("載入失敗或校準失敗:照顯示後端的訊息;校準失敗資料版本不變")
    func failures() async {
        let repository = InMemoryAccountRepository.sample()
        await repository.fail(with: .rejected("信用卡不存在或無權限"))
        let model = detail(SampleAccounts.card, repository: repository).makeReconcilePreview()!
        await model.load()
        #expect(model.preview == nil)
        #expect(model.errorMessage == "信用卡不存在或無權限")
        #expect(!model.canConfirm)

        let (loaded, failing) = await loaded()
        await failing.fail(with: .rejected("權限不足：個人信用卡校準僅限持卡人本人操作"))
        #expect(await loaded.submit() == nil)
        #expect(loaded.errorMessage == "權限不足：個人信用卡校準僅限持卡人本人操作")
        #expect(dataVersion.value == 0)
    }

    @Test("沒有操作權限的卡(他人的個人卡)打不開預覽;帳戶頁的選單也一樣")
    func permission() async {
        let me = InMemoryAuthRepository.Member.sample.user.id
        let others = CreditCard(
            id: AccountID("mei-card"), name: "小美的卡", colorHex: "#FFD4A0", billedDebt: Money(100), unbilledDebt: .zero,
            creditLimit: nil, statementDay: 15, paymentDueDay: 5, isJointFund: false, ownerID: UserID("sample-mei")
        )
        let permissions = PermissionsModel(userID: me, role: .member)
        let model = CreditCardDetailModel(
            card: others, bankAccounts: [], loadedVersion: dataVersion.value, scope: .household,
            repository: InMemoryAccountRepository.sample(), dataVersion: dataVersion, permissions: permissions, today: { today }
        )
        #expect(model.makeReconcilePreview() == nil)

        let accounts = AccountsModel(
            repository: InMemoryAccountRepository(accounts: [.creditCard(others)], summary: SampleAccounts.summary),
            dataVersion: dataVersion, permissions: permissions, defaults: UserDefaults.isolated()
        )
        #expect(accounts.makeReconcilePreview(for: others) == nil)
        let mine = AccountsModel(
            repository: InMemoryAccountRepository.sample(), dataVersion: dataVersion, defaults: UserDefaults.isolated()
        )
        #expect(mine.makeReconcilePreview(for: SampleAccounts.card)?.card == SampleAccounts.card)
    }
}
