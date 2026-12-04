import Foundation
import MyMoneyDomain

/// `/forecast` 的 URLSession 實作。這支 API 是 camelCase。
public struct LiveForecastRepository: ForecastRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    /// 一律明確帶 `scope`(`all` 也帶)，不依賴後端的預設範圍;納入預算預扣時多帶 `include_budget=1`。
    public func forecast(scope: ViewScope, includingBudget: Bool) async throws -> CashFlowForecast {
        var query = [URLQueryItem(name: "scope", value: scope.rawValue)]
        if includingBudget { query.append(URLQueryItem(name: "include_budget", value: "1")) }
        let dto: ForecastDTO = try await client.get("/forecast", query: query)
        return CashFlowForecast(
            dailyBalances: try dto.dailyBalances.map {
                DailyBalance(date: try Self.day($0.date), balance: Money($0.balance))
            },
            minBalance: Money(dto.minBalance),
            // 上游 `e138bd9` 起 `minDate` 永遠有值(沒有變動時是第一天);更早的版本是空字串，仍然當作沒有。
            minDate: CalendarDay(iso: dto.minDate),
            willOverdraft: dto.willOverdraft,
            events: try dto.events.compactMap { try $0.event() },
            startingBalance: dto.startingBalance.map(Money.init),
            cashTotal: dto.cashTotal.map(Money.init),
            bankTotal: dto.bankTotal.map(Money.init),
            cardDeduction: dto.cardDeduction.map(Money.init)
        )
    }

    public func checkPurchase(_ amount: Money, scope: ViewScope, includingBudget: Bool) async throws -> PurchaseCheck {
        let dto: PurchaseCheckDTO = try await client.send(
            "POST", "/forecast/purchase-check",
            body: PurchaseCheckBody(amount: amount.amount, scope: scope.rawValue, includeBudget: includingBudget)
        )
        guard let verdict = PurchaseVerdict(rawValue: dto.verdict) else { throw RepositoryError.unreadableResponse }
        return PurchaseCheck(
            amount: Money(dto.amount),
            verdict: verdict,
            minBalance: Money(dto.minBalance),
            affectedGoalNames: dto.affectedGoals.map(\.name)
        )
    }

    public func setSettled(_ settled: Bool, forEventKey key: String) async throws {
        let _: SettleDTO = try await client.send("POST", "/forecast/settle", body: SettleBody(eventKey: key, settled: settled))
    }

    fileprivate static func day(_ iso: String) throws -> CalendarDay {
        guard let day = CalendarDay(iso: iso) else { throw RepositoryError.unreadableResponse }
        return day
    }
}

private struct ForecastDTO: Decodable {
    struct Day: Decodable {
        let date: String
        let balance: Decimal
    }

    let dailyBalances: [Day]
    let minBalance: Decimal
    let minDate: String
    let willOverdraft: Bool
    let events: [EventDTO]
    /// 上游 5b2faa6 起的欄位;舊的回應沒有。
    let startingBalance: Decimal?
    let cashTotal: Decimal?
    let bankTotal: Decimal?
    /// 上游 `b06d17c` 起的欄位;舊的回應沒有。
    let cardDeduction: Decimal?
}

private struct EventDTO: Decodable {
    let date: String
    let name: String
    let type: String
    let amount: Decimal
    /// 上游 ADR 0016 起的欄位(0/1，snake_case);舊的回應沒有，當成個人私帳。
    let isShared: Int?
    let accountName: String?
    /// 上游 ADR 0018 起的欄位;舊的回應沒有，當成沒有識別碼、未繳、不能勾選。
    let eventKey: String?
    let isSettled: Bool?
    let canSettle: Bool?
    /// 上游 `a68a231` 起的欄位:事件發生後的累計結餘;舊的回應沒有。
    let runningBalance: Decimal?

    enum CodingKeys: String, CodingKey {
        case date, name, type, amount
        case isShared = "is_shared"
        case accountName = "account_name"
        case eventKey = "event_key"
        case isSettled = "is_settled"
        case canSettle = "can_settle"
        case runningBalance = "running_balance"
    }

    /// 收支類型不認得(上游將來新增的)是 `nil`,由清單略過那一筆(#370 清單逐筆容錯):累計結餘與摘要都是後端的值,
    /// 少一筆不會讓其他數字算錯。日期格式錯仍然整份失敗。
    func event() throws -> ForecastEvent? {
        guard let type = TransactionType(rawValue: type) else { return nil }
        return ForecastEvent(
            date: try LiveForecastRepository.day(date), name: name, type: type, amount: Money(amount),
            isShared: (isShared ?? 0) != 0, accountName: accountName,
            key: eventKey, isSettled: isSettled ?? false, canSettle: canSettle ?? false, runningBalance: runningBalance.map(Money.init)
        )
    }
}

private struct SettleBody: Encodable {
    let eventKey: String
    let settled: Bool

    enum CodingKeys: String, CodingKey {
        case eventKey = "event_key"
        case settled
    }
}

/// `POST /forecast/settle` 的回應;內容不用，只確認成功。
private struct SettleDTO: Decodable {
    let eventKey: String

    enum CodingKeys: String, CodingKey {
        case eventKey = "event_key"
    }
}

private struct PurchaseCheckBody: Encodable {
    let amount: Decimal
    let scope: String
    /// 跟 web 一樣送布林。
    let includeBudget: Bool

    enum CodingKeys: String, CodingKey {
        case amount, scope
        case includeBudget = "include_budget"
    }
}

private struct PurchaseCheckDTO: Decodable {
    struct Goal: Decodable {
        let name: String
    }

    let amount: Decimal
    let verdict: String
    let minBalance: Decimal
    let affectedGoals: [Goal]
}
