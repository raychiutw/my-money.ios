import Foundation
import MyMoneyDomain
import Testing

@Suite("信用卡帳戶的信用卡待繳總額與剩餘額度")
struct CreditCardTests {
    private func card(billed: Decimal, unbilled: Decimal, limit: Decimal?) -> CreditCard {
        CreditCard(
            id: AccountID("card"),
            name: "測試卡",
            colorHex: "#FFD4A0",
            billedDebt: Money(billed),
            unbilledDebt: Money(unbilled),
            creditLimit: limit.map(Money.init),
            statementDay: 15,
            paymentDueDay: 5
        )
    }

    @Test("信用卡待繳總額是已出帳待繳款加上未出帳款")
    func totalDueIsBilledPlusUnbilled() {
        #expect(card(billed: 12000, unbilled: 3500, limit: 100_000).totalDue == Money(15500))
    }

    @Test("剩餘額度是信用額度扣掉信用卡待繳總額")
    func remainingCreditIsLimitMinusTotalDue() {
        #expect(card(billed: 12000, unbilled: 3500, limit: 100_000).remainingCredit == Money(84500))
    }

    @Test("剩餘額度最小是 0:刷超過額度時不顯示負數(web 的 Math.max(0, …))")
    func remainingCreditIsNeverNegative() {
        #expect(card(billed: 18000, unbilled: 5000, limit: 20000).remainingCredit == .zero)
    }

    @Test("沒有設定信用額度、或信用額度是 0 時，沒有剩餘額度", arguments: [nil, Decimal(0)])
    func noLimitMeansNoRemainingCredit(limit: Decimal?) {
        #expect(card(billed: 12000, unbilled: 3500, limit: limit).remainingCredit == nil)
    }
}

@Suite("扣款帳戶資訊的充足度(上游 `f8b9cae`)")
struct PaymentAccountStatusTests {
    private func status(balance: Decimal, billed: Decimal) -> PaymentAccountStatus {
        PaymentAccountStatus(balance: Money(balance), isJointFund: false, boundCardCount: 1, boundBilledTotal: Money(billed))
    }

    @Test("存款餘額小於綁定卡的合計已出帳:差額是兩者相減")
    func shortfall() {
        #expect(status(balance: 6900, billed: 29380).shortfall == Money(22480))
    }

    @Test("餘額剛好等於或大於合計已出帳:充足,沒有差額")
    func sufficient() {
        #expect(status(balance: 29380, billed: 29380).shortfall == nil)
        #expect(status(balance: 94300, billed: 16380).shortfall == nil)
        #expect(status(balance: 94300, billed: 16380).hasBilledDebt)
    }

    @Test("合計已出帳是 0:沒有待扣款,就算餘額是負的也不算不足")
    func nothingBilled() {
        let nothing = status(balance: -100, billed: 0)
        #expect(nothing.shortfall == nil)
        #expect(!nothing.hasBilledDebt)
    }
}
