import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

/// 校準未出帳預覽(上游 `8ff5179`、#380):`GET /accounts/:id/reconcile-preview`,外層 camelCase、明細 snake_case。
@Suite("校準未出帳預覽的翻譯")
struct ReconcilePreviewTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")
    private let card = AccountID("70b75089-3652-40a3-8c47-c23d04aab28c")

    private var repository: LiveAccountRepository {
        LiveAccountRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func preview(_ fixture: String) async throws -> ReconcilePreview {
        try stub.reply(status: 200, fixture: fixture)
        return try await repository.reconcilePreview(card)
    }

    @Test("有結帳日:結算區間、校準前後的未出帳與已出帳待繳款、刷卡與刷退、公私拆解、歷史待歸入,數字都是後端的值")
    func withStatementDay() async throws {
        let preview = try await preview("accounts-reconcile-preview.json")

        #expect(stub.requests.last?.httpMethod == "GET")
        #expect(stub.requests.last?.url?.path() == "/accounts/\(card.rawValue)/reconcile-preview")
        #expect(preview.period == ReconcilePreview.Period(
            start: CalendarDay(year: 2026, month: 10, day: 16), end: CalendarDay(year: 2026, month: 11, day: 15),
            previousStatement: CalendarDay(year: 2026, month: 10, day: 15)
        ))
        #expect(preview.unbilled == ReconcilePreview.Change(current: Money(4200), projected: Money(2200), difference: Money(-2000)))
        #expect(preview.billed == ReconcilePreview.Change(current: Money(16380), projected: Money(2000), difference: Money(-14380)))
        #expect(preview.hasChanges)
        #expect(preview.expense == Money(2500) && preview.expenseCount == 3)
        #expect(preview.refund == Money(300) && preview.refundCount == 1)
        #expect(preview.deferredCount == 1)
        #expect(preview.sharedUnbilled == Money(800) && preview.personalUnbilled == Money(1400))
        #expect(preview.reimbursedSharedCount == 0)
        #expect(preview.priorSettleNet == Money(2000))
    }

    @Test("明細:校準後仍未出帳的收支(由新到舊,延至下期、公帳的報銷狀態)與歷史待歸入的另一區")
    func items() async throws {
        let preview = try await preview("accounts-reconcile-preview.json")

        #expect(preview.items.map(\.note) == ["iOS 暫存校準 午餐", "iOS 暫存校準 延後", "iOS 暫存校準 刷退", "iOS 暫存校準 日用品"])
        let deferred = try #require(preview.items.first { $0.note == "iOS 暫存校準 延後" })
        #expect(deferred.isInitiallyDeferred)
        let refund = try #require(preview.items.first { $0.note == "iOS 暫存校準 刷退" })
        #expect(refund.kind == .refund)
        let shared = try #require(preview.items.first { $0.note == "iOS 暫存校準 日用品" })
        #expect(shared.isShared)
        #expect(shared.householdPayment == .advancePending, "還沒報銷的公帳是待報銷")
        #expect(preview.items.first?.householdPayment == nil, "私帳沒有報銷狀態")

        #expect(preview.priorItems.map(\.note) == ["iOS 暫存校準 歷史"])
        #expect(preview.priorItems.first?.amount == Money(2000))
        #expect(preview.priorItems.first?.date == CalendarDay(year: 2026, month: 10, day: 10))
    }

    @Test("沒有結帳日:沒有結算區間與歷史待歸入,仍有未出帳明細")
    func withoutStatementDay() async throws {
        let preview = try await preview("accounts-reconcile-preview-no-statement-day.json")

        #expect(preview.period == nil)
        #expect(preview.priorItems.isEmpty)
        #expect(preview.items.map(\.amount) == [Money(650)])
        #expect(preview.unbilled.projected == Money(650))
        #expect(!preview.hasChanges)
    }

    @Test("帳目一致:沒有差額、沒有明細")
    func noDifference() async throws {
        let preview = try await preview("accounts-reconcile-preview-no-diff.json")

        #expect(!preview.hasChanges)
        #expect(preview.unbilled.difference == .zero && preview.billed.difference == .zero)
        #expect(preview.items.isEmpty)
    }

    @Test("信用卡不存在或沒有權限:後端的訊息原樣傳出")
    func missingCard() async throws {
        try stub.reply(status: 404, fixture: "accounts-reconcile-preview-missing.json")

        await #expect(throws: RepositoryError.rejected("信用卡不存在或無權限")) {
            try await repository.reconcilePreview(card)
        }
    }
}
