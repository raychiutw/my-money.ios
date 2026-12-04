import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 預留金子帳戶(上游 ADR 0048、#377)。
@MainActor
@Suite("預留金子帳戶")
struct ReserveAccountTests {
    private let reserve = BankAccount(
        id: AccountID("sample-reserve"), name: "保費預留", colorHex: "#A8D8EA", balance: Money(5000), isJointFund: false,
        ownerID: InMemoryAuthRepository.Member.sample.user.id, isReserve: true, parentAccountID: SampleAccounts.savings.id
    )

    private func loaded(_ accounts: [Account]? = nil) async -> (AccountsModel, InMemoryAccountRepository) {
        let repository = InMemoryAccountRepository(
            accounts: accounts ?? [.bank(SampleAccounts.savings), .bank(reserve), .creditCard(SampleAccounts.card)],
            summary: BalanceSummary(
                cashTotal: .zero, bankBalanceTotal: Money(55000), mainBankBalanceTotal: Money(50000), reserveBalanceTotal: Money(5000),
                billedDebtTotal: .zero, unbilledDebtTotal: .zero,
                availableBalance: Money(55000), monthlyAmortization: .zero, monthlySavingsReserve: .zero, disposableCash: .zero
            )
        )
        let model = AccountsModel(repository: repository, dataVersion: DataVersion(), defaults: .isolated())
        await model.load()
        return (model, repository)
    }

    @Test("帳戶選單標示預留金帳戶")
    func menuSubtitle() {
        #expect(Account.bank(reserve).menuSubtitle == "活存帳戶・預留金・個人私帳")
    }

    @Test("子帳戶排在主帳戶之下;主帳戶的合計是自己加子帳戶(後端的各帳戶餘額)")
    func groups() async throws {
        let (model, _) = await loaded()

        #expect(model.bankGroups.count == 1)
        let group = try #require(model.bankGroups.first)
        #expect(group.main.id == SampleAccounts.savings.id)
        #expect(group.reserves.map(\.id) == [reserve.id])
        #expect(group.total == Money(55000))
    }

    @Test("主帳戶不在這個檢視範圍時，預留金帳戶自己一組")
    func orphanReserve() async {
        let (model, _) = await loaded([.bank(reserve)])

        #expect(model.bankGroups.map(\.main.id) == [reserve.id])
        #expect(model.bankGroups.first?.reserves.isEmpty == true)
    }

    @Test("活存帳戶合計拆成主帳戶與預留金帳戶(後端的值);沒有預留金時不拆")
    func breakdown() async {
        let (model, _) = await loaded()
        #expect(model.bankBreakdownText == "主帳戶 $50,000・預留金 $5,000")

        let plain = AccountsModel(repository: InMemoryAccountRepository.sample(), dataVersion: DataVersion(), defaults: .isolated())
        await plain.load()
        #expect(plain.bankBreakdownText == nil)
    }

    @Test("主帳戶的選單多「新增預留子帳戶」;有子帳戶時再多「轉入預留金」;預留金帳戶沒有這兩項")
    func menuItems() async {
        let (model, _) = await loaded()

        let main = model.menuItems(for: .bank(SampleAccounts.savings))
        #expect(main.contains(.addReserve))
        #expect(main.contains(.transferToReserve))
        let child = model.menuItems(for: .bank(reserve))
        #expect(!child.contains(.addReserve))
        #expect(!child.contains(.transferToReserve))

        let (alone, _) = await loaded([.bank(SampleAccounts.savings)])
        #expect(!alone.menuItems(for: .bank(SampleAccounts.savings)).contains(.transferToReserve))
    }

    @Test("新增預留子帳戶：帶入預留旗標與所屬主帳戶，儲存送出")
    func addReserve() async {
        let (model, repository) = await loaded()
        let editor = model.makeEditor(addingReserveTo: SampleAccounts.savings)

        #expect(editor.kind == .bank)
        #expect(editor.isReserve)
        #expect(editor.parentAccountID == SampleAccounts.savings.id)
        editor.name = "旅遊預留"
        #expect(await editor.save())

        guard case .bank(let draft)? = await repository.createdDrafts.last else {
            Issue.record("沒有新增活存帳戶")
            return
        }
        #expect(draft.isReserve)
        #expect(draft.parentAccountID == SampleAccounts.savings.id)
    }

    @Test("取消預留旗標:所屬主帳戶一併清掉(送明確的 null),跟 web 一樣,不會留下掛在主帳戶下的一般活存帳戶")
    func turningReserveOffClearsParent() async {
        let (model, repository) = await loaded()
        let editor = model.makeEditor(addingReserveTo: SampleAccounts.savings)
        editor.name = "改回一般帳戶"
        editor.isReserve = false
        #expect(await editor.save())

        guard case .bank(let draft)? = await repository.createdDrafts.last else {
            Issue.record("沒有新增活存帳戶")
            return
        }
        #expect(!draft.isReserve)
        #expect(draft.parentAccountID == nil)
    }

    @Test("編輯器：只有活存帳戶有預留設定;所屬主帳戶的選項是其他不是預留金的活存帳戶")
    func editorFields() async throws {
        let (model, _) = await loaded([.bank(SampleAccounts.savings), .bank(SampleAccounts.meiJointFund), .bank(reserve)])

        let editing = model.makeEditor(editing: .bank(reserve))
        #expect(editing.showsReserveSettings)
        #expect(editing.isReserve)
        #expect(editing.parentAccountID == SampleAccounts.savings.id)
        #expect(editing.parentAccountOptions.map(\.id) == [SampleAccounts.savings.id, SampleAccounts.meiJointFund.id])

        let card = model.makeEditor(adding: .creditCard)
        #expect(!card.showsReserveSettings)

        let main = model.makeEditor(editing: .bank(SampleAccounts.savings))
        #expect(!main.parentAccountOptions.contains { $0.id == SampleAccounts.savings.id }, "不能選自己當主帳戶")
    }

    @Test("轉入預留金：轉出是主帳戶、轉入是第一個預留子帳戶")
    func transferToReserve() async {
        let (model, _) = await loaded()
        let transfer = model.makeTransferToReserve(from: SampleAccounts.savings)
        await transfer.load()

        #expect(transfer.fromAccountID == SampleAccounts.savings.id)
        #expect(transfer.toAccountID == reserve.id)
    }
}
