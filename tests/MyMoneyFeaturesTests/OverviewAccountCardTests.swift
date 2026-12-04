import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("總覽的帳戶卡:信用卡的代墊／私帳與未出帳／繳款日、點了看該帳戶的記帳(#190)")
struct OverviewAccountCardTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let defaults: UserDefaults

    init() {
        let suite = "OverviewAccountCardTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func loaded(_ accounts: [Account], scope: ViewScope = .all) async -> OverviewModel {
        let overview = OverviewModel(
            accounts: InMemoryAccountRepository(accounts: accounts, summary: SampleAccounts.summary),
            transactions: InMemoryTransactionRepository(transactions: []),
            statistics: InMemoryStatisticsRepository.sample(month: CalendarMonth(today)),
            goals: InMemorySavingsGoalRepository(goals: []), dataVersion: DataVersion(), defaults: defaults, today: { today },
            locale: Locale(identifier: "zh_Hant_TW")
        )
        overview.scope = scope
        await overview.load()
        return overview
    }

    private func card(
        billed: Int, unbilled: Int = 0, shared: Int = 0, personal: Int = 0, dueDay: Int? = 5, joint: Bool = false,
        owner: String? = nil, masked: Bool = false, paymentAccount: String? = nil, status: PaymentAccountStatus? = nil
    ) -> Account {
        .creditCard(
            CreditCard(
                id: AccountID("card"), name: "測試卡", colorHex: "#FFD4A0", billedDebt: Money(Decimal(billed)),
                unbilledDebt: Money(Decimal(unbilled)), creditLimit: nil, statementDay: nil, paymentDueDay: dueDay,
                sharedDebt: Money(Decimal(shared)), personalDebt: Money(Decimal(personal)), isJointFund: joint, ownerName: owner,
                isMasked: masked, paymentAccountID: paymentAccount.map { _ in AccountID("bank") }, paymentAccountName: paymentAccount,
                paymentAccountStatus: status
            )
        )
    }

    private static let unset = "預設扣款帳戶：未設定"

    @Test("信用卡多兩行:「代墊 X・私帳 Y」與「未出帳 X・每月 N 日繳款」,數字取後端值")
    func creditCardLines() async throws {
        let overview = await loaded([card(billed: 12000, unbilled: 3500, shared: 3000, personal: 12500)])

        let creditCard = try #require(overview.accountCards.first)
        #expect(creditCard.detailLines == ["代墊 $3,000・私帳 $12,500", "未出帳 $3,500・每月 5 日繳款", Self.unset])
        #expect(creditCard.amount == Money(15500))
        #expect(creditCard.spokenText == "測試卡，個人私帳，信用卡待繳總額 15,500 元，代墊 3,000 元，私帳 12,500 元，未出帳 3,500 元，每月 5 日繳款，預設扣款帳戶未設定")
    }

    @Test("沒有設定繳款日:第二行只有未出帳")
    func creditCardWithoutDueDay() async throws {
        let overview = await loaded([card(billed: 100, unbilled: 50, dueDay: nil)])

        let creditCard = try #require(overview.accountCards.first)
        #expect(creditCard.detailLines == ["代墊 $0・私帳 $0", "未出帳 $50", Self.unset])
    }

    @Test("已全數結清:第一行寫「已全數結清」,第二行只有繳款日")
    func settledCreditCard() async throws {
        let overview = await loaded([card(billed: 0)])

        let creditCard = try #require(overview.accountCards.first)
        #expect(creditCard.detailLines == ["已全數結清", "每月 5 日繳款", Self.unset])
        #expect(creditCard.spokenText == "測試卡，個人私帳，信用卡待繳總額 0 元，已全數結清，每月 5 日繳款，預設扣款帳戶未設定")
    }

    @Test("公帳範圍裡的個人卡是「私卡代墊」,不拆代墊與私帳;他人的卡脫敏,寫持卡人")
    func privateCardAdvanceLines() async throws {
        let own = await loaded([card(billed: 0, unbilled: 1200, shared: 1200)], scope: .household)
        #expect(try #require(own.accountCards.first).detailLines == ["私卡代墊", "每月 5 日繳款", Self.unset])

        let others = await loaded([card(billed: 0, unbilled: 1200, shared: 1200, owner: "小美", masked: true)], scope: .household)
        #expect(try #require(others.accountCards.first).detailLines == ["私卡代墊・持卡人 小美", "每月 5 日繳款"])

        let joint = await loaded([card(billed: 1000, unbilled: 0, shared: 1000, joint: true)], scope: .household)
        #expect(try #require(joint.accountCards.first).detailLines == ["代墊 $1,000・私帳 $0", "未出帳 $0・每月 5 日繳款", Self.unset], "家庭信用卡不是私卡代墊")
    }

    @Test("信用卡第三行是預設扣款帳戶(上游 `f8b9cae`):扣款活存帳戶・餘額・充足;不足用警示色")
    func paymentAccountLine() async throws {
        let enough = PaymentAccountStatus(balance: Money(94300), isJointFund: false, boundCardCount: 1, boundBilledTotal: Money(16380))
        let sufficient = await loaded([card(billed: 16380, paymentAccount: "iOS 測試存款", status: enough)])
        let line = try #require(sufficient.accountCards.first?.detailNotes.last)
        #expect(line == CardNote(text: "扣款 iOS 測試存款・餘額 $94,300・餘額充足"))
        #expect(try #require(sufficient.accountCards.first).spokenText.hasSuffix("，扣款 iOS 測試存款，餘額 94,300 元，餘額充足"))

        let short = PaymentAccountStatus(balance: Money(6900), isJointFund: true, boundCardCount: 2, boundBilledTotal: Money(29380))
        let insufficient = await loaded([card(billed: 16380, paymentAccount: "家庭共同基金", status: short)])
        #expect(insufficient.accountCards.first?.detailNotes.last == CardNote(text: "扣款 家庭共同基金・餘額 $6,900・存款不足", isWarning: true))
        #expect(insufficient.accountCards.first?.warningLines == ["扣款 家庭共同基金・餘額 $6,900・存款不足"])
    }

    @Test("扣款帳戶沒有已出帳待扣款不談充足;看不到餘額(他人私帳活存帳戶)只寫扣款活存帳戶")
    func paymentAccountLineWithoutVerdict() async throws {
        let nothing = PaymentAccountStatus(balance: Money(500), isJointFund: false, boundCardCount: 1, boundBilledTotal: .zero)
        let settled = await loaded([card(billed: 0, paymentAccount: "iOS 測試存款", status: nothing)])
        #expect(settled.accountCards.first?.detailLines.last == "扣款 iOS 測試存款・餘額 $500")

        let hidden = await loaded([card(billed: 100, paymentAccount: "小美的存款")])
        #expect(hidden.accountCards.first?.detailLines.last == "扣款 小美的存款")
    }

    @Test("他人脫敏的私卡不顯示扣款帳戶(綁定是對方的私人設定)")
    func maskedCardHasNoPaymentAccountLine() async throws {
        let others = await loaded(
            [card(billed: 0, unbilled: 1200, shared: 1200, owner: "小美", masked: true, paymentAccount: "小美的存款")], scope: .household
        )
        #expect(try #require(others.accountCards.first).detailLines == ["私卡代墊・持卡人 小美", "每月 5 日繳款"])
    }

    @Test("現金與活存帳戶只有一行歸屬:家庭公帳或個人私帳")
    func cashAndBankLines() async throws {
        let personal = BankAccount(id: AccountID("b1"), name: "薪轉", colorHex: "#A8D8EA", balance: Money(100), isJointFund: false)
        let shared = BankAccount(id: AccountID("b2"), name: "共同基金", colorHex: "#A8D8EA", balance: Money(200), isJointFund: true)
        let wallet = CashWallet(id: AccountID("w1"), name: "皮夾", colorHex: "#10B981", balance: Money(300), isJointFund: false)
        let overview = await loaded([.bank(personal), .bank(shared), .cash(wallet)])

        let lines = Dictionary(uniqueKeysWithValues: overview.accountCards.map { ($0.name, $0.detailLines) })
        #expect(lines == ["薪轉": ["個人私帳"], "共同基金": ["家庭公帳"], "皮夾": ["個人私帳"]])
    }

    @Test("點帳戶卡要帶入該帳戶的記帳篩選:帳戶 ID 與名稱")
    func choiceForTheTransactionsFilter() async throws {
        let overview = await loaded([card(billed: 100)])

        let creditCard = try #require(overview.accountCards.first)
        #expect(creditCard.choice == AccountChoice(id: AccountID("card"), name: "測試卡"))
    }

    // MARK: 活存帳戶的待扣卡費(上游 `3d09060`、#265)

    private func bank(balance: Int) -> Account {
        .bank(BankAccount(
            id: AccountID("bank"), name: "iOS 測試存款", colorHex: "#A8D8EA", balance: Money(Decimal(balance)), isJointFund: false
        ))
    }

    private func boundCard(billed: Int, unbilled: Int = 0, masked: Bool = false) -> Account {
        .creditCard(CreditCard(
            id: AccountID("card"), name: "測試卡", colorHex: "#FFD4A0", billedDebt: Money(Decimal(billed)),
            unbilledDebt: Money(Decimal(unbilled)), creditLimit: nil, statementDay: 15, paymentDueDay: 5, isMasked: masked,
            paymentAccountID: AccountID("bank"), paymentAccountName: "iOS 測試存款"
        ))
    }

    private func bankCard(_ overview: OverviewModel) throws -> OverviewAccountCard {
        try #require(overview.accountCards.first { $0.id == AccountID("bank") })
    }

    @Test("活存帳戶卡:有信用卡綁定它時多兩行小字(待扣卡費、扣後餘額),跟帳戶頁同一個彙總與文字;VoiceOver 整句念出")
    func bankCardShowsBoundCardsDebit() async throws {
        let overview = await loaded([bank(balance: 5000), boundCard(billed: 3000, unbilled: 500)])

        let card = try bankCard(overview)
        #expect(card.detailLines == ["個人私帳", "待扣卡費 1 張・已出帳 $3,000・含未出帳 $3,500", "扣已出帳後餘額 $2,000"])
        #expect(card.warningLines.isEmpty)
        #expect(card.spokenText.contains("待扣卡費 1 張，已出帳 3,000 元，含未出帳 3,500 元，扣已出帳後餘額 2,000 元"))
    }

    @Test("存款不足扣已出帳:扣後餘額與不足的警示是警示行(紅字),VoiceOver 念出存款不足")
    func bankCardWarnsWhenShort() async throws {
        let overview = await loaded([bank(balance: 2000), boundCard(billed: 3000)])

        let card = try bankCard(overview)
        #expect(card.detailLines.suffix(2) == ["扣已出帳後餘額 −$1,000", "存款不足扣繳已出帳，差 $1,000"])
        #expect(card.warningLines == ["扣已出帳後餘額 −$1,000", "存款不足扣繳已出帳，差 $1,000"])
        #expect(card.spokenText.contains("存款不足扣繳已出帳"))
    }

    @Test("沒有卡綁定這個活存帳戶、或綁定的是脫敏的他人私卡:卡片維持原樣")
    func bankCardUnchangedWithoutBoundCards() async throws {
        let plain = await loaded([bank(balance: 5000)])
        #expect(try bankCard(plain).detailLines == ["個人私帳"])

        let masked = await loaded([bank(balance: 5000), boundCard(billed: 900, masked: true)])
        #expect(try bankCard(masked).detailLines == ["個人私帳"], "脫敏卡不計入")
    }
}

