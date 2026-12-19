import Foundation
import MyMoneyDomain
import Testing

@Suite("雙向報銷沖帳(ReimbursementDirection)")
struct ReimbursementDirectionTests {
    private let day = CalendarDay(year: 2026, month: 10, day: 1)

    @Test("ReimbursementItem 預設為 disburse，return 的 signedAmount 為負值")
    func reimbursementItemDirectionAndSignedAmount() {
        let disburse = ReimbursementItem(
            id: TransactionID("r1"), date: day, amount: Money(600), note: "撥款", accountName: "存款"
        )
        #expect(disburse.direction == .disburse)
        #expect(disburse.signedAmount == Money(600))

        let returned = ReimbursementItem(
            id: TransactionID("r2"), date: day, amount: Money(300), note: "繳回", accountName: "存款", direction: .return
        )
        #expect(returned.direction == .return)
        #expect(returned.signedAmount == Money(-300))
    }

    @Test("Reimbursement 預設為 disburse，可指定 return")
    func reimbursementDirection() {
        let disburse = Reimbursement(
            memberID: UserID("u1"), fromAccountID: AccountID("fund"), toAccountID: AccountID("personal"),
            amount: Money(500), date: day, note: ""
        )
        #expect(disburse.direction == .disburse)

        let returned = Reimbursement(
            memberID: UserID("u1"), fromAccountID: AccountID("personal"), toAccountID: AccountID("fund"),
            amount: Money(200), date: day, note: "繳回", direction: .return
        )
        #expect(returned.direction == .return)
        #expect(ReimbursementDirection.disburse.rawValue == "disburse")
        #expect(ReimbursementDirection.return.rawValue == "return")
    }
}
