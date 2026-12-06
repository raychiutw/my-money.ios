import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("編輯收支明細")
struct TransactionEditorTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let repository = InMemoryTransactionRepository(transactions: [])
    private let dataVersion = DataVersion()

    private func editor(for transaction: Transaction, accounts: [Account]? = nil) async -> TransactionEditorModel {
        let editor = TransactionEditorModel(
            editing: transaction,
            transactions: repository,
            accounts: accounts.map { InMemoryAccountRepository(accounts: $0, summary: .zero) } ?? InMemoryAccountRepository.sample(),
            dataVersion: dataVersion
        )
        await editor.prepare()
        return editor
    }

    private var headphones: Transaction {
        SampleTransactions.make(today: today).first { $0.note == "耳機" }!
    }

    // MARK: 成對系統交易(上游 ADR 0031,#313)

    private var transfer: Transaction {
        Transaction(
            id: TransactionID("t-transfer"), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name, type: .expense,
            category: .internalTransfer, amount: Money(5000), note: "轉到現金", date: today, isShared: false, recorderName: "小明"
        )
    }

    @Test("系統紀錄的編輯器鎖定帳戶、分類、收支方向,並說明原因;一般交易沒有鎖")
    func systemRecordIsStructureLocked() async {
        let locked = await editor(for: transfer)
        #expect(locked.isStructureLocked)
        #expect(locked.lockedNotice == "帳戶與收支方向不能更改，選錯請刪除這筆後重新記帳")
        let normal = await editor(for: headphones)
        #expect(!normal.isStructureLocked)
        #expect(normal.lockedNotice == nil)
    }

    @Test("儲存系統紀錄:帳戶、分類、收支方向原樣送出,只有金額、日期、備註改")
    func systemRecordSavesOnlyAmountDateNote() async {
        let editor = await editor(for: transfer)
        editor.amountText = "6000"
        editor.note = "改過"
        editor.date = today.addingDays(-1)

        #expect(await editor.save())

        let draft = await repository.updatedDrafts[transfer.id]
        #expect(draft?.accountID == transfer.accountID)
        #expect(draft?.category == .internalTransfer)
        #expect(draft?.type == .expense)
        #expect(draft?.amount == Money(6000))
        #expect(draft?.note == "改過")
        #expect(draft?.date == today.addingDays(-1))
    }

    @Test("鎖定的系統紀錄:「列入下期帳單」維持原值送出(不能被改),帳戶名稱載入前就有")
    func lockedRecordKeepsDeferralAndShowsAccountName() async {
        let repayment = Transaction(
            id: TransactionID("t-repay"), accountID: SampleAccounts.card.id, accountName: SampleAccounts.card.name, type: .income,
            category: .creditCardRepayment, amount: Money(5000), note: "", date: today, isShared: false, recorderName: "小明"
        )
        let editor = TransactionEditorModel(
            editing: repayment, transactions: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion
        )
        #expect(editor.lockedAccountName == SampleAccounts.card.name, "還沒 prepare 也要有帳戶名稱")
        await editor.prepare()
        editor.defersToNextStatement = true

        #expect(await editor.save())

        #expect(await repository.updatedDrafts[repayment.id]?.defersToNextStatement == false)
    }

    @Test("鎖定的欄位即使被改也不會送出新值(防呆)")
    func lockedFieldsIgnoreChanges() async {
        let editor = await editor(for: transfer)
        editor.type = .income
        editor.chooseCategory(.dining)
        editor.accountID = SampleAccounts.card.id

        #expect(await editor.save())

        let draft = await repository.updatedDrafts[transfer.id]
        #expect(draft?.type == .expense)
        #expect(draft?.category == .internalTransfer)
        #expect(draft?.accountID == transfer.accountID)
    }

    @Test("帶入原值，家人記的也能編輯")
    func prefillsOriginalValues() async {
        let editor = await editor(for: headphones)

        #expect(editor.title == "編輯收支明細")
        #expect(!editor.isShared)
        #expect(editor.type == .expense)
        #expect(editor.category == TransactionCategory("購物"))
        #expect(editor.amountText == "880")
        #expect(editor.note == "耳機")
        #expect(editor.date == today)
        #expect(editor.accountID == SampleAccounts.card.id)
    }

    @Test("儲存時 PUT 原本的紀錄，資料版本遞增")
    func savingUpdatesTransaction() async {
        let editor = await editor(for: headphones)
        editor.amountText = "990"
        editor.isShared = true

        #expect(await editor.save())

        #expect(await repository.updatedDrafts == [headphones.id: TransactionDraft(
            accountID: SampleAccounts.card.id,
            type: .expense,
            category: TransactionCategory("購物"),
            amount: Money(990),
            note: "耳機",
            date: today,
            isShared: true
        )])
        #expect(dataVersion.value == 1)
    }

    @Test("金額無效時提示「請輸入有效的金額」")
    func requiresValidAmount() async {
        let editor = await editor(for: headphones)
        editor.amountText = "0"

        #expect(!(await editor.save()))

        #expect(editor.errorMessage == "請輸入有效的金額")
        #expect(dataVersion.value == 0)
    }

    @Test("沒選資產帳戶時提示「請先建立並選擇帳戶」")
    func requiresAccount() async {
        let editor = await editor(for: headphones)
        editor.accountID = nil

        #expect(!(await editor.save()))

        #expect(editor.errorMessage == "請先建立並選擇帳戶")
    }

    // MARK: 信用卡「列入下期帳單」(上游 ADR 0020，#184)

    @Test("只有選了信用卡才有「列入下期帳單」;切到別的帳戶就收起並重設")
    func deferOnlyForCreditCards() async {
        let editor = await editor(for: headphones)
        #expect(editor.isCreditCardSelected, "耳機是刷卡的")

        editor.defersToNextStatement = true
        editor.accountID = SampleAccounts.savings.id

        #expect(!editor.isCreditCardSelected)
        #expect(!editor.defersToNextStatement, "切到活存帳戶之後，延期勾選要重設")
    }

    @Test("編輯一筆已延至下期的刷卡:勾選帶入原值;取消勾選後儲存送出 false")
    func prefillAndSendDeferFlag() async {
        let deferred = Transaction(
            id: TransactionID("deferred"), accountID: SampleAccounts.card.id, accountName: SampleAccounts.card.name,
            type: .expense, category: .dining, amount: Money(321), note: "延至下期", date: today, isShared: false,
            recorderName: nil, billing: .deferred
        )
        let editor = await editor(for: deferred)
        #expect(editor.defersToNextStatement)

        editor.defersToNextStatement = false
        #expect(await editor.save())

        #expect(await repository.updatedDrafts[deferred.id]?.defersToNextStatement == false)
    }

    @Test("非信用卡帳戶就算勾選狀態殘留，也不送延期")
    func nonCardNeverSendsDefer() async {
        let editor = await editor(for: headphones)
        editor.defersToNextStatement = true
        editor.accountID = SampleAccounts.savings.id
        editor.defersToNextStatement = true

        #expect(await editor.save())

        #expect(await repository.updatedDrafts[headphones.id]?.defersToNextStatement == false)
    }

    // MARK: 家庭公用帳戶禁止記私帳(上游 308ad99、#260、#261,#387)

    private let jointFund = Account.bank(SampleAccounts.meiJointFund)
    private var withJoint: [Account] { SampleAccounts.all + [jointFund] }

    private func entry(on account: Account, shared: Bool, system: Bool = false) -> Transaction {
        Transaction(
            id: TransactionID("t-joint"), accountID: account.id, accountName: account.name, type: .expense,
            category: system ? .internalTransfer : .dining, amount: Money(100), note: "歷史", date: today, isShared: shared,
            recorderName: "小明"
        )
    }

    @Test("歷史異常:私帳記在公用帳戶的收支,打開時帳戶視為未選並提示,沒改選就不能儲存;不自動遷移改寫")
    func historicalPersonalOnJointMustBeFixedBeforeSaving() async {
        let editor = await editor(for: entry(on: jointFund, shared: false), accounts: withJoint)

        #expect(editor.accountID == nil, "不替他選別的帳戶")
        #expect(editor.accountNotice == "家庭公用帳戶不能記個人私帳，請改選個人帳戶或改記家庭公帳")
        #expect(!(await editor.save()))
        #expect(await repository.updatedDrafts.isEmpty, "沒送出任何修改")
    }

    @Test("歷史異常的修正方式一:改選個人帳戶;方式二:改成家庭公帳再選帳戶(公用帳戶可選)")
    func historicalAnomalyCanBeFixedEitherWay() async {
        let personal = await editor(for: entry(on: jointFund, shared: false), accounts: withJoint)
        personal.accountID = SampleAccounts.savings.id
        #expect(personal.accountNotice == nil)
        #expect(await personal.save())
        #expect(await repository.updatedDrafts[TransactionID("t-joint")]?.accountID == SampleAccounts.savings.id)

        let shared = await editor(for: entry(on: jointFund, shared: false), accounts: withJoint)
        shared.isShared = true
        #expect(shared.accountNotice == nil)
        #expect(shared.selectableAccounts.map(\.id).contains(jointFund.id))
        shared.accountID = jointFund.id
        #expect(await shared.save())
        let draft = await repository.updatedDrafts[TransactionID("t-joint")]
        #expect(draft?.accountID == jointFund.id && draft?.isShared == true)
    }

    @Test("沒有異常的不受影響:公帳記在公用帳戶、私帳記在個人帳戶,帳戶原樣、沒有提示")
    func normalEntriesAreUntouched() async {
        let sharedOnJoint = await editor(for: entry(on: jointFund, shared: true), accounts: withJoint)
        #expect(sharedOnJoint.accountID == jointFund.id)
        #expect(sharedOnJoint.accountNotice == nil)

        let personalOnPersonal = await editor(for: entry(on: .bank(SampleAccounts.savings), shared: false), accounts: withJoint)
        #expect(personalOnPersonal.accountID == SampleAccounts.savings.id)
        #expect(personalOnPersonal.accountNotice == nil)
        #expect(!personalOnPersonal.selectableAccounts.map(\.id).contains(jointFund.id), "私帳不列公用帳戶")
    }

    @Test("編輯時把公帳的收支改成私帳:公用帳戶清空並提示,跟記一筆一樣")
    func switchingToPersonalWhileEditing() async {
        let editor = await editor(for: entry(on: jointFund, shared: true), accounts: withJoint)

        editor.isShared = false

        #expect(editor.accountID == nil)
        #expect(editor.accountNotice != nil)
        #expect(!(await editor.save()))
    }

    @Test("成對系統紀錄不受防線影響:帳戶鎖定、原樣送出(後端的成對編輯在防線之前處理)")
    func lockedSystemRecordIsExempt() async {
        let locked = await editor(for: entry(on: jointFund, shared: false, system: true), accounts: withJoint)

        #expect(locked.isStructureLocked)
        #expect(locked.accountID == jointFund.id)
        #expect(locked.accountNotice == nil)
        locked.amountText = "150"
        #expect(await locked.save())
        #expect(await repository.updatedDrafts[TransactionID("t-joint")]?.accountID == jointFund.id)
    }
}

/// 編輯頁的建立時間(#290):唯讀,用後端的建立時間(台灣時間);沒有資料的舊交易不顯示;記一筆沒有。
@MainActor
@Suite("編輯頁的建立時間")
struct CreatedAtTests {
    private func transaction(recordedAt: Date?) -> Transaction {
        Transaction(
            id: TransactionID("created"), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name,
            type: .expense, category: .dining, amount: Money(120), note: "午餐", date: CalendarDay(year: 2026, month: 9, day: 28),
            isShared: false, recorderName: "小明", recordedAt: recordedAt
        )
    }

    private func editor(_ transaction: Transaction) -> TransactionEditorModel {
        TransactionEditorModel(
            editing: transaction, transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository.sample(), dataVersion: DataVersion(), locale: Locale(identifier: "zh_Hant_TW")
        )
    }

    @Test("建立時間用台灣時間的完整日期時間")
    func createdAtText() throws {
        // UTC 2026-09-27 19:57:02 = 台灣 9/28 03:57。
        let date = try #require(RecordedTime.date(fromBackend: "2026-09-27 19:57:02"))
        #expect(editor(transaction(recordedAt: date)).createdAtText == "2026年9月28日 03:57")
    }

    @Test("沒有建立時間的舊交易:不顯示這一列")
    func noCreatedAt() {
        #expect(editor(transaction(recordedAt: nil)).createdAtText == nil)
    }

    @Test("修改時間(上游 #163,#326):用台灣時間的完整日期時間;沒修改過(null)不顯示")
    func updatedAtText() throws {
        let updated = try #require(RecordedTime.date(fromBackend: "2026-11-02 19:30:00"))
        let edited = Transaction(
            id: TransactionID("u"), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name, type: .expense,
            category: .dining, amount: Money(120), note: "午餐", date: CalendarDay(year: 2026, month: 9, day: 28), isShared: false,
            recorderName: "小明", updatedAt: updated
        )
        // UTC 11/2 19:30 = 台灣 11/3 03:30。
        #expect(editor(edited).updatedAtText == "2026年11月3日 03:30")
        #expect(editor(transaction(recordedAt: nil)).updatedAtText == nil)
    }

    @Test("記一筆沒有建立時間(還沒建立)")
    func quickEntryHasNone() {
        let model = QuickEntryModel(
            transactions: InMemoryTransactionRepository(transactions: []), accounts: InMemoryAccountRepository.sample(),
            recurring: InMemoryRecurringRepository(items: []), dataVersion: DataVersion()
        )
        #expect(model.createdAtText == nil)
    }
}
