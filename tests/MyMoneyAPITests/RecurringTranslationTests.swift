import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("週期收支的翻譯(/recurring、/recurring/amortize、/export/recurring)")
struct RecurringTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")

    private var repository: LiveRecurringRepository {
        LiveRecurringRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        let json = try JSONSerialization.jsonObject(with: data)
        return try #require(json as? [String: Any])
    }

    @Test("解讀週期收支:account_id 可以是 null,帶上帳戶名稱")
    func listDecodesItems() async throws {
        try stub.reply(status: 200, fixture: "recurring-list.json")

        let items = try await repository.items(scope: .all)

        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "recurring").appending(queryItems: [URLQueryItem(name: "scope", value: "all")]))
        try #require(items.count == 3)
        #expect(items[0] == RecurringItem(
            id: RecurringItemID("46105044-a9d2-4e49-bf37-215361aabf32"),
            name: "房租",
            type: .expense,
            amount: Money(12000),
            cycle: .monthly,
            dayOfCycle: 5,
            accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"),
            accountName: "iOS 測試存款",
            ownerID: UserID("ff646114-6f6b-4a37-9e27-4757868af51d")
        ))
        #expect(items[1].cycle == .annual)
        #expect(items[1].accountID == nil)
        #expect(items[2].type == .income)
    }

    @Test("讀到每週項目(上游 `e4555a7`):cycle weekly、day_of_cycle 是星期幾")
    func listDecodesWeekly() async throws {
        try stub.reply(status: 200, fixture: "recurring-list-weekly.json")

        let items = try await repository.items(scope: .all)

        try #require(items.count == 5)
        let breakfast = try #require(items.first { $0.name == "iOS 測試每週早餐" })
        #expect(breakfast.cycle == .weekly)
        #expect(breakfast.dayOfCycle == 5)
        #expect(breakfast.monthOfCycle == 1)
        let streaming = try #require(items.first { $0.name == "iOS 測試每週串流" })
        #expect(streaming.cycle == .weekly)
        #expect(streaming.accountName == "iOS 測試週期卡")
    }

    @Test("新增每週項目送 cycle weekly 與星期幾")
    func createWeeklySendsWeekday() async throws {
        try stub.reply(status: 201, fixture: "recurring-create-weekly.json")

        try await repository.create(RecurringDraft(
            name: "iOS 測試每週早餐", type: .expense, amount: Money(700), cycle: .weekly, dayOfCycle: 5, accountID: nil
        ))

        let sent = try body(stub.requests.first)
        #expect(sent["cycle"] as? String == "weekly")
        #expect(sent["day_of_cycle"] as? Int == 5)
        #expect(sent["month_of_cycle"] as? Int == 1)
    }

    @Test("讀到繳費月份(month_of_cycle):月繳與舊資料是 1，季繳可以是 2")
    func listDecodesMonthOfCycle() async throws {
        try stub.reply(status: 200, fixture: "recurring-list-with-month.json")

        let items = try await repository.items(scope: .all)

        try #require(items.count == 4)
        #expect(items.map(\.monthOfCycle) == [1, 1, 1, 2])
        #expect(items[3].cycle == .quarterly)
        #expect(items[3].name == "iOS 測試保險費")
    }

    @Test("舊的回應沒有 month_of_cycle 欄位時當成 1，不壞掉")
    func missingMonthOfCycleDefaultsToOne() async throws {
        try stub.reply(status: 200, fixture: "recurring-list.json")

        let items = try await repository.items(scope: .all)

        #expect(items.map(\.monthOfCycle) == [1, 1, 1])
    }

    @Test("新增與更新都送 month_of_cycle")
    func sendsMonthOfCycle() async throws {
        try stub.reply(status: 201, fixture: "recurring-create-quarterly.json")
        try await repository.create(RecurringDraft(
            name: "iOS 測試保險費", type: .expense, amount: Money(3000), cycle: .quarterly, dayOfCycle: 5, monthOfCycle: 2, accountID: nil
        ))
        let created = try body(stub.requests.last)
        #expect(created["month_of_cycle"] as? Int == 2)
        #expect(created["cycle"] as? String == "quarterly")

        try stub.reply(status: 200, fixture: "recurring-update-month.json")
        try await repository.update(RecurringItemID("78aa0705-cb03-402d-bbc4-b3e778f8c732"), with: RecurringDraft(
            name: "iOS 測試保險費", type: .expense, amount: Money(3000), cycle: .semiannual, dayOfCycle: 5, monthOfCycle: 4, accountID: nil
        ))
        let updated = try body(stub.requests.last)
        #expect(updated["month_of_cycle"] as? Int == 4)
        #expect(stub.requests.last?.httpMethod == "PUT")
    }

    @Test("每月平均用後端算好的每月合計")
    func amortizationDecodes() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize.json")

        let amortization = try await repository.amortization(scope: .all)

        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "recurring/amortize").appending(queryItems: [URLQueryItem(name: "scope", value: "all")]))
        #expect(amortization == RecurringAmortization(monthlyExpense: Money(14000), monthlyIncome: Money(45000)))
    }

    @Test("視角:列表與每月平均一律明確帶 scope(全部也帶)", arguments: [ViewScope.all, .household, .personal])
    func sendsScope(scope: ViewScope) async throws {
        try stub.reply(status: 200, fixture: "recurring-list-scope-\(scope == .all ? "all" : scope == .household ? "household" : "personal").json")
        _ = try await repository.items(scope: scope)
        try stub.reply(status: 200, fixture: "recurring-amortize-scope-\(scope == .household ? "household" : "all").json")
        _ = try await repository.amortization(scope: scope)

        #expect(stub.requests.first?.url?.query() == "scope=\(scope.rawValue)")
        #expect(stub.requests.last?.url?.query() == "scope=\(scope.rawValue)")
    }

    @Test("上游 ADR 0016 起的欄位:歸屬(is_shared 0/1)、建立者 ID 與名稱(user_id、user_name)")
    func decodesOwnershipAndOwner() async throws {
        try stub.reply(status: 200, fixture: "recurring-list-scope-all.json")

        let items = try await repository.items(scope: .all)

        try #require(items.count == 3)
        #expect(items.allSatisfy { !$0.isShared }, "測試帳號的項目都沒綁家庭共同帳戶，是個人私帳")
        #expect(items.allSatisfy { $0.ownerID == UserID("ff646114-6f6b-4a37-9e27-4757868af51d") && $0.ownerName == "iOS 測試帳號" })
    }

    @Test("舊的回應沒有 is_shared、user_id、user_name 時：當個人私帳、不知道建立者，不壞掉")
    func missingOwnershipFieldsAreTolerated() async throws {
        try stub.reply(status: 200, fixture: "recurring-list.json")

        let items = try await repository.items(scope: .all)

        #expect(items.allSatisfy { !$0.isShared && $0.ownerName == nil })
    }

    @Test("家庭公帳視角沒有項目時是空清單，每月平均是 0")
    func householdScopeCanBeEmpty() async throws {
        try stub.reply(status: 200, fixture: "recurring-list-scope-household.json")
        #expect(try await repository.items(scope: .household).isEmpty)

        try stub.reply(status: 200, fixture: "recurring-amortize-scope-household.json")
        #expect(try await repository.amortization(scope: .household) == .zero)
    }

    @Test("新增時 POST /recurring;沒有關聯帳戶時不送 account_id")
    func createSendsBody() async throws {
        try stub.reply(status: 201, fixture: "recurring-create-insurance.json")

        try await repository.create(RecurringDraft(
            name: "年繳保費", type: .expense, amount: Money(24000), cycle: .annual, dayOfCycle: 15, accountID: nil
        ))

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        let json = try body(request)
        #expect(json["name"] as? String == "年繳保費")
        #expect(json["type"] as? String == "expense")
        #expect(json["amount"] as? Int == 24000)
        #expect(json["cycle"] as? String == "annual")
        #expect(json["day_of_cycle"] as? Int == 15)
        #expect(json["account_id"] == nil)
    }

    @Test("新增與更新送 is_shared(0/1):家庭公帳 1、個人私帳 0")
    func sendsOwnership() async throws {
        try stub.reply(status: 201, fixture: "recurring-create-shared.json")
        try await repository.create(RecurringDraft(
            name: "iOS 測試網路費", type: .expense, amount: Money(899), cycle: .monthly, dayOfCycle: 12, accountID: nil, isShared: true
        ))
        #expect(try body(stub.requests.last)["is_shared"] as? Int == 1)

        try stub.reply(status: 200, fixture: "recurring-update-ownership.json")
        try await repository.update(RecurringItemID("35510e57-9131-4544-a8fa-0483316fd68a"), with: RecurringDraft(
            name: "iOS 測試網路費", type: .expense, amount: Money(899), cycle: .monthly, dayOfCycle: 12, accountID: nil, isShared: false
        ))
        #expect(try body(stub.requests.last)["is_shared"] as? Int == 0)
    }

    @Test("編輯時 PUT /recurring/:id")
    func updateSendsBody() async throws {
        try stub.reply(status: 200, fixture: "recurring-update.json")

        try await repository.update(RecurringItemID("f7fb035d-f44b-4dc8-9e31-e21113e4f1a2"), with: RecurringDraft(
            name: "暫時項目(改)", type: .expense, amount: Money(360), cycle: .semiannual, dayOfCycle: 20,
            accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
        ))

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url == stub.baseURL.appending(path: "recurring/f7fb035d-f44b-4dc8-9e31-e21113e4f1a2"))
        #expect(try body(request)["account_id"] as? String == "f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
    }

    @Test("刪除時 DELETE /recurring/:id;不存在時原樣傳遞「項目不存在」")
    func delete() async throws {
        try stub.reply(status: 200, fixture: "recurring-delete.json")
        try await repository.delete(RecurringItemID("f7fb035d-f44b-4dc8-9e31-e21113e4f1a2"))
        #expect(stub.requests.first?.httpMethod == "DELETE")

        try stub.reply(status: 404, fixture: "recurring-delete-not-found.json")
        await #expect(throws: RepositoryError.rejected("項目不存在")) {
            try await repository.delete(RecurringItemID("f7fb035d-f44b-4dc8-9e31-e21113e4f1a2"))
        }
    }

    @Test("缺少名稱時原樣傳遞「請填寫所有必填欄位」")
    func createMissingName() async throws {
        try stub.reply(status: 400, fixture: "recurring-create-missing-name.json")

        await #expect(throws: RepositoryError.rejected("請填寫所有必填欄位")) {
            try await repository.create(RecurringDraft(
                name: "", type: .expense, amount: Money(100), cycle: .monthly, dayOfCycle: 1, accountID: nil
            ))
        }
    }

    @Test("家庭公用帳戶設私帳週期項目:後端回 400,訊息原樣傳出;送的 is_shared 是整數 0(上游 308ad99,2026-12-06 從 prod 錄的)")
    func createPersonalOnJointFundPassesMessage() async throws {
        try stub.reply(status: 400, fixture: "recurring-create-personal-on-joint-fund.json")

        await #expect(throws: RepositoryError.rejected("家庭公用帳戶禁止設定為私帳週期項目，請改選個人私帳帳戶或切換為公帳")) {
            try await repository.create(RecurringDraft(
                name: "iOS 防線測試", type: .expense, amount: Money(10), cycle: .monthly, dayOfCycle: 5,
                accountID: AccountID("c70d655c-0238-4bd7-ba83-92e165437e87"), isShared: false
            ))
        }
        #expect(try body(stub.requests.last)["is_shared"] as? Int == 0)
    }

    @Test("匯出週期收支 CSV:GET /export/recurring,原樣回傳")
    func exportCSV() async throws {
        try stub.reply(status: 200, fixture: "export-recurring.csv")

        let data = try await repository.exportCSV()

        #expect(stub.requests.first?.url?.path() == "/export/recurring")
        #expect(stub.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
        #expect(data == (try Fixture.data("export-recurring.csv")))
    }

    // MARK: 本期已繳(上游 ADR 0047、#376)

    private func rent(day: Int = 5) -> RecurringItem {
        RecurringItem(
            id: RecurringItemID("46105044-a9d2-4e49-bf37-215361aabf32"), name: "房租", type: .expense, amount: Money(12000),
            cycle: .monthly, dayOfCycle: day, accountID: nil, accountName: nil
        )
    }

    @Test("每月平均帶上每一項的本期已繳狀態：已繳、來源、本期已繳金額、後端的換算每月平均")
    func amortizationSettlements() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize-settled.json")

        let amortization = try await repository.amortization(scope: .all)

        let rent = try #require(amortization.settlements[RecurringItemID("46105044-a9d2-4e49-bf37-215361aabf32")])
        #expect(rent.isSettled)
        #expect(rent.source == .manual)
        #expect(rent.settledAmount == Money(12000))
        #expect(rent.monthlyShare == Money(12000))
        #expect(rent.remainingMonthlyShare == .zero)
        #expect(rent.baseRemainingMonthlyShare == .zero)
        #expect(rent.sinkingFund == nil, "每月項目沒有準備金")
        let insurance = try #require(amortization.settlements[RecurringItemID("d7cb10c9-1937-46bd-89d3-9d503753f14e")])
        #expect(!insurance.isSettled)
        #expect(insurance.source == nil)
        #expect(insurance.settledAmount == .zero)
        #expect(insurance.monthlyShare == Money(2000))
        #expect(amortization.settledMonthlyExpense == Money(12000))
    }

    @Test("每週項目的本月已繳金額;舊的回應沒有已繳欄位時是未繳")
    func weeklyAndOldSettlements() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize-weekly.json")
        let weekly = try await repository.amortization(scope: .all)
        #expect(weekly.settlements.values.allSatisfy { !$0.isSettled })
        #expect(weekly.settlements.values.contains { $0.monthlyShare == Money(2800) })

        try stub.reply(status: 200, fixture: "recurring-amortize.json")
        let old = try await repository.amortization(scope: .all)
        #expect(old.settlements.isEmpty)
    }

    @Test("標記本期已繳:POST /recurring/:id/settle {settled: true, month}")
    func settle() async throws {
        try stub.reply(status: 200, fixture: "recurring-settle.json")

        try await repository.setSettled(true, for: rent(), month: CalendarMonth(year: 2026, month: 12))

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/recurring/46105044-a9d2-4e49-bf37-215361aabf32/settle")
        let json = try body(request)
        #expect(json["settled"] as? Bool == true)
        #expect(json["month"] as? String == "2026-12")
    }

    @Test("取消本期已繳:直接送 POST /recurring/:id/settle {settled: false, month}(上游 c94fa2f 已修復 #259)")
    func unsettle() async throws {
        try stub.reply(status: 200, fixture: "recurring-unsettle.json")

        try await repository.setSettled(false, for: rent(day: 31), month: CalendarMonth(year: 2026, month: 12))

        #expect(stub.requests.count == 1)
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/recurring/46105044-a9d2-4e49-bf37-215361aabf32/settle")
        let json = try body(request)
        #expect(json["settled"] as? Bool == false)
        #expect(json["month"] as? String == "2026-12")
    }

    @Test("取消每週項目的本期已繳:一樣直接送一次 POST /recurring/:id/settle")
    func unsettleWeekly() async throws {
        try stub.reply(status: 200, fixture: "recurring-unsettle.json")
        let friday = RecurringItem(
            id: RecurringItemID("46105044-a9d2-4e49-bf37-215361aabf32"), name: "早餐", type: .expense, amount: Money(700), cycle: .weekly,
            dayOfCycle: 5, accountID: nil, accountName: nil
        )

        try await repository.setSettled(false, for: friday, month: CalendarMonth(year: 2026, month: 12))

        #expect(stub.requests.count == 1)
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/recurring/46105044-a9d2-4e49-bf37-215361aabf32/settle")
        let json = try body(request)
        #expect(json["settled"] as? Bool == false)
        #expect(json["month"] as? String == "2026-12")
    }

    @Test("找不到項目時原樣傳遞後端訊息")
    func settleMissing() async throws {
        try stub.reply(status: 404, fixture: "recurring-settle-missing.json")

        await #expect(throws: RepositoryError.rejected("找不到對應的週期收支項目")) {
            try await repository.setSettled(true, for: rent(), month: CalendarMonth(year: 2026, month: 12))
        }
    }

    // MARK: 一年內週期準備金池與預留不足追補(上游 ADR 0047、0048、#378)

    @Test("預留不足：本月待預留含追補，讀出準備金池與長週期項目的準備金、缺口、往後平攤")
    func reservePoolShortfall() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize-shortfall.json")

        let amortization = try await repository.amortization(scope: .all)

        #expect(amortization.pool == RecurringReservePool(
            baseRemainingMonthlyExpense: Money(14000), remainingMonthlyExpense: Money(24000), catchupMonthlyAdd: Money(10000),
            accumulatedSinkingFund: Money(22000), actualReserveBalance: .zero, reserveShortfall: Money(20000),
            annualTotalExpense: Money(168000), annualSettledExpense: .zero, annualRemainingExpense: Money(168000)
        ))
        let insurance = try #require(amortization.settlements[RecurringItemID("d7cb10c9-1937-46bd-89d3-9d503753f14e")])
        #expect(insurance.sinkingFund == RecurringSinkingFund(
            accumulatedMonths: 11, accumulatedFund: Money(22000), shortfall: Money(20000), catchupMonthlyAdd: Money(10000),
            remainingMonthsToDue: 2
        ))
        #expect(insurance.baseRemainingMonthlyShare == Money(2000), "舊回應沒有 base_remaining_monthly_share 時安全回退")
        #expect(insurance.remainingMonthlyShare == Money(12000))
    }

    @Test("上游 38216c8:讀出 base_remaining_monthly_expense 與每一項的 base_remaining_monthly_share")
    func reservePoolSplitBaseAndCatchup() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize-split.json")

        let amortization = try await repository.amortization(scope: .all)

        #expect(amortization.pool?.baseRemainingMonthlyExpense == Money(14000))
        #expect(amortization.pool?.catchupMonthlyAdd == Money(10000))
        #expect(amortization.pool?.remainingMonthlyExpense == Money(24000))
        let rent = try #require(amortization.settlements[RecurringItemID("46105044-a9d2-4e49-bf37-215361aabf32")])
        #expect(rent.baseRemainingMonthlyShare == Money(12000))
        let insurance = try #require(amortization.settlements[RecurringItemID("d7cb10c9-1937-46bd-89d3-9d503753f14e")])
        #expect(insurance.baseRemainingMonthlyShare == Money(2000))
        #expect(insurance.remainingMonthlyShare == Money(12000))
    }

    @Test("預留足夠：沒有追補與缺口，預留金帳戶已存是後端的值")
    func reservePoolEnough() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize-reserve-enough.json")

        let amortization = try await repository.amortization(scope: .all)

        #expect(amortization.pool?.remainingMonthlyExpense == Money(14000))
        #expect(amortization.pool?.actualReserveBalance == Money(30000))
        #expect(amortization.pool?.reserveShortfall == .zero)
        let insurance = try #require(amortization.settlements[RecurringItemID("d7cb10c9-1937-46bd-89d3-9d503753f14e")])
        #expect(insurance.sinkingFund?.catchupMonthlyAdd == .zero)
        #expect(insurance.remainingMonthlyShare == Money(2000))
    }

    @Test("舊的回應沒有準備金池")
    func noPool() async throws {
        try stub.reply(status: 200, fixture: "recurring-amortize.json")
        #expect(try await repository.amortization(scope: .all).pool == nil)
    }

    // MARK: 標準分類(上游 `a90d2b7`,#398)

    @Test("讀到標準分類(category):新項目解碼出指定分類，舊項目為「其他」")
    func decodesCategory() async throws {
        try stub.reply(status: 200, fixture: "recurring-list-with-category.json")

        let items = try await repository.items(scope: .all)

        try #require(items.count == 4)
        let streaming = try #require(items.first { $0.name == "iOS 測試串流" })
        #expect(streaming.category == TransactionCategory("數位訂閱"))
        let rent = try #require(items.first { $0.name == "房租" })
        #expect(rent.category == .other)
    }

    @Test("舊的回應沒有 category 欄位時預設為「其他」")
    func missingCategoryDefaultsToOther() async throws {
        try stub.reply(status: 200, fixture: "recurring-list.json")

        let items = try await repository.items(scope: .all)

        try #require(items.count == 3)
        #expect(items.allSatisfy { $0.category == .other })
    }

    @Test("新增與更新都送 category;無效分類時原樣傳遞後端 400 訊息")
    func sendsCategoryOnCreateAndUpdate() async throws {
        try stub.reply(status: 201, fixture: "recurring-create-with-category.json")
        try await repository.create(RecurringDraft(
            name: "iOS 測試串流", type: .expense, category: TransactionCategory("數位訂閱"),
            amount: Money(390), cycle: .monthly, dayOfCycle: 10, accountID: nil
        ))
        #expect(try body(stub.requests.last)["category"] as? String == "數位訂閱")

        try stub.reply(status: 200, fixture: "recurring-update-category.json")
        try await repository.update(RecurringItemID("558f8370-259b-43f2-94a5-42e54d9b83ef"), with: RecurringDraft(
            name: "iOS 測試串流", type: .expense, category: TransactionCategory("居家水電"),
            amount: Money(390), cycle: .monthly, dayOfCycle: 10, accountID: nil
        ))
        #expect(try body(stub.requests.last)["category"] as? String == "居家水電")

        try stub.reply(status: 400, fixture: "recurring-create-invalid-category.json")
        await #expect(throws: RepositoryError.rejected("分類不屬於對應收支類型之標準分類")) {
            try await repository.create(RecurringDraft(
                name: "iOS 測試錯誤分類", type: .expense, category: .salary,
                amount: Money(100), cycle: .monthly, dayOfCycle: 1, accountID: nil
            ))
        }
    }
}

