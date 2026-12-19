/// 家庭的資金指標(`GET /accounts/balance`),全部由後端算好。
public struct BalanceSummary: Hashable, Sendable {
    /// 所有現金錢包的餘額合計。
    public let cashTotal: Money

    /// 所有銀行存款帳戶的餘額合計(含預留金帳戶)。
    public let bankBalanceTotal: Money

    /// 主帳戶(不是預留金帳戶的銀行存款帳戶)的餘額合計(上游 ADR 0048 的 `mainBankTotal`)。
    public let mainBankBalanceTotal: Money

    /// 預留金帳戶(`is_reserve`)的餘額合計(上游 ADR 0048 的 `reserveBankTotal`):專款專用，從可支配現金隔離扣除。
    public let reserveBalanceTotal: Money

    /// 所有信用卡帳戶的已出帳待繳款合計。
    public let billedDebtTotal: Money

    /// 所有信用卡帳戶的未出帳款合計。
    public let unbilledDebtTotal: Money

    /// 淨可用餘額(Available Balance):現金 + 銀行存款 − 信用卡待繳，後端算好。
    public let availableBalance: Money

    /// 週期支出的分攤平滑(每月)。
    public let monthlyAmortization: Money

    /// 週期支出本月預留(上游 `38216c8` 的 `baseRemainingMonthlyFixed`):扣掉本期已繳、尚未加上不足平攤的基本預留。
    public let baseRecurringReserveThisMonth: Money

    /// 週期支出不足平攤(上游 ADR 0047、0048、`38216c8` 的 `catchupMonthlyAdd`):預留金總數低於前期應有水位而攤進本月的追補額。
    public let catchupMonthlyAdd: Money

    /// 週期支出本月待預留(上游 ADR 0047、0048 的 `remainingMonthlyFixed`):本月預留加上不足平攤，
    /// 真實可支配現金扣的是它，不是每月平均。
    public let recurringReserveThisMonth: Money

    /// 儲蓄目標的每月預留合計。
    public let monthlySavingsReserve: Money

    /// 本月有效總預算(上游 ADR 0046 的 `monthlyBudget`)。
    public let monthlyBudget: Money

    /// 本月日常消費已花(不含系統分類，`monthSpent`)。
    public let monthSpent: Money

    /// 本月剩餘預算(`remainingBudget`,最小 0):還沒花掉的預算，真實可支配現金也先扣掉。
    public let remainingBudget: Money

    /// 真實可支配現金(Disposable Cash):淨可用餘額 − 預留金 − 本月預留 − 不足平攤 − 儲蓄目標每月預留 − 本月剩餘預算，後端算好。
    public let disposableCash: Money

    public init(
        cashTotal: Money = .zero,
        bankBalanceTotal: Money,
        mainBankBalanceTotal: Money? = nil,
        reserveBalanceTotal: Money = .zero,
        billedDebtTotal: Money,
        unbilledDebtTotal: Money,
        availableBalance: Money,
        monthlyAmortization: Money,
        baseRecurringReserveThisMonth: Money? = nil,
        catchupMonthlyAdd: Money = .zero,
        recurringReserveThisMonth: Money? = nil,
        monthlySavingsReserve: Money,
        monthlyBudget: Money = .zero,
        monthSpent: Money = .zero,
        remainingBudget: Money = .zero,
        disposableCash: Money
    ) {
        self.cashTotal = cashTotal
        self.bankBalanceTotal = bankBalanceTotal
        // 舊的回應沒有拆分：全部當主帳戶;沒有本月待預留就是每月平均(上游 ADR 0047 之前可支配現金扣的就是它)。
        self.mainBankBalanceTotal = mainBankBalanceTotal ?? bankBalanceTotal
        self.reserveBalanceTotal = reserveBalanceTotal
        let resolvedRemaining = recurringReserveThisMonth ?? monthlyAmortization
        self.recurringReserveThisMonth = resolvedRemaining
        self.catchupMonthlyAdd = catchupMonthlyAdd
        self.baseRecurringReserveThisMonth = baseRecurringReserveThisMonth
            ?? Money(max(.zero, resolvedRemaining.amount - catchupMonthlyAdd.amount))
        self.monthlyBudget = monthlyBudget
        self.monthSpent = monthSpent
        self.remainingBudget = remainingBudget
        self.billedDebtTotal = billedDebtTotal
        self.unbilledDebtTotal = unbilledDebtTotal
        self.availableBalance = availableBalance
        self.monthlyAmortization = monthlyAmortization
        self.monthlySavingsReserve = monthlySavingsReserve
        self.disposableCash = disposableCash
    }

    /// 全部是 0(沒有任何資產帳戶時)。
    public static let zero = BalanceSummary(
        bankBalanceTotal: .zero,
        billedDebtTotal: .zero,
        unbilledDebtTotal: .zero,
        availableBalance: .zero,
        monthlyAmortization: .zero,
        monthlySavingsReserve: .zero,
        disposableCash: .zero
    )
}
