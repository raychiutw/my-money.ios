import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 雙向報銷沖帳與表單內標記已額外處理(上游 `0a696ff`, #399)。
@MainActor
@Suite("雙向報銷沖帳表單")
struct BidirectionalReimbursementTests {
    private let dataVersion = DataVersion()
    private let me = InMemoryAuthRepository.Member.sample.user.id
    private let mei = UserID("sample-mei")
    private let today = CalendarDay(year: 2026, month: 10, day: 1)

    private let fund = BankAccount(id: AccountID("fund"), name: "家庭共同基金", colorHex: "#A8D8EA", balance: Money(8000), isJointFund: true)

    private func makeAccounts() -> InMemoryAccountRepository {
        InMemoryAccountRepository(accounts: [
            .bank(fund),
            .bank(SampleAccounts.savings),
            .cash(SampleAccounts.wallet),
        ], summary: .zero)
    }

    private func makeModel(
        for advance: HouseholdAdvance,
        role: HouseholdRole = .admin,
        currentUser: UserID? = nil
    ) async -> (ReimbursementModel, InMemoryHouseholdRepository) {
        let repository = InMemoryHouseholdRepository.sample(myRole: role, advances: [advance])
        let household = HouseholdModel(
            repository: repository, accounts: makeAccounts(), currentUser: currentUser ?? me,
            dataVersion: dataVersion, today: { today }
        )
        await household.load()
        let model = household.makeReimbursement(for: advance)
        await model.load()
        return (model, repository)
    }

    /// 本人有支出 200 與退款 500（淨額 -300），以及另一筆支出 300（配退款 500 + 支出 200 可湊出 0 淨額）。
    private var myMixedAdvance: HouseholdAdvance {
        HouseholdAdvance(
            memberID: me, memberName: "小明", totalAdvanced: .zero, totalReimbursed: .zero, pendingReimbursement: .zero,
            advanceItems: [
                AdvanceItem(id: TransactionID("exp-200"), date: today, category: .dining, note: "晚餐", amount: Money(200), accountName: "iOS 測試皮夾", accountKind: .cash),
                AdvanceItem(id: TransactionID("ref-500"), date: today, category: .dining, note: "退款", amount: Money(500), accountName: "iOS 測試皮夾", accountKind: .cash, kind: .refund),
                AdvanceItem(id: TransactionID("exp-300"), date: today, category: .dining, note: "午餐", amount: Money(300), accountName: "iOS 測試皮夾", accountKind: .cash),
            ],
            reimbursementItems: [],
            receivingAccounts: [
                ReceivingAccount(id: SampleAccounts.savings.id, name: SampleAccounts.savings.name, kind: .bank),
                ReceivingAccount(id: SampleAccounts.wallet.id, name: SampleAccounts.wallet.name, kind: .cash),
            ]
        )
    }

    @Test("負淨額自動切換為繳回共同基金模式:標籤、標題、金額與備註同步切換，自訂備註不被覆蓋")
    func switchesToReturnModeAndSyncsNote() async {
        let (model, _) = await makeModel(for: myMixedAdvance)

        // 預設全選：200 - 500 + 300 = 0
        #expect(model.isZeroNet)
        #expect(!model.isReturnMode)

        // 取消 exp-300 → 200 - 500 = -300（負淨額）
        model.toggle(TransactionID("exp-300"))
        #expect(model.isReturnMode)
        #expect(!model.isZeroNet)
        #expect(!model.isReturnBlockedByOwner)
        #expect(model.selectedAmount == Money(-300))
        #expect(model.effectiveAmount == Money(300))
        #expect(model.amountText == "300")
        #expect(model.title == "由小明繳回共同基金")
        #expect(model.amountLabel == "繳回金額")
        #expect(model.dateLabel == "繳回日期")
        #expect(model.note == "小明 繳回公帳收入／退款至家庭共同基金")

        // 取消 ref-500 → +200（正淨額）：備註切回撥款預設
        model.toggle(TransactionID("ref-500"))
        #expect(!model.isReturnMode)
        #expect(model.selectedAmount == Money(200))
        #expect(model.amountLabel == "報銷金額")
        #expect(model.dateLabel == "撥款日期")
        #expect(model.note == "家庭基金撥款報銷 小明 代墊公帳")

        // 使用者自訂備註後，切換模式不覆蓋
        model.note = "自訂備註"
        model.toggle(TransactionID("ref-500"))
        #expect(model.isReturnMode)
        #expect(model.note == "自訂備註")
    }

    @Test("反向模式顯示本人個人帳戶可用餘額，正向模式顯示家庭共同基金餘額")
    func availableBalanceFollowsDirection() async {
        let (model, _) = await makeModel(for: myMixedAdvance)
        model.fromAccountID = fund.id
        model.toAccountID = SampleAccounts.savings.id

        // 切為正淨額（取消退款）→ 共同基金餘額 8000
        model.toggle(TransactionID("ref-500"))
        #expect(!model.isReturnMode)
        #expect(model.availableBalance == Money(8000))

        // 切為負淨額（勾回退款、取消 exp-300）→ 本人個人帳戶餘額（SampleAccounts.savings.balance）
        model.toggle(TransactionID("ref-500"))
        model.toggle(TransactionID("exp-300"))
        #expect(model.isReturnMode)
        #expect(model.availableBalance == SampleAccounts.savings.balance)

        model.toAccountID = SampleAccounts.wallet.id
        #expect(model.availableBalance == SampleAccounts.wallet.balance)
    }

    @Test("本人送出反向繳回:from 與 to 對調(個人帳戶 → 共同基金)、direction 為 return、金額為正數")
    func submitsReturnForSelf() async throws {
        let (model, repository) = await makeModel(for: myMixedAdvance)
        model.toggle(TransactionID("exp-300"))
        model.fromAccountID = fund.id
        model.toAccountID = SampleAccounts.savings.id

        #expect(model.canSubmit)
        let message = await model.submit()

        #expect(message?.contains("繳回家庭共同基金") == true)
        let sent = try #require(await repository.reimbursements.first)
        #expect(sent.direction == .return)
        #expect(sent.fromAccountID == SampleAccounts.savings.id)
        #expect(sent.toAccountID == fund.id)
        #expect(sent.amount == Money(300))
        #expect(sent.advanceIDs == [TransactionID("exp-200"), TransactionID("ref-500")])
        #expect(dataVersion.value == 1)
    }

    @Test("管理員看其他成員的負淨額:依私帳主權阻擋送出、顯示說明，且不洩漏對方餘額")
    func blocksReturnForOtherMember() async {
        let meiOffset = InMemoryHouseholdRepository.meiOffsetAdvance
        let (model, repository) = await makeModel(for: meiOffset, role: .admin, currentUser: me)
        model.fromAccountID = fund.id
        model.toAccountID = AccountID("mei-bank")

        #expect(model.isReturnMode)
        #expect(model.isReturnBlockedByOwner)
        #expect(model.returnBlockedNote?.contains("私帳主權") == true)
        #expect(!model.canSubmit)
        #expect(model.availableBalance == nil, "非本人不應顯示對方個人帳戶餘額")

        #expect(await model.submit() == nil)
        #expect(model.errorMessage?.contains("本人操作") == true)
        #expect(await repository.reimbursements.isEmpty)
    }

    @Test("勾選明細正負相抵淨額為 0:停用主送出鈕並阻擋送出")
    func blocksZeroNetSubmit() async {
        let (model, repository) = await makeModel(for: myMixedAdvance)
        model.fromAccountID = fund.id
        model.toAccountID = SampleAccounts.savings.id

        #expect(model.isZeroNet)
        #expect(!model.canSubmit)
        #expect(await model.submit() == nil)
        #expect(model.errorMessage?.contains("已額外處理") == true)
        #expect(await repository.reimbursements.isEmpty)
    }

    @Test("表單內直接「標記已額外處理」:送出勾選明細、遞增資料版本並回傳後端訊息")
    func marksSettledDirectlyInForm() async throws {
        let (model, repository) = await makeModel(for: myMixedAdvance)

        #expect(model.canMarkSettled)
        let message = await model.markSettled()

        #expect(message == "已將 3 筆公帳代墊項目移出待報銷清單（標記為已額外處理完成）！")
        let sent = try #require(await repository.markedSettled.first)
        #expect(sent.memberID == me)
        #expect(sent.ids == [TransactionID("exp-200"), TransactionID("ref-500"), TransactionID("exp-300")])
        #expect(dataVersion.value == 1)

        // 全部取消勾選時不能標記
        for group in model.groups { model.setGroup(group.id, selected: false) }
        #expect(!model.canMarkSettled)
        #expect(await model.markSettled() == nil)
        #expect(await repository.markedSettled.count == 1)
    }
}
