import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("信用卡精簡列")
struct CreditCardSummaryRowTests {
    @Test("第 2 行只放一項：有待繳時是繳款日，信用卡待繳總額是 0 時是「已全數結清」;有待繳但沒有繳款日時沒有第 2 行")
    func summaryLine() {
        #expect(SampleAccounts.card.summaryLine == "每月 5 日繳款")
        #expect(SampleAccounts.lowLimitCard.summaryLine == "每月 20 日繳款")

        let settled = CreditCard(
            id: AccountID("settled"), name: "卡", colorHex: "#FFD4A0", billedDebt: .zero, unbilledDebt: .zero,
            creditLimit: nil, statementDay: 15, paymentDueDay: 5
        )
        #expect(settled.summaryLine == "已全數結清")

        let withoutDueDay = CreditCard(
            id: AccountID("no-due-day"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(100), unbilledDebt: .zero,
            creditLimit: nil, statementDay: nil, paymentDueDay: nil
        )
        #expect(withoutDueDay.summaryLine == nil)
    }
}

@MainActor
@Suite("信用卡詳細頁")
struct CreditCardDetailTests {
    private let dataVersion = DataVersion()
    private let today = CalendarDay(year: 2026, month: 9, day: 28)

    private func card(billed: Int, unbilled: Int, shared: Int, personal: Int) -> CreditCard {
        CreditCard(
            id: AccountID("card"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(Decimal(billed)),
            unbilledDebt: Money(Decimal(unbilled)), creditLimit: nil, statementDay: 15, paymentDueDay: 5,
            sharedDebt: Money(Decimal(shared)), personalDebt: Money(Decimal(personal))
        )
    }

    private func detail(
        _ card: CreditCard,
        scope: AccountScope = .all,
        repository: InMemoryAccountRepository = InMemoryAccountRepository.sample()
    ) -> CreditCardDetailModel {
        CreditCardDetailModel(
            card: card, bankAccounts: [SampleAccounts.savings], loadedVersion: dataVersion.value, scope: scope, repository: repository,
            dataVersion: dataVersion, today: { today }
        )
    }

    @Test("「繳款」選單只列有對應欠款的項目：家庭代墊公帳、個人私帳消費、信用卡待繳總額是 0 的項目隱藏")
    func paymentPresets() {
        #expect(detail(SampleAccounts.card).paymentPresets == [.shared, .personal, .full])
        // 小額卡沒有欠款公私拆解，只能全額結清。
        #expect(detail(SampleAccounts.lowLimitCard).paymentPresets == [.full])
        #expect(detail(card(billed: 500, unbilled: 0, shared: 500, personal: 0)).paymentPresets == [.shared, .full])
        #expect(detail(card(billed: 0, unbilled: 800, shared: 0, personal: 800)).paymentPresets == [.personal, .full])
        #expect(detail(card(billed: 0, unbilled: 0, shared: 0, personal: 0)).paymentPresets.isEmpty)
    }

    @Test("有結帳日、或有已出帳或未出帳的款項才顯示「出帳作業」(上游 ADR 0024:預覽可以重複檢視)")
    func showsRolloverWithStatementDayOrDebt() {
        #expect(detail(SampleAccounts.card).showsRollover)
        #expect(detail(card(billed: 0, unbilled: 1, shared: 0, personal: 1)).showsRollover)
        #expect(detail(card(billed: 5000, unbilled: 0, shared: 0, personal: 5000)).showsRollover)
        #expect(detail(card(billed: 0, unbilled: 0, shared: 0, personal: 0)).showsRollover, "有結帳日，沒有款項也能檢視這一期")

        let bare = CreditCard(
            id: AccountID("bare"), name: "卡", colorHex: "#FFD4A0", billedDebt: .zero, unbilledDebt: .zero,
            creditLimit: nil, statementDay: nil, paymentDueDay: nil
        )
        #expect(!detail(bare).showsRollover)
    }

    @Test("沒設結帳日的卡按「出帳作業」要先請使用者設定結帳日(上游 ADR 0030:後端對沒結帳日的卡回 400)，不開預覽")
    func rolloverNeedsStatementDay() {
        let bare = CreditCard(
            id: AccountID("bare"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(500), unbilledDebt: .zero,
            creditLimit: nil, statementDay: nil, paymentDueDay: nil
        )
        #expect(detail(bare).showsRollover, "有款項就顯示按鈕")
        #expect(detail(bare).rolloverNeedsStatementDay)
        #expect(!detail(SampleAccounts.card).rolloverNeedsStatementDay)
        #expect(StatementRolloverModel.missingStatementDayMessage == "請先設定每月結帳日，才能做出帳作業")
    }

    private func card(paymentAccount name: String?, id: String? = "bank", status: PaymentAccountStatus? = nil, masked: Bool = false) -> CreditCard {
        CreditCard(
            id: AccountID("card"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(100), unbilledDebt: .zero, creditLimit: nil,
            statementDay: 15, paymentDueDay: 5, isMasked: masked, paymentAccountID: id.map(AccountID.init), paymentAccountName: name,
            paymentAccountStatus: status
        )
    }

    @Test("扣款帳戶區塊(上游 `3d09060`、`f8b9cae`):扣款活存帳戶、存款餘額、本期已出帳待扣;充足時寫「餘額充足」")
    func paymentAccountSufficient() {
        let status = PaymentAccountStatus(balance: Money(94300), isJointFund: false, boundCardCount: 1, boundBilledTotal: Money(16380))
        let model = detail(card(paymentAccount: "iOS 測試存款", status: status))

        #expect(model.paymentAccountRows == [
            CardDetailRow("預設扣款帳戶", "iOS 測試存款"), CardDetailRow("存款餘額", "$94,300"), CardDetailRow("本期已出帳待扣", "$16,380"),
        ])
        #expect(model.paymentAccountNote == CardNote(text: "餘額充足"))
        #expect(!model.showsSetPaymentAccount)
    }

    @Test("扣款帳戶綁了多張卡:寫共綁定張數與合計已出帳;存款不足時警示並寫差額")
    func paymentAccountInsufficientSharedBank() {
        let status = PaymentAccountStatus(balance: Money(6900), isJointFund: true, boundCardCount: 2, boundBilledTotal: Money(29380))
        let model = detail(card(paymentAccount: "iOS 家庭共同基金", status: status))

        #expect(model.paymentAccountRows.last == CardDetailRow("共綁定 2 張卡・合計已出帳", "$29,380"))
        #expect(model.paymentAccountNote == CardNote(text: "存款不足（差額 $22,480）", isWarning: true))
    }

    @Test("扣款帳戶沒有已出帳待扣款:寫「目前無已出帳待扣款」;看不到餘額(他人私帳活存帳戶)只有名稱")
    func paymentAccountWithoutVerdict() {
        let nothing = PaymentAccountStatus(balance: Money(500), isJointFund: false, boundCardCount: 1, boundBilledTotal: .zero)
        #expect(detail(card(paymentAccount: "iOS 測試存款", status: nothing)).paymentAccountNote == CardNote(text: "目前無已出帳待扣款"))

        let hidden = detail(card(paymentAccount: "小美的存款"))
        #expect(hidden.paymentAccountRows == [CardDetailRow("預設扣款帳戶", "小美的存款")])
        #expect(hidden.paymentAccountNote == nil)
    }

    @Test("沒設定扣款帳戶(或綁定的活存帳戶已刪除):寫「未設定」,有編輯權限的人多「設定扣款帳戶」")
    func paymentAccountUnset() {
        for unset in [card(paymentAccount: nil, id: nil), card(paymentAccount: nil, id: "deleted")] {
            let model = detail(unset)
            #expect(model.paymentAccountRows == [CardDetailRow("預設扣款帳戶", "未設定")])
            #expect(model.paymentAccountNote == nil)
            #expect(model.showsSetPaymentAccount)
        }

        // 家庭信用卡只有建立者或家庭管理員能編輯;一般成員看得到但不能設定。
        let jointCard = CreditCard(
            id: AccountID("card"), name: "家庭卡", colorHex: "#FFD4A0", billedDebt: Money(100), unbilledDebt: .zero, creditLimit: nil,
            statementDay: 15, paymentDueDay: 5, isJointFund: true, ownerID: UserID("creator")
        )
        let readOnly = CreditCardDetailModel(
            card: jointCard, bankAccounts: [], loadedVersion: dataVersion.value, scope: .household,
            repository: InMemoryAccountRepository.sample(), dataVersion: dataVersion,
            permissions: PermissionsModel(userID: UserID("me"), role: .member), today: { today }
        )
        #expect(!readOnly.canEdit)
        #expect(!readOnly.showsSetPaymentAccount, "沒有編輯權限的人只看到「未設定」")
    }

    @Test("他人脫敏的私卡沒有扣款帳戶區塊(綁定是對方的私人設定)")
    func maskedCardHasNoPaymentAccount() {
        let model = detail(card(paymentAccount: "別人的存款", masked: true))
        #expect(model.paymentAccountRows.isEmpty)
        #expect(model.paymentAccountNote == nil)
        #expect(!model.showsSetPaymentAccount)
    }

    @Test("出帳作業的預覽 sheet:確認後送出，資料版本遞增;載入的是這張卡的預覽")
    func rollOver() async {
        let repository = InMemoryAccountRepository.sample()
        let model = detail(SampleAccounts.lowLimitCard, repository: repository)

        let rollover = model.makeStatementRollover()
        await rollover.load()
        #expect(rollover.items.count == 2)
        let message = await rollover.submit()

        #expect(await repository.rolledOverIDs == [SampleAccounts.lowLimitCard.id])
        #expect(message?.hasPrefix("帳單出帳作業完成！") == true)
        #expect(dataVersion.value == 1)
    }

    @Test("從「繳款」選單繳家庭代墊：扣款帳戶是這個範圍的活存帳戶;成功後資料版本遞增，詳細頁重新取得這張卡和扣款帳戶")
    func refreshesAfterPayment() async {
        let repository = InMemoryAccountRepository.sample()
        let model = detail(SampleAccounts.card, scope: .personal, repository: repository)

        let payment = model.makePayment(.shared)
        #expect(payment.amountText == "2200", "預設填已出帳公帳(上游 ADR 0025),不是含未出帳的全部公帳 3000")
        #expect(payment.bankAccounts.map(\.id) == [SampleAccounts.savings.id])
        #expect(payment.bankAccountID == nil, "扣款帳戶是空的，要自己選(上游 ADR 0011，#112)")
        payment.bankAccountID = SampleAccounts.savings.id
        #expect(await payment.submit() == .paid)
        await model.refreshIfStale()

        #expect(model.card.billedDebt == Money(9800), "已出帳 12,000 − 2,200")
        #expect(model.card.debtMatrix?.billedShared == .zero, "還款先沖已出帳公帳")
        #expect(model.bankAccounts.map(\.balance) == [Money(47800)])
        // 跟打開詳細頁的畫面同一個帳戶檢視範圍。
        #expect(await repository.requestedScopes == [.personal])
    }

    @Test("出帳作業之後重新取得：未出帳款轉入已出帳待繳款;有結帳日，出帳過還能再打開預覽檢視")
    func refreshesAfterRollover() async {
        let repository = InMemoryAccountRepository.sample()
        let model = detail(SampleAccounts.lowLimitCard, repository: repository)

        let rollover = model.makeStatementRollover()
        await rollover.load()
        _ = await rollover.submit()
        await model.refreshIfStale()

        #expect(model.card.billedDebt == Money(13000))
        #expect(model.card.unbilledDebt == .zero)
        #expect(model.showsRollover)
    }

    /// 例如在總覽記了一筆信用卡支出，帳戶頁還沒重新載入完就點進信用卡(code review)。
    @Test("帳戶頁的資料比目前的資料版本舊時，打開的詳細頁會重新取得")
    func refreshesWhenOpenedFromStaleAccounts() async {
        let repository = InMemoryAccountRepository.sample()
        let accounts = AccountsModel(repository: repository, dataVersion: dataVersion)
        await accounts.load()
        dataVersion.bump()
        let fetchesBefore = await repository.fetchCount

        let model = accounts.makeCardDetail(for: SampleAccounts.card)
        await model.refreshIfStale()

        #expect(await repository.fetchCount == fetchesBefore + 1)
    }

    @Test("資料版本沒變時不重新取得(剛打開時用精簡列的資料)")
    func doesNotRefetchWhenFresh() async {
        let repository = InMemoryAccountRepository.sample()
        let model = detail(SampleAccounts.card, repository: repository)

        await model.refreshIfStale()

        #expect(await repository.fetchCount == 0)
        #expect(model.card == SampleAccounts.card)
    }

    @Test("重新取得時這張卡已經不在這個帳戶檢視範圍(被刪除，或歸屬改了),就要回到上一頁")
    func goneWhenCardDisappears() async throws {
        let repository = InMemoryAccountRepository.sample()
        let model = detail(SampleAccounts.card, repository: repository)
        #expect(!model.isGone)

        try await repository.delete(SampleAccounts.card.id)
        dataVersion.bump()
        await model.refreshIfStale()

        #expect(model.isGone)
    }

    @Test("toolbar 的「編輯」打開這張卡的資產帳戶編輯器")
    func editorEditsThisCard() {
        let editor = detail(SampleAccounts.card).makeEditor()

        #expect(editor.kind == .creditCard)
        #expect(editor.name == "iOS 測試信用卡")
        #expect(!editor.canChangeKind)
    }
}
