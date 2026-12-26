import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("家庭的翻譯(/households)")
struct HouseholdTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")
    private let me = UserID("ff646114-6f6b-4a37-9e27-4757868af51d")

    private var repository: LiveHouseholdRepository {
        LiveHouseholdRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        let json = try JSONSerialization.jsonObject(with: data)
        return try #require(json as? [String: Any])
    }

    @Test("代墊明細與報銷明細帶記錄時間(上游 718ace9、#207):created_at 是 UTC,轉成台灣時間;沒有這個欄位的舊回應是 nil")
    func advancesCarryRecordedTime() async throws {
        try stub.reply(status: 200, fixture: "households-advances-with-time.json")
        let withTime = try await repository.advances()
        let times = withTime.flatMap { $0.advanceItems.map(\.recordedAt) + $0.reimbursementItems.map(\.recordedAt) }
        try #require(!times.isEmpty)
        #expect(times.allSatisfy { $0.map(RecordedTime.clockText(of:)) == "03:57" })

        try stub.reply(status: 200, fixture: "households-advances-after-reimburse.json")
        let legacy = try await repository.advances()
        #expect(legacy.flatMap { $0.advanceItems.map(\.recordedAt) }.allSatisfy { $0 == nil })
    }

    @Test("上游 d0424df:待報銷總額是未結清明細的加總，不是累計代墊減已報銷;iOS 顯示後端的值，不重算")
    func pendingIsTheSumOfUnsettledItems() async throws {
        try stub.reply(status: 200, fixture: "households-advances-itemized.json")

        let mine = try #require(try await repository.advances().first)

        #expect(mine.totalAdvanced == Money(370))
        #expect(mine.totalReimbursed == Money(100))
        // 370 − 100 = 270 是舊算法;新算法是兩筆未結清明細 120 + 250。
        #expect(mine.pendingReimbursement == Money(370))
        #expect(mine.advanceItems.map(\.amount) == [Money(120), Money(250)])
        #expect(mine.advanceItems.map(\.note) == ["代墊捷運", "全家晚餐"])
    }

    @Test("上游 d0424df:勾選報銷之後，被結清的代墊從待報銷明細移出")
    func settledItemsLeaveThePendingList() async throws {
        try stub.reply(status: 200, fixture: "households-advances-after-itemized-reimburse.json")

        let mine = try #require(try await repository.advances().first)

        #expect(mine.totalAdvanced == Money(370))
        #expect(mine.totalReimbursed == Money(220))
        #expect(mine.pendingReimbursement == Money(250))
        #expect(mine.advanceItems.map(\.note) == ["全家晚餐"])
        #expect(mine.reimbursementItems.map(\.amount).sorted() == [Money(100), Money(120)])
    }

    @Test("代墊統計:GET /households/advances 解讀成每位成員的累計代墊、已報銷、待報銷與兩份明細")
    func advancesDecodeSummaryAndItems() async throws {
        try stub.reply(status: 200, fixture: "households-advances-after-reimburse.json")

        let advances = try await repository.advances()

        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/advances"))
        let mine = try #require(advances.first)
        #expect(advances.count == 1)
        #expect(mine.memberID == me)
        #expect(mine.memberName == "iOS 測試帳號")
        #expect(mine.totalAdvanced == Money(250))
        #expect(mine.totalReimbursed == Money(100))
        #expect(mine.pendingReimbursement == Money(150))
        #expect(!mine.isSettled)
        #expect(mine.advanceItems == [AdvanceItem(
            id: TransactionID("0c25bc66-98b6-4c63-861d-b26d795421f2"), date: CalendarDay(year: 2026, month: 9, day: 28),
            category: .dining, note: "全家晚餐", amount: Money(250), accountName: "iOS 測試皮夾", accountKind: .cash
        )])
        #expect(mine.reimbursementItems == [ReimbursementItem(
            id: TransactionID("ff606182-d7d5-4f33-962d-f55429b681a6"), date: CalendarDay(year: 2026, month: 9, day: 28),
            amount: Money(100), note: "iOS 測試報銷 (來自家庭基金 iOS 家庭共同基金)", accountName: "iOS 測試存款"
        )])
    }

    @Test("代墊統計附上每位成員的可收款帳戶，只有名稱和類型(b1382f4);舊的回應沒有這個欄位時是空的")
    func advancesDecodeReceivingAccounts() async throws {
        try stub.reply(status: 200, fixture: "households-advances-with-receiving.json")

        let mine = try #require(try await repository.advances().first)

        #expect(mine.pendingReimbursement == Money(150))
        #expect(mine.receivingAccounts == [
            ReceivingAccount(id: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"), name: "iOS 測試存款", kind: .bank),
            ReceivingAccount(id: AccountID("0fa1efa6-9789-4040-9fe7-22ef3be11b3c"), name: "iOS 測試皮夾", kind: .cash),
        ])

        try stub.reply(status: 200, fixture: "households-advances-after-reimburse.json")
        #expect(try #require(try await repository.advances().first).receivingAccounts.isEmpty)
    }

    @Test("可收款帳戶只收活存帳戶和現金：其他類型(信用卡或 iOS 還不認得的)只略過那一筆")
    func receivingAccountsSkipOtherKinds() async throws {
        let recorded = try String(decoding: Fixture.data("households-advances-with-receiving.json"), as: UTF8.self)
        let other = recorded.replacingOccurrences(of: #""type":"cash""#, with: #""type":"credit_card""#)
        try #require(other != recorded)
        stub.reply(status: 200, json: Data(other.utf8))

        let mine = try #require(try await repository.advances().first)

        #expect(mine.receivingAccounts.map(\.name) == ["iOS 測試存款"])
    }

    @Test("代墊統計：沒有家庭時是空的")
    func advancesWithoutHousehold() async throws {
        try stub.reply(status: 200, fixture: "households-advances-no-household.json")

        #expect(try await repository.advances().isEmpty)
    }

    @Test("撥款報銷:POST /households/reimburse 送收款成員、撥款的共同基金、收款帳戶、金額、台灣日期與備註")
    func reimburseSendsBodyAndReturnsMessage() async throws {
        try stub.reply(status: 200, fixture: "households-reimburse.json")

        let message = try await repository.reimburse(Reimbursement(
            memberID: me,
            fromAccountID: AccountID("c70d655c-0238-4bd7-ba83-92e165437e87"),
            toAccountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"),
            amount: Money(100),
            date: CalendarDay(year: 2026, month: 9, day: 28),
            note: "iOS 測試報銷"
        ))

        #expect(message == "成功從共同基金撥款報銷 NT$ 100 給 iOS 測試帳號！")
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == stub.baseURL.appending(path: "households/reimburse"))
        let json = try body(request)
        #expect(json["target_user_id"] as? String == me.rawValue)
        #expect(json["from_account_id"] as? String == "c70d655c-0238-4bd7-ba83-92e165437e87")
        #expect(json["to_account_id"] as? String == "f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
        #expect(json["amount"] as? Int == 100)
        #expect(json["date"] as? String == "2026-09-28")
        #expect(json["note"] as? String == "iOS 測試報銷")
    }

    @Test("上游 d0424df:勾選指定的代墊明細——advance_ids 只帶被勾選的 ID;沒勾選時整個欄位不送")
    func reimburseSendsAdvanceIDsOnlyWhenSelected() async throws {
        try stub.reply(status: 200, fixture: "households-reimburse-itemized.json")
        let reimbursement = Reimbursement(
            memberID: me,
            fromAccountID: AccountID("c70d655c-0238-4bd7-ba83-92e165437e87"),
            toAccountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"),
            amount: Money(120),
            date: CalendarDay(year: 2026, month: 9, day: 29),
            note: "代墊捷運",
            advanceIDs: [TransactionID("438f6bf3-1f62-4592-97d4-0cba6c05b06e")]
        )

        let message = try await repository.reimburse(reimbursement)

        #expect(message == "成功從共同基金撥款報銷 NT$ 120 給 iOS 測試帳號！")
        let first = try #require(stub.requests.first)
        let json = try body(first)
        #expect(json["advance_ids"] as? [String] == ["438f6bf3-1f62-4592-97d4-0cba6c05b06e"])
        #expect(json["amount"] as? Int == 120)

        try stub.reply(status: 200, fixture: "households-reimburse.json")
        _ = try await repository.reimburse(Reimbursement(
            memberID: me, fromAccountID: AccountID("a"), toAccountID: AccountID("b"), amount: Money(100),
            date: CalendarDay(year: 2026, month: 9, day: 28), note: ""
        ))
        let last = try #require(stub.requests.last)
        #expect(try body(last).keys.contains("advance_ids") == false, "沒勾選時不送 advance_ids(後端依時間順序對齊)")
    }

    @Test("撥款報銷的錯誤原樣傳遞")
    func reimburseRejected() async throws {
        try stub.reply(status: 400, fixture: "households-reimburse-not-joint.json")

        await #expect(throws: RepositoryError.rejected("撥款帳戶必須為家庭共同基金公帳 (公用帳戶)")) {
            try await repository.reimburse(Reimbursement(
                memberID: me, fromAccountID: AccountID("a"), toAccountID: AccountID("b"), amount: Money(1),
                date: CalendarDay(year: 2026, month: 9, day: 28), note: ""
            ))
        }
    }

    @Test("權限不足的 403:邀請與撥款報銷都把後端的中文原因原樣傳遞，不當成 session 過期(上游 ADR 0013，#132)")
    func forbiddenKeepsTheBackendReason() async throws {
        // 測試帳號只有自己一個人、是家庭管理員，錄不到真正的 403:body 用真實的 `{success:false, error}` 回應(未加入家庭時邀請，400)，
        // 只把狀態碼換成 403，驗證 403 走同一條「原樣傳遞訊息」的路。後端的 403 訊息來源是 B:handlers/households.ts@af5444c。
        try stub.reply(status: 403, fixture: "households-invite-none.json")
        await #expect(throws: RepositoryError.rejected("尚未建立或加入家庭群組")) {
            try await repository.invite()
        }

        try stub.reply(status: 403, fixture: "households-invite-none.json")
        await #expect(throws: RepositoryError.rejected("尚未建立或加入家庭群組")) {
            try await repository.reimburse(Reimbursement(
                memberID: me, fromAccountID: AccountID("a"), toAccountID: AccountID("b"), amount: Money(1),
                date: CalendarDay(year: 2026, month: 9, day: 28), note: ""
            ))
        }
        #expect(session.expirationCount == 0, "403 不是 401，不該清掉 session")
    }

    @Test("還沒加入家庭時是 nil")
    func currentWithoutHousehold() async throws {
        try stub.reply(status: 200, fixture: "households-current-none.json")

        #expect(try await repository.current() == nil)
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/current"))
    }

    @Test("家庭：名稱、我的角色、成員名冊(加入時間是 UTC)")
    func currentHousehold() async throws {
        try stub.reply(status: 200, fixture: "households-current.json")

        let household = try #require(try await repository.current())

        #expect(household.name == "iOS 測試家庭")
        #expect(household.myRole == .admin)
        #expect(household.members == [HouseholdMember(
            userID: me,
            name: "iOS 測試帳號",
            email: "mymoney-ios-test@example.com",
            role: .admin,
            joinedAt: try Date("2026-09-27T21:20:20Z", strategy: .iso8601)
        )])
    }

    @Test("建立家庭:POST /households {name}")
    func create() async throws {
        try stub.reply(status: 201, fixture: "households-create.json")

        try await repository.create(name: "iOS 測試家庭")

        #expect(stub.requests.first?.httpMethod == "POST")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households"))
        #expect(try body(stub.requests.first)["name"] as? String == "iOS 測試家庭")
    }

    @Test("用邀請碼加入:POST /households/join {code}")
    func join() async throws {
        try stub.reply(status: 404, fixture: "households-join-invalid.json")

        await #expect(throws: RepositoryError.rejected("邀請碼無效或已過期")) {
            try await repository.join(code: "FAM-0000")
        }
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/join"))
        #expect(try body(stub.requests.first)["code"] as? String == "FAM-0000")
    }

    @Test("產生邀請碼：每次一組新的，有效期限是 ISO 8601")
    func invite() async throws {
        try stub.reply(status: 200, fixture: "households-invite.json")

        let invitation = try await repository.invite()

        #expect(stub.requests.first?.httpMethod == "POST")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/invite"))
        #expect(invitation == HouseholdInvitation(
            code: "FAM-UY7L", expiresAt: try Date("2026-10-04T21:20:25.335Z", strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        ))
    }

    @Test("離開家庭:DELETE 只回 {success, message}")
    func leave() async throws {
        try stub.reply(status: 200, fixture: "households-leave.json")

        try await repository.leave()

        #expect(stub.requests.first?.httpMethod == "DELETE")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/leave"))
    }

    @Test("移除成員:DELETE /households/members/:userId")
    func removeMember() async throws {
        try stub.reply(status: 400, fixture: "households-remove-self.json")

        await #expect(throws: RepositoryError.rejected("請使用離開家庭功能")) {
            try await repository.removeMember(me)
        }
        #expect(stub.requests.first?.httpMethod == "DELETE")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "households/members/\(me.rawValue)"))
    }

    @Test("後端的錯誤原樣傳遞", arguments: [
        ("households-create-missing-name.json", 400, "請輸入家庭名稱"),
        ("households-join-already-member.json", 400, "你已經加入家庭群組，無法重複加入"),
        ("households-leave-none.json", 400, "你未加入任何家庭"),
    ])
    func rejections(fixture: String, status: Int, message: String) async throws {
        try stub.reply(status: status, fixture: fixture)

        await #expect(throws: RepositoryError.rejected(message)) {
            switch fixture {
            case "households-create-missing-name.json": try await repository.create(name: "")
            case "households-join-already-member.json": try await repository.join(code: "FAM-0000")
            default: try await repository.leave()
            }
        }
    }

    // MARK: 上游 ADR 0027、0029(`b310a59`、`7cebd6b`、`fe90634`):退款負項、已結清明細、溢撥、信用卡出帳狀態、解除報銷、已額外處理

    private func mine(_ fixture: String) async throws -> HouseholdAdvance {
        try stub.reply(status: 200, fixture: fixture)
        return try #require(try await repository.advances().first { $0.memberID == me })
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("公帳退款(收入)以退款項進待報銷明細,待報銷總額是支出減退款(後端的值 1150 = 250 + 400 + 600 − 100);信用卡扣款的明細帶帳單狀態")
    func refundsAndCardBilling() async throws {
        let advance = try await mine("households-advances-refund-and-surplus.json")

        #expect(advance.pendingReimbursement == Money(1150))
        let refund = try #require(advance.advanceItems.first { $0.note == "公帳刷退" })
        #expect(refund.kind == .refund)
        #expect(refund.amount == Money(100))
        #expect(refund.accountKind == .creditCard)
        #expect(refund.billing == .unbilled)
        let cash = try #require(advance.advanceItems.first { $0.note == "全家晚餐" })
        #expect(cash.kind == .expense)
        #expect(cash.billing == nil, "現金墊付沒有信用卡帳單狀態")
    }

    @Test("溢撥預收:累計撥款 220 沒有對應到任何明細(linked 0、unlinked 220)，iOS 顯示後端的值")
    func surplusPrepayment() async throws {
        let advance = try await mine("households-advances-refund-and-surplus.json")

        #expect(advance.totalReimbursed == Money(220))
        #expect(advance.linkedReimbursed == .zero)
        #expect(advance.unlinkedReimbursed == Money(220))
    }

    @Test("已結清明細:報銷了家庭晚餐之後,它從待報銷移到 settled_items,並對得到是哪一次撥款結清的")
    func settledItems() async throws {
        let advance = try await mine("households-advances-with-settled-items.json")

        #expect(advance.pendingReimbursement == Money(550))
        #expect(advance.linkedReimbursed == Money(600))
        #expect(advance.unlinkedReimbursed == Money(220))
        #expect(advance.advanceItems.map(\.note).contains("家庭晚餐") == false)
        let settled = try #require(advance.settledItems.first)
        #expect(advance.settledItems.count == 1)
        #expect(settled.item.note == "家庭晚餐")
        #expect(settled.item.amount == Money(600))
        let reimbursementID = TransactionID("52fab3e1-a2ae-4c32-98fc-fe8a1ec544b9")
        #expect(settled.settlement == .reimbursed(reimbursementID))
        #expect(advance.reimbursementItem(settling: settled)?.amount == Money(600), "結清它的那一次撥款(報銷明細裡的那一筆)")
    }

    @Test("已額外處理(reimbursement_id 是 EXTERNAL_SETTLED):也在已結清明細,不對應任何撥款，且不計入已對應撥款額")
    func handledSeparately() async throws {
        let advance = try await mine("households-advances-external-settled.json")

        #expect(advance.settledItems.map(\.item.note) == ["家庭交通", "家庭晚餐"])
        #expect(advance.settledItems.first?.settlement == .handledSeparately)
        #expect(advance.reimbursementItem(settling: try #require(advance.settledItems.first)) == nil)
        #expect(advance.linkedReimbursed == Money(600), "只算共同基金撥款對應的,已額外處理不虛增")
        #expect(advance.pendingReimbursement == Money(150))
    }

    @Test("兩筆都解除報銷之後回到待報銷;已結清明細是空的")
    func afterUnlinking() async throws {
        let advance = try await mine("households-advances-after-unlink.json")

        #expect(advance.settledItems.isEmpty)
        #expect(advance.advanceItems.count == 4)
        #expect(advance.pendingReimbursement == Money(1150))
        #expect(advance.unlinkedReimbursed == Money(820))
    }

    @Test("舊的回應沒有新欄位:已結清明細是空的、對應撥款額 0、每筆明細是支出且沒有帳單狀態")
    func oldResponsesStillDecode() async throws {
        let advance = try #require(try await { try stub.reply(status: 200, fixture: "households-advances-after-reimburse.json"); return try await repository.advances().first }())

        #expect(advance.settledItems.isEmpty)
        #expect(advance.linkedReimbursed == .zero)
        #expect(advance.unlinkedReimbursed == .zero)
        #expect(advance.advanceItems.allSatisfy { $0.kind == .expense })
    }

    @Test("解除報銷:POST /households/advances/:id/unlink,沒有 body,回傳後端的訊息(在最上層,沒有 data)")
    func unlinkAdvance() async throws {
        try stub.reply(status: 200, fixture: "households-advance-unlink.json")

        let message = try await repository.unlinkAdvance(TransactionID("08971f2a-d98e-4dad-8e39-e996c48dafd3"))

        #expect(message == "已成功解除報銷，該筆明細已退回待報銷清單")
        let request = try #require(stub.requests.last)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/households/advances/08971f2a-d98e-4dad-8e39-e996c48dafd3/unlink")
    }

    @Test("解除報銷的錯誤原樣傳遞:尚未報銷(400)、找不到(404)、沒有家庭(400)", arguments: [
        ("households-advance-unlink-not-settled.json", 400, "該筆收支尚未報銷或非已結清項目"),
        ("households-advance-unlink-missing.json", 404, "找不到該筆收支明細"),
        ("households-advance-unlink-no-household.json", 400, "尚未建立或加入家庭群組"),
    ])
    func unlinkErrors(fixture: String, status: Int, message: String) async throws {
        try stub.reply(status: status, fixture: fixture)

        await #expect(throws: RepositoryError.rejected(message)) {
            try await repository.unlinkAdvance(TransactionID("x"))
        }
    }

    @Test("標記已額外處理:POST /households/advances/mark-settled,body 帶目標成員與明細 ID;回傳後端的訊息")
    func markSettled() async throws {
        try stub.reply(status: 200, fixture: "households-advances-mark-settled.json")

        let message = try await repository.markAdvancesSettled(
            for: me, ids: [TransactionID("b"), TransactionID("a")]
        )

        #expect(message == "已將 1 筆公帳代墊項目移出待報銷清單（標記為已額外處理完成）！")
        let request = try #require(stub.requests.last)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/households/advances/mark-settled")
        let json = try body(of: request)
        #expect(json["target_user_id"] as? String == me.rawValue)
        #expect(json["advance_ids"] as? [String] == ["a", "b"], "排序固定")
    }

    @Test("標記已額外處理的錯誤原樣傳遞:沒勾選(400)、沒有家庭(400)", arguments: [
        ("households-advances-mark-settled-empty.json", "請至少勾選一筆要標記已額外處理的代墊明細"),
        ("households-advances-mark-settled-no-household.json", "尚未建立或加入家庭群組"),
    ])
    func markSettledErrors(fixture: String, message: String) async throws {
        try stub.reply(status: 400, fixture: fixture)

        await #expect(throws: RepositoryError.rejected(message)) {
            try await repository.markAdvancesSettled(for: me, ids: [])
        }
    }

    // MARK: 已結清與報銷單分頁(上游 ADR 0051、#425)

    @Test("不帶分頁參數:全部回來,兩個旗標都是 false,總筆數是後端的值")
    func historyWithoutPagingHasNoMore() async throws {
        try stub.reply(status: 200, fixture: "households-advances-history-all.json")

        let mine = try #require(try await repository.advances().first)

        #expect(mine.settledItems.count == 3)
        #expect(mine.settledTotal == 3)
        #expect(!mine.settledHasMore)
        #expect(mine.reimbursementItems.count == 6)
        #expect(mine.reimbursementTotal == 6)
        #expect(!mine.reimbursementHasMore)
        #expect(stub.requests(to: "/households/advances").last?.url?.query == nil, "第一批不帶分頁參數，用後端預設")
    }

    @Test("第一批:兩個清單各 1 筆,兩個旗標 true;待報銷維持全量")
    func firstPageHasMore() async throws {
        try stub.reply(status: 200, fixture: "households-advances-history-page1.json")

        let mine = try #require(try await repository.advances(historyOffset: 0, historyLimit: 1).first)

        #expect(mine.settledItems.count == 1)
        #expect(mine.settledHasMore)
        #expect(mine.reimbursementItems.count == 1)
        #expect(mine.reimbursementHasMore)
        #expect(mine.settledTotal == 3)
        #expect(mine.reimbursementTotal == 6)
        #expect(mine.advanceItems.count == 1)
    }

    @Test("兩個旗標各自獨立:已結清到底,報銷單還有")
    func flagsAreIndependent() async throws {
        try stub.reply(status: 200, fixture: "households-advances-history-last.json")

        let mine = try #require(try await repository.advances(historyOffset: 2, historyLimit: 1).first)

        #expect(!mine.settledHasMore)
        #expect(mine.reimbursementHasMore)
    }

    @Test("位移與筆數帶成 history_offset、history_limit;兩個清單共用同一組")
    func sendsHistoryQuery() async throws {
        try stub.reply(status: 200, fixture: "households-advances-history-page2.json")

        _ = try await repository.advances(historyOffset: 1, historyLimit: 1)
        _ = try await repository.advances(historyOffset: 7, historyLimit: nil)

        let queries = stub.requests(to: "/households/advances").compactMap { $0.url?.query }
        #expect(queries == ["history_limit=1&history_offset=1", "history_offset=7"])
    }

    @Test("下一批接在後面不重複:第一批加第二批加最後一批 = 不分頁的全量")
    func pagesAppendToTheFullList() async throws {
        try stub.reply(status: 200, fixture: "households-advances-history-page1.json")
        var mine = try #require(try await repository.advances(historyOffset: 0, historyLimit: 1).first)
        try stub.reply(status: 200, fixture: "households-advances-history-page2.json")
        let second = try #require(try await repository.advances(historyOffset: 1, historyLimit: 1).first)
        mine = mine.appendingHistory(.settled, from: second).appendingHistory(.reimbursement, from: second)
        try stub.reply(status: 200, fixture: "households-advances-history-last.json")
        let third = try #require(try await repository.advances(historyOffset: 2, historyLimit: 1).first)
        mine = mine.appendingHistory(.settled, from: third).appendingHistory(.reimbursement, from: third)
        // 重複取同一批不會重複接。
        mine = mine.appendingHistory(.settled, from: third)

        try stub.reply(status: 200, fixture: "households-advances-history-all.json")
        let all = try #require(try await repository.advances().first)

        #expect(mine.settledItems.map(\.id) == all.settledItems.map(\.id))
        #expect(!mine.settledHasMore)
        #expect(mine.reimbursementItems.map(\.id) == Array(all.reimbursementItems.map(\.id).prefix(3)))
        #expect(mine.reimbursementHasMore)
    }
}
