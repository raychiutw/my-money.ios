import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("統計與預算的翻譯(/transactions/summary/*、/budgets)")
struct StatisticsTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")
    private let september = CalendarMonth(year: 2026, month: 9)

    private var repository: LiveStatisticsRepository {
        LiveStatisticsRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func query(_ request: URLRequest?) throws -> [String: String] {
        let url = try #require(request?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test("支出分類：帶上月份與視角，依後端的順序")
    func categoryExpenses() async throws {
        try stub.reply(status: 200, fixture: "stats-category.json")

        let expenses = try await repository.categoryExpenses(month: september, scope: .household)

        #expect(stub.requests.first?.url?.path() == "/transactions/summary/category")
        #expect(try query(stub.requests.first) == ["month": "2026-09", "scope": "household"])
        #expect(expenses == [
            CategoryExpense(category: TransactionCategory("購物"), total: Money(880)),
            CategoryExpense(category: .dining, total: Money(120)),
        ])
    }

    @Test("這個月沒有支出")
    func categoryExpensesEmpty() async throws {
        try stub.reply(status: 200, fixture: "stats-category-empty.json")

        #expect(try await repository.categoryExpenses(month: CalendarMonth(year: 2026, month: 8), scope: .all).isEmpty)
    }

    @Test("收支趨勢：帶上年份與視角，把同一個月的收入與支出合成一筆")
    func monthlySummaries() async throws {
        try stub.reply(status: 200, fixture: "stats-monthly.json")

        let summaries = try await repository.monthlySummaries(year: 2026, scope: .personal)

        #expect(stub.requests.first?.url?.path() == "/transactions/summary/monthly")
        #expect(try query(stub.requests.first) == ["year": "2026", "scope": "personal"])
        #expect(summaries == [MonthlySummary(month: september, income: Money(45000), expense: Money(1000))])
    }

    @Test("上游 `5414244`:年度收支趨勢可以排除系統移轉分類(帶 exclude_system=1);不帶時不送這個參數")
    func monthlySummariesExcludingSystemCategories() async throws {
        try stub.reply(status: 200, fixture: "transactions-summary-monthly-exclude-system.json")

        let summaries = try await repository.monthlySummaries(year: 2026, scope: .all, excludingSystemCategories: true)

        #expect(try query(stub.requests.first) == ["year": "2026", "scope": "all", "exclude_system": "1"])
        #expect(summaries == [MonthlySummary(month: september, income: .zero, expense: Money(250))])

        try stub.reply(status: 200, fixture: "stats-monthly.json")
        _ = try await repository.monthlySummaries(year: 2026, scope: .all)
        #expect(try query(stub.requests.last) == ["year": "2026", "scope": "all"])
    }

    @Test("上游 a09e923:每月統計不再排除任何分類(ATM 提款、內部轉帳、公帳代墊報銷都算)，iOS 顯示後端的值")
    func monthlySummariesIncludeEveryRecord() async throws {
        try stub.reply(status: 200, fixture: "stats-monthly-all-records.json")

        let summaries = try await repository.monthlySummaries(year: 2026, scope: .all)

        #expect(summaries == [
            MonthlySummary(month: september, income: Money(1220), expense: Money(1670)),
            MonthlySummary(month: CalendarMonth(year: 2026, month: 10), income: Money(500), expense: Money(500)),
        ])
    }

    @Test("公帳代墊款：每位家庭成員一筆")
    func householdShares() async throws {
        try stub.reply(status: 200, fixture: "stats-household-shares.json")

        let shares = try await repository.householdShares(month: september)

        #expect(stub.requests.first?.url?.path() == "/transactions/summary/household-shares")
        #expect(try query(stub.requests.first) == ["month": "2026-09"])
        #expect(shares == [HouseholdShare(
            userID: UserID("ff646114-6f6b-4a37-9e27-4757868af51d"), userName: "iOS 測試帳號", total: Money(120)
        )])
    }

    @Test("沒有家庭時沒有公帳代墊款")
    func householdSharesWithoutHousehold() async throws {
        try stub.reply(status: 200, fixture: "stats-household-shares-empty.json")

        #expect(try await repository.householdShares(month: september).isEmpty)
    }

    @Test("預算額度：帶上月份與視角，讀出各分類的額度、已花、超支與每月總預算摘要(上游 ADR 0046)")
    func budgets() async throws {
        try stub.reply(status: 200, fixture: "budgets-list-spent.json")

        let overview = try await repository.budgets(month: september, scope: .all)

        #expect(stub.requests.first?.url?.path() == "/budgets")
        #expect(try query(stub.requests.first) == ["month": "2026-09", "scope": "all"])
        #expect(overview.budgets == [
            Budget(category: .dining, amount: Money(100), spent: Money(250), isOver: true),
            Budget(category: TransactionCategory("購物"), amount: Money(1000), spent: .zero, isOver: false),
        ])
        #expect(overview.summary == BudgetSummary(
            categoryBudgetSum: Money(1100), effectiveTotal: Money(1100), totalSpent: Money(250), remaining: Money(850), isOver: false
        ))
    }

    @Test("公帳與私帳兩層：全部視角的額度是兩層相加，另外讀出各層額度;手動每月總預算大於分類合計時依它")
    func budgetLayers() async throws {
        try stub.reply(status: 200, fixture: "budgets-list-layers.json")

        let overview = try await repository.budgets(month: CalendarMonth(year: 2026, month: 12), scope: .all)

        let pets = try #require(overview.budgets.first { $0.category.name == "寵物毛孩" })
        #expect(pets.amount == Money(2500))
        #expect(pets.personalAmount == Money(2000))
        #expect(pets.sharedAmount == Money(500))
        #expect(overview.summary.manualTotal == Money(30000))
        #expect(overview.summary.personalManualTotal == Money(30000))
        #expect(overview.summary.sharedManualTotal == .zero)
        #expect(overview.summary.categoryBudgetSum == Money(3600))
        #expect(overview.summary.effectiveTotal == Money(30000))
        #expect(overview.summary.followsManualTotal)
    }

    @Test("這個視角沒有預算：沒有分類、摘要全是 0")
    func budgetsEmpty() async throws {
        try stub.reply(status: 200, fixture: "budgets-list-scope-household.json")

        let overview = try await repository.budgets(month: CalendarMonth(year: 2026, month: 12), scope: .household)

        #expect(try query(stub.requests.first) == ["month": "2026-12", "scope": "household"])
        #expect(overview == .empty)
    }

    @Test("舊的回應沒有 summary:用分類合計當有效總預算")
    func budgetsWithoutSummary() async throws {
        try stub.reply(status: 200, fixture: "budgets-list.json")

        let overview = try await repository.budgets(month: september, scope: .all)

        #expect(overview.summary.effectiveTotal == Money(1100))
        #expect(overview.summary.totalSpent == Money(1000))
        #expect(overview.summary.remaining == Money(100))
    }

    private func sentJSON() throws -> [String: Any] {
        let body = try #require(stub.requests.first?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test("設定分類預算：PUT /budgets,一律常駐(month: default),帶歸屬 is_shared")
    func setCategoryBudget() async throws {
        try stub.reply(status: 200, fixture: "budgets-put-default-shared.json")

        try await repository.setBudget(Money(500), for: .category(TransactionCategory("寵物毛孩")), isShared: true)

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path() == "/budgets")
        let json = try sentJSON()
        #expect(json["category"] as? String == "寵物毛孩")
        #expect(json["amount"] as? Int == 500)
        #expect(json["month"] as? String == "default")
        #expect(json["is_shared"] as? Int == 1)
    }

    @Test("設定每月總預算：分類送 __TOTAL__")
    func setMonthlyTotal() async throws {
        try stub.reply(status: 200, fixture: "budgets-put-total.json")

        try await repository.setBudget(Money(30000), for: .monthlyTotal, isShared: false)

        let json = try sentJSON()
        #expect(json["category"] as? String == "__TOTAL__")
        #expect(json["month"] as? String == "default")
        #expect(json["is_shared"] as? Int == 0)
    }

    @Test("清除預算:DELETE /budgets?category=&is_shared=")
    func clearBudget() async throws {
        try stub.reply(status: 200, fixture: "budgets-delete.json")
        try await repository.clearBudget(.category(TransactionCategory("寵物毛孩")), isShared: true)
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.path() == "/budgets")
        #expect(try query(request) == ["category": "寵物毛孩", "is_shared": "1"])

        try stub.reply(status: 200, fixture: "budgets-delete-total.json")
        try await repository.clearBudget(.monthlyTotal, isShared: false)
        #expect(try query(stub.requests.last) == ["category": "__TOTAL__", "is_shared": "0"])
    }

    @Test("清除被拒時原樣傳遞後端訊息")
    func clearBudgetRejected() async throws {
        try stub.reply(status: 400, fixture: "budgets-delete-missing-category.json")

        await #expect(throws: RepositoryError.rejected("請指定要清除的預算分類")) {
            try await repository.clearBudget(.category(.dining), isShared: false)
        }
    }

    @Test("缺少欄位時原樣傳遞「請填寫所有欄位」")
    func setBudgetRejected() async throws {
        try stub.reply(status: 400, fixture: "budgets-put-missing-amount.json")

        await #expect(throws: RepositoryError.rejected("請填寫所有欄位")) {
            try await repository.setBudget(.zero, for: .category(.dining), isShared: false)
        }
    }
}
