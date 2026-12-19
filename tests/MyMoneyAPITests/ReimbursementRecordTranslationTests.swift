import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

/// 撥款沖帳紀錄的編輯與刪除走 `PUT`、`DELETE /transactions/:id`(上游 ADR 0031,#314)。
/// 測試帳號不加入家庭,所以回應是照上游 `2fdc890` 的 handler 手寫的(帶 `account_id`),不是錄的 fixture。
@Suite("撥款沖帳紀錄的翻譯(/transactions/:id 與 /households/advances)")
struct ReimbursementRecordTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")

    private var repository: LiveHouseholdRepository {
        LiveHouseholdRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    @Test("報銷紀錄多帶 account_id(上游 2fdc890)")
    func decodesAccountID() async throws {
        stub.reply(status: 200, json: Data(#"""
        {"success":true,"data":[{"user_id":"u1","user_name":"小明","total_advanced":600,"total_reimbursed":600,"pending_reimburse":0,
        "advance_items":[],"reimbursement_items":[{"id":"r1","user_id":"u1","account_id":"acc-9","date":"2026-09-25","created_at":"2026-09-25 03:00:00","amount":600,"note":"撥款","account_name":"存款"}],
        "receiving_accounts":[],"settled_items":[]}]}
        """#.utf8))

        let advances = try await repository.advances()

        #expect(advances.first?.reimbursementItems.first?.accountID == AccountID("acc-9"))
    }

    @Test("報銷紀錄解碼 direction 與 type(上游 0a696ff):return 或 expense 為 .return，預設 .disburse")
    func decodesDirection() async throws {
        stub.reply(status: 200, json: Data(#"""
        {"success":true,"data":[{"user_id":"u1","user_name":"小明","total_advanced":0,"total_reimbursed":-300,"pending_reimburse":0,
        "advance_items":[],"reimbursement_items":[
            {"id":"r-return","user_id":"u1","account_id":"acc-1","date":"2026-10-01","amount":300,"note":"繳回","type":"expense","direction":"return","account_name":"存款"},
            {"id":"r-expense-only","user_id":"u1","account_id":"acc-1","date":"2026-10-01","amount":100,"note":"繳回舊欄位","type":"expense","account_name":"存款"},
            {"id":"r-disburse","user_id":"u1","account_id":"acc-1","date":"2026-10-01","amount":200,"note":"撥款","type":"income","direction":"disburse","account_name":"存款"}
        ],
        "receiving_accounts":[],"settled_items":[]}]}
        """#.utf8))

        let items = try #require(try await repository.advances().first?.reimbursementItems)

        #expect(items.map(\.direction) == [.return, .return, .disburse])
    }

    @Test("反向繳回:POST /households/reimburse 送出 direction: return")
    func reimburseSendsReturnDirection() async throws {
        stub.reply(status: 200, json: Data(#"{"success":true,"data":{"message":"成功繳回","from_balance":700,"to_balance":5300,"direction":"return"}}"#.utf8))

        let message = try await repository.reimburse(Reimbursement(
            memberID: UserID("u1"), fromAccountID: AccountID("personal-1"), toAccountID: AccountID("fund-1"),
            amount: Money(300), date: CalendarDay(year: 2026, month: 10, day: 1), note: "繳回",
            advanceIDs: [TransactionID("adv-1")], direction: .return
        ))

        #expect(message == "成功繳回")
        let body = try #require(stub.requests.first?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["direction"] as? String == "return")
        #expect(json["from_account_id"] as? String == "personal-1")
        #expect(json["to_account_id"] as? String == "fund-1")
    }

    @Test("編輯:PUT /transactions/:id,正向帶 type income、反向帶 type expense")
    func updateBody() async throws {
        stub.reply(status: 200, json: Data(#"{"success":true}"#.utf8))

        try await repository.updateReimbursement(
            TransactionID("r1"), accountID: AccountID("acc-9"), amount: Money(700), date: CalendarDay(year: 2026, month: 9, day: 26), note: "改過",
            direction: .disburse
        )

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url == stub.baseURL.appending(path: "transactions/r1"))
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["account_id"] as? String == "acc-9")
        #expect(json["type"] as? String == "income")
        #expect(json["category"] as? String == "公帳代墊報銷")
        #expect(json["amount"] as? Int == 700)
        #expect(json["date"] as? String == "2026-09-26")
        #expect(json["note"] as? String == "改過")
        #expect(json["is_shared"] as? Int == 0)

        stub.reply(status: 200, json: Data(#"{"success":true}"#.utf8))
        try await repository.updateReimbursement(
            TransactionID("r2"), accountID: AccountID("acc-9"), amount: Money(350), date: CalendarDay(year: 2026, month: 10, day: 2), note: "改繳回",
            direction: .return
        )
        let returnBody = try #require(stub.requests.last?.httpBody)
        let returnJSON = try #require(JSONSerialization.jsonObject(with: returnBody) as? [String: Any])
        #expect(returnJSON["type"] as? String == "expense")
        #expect(returnJSON["amount"] as? Int == 350)
        #expect(returnJSON["is_shared"] as? Int == 0)
    }

    @Test("刪除:DELETE /transactions/:id")
    func deleteRequest() async throws {
        stub.reply(status: 200, json: Data(#"{"success":true,"message":"已刪除"}"#.utf8))

        try await repository.deleteReimbursement(TransactionID("r1"))

        #expect(stub.requests.first?.httpMethod == "DELETE")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "transactions/r1"))
    }

    @Test("後端拒絕(400)的訊息原樣丟出")
    func rejection() async throws {
        stub.reply(status: 400, json: Data(#"{"success":false,"error":"修改後報銷金額不得低於目前已結清代墊明細合計。"}"#.utf8))

        await #expect(throws: RepositoryError.rejected("修改後報銷金額不得低於目前已結清代墊明細合計。")) {
            try await repository.updateReimbursement(
                TransactionID("r1"), accountID: AccountID("a"), amount: Money(1), date: CalendarDay(year: 2026, month: 9, day: 26), note: "",
                direction: .disburse
            )
        }
    }
}
