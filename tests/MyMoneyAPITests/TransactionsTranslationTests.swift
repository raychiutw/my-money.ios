import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("收支明細的翻譯(GET、POST /transactions)")
struct TransactionsTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")

    private var repository: LiveTransactionRepository {
        LiveTransactionRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private let september1 = CalendarDay(year: 2026, month: 9, day: 1)
    private let september30 = CalendarDay(year: 2026, month: 9, day: 30)

    // MARK: 完成後餘額(上游 `31fb37f`、#262、#263,2026-12-06 從 prod 錄的)

    private func running(_ fixture: String) async throws -> [Transaction] {
        try stub.reply(status: 200, fixture: fixture)
        return try await repository.transactions(from: nil, to: nil, scope: .all, accountID: nil, limit: 20, offset: 0)
    }

    @Test("銀行存款與現金錢包的列有完成後餘額;信用卡的列後端回 null,所以沒有")
    func balanceAfterOfBankAndCash() async throws {
        let list = try await running("transactions-running-balance.json")

        let card = try #require(list.first { $0.note == "iOS 暫存餘額" })
        #expect(card.balanceAfter == nil, "信用卡不顯示存款式餘額")
        let jointFund = try #require(list.first { $0.accountName == "iOS 家庭共同基金" })
        #expect(jointFund.balanceAfter == Money(6900))
        let savings = try #require(list.first { $0.accountName == "iOS 測試存款" })
        #expect(savings.balanceAfter == Money(94300))
        let wallet = try #require(list.first { $0.accountName == "iOS 測試皮夾" })
        #expect(wallet.balanceAfter == Money(1750))
    }

    @Test("依帳戶篩選又分頁:餘額仍是帳戶完整時間軸上的值,和沒篩選時同一筆的餘額一致(後端的保證,iOS 原樣顯示)")
    func balanceAfterIsNotDistortedByFilteringAndPaging() async throws {
        let all = try await running("transactions-running-balance.json")
        try stub.reply(status: 200, fixture: "transactions-running-balance-filtered.json")

        let filtered = try await repository.transactions(
            from: nil, to: nil, scope: .all, accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"), limit: 3, offset: 0
        )

        #expect(filtered.count == 3)
        #expect(filtered.map(\.balanceAfter) == [Money(94300), Money(93700), Money(93200)])
        for row in filtered {
            #expect(row.balanceAfter == all.first { $0.id == row.id }?.balanceAfter, "\(row.id) 篩選前後的餘額不一樣")
        }
    }

    @Test("舊後端沒有這個欄位:整份照常讀,每一列都沒有完成後餘額")
    func balanceAfterMissingOnOldBackend() async throws {
        let list = try await running("transactions-list.json")

        #expect(!list.isEmpty)
        #expect(list.allSatisfy { $0.balanceAfter == nil })
    }

    @Test("欄位不是數字:只是這一列沒有完成後餘額,不讓整份讀不出來")
    func balanceAfterNotANumber() async throws {
        var text = try #require(String(data: Fixture.data("transactions-running-balance.json"), encoding: .utf8))
        let range = try #require(text.range(of: "\"account_balance_after\":6900"))
        text.replaceSubrange(range, with: "\"account_balance_after\":\"六千九\"")
        stub.reply(status: 200, json: Data(text.utf8))

        let list = try await repository.transactions(from: nil, to: nil, scope: .all, accountID: nil, limit: 20, offset: 0)

        #expect(list.first { $0.accountName == "iOS 家庭共同基金" }?.balanceAfter == nil)
        #expect(list.first { $0.accountName == "iOS 測試存款" }?.balanceAfter == Money(94300), "別的列不受影響")
    }

    // MARK: 後端篩選與分頁(上游 `b06d17c`、ADR 0035、#184,#317)

    private func queryItems(of request: URLRequest?) throws -> [String: String] {
        let url = try #require(request?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test("一頁:送 scope、起迄日、limit,沒有的篩選與游標整個不送;回傳 next_cursor(2026-11-03 從 prod 錄的)")
    func firstPage() async throws {
        try stub.reply(status: 200, fixture: "transactions-page-cursor.json")
        let query = TransactionQuery(scope: .all, from: september1, to: CalendarDay(year: 2026, month: 11, day: 3))

        let page = try await repository.page(query, cursor: nil, limit: 2)

        #expect(try queryItems(of: stub.requests.first) == ["scope": "all", "from": "2026-09-01", "to": "2026-11-03", "limit": "2"])
        #expect(page.transactions.count == 2)
        #expect(page.nextCursor?.isEmpty == false)
    }

    @Test("下一頁:游標原樣帶回(後端回的 next_cursor 已是編碼過的字串,再經 URLQueryItem 編碼一次,後端解兩次還原)")
    func nextPage() async throws {
        try stub.reply(status: 200, fixture: "transactions-page-cursor.json")
        let first = try await repository.page(TransactionQuery(scope: .all), cursor: nil, limit: 2)
        try stub.reply(status: 200, fixture: "transactions-page-cursor-next.json")

        let second = try await repository.page(TransactionQuery(scope: .all), cursor: first.nextCursor, limit: 2)

        #expect(try queryItems(of: stub.requests.last)["cursor"] == first.nextCursor)
        let url = try #require(stub.requests.last?.url?.absoluteString)
        #expect(url.contains("cursor=2026-10-17%257C"), "游標裡的 % 要再編碼成 %25:\(url)")
        #expect(second.transactions.map(\.id) != first.transactions.map(\.id))
    }

    @Test("篩選全部交給後端:分類、類型、帳戶、關鍵字(去前後空白);空白關鍵字不送")
    func filtersAreSentToTheBackend() async throws {
        try stub.reply(status: 200, fixture: "transactions-page-cursor.json")
        let query = TransactionQuery(
            scope: .household, from: september1, to: september30, accountID: AccountID("acc-1"), category: TransactionCategory("餐飲"),
            type: .expense, keyword: "  午餐 "
        )

        _ = try await repository.page(query, cursor: nil, limit: 20)

        #expect(try queryItems(of: stub.requests.first) == [
            "scope": "household", "from": "2026-09-01", "to": "2026-09-30", "account_id": "acc-1", "category": "餐飲",
            "type": "expense", "q": "午餐", "limit": "20",
        ])
        _ = try await repository.page(TransactionQuery(keyword: "   "), cursor: nil, limit: 20)
        #expect(try queryItems(of: stub.requests.last)["q"] == nil)
    }

    @Test("區間統計:GET /transactions/summary/range 帶同樣的篩選(沒有 limit、cursor);總額、筆數與每日小計(系統分類也算)")
    func rangeSummary() async throws {
        try stub.reply(status: 200, fixture: "transactions-summary-range.json")
        let query = TransactionQuery(scope: .all, from: september1, to: CalendarDay(year: 2026, month: 11, day: 3), type: .expense)

        let summary = try await repository.rangeSummary(query)

        let request = try #require(stub.requests.first)
        #expect(request.url?.path() == "/transactions/summary/range")
        #expect(try queryItems(of: request) == ["scope": "all", "from": "2026-09-01", "to": "2026-11-03", "type": "expense"])
        #expect(summary.totalIncome == Money(2320))
        #expect(summary.totalExpense == Money(3070))
        #expect(summary.count == 14)
        #expect(summary.byDay.first == RangeSummary.Day(date: CalendarDay(year: 2026, month: 10, day: 17), income: Money(600), expense: Money(1100)))
    }

    // MARK: 含上期延入(上游 ADR 0051、#426;2026-12-26 從 prod 錄的)

    private let cardID = AccountID("70b75089-3652-40a3-8c47-c23d04aab28c")
    private var cycleQuery: TransactionQuery {
        TransactionQuery(
            scope: .all, from: CalendarDay(year: 2026, month: 12, day: 16), to: CalendarDay(year: 2027, month: 1, day: 15),
            accountID: cardID
        )
    }

    @Test("沒有含上期延入:清單不送 include_prior_deferred 與 cycle_statement_date,只有本期兩筆")
    func plainCycleOmitsPriorDeferredParameters() async throws {
        try stub.reply(status: 200, fixture: "transactions-cycle-current-plain.json")

        let page = try await repository.page(cycleQuery, cursor: nil, limit: 20)

        let items = try queryItems(of: stub.requests.first)
        #expect(items["include_prior_deferred"] == nil)
        #expect(items["cycle_statement_date"] == nil)
        #expect(page.transactions.count == 2)
    }

    @Test("後端要帳戶與起日才認含上期延入:缺帳戶或缺起日時不送 include_prior_deferred,結帳日也不送")
    func priorDeferredNeedsAccountAndFromDate() async throws {
        let day = CalendarDay(year: 2026, month: 12, day: 16)
        try stub.reply(status: 200, fixture: "transactions-cycle-current-plain.json")
        for query in [
            TransactionQuery(from: day, includePriorDeferred: true, cycleStatementDate: day),
            TransactionQuery(accountID: AccountID("a"), includePriorDeferred: true, cycleStatementDate: day),
            TransactionQuery(from: day, accountID: AccountID("a"), includePriorDeferred: false, cycleStatementDate: day),
        ] {
            _ = try await repository.page(query, cursor: nil, limit: 20)

            let items = try queryItems(of: stub.requests.last)
            #expect(items["include_prior_deferred"] == nil, "\(query)")
            #expect(items["cycle_statement_date"] == nil, "\(query)")
        }
    }

    @Test("含上期延入:清單送 include_prior_deferred=1;多一筆 12/10 的上期延入款(未出帳、勾了延至下期)")
    func pageWithPriorDeferred() async throws {
        try stub.reply(status: 200, fixture: "transactions-cycle-current-with-prior-deferred.json")
        var query = cycleQuery
        query.includePriorDeferred = true

        let page = try await repository.page(query, cursor: nil, limit: 20)

        let items = try queryItems(of: stub.requests.first)
        #expect(items["include_prior_deferred"] == "1")
        #expect(items["account_id"] == cardID.rawValue)
        #expect(items["from"] == "2026-12-16")
        #expect(items["cycle_statement_date"] == nil)
        #expect(page.transactions.count == 3)
        let carried = try #require(page.transactions.first { $0.date == CalendarDay(year: 2026, month: 12, day: 10) })
        #expect(carried.amount == Money(300))
        #expect(carried.billing == .deferred)
    }

    @Test("含上期延入:區間統計同樣送 include_prior_deferred=1,支出 700→1000、筆數 2→3 原樣取後端的值")
    func rangeSummaryWithPriorDeferred() async throws {
        try stub.reply(status: 200, fixture: "transactions-summary-range-plain.json")
        let plain = try await repository.rangeSummary(cycleQuery)
        #expect(try queryItems(of: stub.requests.last)["include_prior_deferred"] == nil)
        #expect(plain.totalExpense == Money(700))
        #expect(plain.count == 2)

        try stub.reply(status: 200, fixture: "transactions-summary-range-with-prior-deferred.json")
        var query = cycleQuery
        query.includePriorDeferred = true
        let summary = try await repository.rangeSummary(query)

        #expect(try queryItems(of: stub.requests.last)["include_prior_deferred"] == "1")
        #expect(summary.totalExpense == Money(1000))
        #expect(summary.count == 3)
    }

    @Test("歷史週期:帶 cycle_statement_date(結帳日),清單與區間統計都送;沒有結帳日就不送(沒有 prod fixture,只驗證參數)")
    func cycleStatementDateIsSentToBoth() async throws {
        var query = cycleQuery
        query.includePriorDeferred = true
        query.cycleStatementDate = CalendarDay(year: 2026, month: 12, day: 15)
        try stub.reply(status: 200, fixture: "transactions-cycle-current-with-prior-deferred.json")
        _ = try await repository.page(query, cursor: nil, limit: 20)
        try stub.reply(status: 200, fixture: "transactions-summary-range-with-prior-deferred.json")
        _ = try await repository.rangeSummary(query)

        for request in stub.requests {
            let items = try queryItems(of: request)
            #expect(items["include_prior_deferred"] == "1")
            #expect(items["cycle_statement_date"] == "2026-12-15")
        }
    }

    /// 上游 `b06d17c`(ADR 0035,#163)起:收支多 `updated_at`(UTC;新建與歷史資料是 null,PUT 時寫入)。
    /// 錄自 prod 的回應都是 null(測試帳號的資料沒改過);有值的情況是把真實 fixture 的第一筆改成有值。
    @Test("updated_at:null 解成 nil;有值解成時間(修改時間,#326)")
    func decodesUpdatedAt() async throws {
        try stub.reply(status: 200, fixture: "transactions-updated-at.json")
        let untouched = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 5, offset: 0)
        #expect(untouched.allSatisfy { $0.updatedAt == nil })

        var json = try #require(try JSONSerialization.jsonObject(with: Fixture.data("transactions-updated-at.json")) as? [String: Any])
        var rows = try #require(json["data"] as? [[String: Any]])
        rows[0]["updated_at"] = "2026-11-02 19:30:00"
        json["data"] = rows
        stub.reply(status: 200, json: try JSONSerialization.data(withJSONObject: json))
        let edited = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 5, offset: 0)
        #expect(edited.first?.updatedAt == RecordedTime.date(fromBackend: "2026-11-02 19:30:00"))
        #expect(edited.dropFirst().allSatisfy { $0.updatedAt == nil })
    }

    @Test("最近的收支明細不限日期：不送 from / to(跟 web 的總覽一樣)")
    func recentOmitsDates() async throws {
        try stub.reply(status: 200, fixture: "transactions-recent.json")

        let recent = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 6, offset: 0)

        let url = try #require(stub.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) == [
            "scope": "all", "limit": "6", "offset": "0",
        ])
        #expect(recent.map(\.category.name) == ["購物", "餐飲", "薪資"])
    }

    @Test("查詢時帶上起迄日、視角與分頁參數")
    func listSendsQuery() async throws {
        try stub.reply(status: 200, fixture: "transactions-list.json")

        _ = try await repository.transactions(from: september1, to: september30, scope: .household, limit: 200, offset: 400)

        let url = try #require(stub.requests.first?.url)
        #expect(url.path() == "/transactions")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) == [
            "from": "2026-09-01", "to": "2026-09-30", "scope": "household", "limit": "200", "offset": "400",
        ])
        #expect(stub.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
    }

    @Test("依帳戶查詢(上游 ADR 0019):帶 account_id;不指定帳戶就不帶這個參數")
    func listSendsAccountID() async throws {
        try stub.reply(status: 200, fixture: "transactions-account-filter.json")
        let savings = AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37")

        let transactions = try await repository.transactions(
            from: september1, to: september30, scope: .all, accountID: savings, limit: 200, offset: 0
        )

        func queryNames(_ request: URLRequest?) -> Set<String> {
            let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            return Set(items.map(\.name))
        }
        let first = try #require(stub.requests.first)
        #expect(queryNames(first).contains("account_id"))
        let items = URLComponents(url: try #require(first.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "account_id" }?.value == savings.rawValue)
        #expect(transactions.count == 2)
        #expect(transactions.allSatisfy { $0.accountID == savings }, "後端只回這個帳戶的收支明細")

        try stub.reply(status: 200, fixture: "transactions-list.json")
        _ = try await repository.transactions(from: september1, to: september30, scope: .all, limit: 200, offset: 0)
        #expect(!queryNames(stub.requests.last).contains("account_id"), "沒指定帳戶時不送 account_id")
    }

    @Test("上游 d0424df:公帳分三態——共同帳戶直接扣款、個人墊付待報銷、個人墊付已撥款;私帳沒有狀態")
    func listDecodesHouseholdPaymentStates() async throws {
        try stub.reply(status: 200, fixture: "transactions-list-shared-states.json")

        let transactions = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 200, offset: 0)
        func payment(_ note: String) throws -> HouseholdPayment? {
            try #require(transactions.first { $0.note == note }, "fixture 裡找不到「\(note)」").householdPayment
        }

        #expect(try payment("共同基金午餐") == .jointFund)
        #expect(try payment("全家晚餐") == .advancePending)
        #expect(try payment("代墊捷運") == .advanceReimbursed)
        // 私帳(is_shared 0)沒有公帳狀態。
        let privateRows = transactions.filter { !$0.isShared }
        try #require(!privateRows.isEmpty)
        #expect(privateRows.allSatisfy { $0.householdPayment == nil })
    }

    @Test("上游 `fe90634`:reimbursement_id 是 EXTERNAL_SETTLED 的公帳代墊是「已額外處理」(第四態);撥款流水 ID 仍是已撥款")
    func listDecodesHandledSeparately() async throws {
        try stub.reply(status: 200, fixture: "transactions-list-shared-states-external-settled.json")

        let transactions = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 200, offset: 0)

        #expect(transactions.first { $0.note == "家庭交通" }?.householdPayment == .advanceHandledSeparately)
        #expect(transactions.first { $0.note == "家庭晚餐" }?.householdPayment == .advanceReimbursed)
        #expect(transactions.first { $0.note == "全家晚餐" }?.householdPayment == .advancePending)
    }

    @Test("舊的回應沒有 account_is_joint:公帳的狀態未知(nil)，不誤判成待報銷")
    func legacyResponsesHaveNoPaymentState() async throws {
        try stub.reply(status: 200, fixture: "transactions-list.json")

        let transactions = try await repository.transactions(from: nil, to: nil, scope: .all, limit: 200, offset: 0)

        try #require(transactions.contains { $0.isShared })
        #expect(transactions.allSatisfy { $0.householdPayment == nil })
    }

    @Test("解讀成收支明細:is_shared 0/1 是個人私帳與家庭公帳，帶上帳戶名稱與記帳人(名稱與 user_id)")
    func listDecodesTransactions() async throws {
        try stub.reply(status: 200, fixture: "transactions-list.json")

        let transactions = try await repository.transactions(from: september1, to: september30, scope: .all, limit: 200, offset: 0)

        try #require(transactions.count == 3)
        #expect(transactions[0] == Transaction(
            id: TransactionID("24ba06af-6565-4dc9-8960-95727636eb38"),
            accountID: AccountID("70b75089-3652-40a3-8c47-c23d04aab28c"),
            accountName: "iOS 測試信用卡",
            type: .expense,
            category: TransactionCategory("購物"),
            amount: Money(880),
            note: "耳機",
            date: CalendarDay(year: 2026, month: 9, day: 27),
            isShared: false,
            recorderName: "iOS 測試帳號",
            recorderID: UserID("ff646114-6f6b-4a37-9e27-4757868af51d"),
            recordedAt: RecordedTime.date(fromBackend: "2026-09-27 19:57:02")
        ))
        #expect(transactions[0].recordedAt.map(RecordedTime.clockText(of:)) == "03:57", "created_at 是 UTC:2026-09-27 19:57:02 → 台灣 28 日 03:57(#207)")
        #expect(transactions.allSatisfy { $0.recordedAt != nil })
        #expect(transactions[1].isShared)
        #expect(transactions[2].type == .income)
        #expect(transactions[2].category == .salary)
    }

    @Test("後端 97f4789 起交易列多了 unbilled_offset 欄位(信用卡還款沖到未出帳款的部分):iOS 不解碼、不使用，解讀不受影響")
    func listIgnoresUnbilledOffset() async throws {
        try stub.reply(status: 200, fixture: "transactions-list-unbilled-offset.json")

        let transactions = try await repository.transactions(from: september1, to: september30, scope: .all, limit: 200, offset: 0)

        try #require(transactions.count == 5)
        #expect(transactions.map(\.category.name) == ["公帳代墊報銷", "公帳代墊報銷", "餐飲", "ATM提款", "ATM提款"])
        #expect(transactions.filter(\.isSystemRecord).count == 4)
        #expect(transactions[2].note == "全家晚餐")
        #expect(transactions[2].amount == Money(250))
    }

    @Test("ATM 提款產生的兩筆收支明細是系統分類(受保護、不算進合計)")
    func atmWithdrawalRecordsAreSystemRecords() async throws {
        try stub.reply(status: 200, fixture: "transactions-list-with-transfer.json")

        let page = try await repository.transactions(
            from: CalendarDay(year: 2026, month: 9, day: 28), to: CalendarDay(year: 2026, month: 9, day: 28),
            scope: .all, limit: 200, offset: 0
        )

        #expect(page.map(\.category) == [.atmWithdrawal, .atmWithdrawal])
        #expect(page.map(\.type) == [.expense, .income])
        #expect(page.allSatisfy { $0.isSystemRecord })
    }

    @Test("記一筆時 POST /transactions,家庭公帳送成 is_shared: 1")
    func createSendsBody() async throws {
        try stub.reply(status: 201, fixture: "transactions-create-shared-expense.json")

        try await repository.create(TransactionDraft(
            accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"),
            type: .expense,
            category: .dining,
            amount: Money(120),
            note: "午餐",
            date: CalendarDay(year: 2026, month: 9, day: 27),
            isShared: true
        ))

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == stub.baseURL.appending(path: "transactions"))
        let data = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["account_id"] as? String == "f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
        #expect(json["type"] as? String == "expense")
        #expect(json["category"] as? String == "餐飲")
        #expect(json["amount"] as? Int == 120)
        #expect(json["note"] as? String == "午餐")
        #expect(json["date"] as? String == "2026-09-27")
        #expect(json["is_shared"] as? Int == 1)
    }

    @Test("家庭公用帳戶記私帳:後端回 400,訊息原樣傳出(上游 308ad99,2026-12-06 從 prod 錄的)")
    func createPersonalOnJointFundPassesMessage() async throws {
        try stub.reply(status: 400, fixture: "transactions-create-personal-on-joint-fund.json")

        await #expect(throws: RepositoryError.rejected("家庭公用帳戶禁止記錄為私帳，請改選個人私帳帳戶或切換為公帳")) {
            try await repository.create(TransactionDraft(
                accountID: AccountID("c70d655c-0238-4bd7-ba83-92e165437e87"), type: .expense, category: .dining, amount: Money(10),
                note: "iOS 防線測試", date: CalendarDay(year: 2026, month: 12, day: 6), isShared: false
            ))
        }
        let data = try #require(stub.requests.last?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["is_shared"] as? Int == 0, "送的是整數 0,後端的嚴格比對(=== 0)才會觸發")
    }

    @Test("欄位不齊時原樣傳遞後端的訊息")
    func createFailurePassesMessage() async throws {
        try stub.reply(status: 400, fixture: "transactions-create-missing-fields.json")

        await #expect(throws: RepositoryError.rejected("請填寫必填欄位")) {
            try await repository.create(TransactionDraft(
                accountID: AccountID(""), type: .expense, category: .dining, amount: Money(120), note: "",
                date: CalendarDay(year: 2026, month: 9, day: 27), isShared: true
            ))
        }
    }
}
