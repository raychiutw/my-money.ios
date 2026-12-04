import Foundation
import MyMoneyDomain

/// `/transactions/summary/*` 與 `/budgets` 的 URLSession 實作。
public struct LiveStatisticsRepository: StatisticsRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public func categoryExpenses(month: CalendarMonth, scope: ViewScope) async throws -> [CategoryExpense] {
        let rows: [CategoryRow] = try await client.get("/transactions/summary/category", query: [
            URLQueryItem(name: "month", value: month.iso),
            URLQueryItem(name: "scope", value: scope.rawValue),
        ])
        return rows.map { CategoryExpense(category: TransactionCategory($0.category), total: Money($0.total)) }
    }

    /// 後端每個月的收入與支出各一列，這裡合成一筆;沒有的那一邊是 0。
    public func monthlySummaries(year: Int, scope: ViewScope, excludingSystemCategories: Bool) async throws -> [MonthlySummary] {
        var query = [URLQueryItem(name: "year", value: String(year)), URLQueryItem(name: "scope", value: scope.rawValue)]
        if excludingSystemCategories { query.append(URLQueryItem(name: "exclude_system", value: "1")) }
        let rows: [MonthlyRow] = try await client.get("/transactions/summary/monthly", query: query)
        var byMonth: [CalendarMonth: (income: Decimal, expense: Decimal)] = [:]
        for row in rows {
            guard let month = CalendarMonth(iso: row.month), let type = TransactionType(rawValue: row.type) else {
                throw RepositoryError.unreadableResponse
            }
            switch type {
            case .income: byMonth[month, default: (0, 0)].income = row.total
            case .expense: byMonth[month, default: (0, 0)].expense = row.total
            }
        }
        return byMonth.sorted { $0.key < $1.key }.map {
            MonthlySummary(month: $0.key, income: Money($0.value.income), expense: Money($0.value.expense))
        }
    }

    public func householdShares(month: CalendarMonth) async throws -> [HouseholdShare] {
        let rows: [ShareRow] = try await client.get("/transactions/summary/household-shares", query: [
            URLQueryItem(name: "month", value: month.iso),
        ])
        return rows.map { HouseholdShare(userID: UserID($0.userID), userName: $0.userName, total: Money($0.total)) }
    }

    public func budgets(month: CalendarMonth, scope: ViewScope) async throws -> BudgetOverview {
        let (rows, summary): ([BudgetRow], BudgetSummaryDTO?) = try await client.get(
            "/budgets",
            query: [URLQueryItem(name: "month", value: month.iso), URLQueryItem(name: "scope", value: scope.rawValue)],
            summary: BudgetSummaryDTO.self
        )
        let budgets = rows.map(\.budget)
        return BudgetOverview(budgets: budgets, summary: summary?.summary ?? BudgetSummaryDTO.fallback(for: budgets))
    }

    /// 一律設常駐預設(`month: default`,跟 web 一樣),後端同時清掉這一層的單月覆寫。
    public func setBudget(_ amount: Money, for target: BudgetTarget, isShared: Bool) async throws {
        try await client.send(
            "PUT", "/budgets",
            body: BudgetBody(category: target.wireCategory, amount: amount.amount, month: "default", isShared: isShared ? 1 : 0)
        )
    }

    public func clearBudget(_ target: BudgetTarget, isShared: Bool) async throws {
        try await client.send("DELETE", "/budgets", query: [
            URLQueryItem(name: "category", value: target.wireCategory),
            URLQueryItem(name: "is_shared", value: isShared ? "1" : "0"),
        ])
    }
}

private struct CategoryRow: Decodable {
    let category: String
    let total: Decimal
}

private struct MonthlyRow: Decodable {
    let month: String
    let type: String
    let total: Decimal
}

private struct ShareRow: Decodable {
    let userID: String
    let userName: String
    let total: Decimal

    enum CodingKeys: String, CodingKey {
        case total
        case userID = "user_id"
        case userName = "user_name"
    }
}

/// `GET /budgets` 的一列(snake_case)。上游 ADR 0046 起多了兩層的額度;舊的回應沒有，整筆當成私帳。
private struct BudgetRow: Decodable {
    let category: String
    let amount: Decimal
    let spent: Decimal
    let over: Bool
    let personalAmount: Decimal?
    let sharedAmount: Decimal?

    enum CodingKeys: String, CodingKey {
        case category, amount, spent, over
        case personalAmount = "personal_amount"
        case sharedAmount = "shared_amount"
    }

    var budget: Budget {
        Budget(
            category: TransactionCategory(category), amount: Money(amount), spent: Money(spent), isOver: over,
            personalAmount: personalAmount.map(Money.init), sharedAmount: Money(sharedAmount ?? 0)
        )
    }
}

/// `GET /budgets` envelope 頂層的 `summary`(snake_case)。
private struct BudgetSummaryDTO: Decodable {
    let manualTotalBudget: Decimal
    let personalManualTotalBudget: Decimal
    let sharedManualTotalBudget: Decimal
    let categoryBudgetSum: Decimal
    let effectiveTotalBudget: Decimal
    let totalSpent: Decimal
    let remainingBudget: Decimal
    let overBudget: Bool

    enum CodingKeys: String, CodingKey {
        case manualTotalBudget = "manual_total_budget"
        case personalManualTotalBudget = "personal_manual_total_budget"
        case sharedManualTotalBudget = "shared_manual_total_budget"
        case categoryBudgetSum = "category_budget_sum"
        case effectiveTotalBudget = "effective_total_budget"
        case totalSpent = "total_spent"
        case remainingBudget = "remaining_budget"
        case overBudget = "over_budget"
    }

    var summary: BudgetSummary {
        BudgetSummary(
            manualTotal: Money(manualTotalBudget), personalManualTotal: Money(personalManualTotalBudget),
            sharedManualTotal: Money(sharedManualTotalBudget), categoryBudgetSum: Money(categoryBudgetSum),
            effectiveTotal: Money(effectiveTotalBudget), totalSpent: Money(totalSpent), remaining: Money(remainingBudget),
            isOver: overBudget
        )
    }

    /// 舊的後端沒有 `summary`:跟 web 的 `listWithSummary` 一樣，用分類合計當有效總預算。
    static func fallback(for budgets: [Budget]) -> BudgetSummary {
        let sum = budgets.reduce(Money.zero) { $0 + $1.amount }
        let spent = budgets.reduce(Money.zero) { $0 + $1.spent }
        return BudgetSummary(
            categoryBudgetSum: sum, effectiveTotal: sum, totalSpent: spent, remaining: max(.zero, sum - spent),
            isOver: sum > .zero && spent > sum
        )
    }
}

private struct BudgetBody: Encodable {
    let category: String
    let amount: Decimal
    let month: String
    let isShared: Int

    enum CodingKeys: String, CodingKey {
        case category, amount, month
        case isShared = "is_shared"
    }
}

extension BudgetTarget {
    /// 後端的分類;每月總預算是虛擬分類 `__TOTAL__`。
    fileprivate var wireCategory: String {
        switch self {
        case .category(let category): category.name
        case .monthlyTotal: "__TOTAL__"
        }
    }
}
