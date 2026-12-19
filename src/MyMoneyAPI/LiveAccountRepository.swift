import Foundation
import MyMoneyDomain

/// `/accounts` 的 URLSession 實作。
public struct LiveAccountRepository: AccountRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    /// 不認得的帳戶類型(後端將來新增的)只略過那一個，不讓整份清單失敗(parity 刻意偏離)。
    public func accounts(scope: AccountScope) async throws -> [Account] {
        let dtos: [AccountDTO] = try await client.get("/accounts", query: Self.query(scope))
        return dtos.compactMap { $0.account() }
    }

    public func balanceSummary(scope: AccountScope) async throws -> BalanceSummary {
        let dto: BalanceSummaryDTO = try await client.get("/accounts/balance", query: Self.query(scope))
        return dto.summary
    }

    /// 一律明確帶 `scope`,`all` 也帶，不依賴後端的預設範圍。
    private static func query(_ scope: AccountScope) -> [URLQueryItem] {
        [URLQueryItem(name: "scope", value: scope.rawValue)]
    }

    public func create(_ draft: AccountDraft) async throws {
        try await client.send("POST", "/accounts", body: AccountBody(draft))
    }

    public func update(_ id: AccountID, with draft: AccountDraft) async throws {
        try await client.send("PUT", "/accounts/\(id.rawValue)", body: AccountBody(draft))
    }

    public func delete(_ id: AccountID) async throws {
        try await client.send("DELETE", "/accounts/\(id.rawValue)")
    }

    public func payCreditCard(_ payment: CardPayment) async throws {
        try await client.send("POST", "/accounts/pay-credit-card", body: PaymentBody(payment))
    }

    public func statementPreview(_ id: AccountID) async throws -> StatementPreview {
        let dto: StatementPreviewDTO = try await client.get("/accounts/\(id.rawValue)/rollover-preview")
        return try dto.preview()
    }

    /// 回應還有 `balance`、`unbilled`、`rolledAmount` 等，畫面會重新載入帳戶，只取訊息。
    public func rollOverStatement(_ id: AccountID, deferring: Set<TransactionID>) async throws -> String {
        let dto: MessageDTO = try await client.send(
            "POST", "/accounts/\(id.rawValue)/rollover-statement", body: RolloverBody(deferring: deferring)
        )
        return dto.message
    }

    public func reconcilePreview(_ id: AccountID) async throws -> ReconcilePreview {
        let dto: ReconcilePreviewDTO = try await client.get("/accounts/\(id.rawValue)/reconcile-preview")
        return try dto.preview()
    }

    /// 回應還有 `unbilled`、`shared_debt`、`personal_debt`,畫面會重新載入帳戶，只取訊息。
    public func reconcileUnbilled(_ id: AccountID) async throws -> String {
        let dto: MessageDTO = try await client.send("POST", "/accounts/\(id.rawValue)/reconcile")
        return dto.message
    }

    public func transfer(_ transfer: AccountTransfer) async throws -> String {
        let dto: MessageDTO = try await client.send("POST", "/accounts/transfer", body: TransferBody(transfer))
        return dto.message
    }
}

/// `POST /accounts/transfer` 的 body。回應的 `data` 是 `{message, from_balance, to_balance}`,只用 `message`。
private struct TransferBody: Encodable {
    let fromAccountID: String
    let toAccountID: String
    let amount: Decimal
    let date: String
    let note: String

    enum CodingKeys: String, CodingKey {
        case amount, date, note
        case fromAccountID = "from_account_id"
        case toAccountID = "to_account_id"
    }

    init(_ transfer: AccountTransfer) {
        fromAccountID = transfer.fromAccountID.rawValue
        toAccountID = transfer.toAccountID.rawValue
        amount = transfer.amount.amount
        date = transfer.date.iso
        note = transfer.note
    }
}

/// 只用到 `data.message` 的回應(結帳日出帳作業、轉帳、撥款報銷)。
struct MessageDTO: Decodable {
    let message: String
}

private struct PaymentBody: Encodable {
    let bankAccountID: String
    let creditCardID: String
    let amount: Decimal
    let date: String
    let note: String
    let isShared: Int

    enum CodingKeys: String, CodingKey {
        case amount, date, note
        case bankAccountID = "bank_account_id"
        case creditCardID = "credit_card_id"
        case isShared = "is_shared"
    }

    init(_ payment: CardPayment) {
        bankAccountID = payment.bankAccountID.rawValue
        creditCardID = payment.creditCardID.rawValue
        amount = payment.amount.amount
        date = payment.date.iso
        note = payment.note
        isShared = payment.isShared ? 1 : 0
    }
}

/// `POST` 與 `PUT /accounts` 的 body。
///
/// 現金錢包和銀行存款帳戶不送信用額度與日期(`nil` 不會被編碼);`is_joint` 一定要送，
/// 因為後端的 PUT 沒收到時會寫成 0,把家庭共同基金的標記清掉。
private struct AccountBody: Encodable {
    let type: String
    let name: String
    let balance: Decimal
    let unbilled: Decimal
    let creditLimit: Decimal?
    let statementDay: Int?
    let paymentDueDay: Int?
    let color: String
    let isJoint: Int
    /// 信用卡的預設扣款帳戶(上游 `3d09060`):只有信用卡會送。後端的 PUT 對「欄位沒送」是保留原值、對 `null` 才是清除,
    /// 所以沒綁定要送**明確的 `null`**——省略欄位使用者就清不掉。現金與活存帳戶完全不送。
    let paymentAccount: PaymentAccountField
    /// 預留金帳戶(上游 ADR 0048):只有活存帳戶送，`nil` 是不送;主帳戶沒有時送明確的 `null`。
    let isReserve: Int?
    let parentAccountID: String?

    enum PaymentAccountField {
        case omitted
        case set(String)
        case cleared
    }

    enum CodingKeys: String, CodingKey {
        case type, name, balance, unbilled, color
        case creditLimit = "credit_limit"
        case statementDay = "statement_day"
        case paymentDueDay = "payment_due_day"
        case paymentAccountID = "payment_account_id"
        case isJoint = "is_joint"
        case isReserve = "is_reserve"
        case parentAccountID = "parent_account_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(name, forKey: .name)
        try container.encode(balance, forKey: .balance)
        try container.encode(unbilled, forKey: .unbilled)
        try container.encodeIfPresent(creditLimit, forKey: .creditLimit)
        try container.encodeIfPresent(statementDay, forKey: .statementDay)
        try container.encodeIfPresent(paymentDueDay, forKey: .paymentDueDay)
        switch paymentAccount {
        case .omitted: break
        case .set(let id): try container.encode(id, forKey: .paymentAccountID)
        case .cleared: try container.encodeNil(forKey: .paymentAccountID)
        }
        try container.encode(color, forKey: .color)
        try container.encode(isJoint, forKey: .isJoint)
        if let isReserve {
            try container.encode(isReserve, forKey: .isReserve)
            if let parentAccountID {
                try container.encode(parentAccountID, forKey: .parentAccountID)
            } else {
                try container.encodeNil(forKey: .parentAccountID)
            }
        }
    }

    init(_ draft: AccountDraft) {
        switch draft {
        case .cash(let wallet):
            type = "cash"
            name = wallet.name
            balance = wallet.balance.amount
            unbilled = 0
            creditLimit = nil
            statementDay = nil
            paymentDueDay = nil
            color = wallet.colorHex
            isJoint = wallet.isJointFund ? 1 : 0
            paymentAccount = .omitted
            isReserve = nil
            parentAccountID = nil
        case .bank(let bank):
            type = "bank"
            name = bank.name
            balance = bank.balance.amount
            unbilled = 0
            creditLimit = nil
            statementDay = nil
            paymentDueDay = nil
            color = bank.colorHex
            isJoint = bank.isJointFund ? 1 : 0
            paymentAccount = .omitted
            isReserve = bank.isReserve ? 1 : 0
            parentAccountID = bank.parentAccountID?.rawValue
        case .creditCard(let card):
            type = "credit_card"
            name = card.name
            balance = card.billedDebt.amount
            unbilled = card.unbilledDebt.amount
            creditLimit = card.creditLimit?.amount
            statementDay = card.statementDay
            paymentDueDay = card.paymentDueDay
            color = card.colorHex
            isJoint = card.isJointFund ? 1 : 0
            isReserve = nil
            parentAccountID = nil
            switch card.paymentAccount {
            case .unchanged: paymentAccount = .omitted
            case .none: paymentAccount = .cleared
            case .bank(let id): paymentAccount = .set(id.rawValue)
            }
        }
    }
}

/// `GET /accounts` 的一筆:資料表欄位，所以是 snake_case。
///
/// `balance` 一詞兩義：現金錢包和銀行存款帳戶是餘額，信用卡帳戶是已出帳待繳款(CLAUDE.md「規則」)。
private struct AccountDTO: Decodable {
    let id: String
    let name: String
    let type: String
    let balance: Decimal
    let unbilled: Decimal?
    let creditLimit: Decimal?
    let statementDay: Int?
    let paymentDueDay: Int?
    let color: String
    /// 0/1;`79edd20` 以前的資料可能沒有這個欄位。
    let isJoint: Int?
    /// 擁有者(個人私帳是本人，家庭共同帳戶是建立者)，判斷誰能編輯、刪除(上游 ADR 0013)。
    let userID: String?
    /// 欠款公私拆解，只有信用卡帳戶有。
    let sharedDebt: Decimal?
    let personalDebt: Decimal?
    /// 預設扣款帳戶(上游 `3d09060`):ID 與名稱;沒綁定是 null,綁定的活存帳戶被刪除後只剩 ID。舊的回應沒有這兩個欄位。
    let paymentAccountID: String?
    let paymentAccountName: String?
    /// 扣款帳戶資訊(上游 `f8b9cae`):沒綁定、綁的是他人私帳活存帳戶時四個欄位都是 null,舊的回應沒有。
    let paymentAccountBalance: Decimal?
    let paymentAccountIsJoint: Int?
    let paymentAccountBoundCount: Int?
    let paymentAccountBoundBilledTotal: Decimal?
    /// 欠款雙層矩陣(上游 ADR 0025,`a4c0f4b` 起);舊的回應沒有，四個欄位都有才算有。
    let billedSharedDebt: Decimal?
    let billedPersonalDebt: Decimal?
    let unbilledSharedDebt: Decimal?
    let unbilledPersonalDebt: Decimal?
    /// 擁有者的名稱。
    let ownerName: String?
    /// 他人的個人信用卡在公帳範圍經過脫敏(上游 ADR 0015);沒有這個欄位時是 `nil`。
    let isMasked: LenientBool?
    /// 預留金帳戶(0/1)與所屬主帳戶(上游 ADR 0048);舊的回應沒有。
    let isReserve: Int?
    let parentAccountID: String?

    enum CodingKeys: String, CodingKey {
        case id, name, type, balance, unbilled, color
        case ownerName = "owner_name"
        case isMasked = "is_masked"
        case userID = "user_id"
        case sharedDebt = "shared_debt"
        case personalDebt = "personal_debt"
        case paymentAccountID = "payment_account_id"
        case paymentAccountName = "payment_account_name"
        case paymentAccountBalance = "payment_account_balance"
        case paymentAccountIsJoint = "payment_account_is_joint"
        case paymentAccountBoundCount = "payment_account_bound_count"
        case paymentAccountBoundBilledTotal = "payment_account_bound_billed_total"
        case billedSharedDebt = "billed_shared_debt"
        case billedPersonalDebt = "billed_personal_debt"
        case unbilledSharedDebt = "unbilled_shared_debt"
        case unbilledPersonalDebt = "unbilled_personal_debt"
        case creditLimit = "credit_limit"
        case statementDay = "statement_day"
        case paymentDueDay = "payment_due_day"
        case isJoint = "is_joint"
        case isReserve = "is_reserve"
        case parentAccountID = "parent_account_id"
    }

    private var debtMatrix: DebtMatrix? {
        guard let billedSharedDebt, let billedPersonalDebt, let unbilledSharedDebt, let unbilledPersonalDebt else { return nil }
        return DebtMatrix(
            billedShared: Money(billedSharedDebt), billedPersonal: Money(billedPersonalDebt),
            unbilledShared: Money(unbilledSharedDebt), unbilledPersonal: Money(unbilledPersonalDebt)
        )
    }

    /// 有存款餘額才算看得到扣款帳戶;張數與合計缺了就當作只有這張卡、合計是這張卡的已出帳(web 的退路)。
    private var paymentAccountStatus: PaymentAccountStatus? {
        guard let paymentAccountBalance else { return nil }
        return PaymentAccountStatus(
            balance: Money(paymentAccountBalance),
            isJointFund: paymentAccountIsJoint == 1,
            boundCardCount: paymentAccountBoundCount ?? 1,
            boundBilledTotal: Money(paymentAccountBoundBilledTotal ?? balance)
        )
    }

    /// 不認得的類型是 `nil`,由呼叫端略過。
    func account() -> Account? {
        switch type {
        case "cash":
            return .cash(CashWallet(
                id: AccountID(id), name: name, colorHex: color, balance: Money(balance), isJointFund: isJoint == 1,
                ownerID: userID.map(UserID.init)
            ))
        case "bank":
            return .bank(BankAccount(
                id: AccountID(id),
                name: name,
                colorHex: color,
                balance: Money(balance),
                isJointFund: isJoint == 1,
                ownerID: userID.map(UserID.init),
                isReserve: isReserve == 1,
                parentAccountID: parentAccountID.map(AccountID.init)
            ))
        case "credit_card":
            return .creditCard(CreditCard(
                id: AccountID(id),
                name: name,
                colorHex: color,
                billedDebt: Money(balance),
                unbilledDebt: Money(unbilled ?? 0),
                creditLimit: creditLimit.map(Money.init),
                statementDay: statementDay,
                paymentDueDay: paymentDueDay,
                sharedDebt: Money(sharedDebt ?? 0),
                personalDebt: Money(personalDebt ?? 0),
                isJointFund: isJoint == 1,
                ownerID: userID.map(UserID.init),
                ownerName: ownerName,
                isMasked: isMasked?.value ?? false,
                debtMatrix: debtMatrix,
                paymentAccountID: paymentAccountID.flatMap { $0.isEmpty ? nil : AccountID($0) },
                // 空字串名稱當作沒有名稱(懸空)。
                paymentAccountName: paymentAccountName.flatMap { $0.isEmpty ? nil : $0 },
                paymentAccountStatus: paymentAccountStatus
            ))
        default:
            return nil
        }
    }
}

/// `GET /accounts/balance`:計算出來的指標，所以是 camelCase。
private struct BalanceSummaryDTO: Decodable {
    /// `bd0507b` 才有;以前的後端沒有這個欄位，也就沒有現金錢包。
    let cashTotal: Decimal?
    let bankTotal: Decimal
    /// 上游 ADR 0046～0048(`7e8c933`、`270cdaa`、`159cbc3`)起的欄位;舊的回應沒有。
    let mainBankTotal: Decimal?
    let reserveBankTotal: Decimal?
    let ccBilled: Decimal
    let ccUnbilled: Decimal
    let available: Decimal
    let monthlyFixed: Decimal
    let settledMonthlyFixed: Decimal?
    let baseRemainingMonthlyFixed: Decimal?
    let catchupMonthlyAdd: Decimal?
    let remainingMonthlyFixed: Decimal?
    let monthlyGoals: Decimal
    let monthlyBudget: Decimal?
    let monthSpent: Decimal?
    let remainingBudget: Decimal?
    let disposable: Decimal

    var summary: BalanceSummary {
        let baseReserve: Money? = baseRemainingMonthlyFixed.map(Money.init)
            ?? settledMonthlyFixed.map { Money(max(0, monthlyFixed - $0)) }
        return BalanceSummary(
            cashTotal: Money(cashTotal ?? 0),
            bankBalanceTotal: Money(bankTotal),
            mainBankBalanceTotal: mainBankTotal.map(Money.init),
            reserveBalanceTotal: Money(reserveBankTotal ?? 0),
            billedDebtTotal: Money(ccBilled),
            unbilledDebtTotal: Money(ccUnbilled),
            availableBalance: Money(available),
            monthlyAmortization: Money(monthlyFixed),
            baseRecurringReserveThisMonth: baseReserve,
            catchupMonthlyAdd: Money(catchupMonthlyAdd ?? 0),
            recurringReserveThisMonth: remainingMonthlyFixed.map(Money.init),
            monthlySavingsReserve: Money(monthlyGoals),
            monthlyBudget: Money(monthlyBudget ?? 0),
            monthSpent: Money(monthSpent ?? 0),
            remainingBudget: Money(remainingBudget ?? 0),
            disposableCash: Money(disposable)
        )
    }
}

/// 旗標欄位可能是 true／false 或 0／1(資料庫旗標是 0／1，計算出來的是 true／false，CLAUDE.md「規則」);
/// 還沒在 prod 看過 `is_masked` 的實際型別(需要第二個帳號)，兩種都接受，不因為型別不同讓整份帳戶清單解碼失敗。
private struct LenientBool: Decodable {
    let value: Bool

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            value = flag
        } else {
            value = try container.decode(Int.self) != 0
        }
    }
}
