import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

/// 預留金子帳戶(上游 ADR 0048、#377):活存帳戶的 `is_reserve`(0/1)與 `parent_account_id`。
@Suite("預留金子帳戶的翻譯")
struct ReserveAccountTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")
    private let parent = AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37")

    private var repository: LiveAccountRepository {
        LiveAccountRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func body(of request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("讀出預留金帳戶與所屬主帳戶;一般活存帳戶不是預留、沒有主帳戶")
    func decodes() async throws {
        try stub.reply(status: 200, fixture: "accounts-list-reserve.json")

        let banks = try await repository.accounts(scope: .all).compactMap { if case .bank(let bank) = $0 { bank } else { nil } }

        let reserve = try #require(banks.first { $0.name == "iOS 測試預留金" })
        #expect(reserve.isReserve)
        #expect(reserve.parentAccountID == parent)
        let main = try #require(banks.first { $0.id == parent })
        #expect(!main.isReserve)
        #expect(main.parentAccountID == nil)
    }

    @Test("新增預留子帳戶送 is_reserve: 1 與 parent_account_id")
    func create() async throws {
        try stub.reply(status: 201, fixture: "accounts-create-reserve.json")

        try await repository.create(.bank(BankAccountDraft(
            name: "iOS 測試預留金", colorHex: "#A8D8EA", balance: Money(5000), isJointFund: false, isReserve: true, parentAccountID: parent
        )))

        let json = try body(of: stub.requests.first)
        #expect(json["is_reserve"] as? Int == 1)
        #expect(json["parent_account_id"] as? String == parent.rawValue)
    }

    @Test("活存帳戶一律送 is_reserve 與 parent_account_id;沒有主帳戶送明確的 null(後端對沒送的欄位保留原值)")
    func updateClears() async throws {
        try stub.reply(status: 200, fixture: "accounts-update-reserve-off.json")

        try await repository.update(AccountID("5753a85d-ff05-4eef-b287-c10a565f4e27"), with: .bank(BankAccountDraft(
            name: "iOS 測試預留金", colorHex: "#A8D8EA", balance: Money(5000), isJointFund: false
        )))

        let json = try body(of: stub.requests.first)
        #expect(json["is_reserve"] as? Int == 0)
        #expect(json.keys.contains("parent_account_id"))
        #expect(json["parent_account_id"] is NSNull)
    }

    @Test("資金指標把活存帳戶拆成主帳戶與預留金帳戶")
    func balanceSplit() async throws {
        try stub.reply(status: 200, fixture: "accounts-balance-with-reserve.json")

        let summary = try await repository.balanceSummary(scope: .all)

        #expect(summary.bankBalanceTotal == Money(106200))
        #expect(summary.mainBankBalanceTotal == Money(101200))
        #expect(summary.reserveBalanceTotal == Money(5000))
    }
}
