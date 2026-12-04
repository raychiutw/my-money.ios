import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("結帳日出帳作業")
struct StatementRolloverTests {
    private let dataVersion = DataVersion()

    private func loaded(today: Int) async -> (AccountsModel, InMemoryAccountRepository) {
        let repository = InMemoryAccountRepository.sample()
        let model = AccountsModel(
            repository: repository, dataVersion: dataVersion, today: { CalendarDay(year: 2026, month: 9, day: today) }
        )
        await model.load()
        return (model, repository)
    }

    @Test("有結帳日、或有已出帳或未出帳的款項就能打開出帳作業(預覽可以重複檢視，出帳過一次按鈕也不會消失;上游 ADR 0024);都沒有時不能")
    func showsRolloverWithStatementDayOrDebt() async {
        let (model, _) = await loaded(today: 1)
        #expect(model.creditCards.map(model.showsRollover) == [true, true])

        func card(billed: Int, unbilled: Int, statementDay: Int?) -> CreditCard {
            CreditCard(
                id: AccountID("c"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(Decimal(billed)),
                unbilledDebt: Money(Decimal(unbilled)), creditLimit: nil, statementDay: statementDay, paymentDueDay: 5
            )
        }
        #expect(model.showsRollover(card(billed: 5000, unbilled: 0, statementDay: 15)), "已出帳、未出帳都是 0，有結帳日也能再檢視")
        #expect(model.showsRollover(card(billed: 5000, unbilled: 0, statementDay: nil)))
        #expect(!model.showsRollover(card(billed: 0, unbilled: 0, statementDay: nil)))
    }

    @Test("長按選單的出帳作業:沒設結帳日的卡要先請使用者設定結帳日")
    func rolloverNeedsStatementDay() async {
        let (model, _) = await loaded(today: 28)
        let bare = CreditCard(
            id: AccountID("bare"), name: "卡", colorHex: "#FFD4A0", billedDebt: Money(500), unbilledDebt: .zero,
            creditLimit: nil, statementDay: nil, paymentDueDay: nil
        )
        #expect(model.rolloverNeedsStatementDay(for: bare))
        #expect(model.creditCards.map(model.rolloverNeedsStatementDay) == [false, false])
    }

    @Test("長按選單的出帳作業:打開預覽 sheet,確認後送出延期的明細，資料版本遞增")
    func rollOverFromTheAccountsList() async throws {
        let (model, repository) = await loaded(today: 28)
        let card = try #require(model.creditCards.first)

        let rollover = model.makeStatementRollover(for: card)
        await rollover.load()
        #expect(rollover.deferredCount == 1, "開窗時已延至下期的那一筆")
        let message = await rollover.submit()

        #expect(await repository.rolledOverIDs == [card.id])
        #expect(message?.hasPrefix("帳單出帳作業完成！") == true)
        #expect(dataVersion.value == 1)
    }
}
