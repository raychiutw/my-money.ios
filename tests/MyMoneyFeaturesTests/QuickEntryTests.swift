import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("記一筆")
struct QuickEntryTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let transactions = InMemoryTransactionRepository(transactions: [])
    private let dataVersion = DataVersion()

    private func model(accounts: [Account] = SampleAccounts.all) async -> QuickEntryModel {
        let model = QuickEntryModel(
            transactions: transactions,
            accounts: InMemoryAccountRepository(accounts: accounts, summary: .zero),
            recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion,
            today: { today }
        )
        await model.prepare()
        return model
    }

    @Test("預設值：家庭公帳、支出、餐飲、今天;帳戶是空的，不預選任何一個(上游 ADR 0011，#109)")
    func defaults() async {
        let entry = await model()

        #expect(entry.isShared)
        #expect(entry.type == .expense)
        #expect(entry.category == .dining)
        #expect(entry.date == today)
        #expect(entry.accountID == nil, "不該預選第一個帳戶")
        #expect(entry.amountText == "")
    }

    @Test("記一筆:成功送出後記住帳戶,下次打開帶入(#273,偏離 ADR 0011);可以改選,沒記過時仍是空的")
    func recallsLastAccount() async {
        let suite = "QuickEntryMemory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func make() async -> QuickEntryModel {
            let model = QuickEntryModel(
                transactions: transactions,
                accounts: InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero),
                recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion,
                accountMemory: AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry),
                today: { today }
            )
            await model.prepare()
            model.startNewEntry()
            return model
        }
        let first = await make()
        #expect(first.accountID == nil, "沒記過不預選")
        first.accountID = SampleAccounts.savings.id
        first.amountText = "80"
        #expect(await first.save())

        let next = await make()
        #expect(next.accountID == SampleAccounts.savings.id, "下次打開帶入上次的帳戶")
        next.accountID = nil
        #expect(next.accountID == nil, "可以改選")
    }

    @Test("記一筆:沒送出(取消)不更新記憶")
    func cancelDoesNotRemember() async {
        let suite = "QuickEntryMemory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        let model = QuickEntryModel(
            transactions: transactions,
            accounts: InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero),
            recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion, accountMemory: memory, today: { today }
        )
        await model.prepare()
        model.startNewEntry()
        model.accountID = SampleAccounts.savings.id
        #expect(memory.recall(among: SampleAccounts.all) == nil)
    }

    @Test("記一筆:帳戶載入失敗後重試成功,仍帶入記住的帳戶(code review)")
    func recallsAfterFailedLoadThenRetry() async {
        let suite = "QuickEntryMemory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        memory.remember(SampleAccounts.savings.id)
        let accounts = InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero)
        let model = QuickEntryModel(
            transactions: transactions, accounts: accounts, recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion, accountMemory: memory, today: { today }
        )
        model.startNewEntry()
        await accounts.fail(with: .unreadableResponse)
        await model.prepare()
        #expect(model.accountID == nil)

        await accounts.recover()
        await model.prepare()
        #expect(model.accountID == SampleAccounts.savings.id)
    }

    @Test("切到收入時分類變成「薪資」,切回支出變成「餐飲」")
    func switchingTypeResetsCategory() async {
        let entry = await model()
        entry.category = TransactionCategory("交通")

        entry.type = .income
        #expect(entry.category == .salary)
        #expect(entry.categories == TransactionCategory.incomeCategories)

        entry.type = .expense
        #expect(entry.category == .dining)
        #expect(entry.categories == TransactionCategory.expenseCategories)
    }

    @Test("還沒有任何資產帳戶時提示先建立")
    func requiresAnAccount() async {
        let entry = await model(accounts: [])
        entry.amountText = "120"

        #expect(!(await entry.save()))

        #expect(entry.errorMessage == "請先至「帳戶」建立至少一個帳戶")
    }

    @Test("有資產帳戶但沒選帳戶就儲存:提示「請選擇扣款或存入帳戶」，不送出")
    func requiresAnAccountChoice() async {
        let entry = await model()
        entry.amountText = "120"

        #expect(!(await entry.save()))

        #expect(entry.errorMessage == "請選擇扣款或存入帳戶")
        #expect(await transactions.createdDrafts.isEmpty)
        #expect(dataVersion.value == 0)
    }

    @Test("每次打開一筆新的記一筆，帳戶都清成空的，連續記帳也一樣(上游 ADR 0011，#109)")
    func startingANewEntryClearsTheAccount() async {
        let entry = await model()
        entry.accountID = SampleAccounts.card.id

        entry.startNewEntry()

        #expect(entry.accountID == nil)
    }

    /// 表單的 `.task` 在從帳戶清單頁返回時會再跑一次 `prepare`:不能因此把剛選的帳戶清掉，也不能重設分類的鎖定。
    @Test("從帳戶清單頁返回(prepare 再跑一次)時，保留剛選的帳戶與手動選過分類的鎖定")
    func prepareAgainKeepsTheChoices() async {
        let entry = await model()
        entry.chooseCategory(TransactionCategory("娛樂"))
        entry.accountID = SampleAccounts.card.id

        await entry.prepare()

        #expect(entry.accountID == SampleAccounts.card.id, "返回表單之後帳戶被清掉了")
        entry.note = "Netflix 月費"
        #expect(entry.category == TransactionCategory("娛樂"), "返回表單之後分類的鎖定被重設了")
    }

    @Test("金額不是正數時提示「請輸入有效的金額」", arguments: ["", "0", "abc", "-5", "1,000", "12.5"])
    func requiresPositiveAmount(amount: String) async {
        let entry = await model()
        entry.accountID = SampleAccounts.savings.id
        entry.amountText = amount

        #expect(!(await entry.save()))

        #expect(entry.errorMessage == "請輸入有效的金額")
        #expect(await transactions.createdDrafts.isEmpty)
    }

    @Test("記好一筆後資料版本遞增;清空金額、備註、日期和帳戶，類型、分類、歸屬保留給下一筆")
    func savingKeepsSelectionsForNextEntry() async {
        let entry = await model()
        entry.isShared = false
        entry.category = TransactionCategory("交通")
        entry.accountID = SampleAccounts.card.id
        entry.amountText = "250"
        entry.note = "  計程車  "
        entry.date = CalendarDay(year: 2026, month: 9, day: 26)

        #expect(await entry.save())

        #expect(await transactions.createdDrafts == [TransactionDraft(
            accountID: SampleAccounts.card.id,
            type: .expense,
            category: TransactionCategory("交通"),
            amount: Money(250),
            note: "計程車",
            date: CalendarDay(year: 2026, month: 9, day: 26),
            isShared: false
        )])
        #expect(dataVersion.value == 1)
        #expect(entry.amountText == "")
        #expect(entry.note == "")
        #expect(entry.date == today)
        #expect(!entry.isShared)
        #expect(entry.category == TransactionCategory("交通"))
        #expect(entry.accountID == nil, "帳戶不沿用上一筆")
    }

    @Test("儲存失敗時顯示後端的訊息，資料版本不變")
    func failureShowsMessage() async {
        await transactions.fail(with: .rejected("帳戶不存在"))
        let entry = await model()
        entry.accountID = SampleAccounts.savings.id
        entry.amountText = "120"

        #expect(!(await entry.save()))

        #expect(entry.errorMessage == "帳戶不存在")
        #expect(dataVersion.value == 0)
    }

    // MARK: 信用卡「列入下期帳單」(上游 ADR 0020，#184)

    @Test("選了信用卡才有「列入下期帳單」，預設不勾;勾了儲存會送出，成功後下一筆重設")
    func deferForCreditCards() async {
        let entry = await model()
        #expect(!entry.isCreditCardSelected)
        #expect(!entry.defersToNextStatement)

        entry.accountID = SampleAccounts.card.id
        #expect(entry.isCreditCardSelected)
        entry.amountText = "321"
        entry.defersToNextStatement = true
        #expect(await entry.save())

        #expect(await transactions.createdDrafts.last?.defersToNextStatement == true)
        #expect(!entry.defersToNextStatement, "下一筆不沿用上一筆的延期勾選")
    }

    @Test("切到非信用卡的帳戶就收起並重設，儲存不送延期")
    func switchingAwayFromTheCardResetsDefer() async {
        let entry = await model()
        entry.accountID = SampleAccounts.card.id
        entry.defersToNextStatement = true

        entry.accountID = SampleAccounts.savings.id
        #expect(!entry.isCreditCardSelected)
        #expect(!entry.defersToNextStatement)
        entry.amountText = "100"
        #expect(await entry.save())

        #expect(await transactions.createdDrafts.last?.defersToNextStatement == false)
    }

    // MARK: 家庭公用帳戶禁止記私帳(上游 308ad99、#260、#261,#387)

    private let jointFund = Account.bank(SampleAccounts.meiJointFund)
    private let jointCard = Account.creditCard(CreditCard(
        id: AccountID("joint-card"), name: "家庭卡", colorHex: "#FFD4A0", billedDebt: .zero, unbilledDebt: .zero,
        creditLimit: nil, statementDay: 15, paymentDueDay: 5, isJointFund: true
    ))
    private var mixedAccounts: [Account] { SampleAccounts.all + [jointFund, jointCard] }

    @Test("歸屬選家庭公帳:帳戶清單是完整的(公用帳戶加本人私人帳戶,保留個人代墊公帳);選個人私帳:公用帳戶(含家庭信用卡)不列")
    func personalEntryHidesJointAccounts() async {
        let entry = await model(accounts: mixedAccounts)

        entry.isShared = true
        #expect(entry.selectableAccounts.map(\.id) == mixedAccounts.map(\.id))

        entry.isShared = false
        let ids = entry.selectableAccounts.map(\.id)
        #expect(!ids.contains(jointFund.id) && !ids.contains(jointCard.id))
        #expect(ids == SampleAccounts.all.map(\.id), "個人的存款與信用卡都還在")
    }

    @Test("已經選了公用帳戶再切到私帳:帳戶清空並寫提示,不替他選別的帳戶;重新選個人帳戶或切回公帳,提示就消失")
    func switchingToPersonalClearsAJointAccount() async {
        let entry = await model(accounts: mixedAccounts)
        entry.accountID = jointFund.id

        entry.isShared = false

        #expect(entry.accountID == nil, "清空,不自動代選")
        #expect(entry.accountNotice == "家庭公用帳戶不能記個人私帳，請改選個人帳戶或改記家庭公帳")

        entry.accountID = SampleAccounts.savings.id
        #expect(entry.accountNotice == nil, "重新選了就不再提示")

        entry.accountID = nil
        entry.isShared = true
        #expect(entry.accountNotice == nil)
    }

    @Test("沒選帳戶或選的是個人帳戶時切到私帳:不清空、不提示")
    func switchingToPersonalKeepsAPersonalAccount() async {
        let entry = await model(accounts: mixedAccounts)
        entry.isShared = false
        #expect(entry.accountNotice == nil)

        entry.isShared = true
        entry.accountID = SampleAccounts.savings.id
        entry.isShared = false

        #expect(entry.accountID == SampleAccounts.savings.id)
        #expect(entry.accountNotice == nil)
    }

    @Test("記住的帳戶是公用帳戶、這次是私帳:不帶入(歸屬會保留給下一筆,所以上次記公帳這次記私帳會遇到)")
    func recalledJointAccountIsNotUsedForPersonalEntry() async {
        let suite = "QuickEntryJointMemory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AccountMemory(defaults: defaults, userID: UserID("me"), purpose: .quickEntry)
        memory.remember(jointFund.id)
        let entry = QuickEntryModel(
            transactions: transactions, accounts: InMemoryAccountRepository(accounts: mixedAccounts, summary: .zero),
            recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion, accountMemory: memory, today: { today }
        )
        await entry.prepare()

        entry.isShared = false
        entry.startNewEntry()
        #expect(entry.accountID == nil, "私帳不帶入公用帳戶")

        entry.isShared = true
        entry.startNewEntry()
        #expect(entry.accountID == jointFund.id, "公帳照舊帶入")
    }

    @Test("私帳而名下沒有任何個人帳戶:送出時說明原因(請改記公帳或先建立個人帳戶),不送出")
    func personalEntryWithoutPersonalAccount() async {
        let entry = await model(accounts: [jointFund])
        entry.isShared = false
        entry.amountText = "100"

        #expect(!(await entry.save()))
        #expect(entry.errorMessage == "沒有個人帳戶可以記個人私帳，請改記家庭公帳，或先建立個人帳戶")
        #expect(await transactions.createdDrafts.isEmpty)
    }

    @Test("後端仍然拒絕(例如別的裝置剛改了帳戶):照顯示後端的訊息,不改寫")
    func backendRejectionIsShownAsIs() async {
        let repository = InMemoryTransactionRepository(transactions: [])
        await repository.fail(with: .rejected("家庭公用帳戶禁止記錄為私帳，請改選個人私帳帳戶或切換為公帳"))
        let entry = QuickEntryModel(
            transactions: repository, accounts: InMemoryAccountRepository(accounts: mixedAccounts, summary: .zero),
            recurring: InMemoryRecurringRepository(items: []), dataVersion: dataVersion, today: { today }
        )
        await entry.prepare()
        entry.isShared = false
        entry.accountID = SampleAccounts.savings.id
        entry.amountText = "100"

        #expect(!(await entry.save()))
        #expect(entry.errorMessage == "家庭公用帳戶禁止記錄為私帳，請改選個人私帳帳戶或切換為公帳")
    }
}
