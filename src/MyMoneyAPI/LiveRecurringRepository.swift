import Foundation
import MyMoneyDomain

/// `/recurring` 的 URLSession 實作。
public struct LiveRecurringRepository: RecurringRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    /// 一律明確帶 `scope`(`all` 也帶)，不依賴後端的預設範圍。
    /// 收支類型或週期不認得的那一筆略過，其餘照常(清單裡有家人建立的項目，別的 client 用了新的週期不能讓整頁失敗);
    /// 其他回應仍然是看不懂就整份丟 `unreadableResponse`(#231)。
    public func items(scope: ViewScope) async throws -> [RecurringItem] {
        let dtos: [RecurringItemDTO] = try await client.get("/recurring", query: [URLQueryItem(name: "scope", value: scope.rawValue)])
        return dtos.compactMap { $0.item() }
    }

    public func amortization(scope: ViewScope) async throws -> RecurringAmortization {
        let dto: AmortizationDTO = try await client.get(
            "/recurring/amortize", query: [URLQueryItem(name: "scope", value: scope.rawValue)]
        )
        return dto.amortization
    }

    /// 標記用 `POST /recurring/:id/settle`。取消對每月、每週項目在 prod 一律回 500(上游用 `LIKE` 刪除，樣式超過 D1 的
    /// 50 bytes 上限,onion523/my-money#259),所以改用預測的單筆已繳(`POST /forecast/settle`)逐一取消:
    /// 月份 key `recurring:<id>:<YYYY-MM>`,加上當月扣款日 key `recurring:<id>:<YYYY-MM-DD>`(扣款日超過月底取月底);
    /// 每週項目是本月每一個那個星期幾的日期 key(預測頁可以逐週勾)。見 parity 第 120 項。
    public func setSettled(_ settled: Bool, for item: RecurringItem, month: CalendarMonth) async throws {
        if settled {
            let _: SettleResultDTO = try await client.send(
                "POST", "/recurring/\(item.id.rawValue)/settle", body: RecurringSettleBody(settled: true, month: month.iso)
            )
            return
        }
        let prefix = "recurring:\(item.id.rawValue):\(month.iso)"
        let days: [Int] = if item.cycle == .weekly {
            (1...month.dayCount).filter { CalendarDay(year: month.year, month: month.month, day: $0).isoWeekday == item.dayOfCycle }
        } else {
            [min(max(item.dayOfCycle, 1), month.dayCount)]
        }
        for key in [prefix] + days.map({ "\(prefix)-\(String(format: "%02d", $0))" }) {
            let _: ForecastSettleResultDTO = try await client.send(
                "POST", "/forecast/settle", body: ForecastSettleBody(eventKey: key, settled: false)
            )
        }
    }

    public func create(_ draft: RecurringDraft) async throws {
        try await client.send("POST", "/recurring", body: RecurringBody(draft))
    }

    /// 沒有 `account_id` 時，後端會清空關聯帳戶。
    public func update(_ id: RecurringItemID, with draft: RecurringDraft) async throws {
        try await client.send("PUT", "/recurring/\(id.rawValue)", body: RecurringBody(draft))
    }

    public func delete(_ id: RecurringItemID) async throws {
        try await client.send("DELETE", "/recurring/\(id.rawValue)")
    }

    /// token 放在 Authorization header(web 放在 URL query)。
    public func exportCSV() async throws -> Data {
        try await client.getRaw("/export/recurring")
    }
}

/// `GET /recurring` 的一筆：資料表欄位加上 JOIN 的 `account_name`、`user_name`。
private struct RecurringItemDTO: Decodable {
    let id: String
    let userID: String?
    let userName: String?
    /// 上游 ADR 0016 起的欄位(0/1);舊的回應沒有，當成個人私帳。
    let isShared: Int?
    let accountID: String?
    let accountName: String?
    let name: String
    let type: String
    let amount: Decimal
    let cycle: String
    let dayOfCycle: Int
    /// 上游 `feabed3` 起的欄位;舊的回應沒有，當成 1。
    let monthOfCycle: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, type, amount, cycle
        case userID = "user_id"
        case userName = "user_name"
        case isShared = "is_shared"
        case accountID = "account_id"
        case accountName = "account_name"
        case dayOfCycle = "day_of_cycle"
        case monthOfCycle = "month_of_cycle"
    }

    /// 收支類型或週期不認得時是 `nil`。
    func item() -> RecurringItem? {
        guard let type = TransactionType(rawValue: type), let cycle = RecurringCycle(rawValue: cycle) else {
            return nil
        }
        return RecurringItem(
            id: RecurringItemID(id),
            name: name,
            type: type,
            amount: Money(amount),
            cycle: cycle,
            dayOfCycle: dayOfCycle,
            monthOfCycle: monthOfCycle ?? 1,
            accountID: accountID.map(AccountID.init),
            accountName: accountName,
            isShared: (isShared ?? 0) != 0,
            ownerID: userID.map(UserID.init),
            ownerName: userName
        )
    }
}

private struct AmortizationDTO: Decodable {
    /// 每一項的已繳狀態(上游 ADR 0047);舊的回應沒有這些欄位。來源不認得時當成沒有來源，不讓整份回應失敗。
    struct Item: Decodable {
        let id: String
        let monthlyShare: Decimal?
        let isSettledCurrentCycle: Bool?
        let settledSource: String?
        let settledAmountThisCycle: Decimal?
        let cycle: String?
        let remainingMonthlyShare: Decimal?
        let accumulatedMonths: Int?
        let accumulatedSinkingFund: Decimal?
        let shortfallAmount: Decimal?
        let catchupMonthlyAdd: Decimal?
        let remainingMonthsToDue: Int?

        enum CodingKeys: String, CodingKey {
            case id, cycle
            case monthlyShare = "monthly_share"
            case isSettledCurrentCycle = "is_settled_current_cycle"
            case settledSource = "settled_source"
            case settledAmountThisCycle = "settled_amount_this_cycle"
            case remainingMonthlyShare = "remaining_monthly_share"
            case accumulatedMonths = "accumulated_months"
            case accumulatedSinkingFund = "accumulated_sinking_fund"
            case shortfallAmount = "shortfall_amount"
            case catchupMonthlyAdd = "catchup_monthly_add"
            case remainingMonthsToDue = "remaining_months_to_due"
        }

        var settlement: RecurringSettlement? {
            guard let isSettledCurrentCycle, let monthlyShare else { return nil }
            return RecurringSettlement(
                isSettled: isSettledCurrentCycle, source: settledSource.flatMap(RecurringSettlement.Source.init(rawValue:)),
                settledAmount: Money(settledAmountThisCycle ?? 0), monthlyShare: Money(monthlyShare),
                remainingMonthlyShare: remainingMonthlyShare.map(Money.init), sinkingFund: sinkingFund
            )
        }

        /// 只有長週期項目(雙月以上)有準備金。
        private var sinkingFund: RecurringSinkingFund? {
            guard
                let cycle, let parsed = RecurringCycle(rawValue: cycle), parsed.months >= 2,
                let accumulatedMonths, let accumulatedSinkingFund
            else { return nil }
            return RecurringSinkingFund(
                accumulatedMonths: accumulatedMonths, accumulatedFund: Money(accumulatedSinkingFund),
                shortfall: Money(shortfallAmount ?? 0), catchupMonthlyAdd: Money(catchupMonthlyAdd ?? 0),
                remainingMonthsToDue: remainingMonthsToDue ?? 1
            )
        }
    }

    let monthlyExpense: Decimal
    let monthlyIncome: Decimal
    let settledMonthlyExpense: Decimal?
    let settledMonthlyIncome: Decimal?
    let items: [Item]?
    let remainingMonthlyExpense: Decimal?
    let catchupMonthlyAdd: Decimal?
    let accumulatedSinkingFund: Decimal?
    let actualReserveBalance: Decimal?
    let reserveShortfall: Decimal?
    let annualTotalExpense: Decimal?
    let annualSettledExpense: Decimal?
    let annualRemainingExpense: Decimal?

    enum CodingKeys: String, CodingKey {
        case monthlyExpense = "monthly_expense"
        case monthlyIncome = "monthly_income"
        case settledMonthlyExpense = "settled_monthly_expense"
        case settledMonthlyIncome = "settled_monthly_income"
        case items
        case remainingMonthlyExpense = "remaining_monthly_expense"
        case catchupMonthlyAdd = "catchup_monthly_add"
        case accumulatedSinkingFund = "accumulated_sinking_fund"
        case actualReserveBalance = "actual_reserve_balance"
        case reserveShortfall = "reserve_shortfall"
        case annualTotalExpense = "annual_total_expense"
        case annualSettledExpense = "annual_settled_expense"
        case annualRemainingExpense = "annual_remaining_expense"
    }

    /// 上游 ADR 0047、0048 的準備金池;舊的回應沒有 `remaining_monthly_expense` 時是 `nil`。
    private var pool: RecurringReservePool? {
        guard let remainingMonthlyExpense else { return nil }
        return RecurringReservePool(
            remainingMonthlyExpense: Money(remainingMonthlyExpense), catchupMonthlyAdd: Money(catchupMonthlyAdd ?? 0),
            accumulatedSinkingFund: Money(accumulatedSinkingFund ?? 0), actualReserveBalance: Money(actualReserveBalance ?? 0),
            reserveShortfall: Money(reserveShortfall ?? 0), annualTotalExpense: Money(annualTotalExpense ?? 0),
            annualSettledExpense: Money(annualSettledExpense ?? 0), annualRemainingExpense: Money(annualRemainingExpense ?? 0)
        )
    }

    var amortization: RecurringAmortization {
        var settlements: [RecurringItemID: RecurringSettlement] = [:]
        for item in items ?? [] {
            if let settlement = item.settlement { settlements[RecurringItemID(item.id)] = settlement }
        }
        return RecurringAmortization(
            monthlyExpense: Money(monthlyExpense), monthlyIncome: Money(monthlyIncome),
            settledMonthlyExpense: Money(settledMonthlyExpense ?? 0), settledMonthlyIncome: Money(settledMonthlyIncome ?? 0),
            settlements: settlements, pool: pool
        )
    }
}

private struct RecurringSettleBody: Encodable {
    let settled: Bool
    let month: String
}

private struct SettleResultDTO: Decodable {
    let id: String
}

private struct ForecastSettleBody: Encodable {
    let eventKey: String
    let settled: Bool

    enum CodingKeys: String, CodingKey {
        case eventKey = "event_key"
        case settled
    }
}

private struct ForecastSettleResultDTO: Decodable {
    let eventKey: String

    enum CodingKeys: String, CodingKey {
        case eventKey = "event_key"
    }
}

/// `account_id` 是 `nil` 時整個欄位不送(跟 web 一樣)。
private struct RecurringBody: Encodable {
    let name: String
    let type: String
    let amount: Decimal
    let cycle: String
    let dayOfCycle: Int
    let monthOfCycle: Int
    let accountID: String?
    /// 0/1(資料表旗標);家庭公帳是 1。
    let isShared: Int

    enum CodingKeys: String, CodingKey {
        case name, type, amount, cycle
        case dayOfCycle = "day_of_cycle"
        case monthOfCycle = "month_of_cycle"
        case accountID = "account_id"
        case isShared = "is_shared"
    }

    init(_ draft: RecurringDraft) {
        name = draft.name
        type = draft.type.rawValue
        amount = draft.amount.amount
        cycle = draft.cycle.rawValue
        dayOfCycle = draft.dayOfCycle
        monthOfCycle = draft.monthOfCycle
        accountID = draft.accountID?.rawValue
        isShared = draft.isShared ? 1 : 0
    }
}
