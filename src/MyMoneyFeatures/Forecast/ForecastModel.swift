import Foundation
import MyMoneyDomain
import Observation

/// 現金流預測頁的 model(parity.md「現金流預測」)。
/// 預測頁的起始餘額(`ForecastModel.startingBalance(of:)`)。
public struct StartingBalance: Equatable, Sendable {
    public let amount: Money
    /// 「現金 $1,750・活存帳戶 $101,200」。
    public let detail: String
    /// 舊回應(沒有 `cardDeduction`)起始餘額比現金加活存帳戶少時的說明;其他情況是 `nil`。
    public let note: String?
}

@MainActor
@Observable
public final class ForecastModel {
    public typealias Phase = LoadPhase

    public private(set) var phase: Phase = .loading
    /// 資料回來之前是 `nil`:畫面不會先顯示「安全」或 $0(parity 刻意偏離第 7 項)。
    public private(set) var forecast: CashFlowForecast?

    /// 視角(上游 ADR 0016):預設全部;選過的視角記在 UserDefaults。換視角時購買力試算的結果清掉。
    public var scope: ViewScope {
        didSet {
            scopeMemory.save(scope)
            resetRange()
            purchaseCheck = nil
            purchaseError = nil
        }
    }

    /// 區間篩選的起日與迄日(上游 `aecab6b`、#277);`nil` 是整個期程。迄日不早於起日。
    public var rangeStart: CalendarDay? {
        didSet {
            if let start = rangeStart, let end = rangeEnd, end < start { rangeEnd = start }
        }
    }

    public var rangeEnd: CalendarDay? {
        didSet {
            if let start = rangeStart, let end = rangeEnd, end < start { rangeStart = end }
        }
    }

    /// 納入預算預扣(上游 ADR 0046):預設關閉，選擇記在 UserDefaults。換了就重抓預測，舊的試算結果清掉。
    public var includesBudget: Bool {
        didSet {
            defaults.set(includesBudget, forKey: Self.includeBudgetKey)
            purchaseCheck = nil
            purchaseError = nil
        }
    }

    static let includeBudgetKey = "forecast.includeBudget"

    public var purchaseAmountText = ""
    public private(set) var purchaseCheck: PurchaseCheck?
    public private(set) var purchaseError: String?
    public private(set) var isChecking = false

    /// 正在送出「已繳」的事件識別碼:送出期間那一筆的圓圈停用，避免連點(上游 ADR 0018)。
    public private(set) var settlingKeys: Set<String> = []
    /// 勾選或取消已繳失敗時，後端的訊息(例如 403 無權限)。
    public private(set) var settleError: String?

    @ObservationIgnored private let repository: any ForecastRepository
    @ObservationIgnored private let context: SessionContext
    public var dataVersion: DataVersion { context.dataVersion }
    @ObservationIgnored private var freshness = LoadFreshness<Selection>()

    /// 檢視範圍:視角加「納入預算預扣」。
    public struct Selection: Hashable, Sendable {
        public let scope: ViewScope
        public let includesBudget: Bool
    }

    /// 畫面的 `.task(id:)` 與 `refreshIfStale()` 共用的重載鍵:視角、納入預算預扣或資料版本變了就要重載。
    public var reloadKey: ReloadKey<Selection> {
        ReloadKey(scope: Selection(scope: scope, includesBudget: includesBudget), version: dataVersion.value)
    }
    private var defaults: UserDefaults { context.defaults }
    private var locale: Locale { context.locale }
    private var today: () -> CalendarDay { context.today }

    @ObservationIgnored private var scopeMemory: ScopeMemory<ViewScope> { ScopeMemory(defaults: defaults, key: "forecast.scope") }

    /// 骨架屏的預定收支筆數與摘要有沒有「起始餘額」那一組(#204 核對);第一次沒有記錄時 3 筆、有起始餘額。
    public struct SkeletonCounts: Equatable, Sendable {
        public let events: Int
        public let hasStartingBalance: Bool

        public init(events: Int, hasStartingBalance: Bool) {
            self.events = events
            self.hasStartingBalance = hasStartingBalance
        }
    }

    private var skeletonMemory: SkeletonShapeMemory { SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.forecast") }

    public var skeletonCounts: SkeletonCounts {
        SkeletonCounts(
            events: skeletonMemory.count(for: "events", default: 3, limit: 6),
            hasStartingBalance: skeletonMemory.flag(for: "startingBalance") ?? true
        )
    }

    /// `locale` 決定日期的格式，預設跟著系統;`today` 決定日期要不要寫年份。
    public init(repository: any ForecastRepository, context: SessionContext) {
        self.repository = repository
        self.context = context
        scope = ScopeMemory<ViewScope>(defaults: context.defaults, key: "forecast.scope").load()
        includesBudget = context.defaults.bool(forKey: Self.includeBudgetKey)
    }

    /// 個別參數的寫法(測試與預覽用),轉成 `SessionContext`。
    public convenience init(
        repository: any ForecastRepository,
        dataVersion: DataVersion,
        defaults: UserDefaults = .standard,
        locale: Locale = .autoupdatingCurrent,
        today: @escaping () -> CalendarDay = { CalendarDay.today() }
    ) {
        self.init(
            repository: repository,
            context: SessionContext(dataVersion: dataVersion, defaults: defaults, locale: locale, today: today)
        )
    }

    /// 預測頁描述期程的文字(後端的期程是 `ForecastHorizon.label`)。
    public static var chartTitle: String { "未來 \(ForecastHorizon.label)逐日餘額" }
    public static var eventsCountTitle: String { "未來 \(ForecastHorizon.label)的預定收支" }
    public static var noEventsText: String { "未來 \(ForecastHorizon.label)沒有預定收支" }

    /// 預測裡的日期(預定收支日、逐日餘額),例如「10月5日」,不是今年的加上年份(DESIGN.md「日期」)。
    public func dateText(_ day: CalendarDay) -> String {
        day.text(today: today(), locale: locale)
    }

    /// 預定收支列左邊的次要文字「日期・歸屬」，例如「10月5日・家庭公帳」(#155)。
    public func subtitle(of event: ForecastEvent) -> String {
        "\(dateText(event.date))・\(OwnershipName.title(isShared: event.isShared))"
    }

    /// 預定收支列右邊金額下面的資產帳戶名稱;沒有帳戶就沒有這一行。
    public func accountText(of event: ForecastEvent) -> String? { event.accountName }

    /// VoiceOver 念的整句，例如「房租,10月5日,家庭公帳,帳戶 洋蔥玉山-共同基金,支出 12,000 元」。
    public func spokenText(of event: ForecastEvent) -> String {
        var parts = [event.name, dateText(event.date), OwnershipName.title(isShared: event.isShared)]
        if let account = event.accountName { parts.append("帳戶 \(account)") }
        parts.append("\(event.type == .income ? "收入" : "支出") \(event.amount.spokenText)")
        if event.isSettled { parts.append("已繳，不計入預測") }
        if let balance = event.runningBalance {
            parts.append("事件後結餘 \(balance.spokenText)" + (balance < .zero ? ",透支" : ""))
        }
        return parts.joined(separator: ",")
    }

    /// 已繳事件的說明文字(畫面上不只靠變淡與刪除線);未繳的事件沒有。
    public func settledNote(of event: ForecastEvent) -> String? {
        event.isSettled ? "已繳(不計入預測)" : nil
    }

    /// 預測頁的「起始餘額」:主數字加「現金」「活存帳戶」兩個數字,有預扣卡款(後端 `cardDeduction`,上游 #98)時再加「預扣卡款」,
    /// 讓現金 + 活存 − 預扣卡款 = 起始餘額成立;三個數字都是後端的值,不寫成算式(#325)。
    /// 舊回應沒有 `cardDeduction` 而起始餘額又比現金加活存少時,退回一般性說明。舊回應或缺少現金、活存帳戶時是 `nil`,畫面不顯示這一組。
    public func startingBalance(of forecast: CashFlowForecast) -> StartingBalance? {
        guard let start = forecast.startingBalance, let cash = forecast.cashTotal, let bank = forecast.bankTotal else { return nil }
        var detail = "\(Terms.cash) \(cash.formatted())・\(Terms.bankAccount) \(bank.formatted())"
        var note: String?
        if let deduction = forecast.cardDeduction {
            if deduction > .zero { detail += "・預扣卡款 \(deduction.formatted())" }
        } else if start != cash + bank {
            // 後端已把繳款日不在未來 \(ForecastHorizon.label)內(或沒設繳款日)的信用卡待繳款先扣掉;沒有 `cardDeduction` 的舊回應用這句說明。
            note = "已先扣掉繳款日不在未來 \(ForecastHorizon.label)內的信用卡待繳款"
        }
        return StartingBalance(amount: start, detail: detail, note: note)
    }

    /// 最低餘額發生的日期;沒有變動時是「無變動」。
    public func minDateText(of forecast: CashFlowForecast) -> String {
        guard let minDate = forecast.minDate else { return "無變動" }
        return dateText(minDate)
    }

    // MARK: 區間篩選(上游 `aecab6b`、#277)

    /// 整個期程的第一天與最後一天(後端回來幾筆就幾筆);還沒載入是 `nil`。
    public var fullRange: ClosedRange<CalendarDay>? {
        guard let first = forecast?.dailyBalances.first?.date, let last = forecast?.dailyBalances.last?.date else { return nil }
        return first...last
    }

    /// 正在用區間篩選(起日或迄日縮小了整個期程)。
    public var isRangeFiltered: Bool {
        guard let full = fullRange else { return false }
        return (rangeStart.map { $0 > full.lowerBound } ?? false) || (rangeEnd.map { $0 < full.upperBound } ?? false)
    }

    private func isVisible(_ day: CalendarDay) -> Bool {
        (rangeStart.map { day >= $0 } ?? true) && (rangeEnd.map { day <= $0 } ?? true)
    }

    /// 區間內的逐日餘額與預定收支;沒篩選時就是後端回的全部。
    public var visibleDailyBalances: [DailyBalance] { forecast?.dailyBalances.filter { isVisible($0.date) } ?? [] }
    public var visibleEvents: [ForecastEvent] { forecast?.events.filter { isVisible($0.date) } ?? [] }

    /// 區間內的最低餘額與日期:沒篩選用後端的值;篩選時是區間內逐日餘額的最小值(顯示用的取最小值，跟 web 的區間指標卡一樣在前端算，
    /// 不是業務規則重算;餘額本身是後端算好的),同值取最早的一天。
    public var visibleMinBalance: Money {
        guard isRangeFiltered else { return forecast?.minBalance ?? .zero }
        return visibleDailyBalances.map(\.balance).min() ?? .zero
    }

    public var visibleMinDate: CalendarDay? {
        guard isRangeFiltered else { return forecast?.minDate }
        let low = visibleMinBalance
        return visibleDailyBalances.first { $0.balance == low }?.date
    }

    /// 區間內會不會透支:沒篩選用後端的 `willOverdraft`;篩選時看區間最低餘額是不是負的。
    public var visibleWillOverdraft: Bool {
        isRangeFiltered ? visibleMinBalance < .zero : (forecast?.willOverdraft ?? false)
    }

    /// 回到整個期程。
    public func resetRange() {
        rangeStart = nil
        rangeEnd = nil
    }

    public func load() async {
        let key = reloadKey
        let (scope, includesBudget) = (key.scope.scope, key.scope.includesBudget)
        do {
            let loaded = try await repository.forecast(scope: scope, includingBudget: includesBudget)
            // 被取消(換了視角或開關)或已經過期的結果不套用。
            guard !Task.isCancelled, scope == self.scope, includesBudget == self.includesBudget else { return }
            forecast = loaded
            // 期程隨日期位移:選好的區間整個落在新的期程之外就回到整個期程，不顯示沒有資料的 $0。
            if let full = fullRange, (rangeStart.map { $0 > full.upperBound } ?? false) || (rangeEnd.map { $0 < full.lowerBound } ?? false) {
                resetRange()
            }
            freshness.markLoaded(key)
            skeletonMemory.record(count: loaded.events.count, for: "events")
            skeletonMemory.record(flag: loaded.startingBalance != nil, for: "startingBalance")
            phase = .loaded
        } catch {
            // 被取消的載入不是載入失敗;下一次載入會更新畫面。
            guard !Task.isCancelled, scope == self.scope, includesBudget == self.includesBudget else { return }
            phase = .failure(error)
        }
    }

    /// 標示或取消一筆事件的「已繳」(上游 ADR 0018):送出成功後重抓預測——已繳事件從逐日餘額、最低餘額排除由後端算，
    /// client 不重算。沒有識別碼或不能勾選的事件、正在送出的事件都不送。
    public func setSettled(_ settled: Bool, for event: ForecastEvent) async {
        guard let key = event.key, event.canSettle, !settlingKeys.contains(key) else { return }
        settleError = nil
        settlingKeys.insert(key)
        defer { settlingKeys.remove(key) }
        do {
            try await repository.setSettled(settled, forEventKey: key)
        } catch {
            let message = error.localizedDescription
            settleError = message.isEmpty ? "更新已繳狀態失敗" : message
            return
        }
        // 遞增資料版本:總覽「接下來 12 個月」等其他畫面也要重抓(#189);先遞增再 `load()`，這頁記下的版本就是新的，不會再重抓一次。
        dataVersion.bump()
        await load()
    }

    /// 使用者看過「無法更新已繳狀態」的提示之後清掉。
    public func clearSettleError() {
        settleError = nil
    }

    /// 資料版本或視角在上一次載入之後改變過，才重新載入。
    public func refreshIfStale() async {
        guard freshness.isStale(reloadKey) else { return }
        await load()
    }

    /// 購買力試算;接受任何正整數(parity 刻意偏離第 4 項)。
    public func checkPurchase() async {
        purchaseError = nil
        guard let amount = PositiveAmount.parse(purchaseAmountText) else {
            purchaseCheck = nil
            purchaseError = PositiveAmount.invalidMessage(label: "購買金額")
            return
        }
        isChecking = true
        defer { isChecking = false }
        let (scope, includesBudget) = (scope, includesBudget)
        do {
            let check = try await repository.checkPurchase(amount, scope: scope, includingBudget: includesBudget)
            // 試算期間換了視角或開關:舊的結論不套用。
            guard scope == self.scope, includesBudget == self.includesBudget else { return }
            purchaseCheck = check
        } catch {
            guard scope == self.scope, includesBudget == self.includesBudget else { return }
            purchaseCheck = nil
            let message = error.localizedDescription
            purchaseError = message.isEmpty ? "檢查失敗" : message
        }
    }
}

extension CashFlowForecast {
    public var riskTitle: String { willOverdraft ? "存在透支風險" : "現金流充裕安全" }
}

extension PurchaseCheck {
    public var title: String {
        switch verdict {
        case .safe: "放心購買"
        case .caution: "審慎評估"
        case .danger: "不建議購買"
        }
    }

    public var message: String {
        switch verdict {
        case .safe:
            "花 \(amount.formatted()) 之後，未來 \(ForecastHorizon.label)的最低餘額仍有 \(minBalance.formatted()),也不影響儲蓄目標的每月預留。"
        case .caution:
            "花 \(amount.formatted()) 不會透支，但會壓縮儲蓄目標的每月預留(可能影響\(affectedGoalNames.joined(separator: "、")))。建議延後購買或調降金額。"
        case .danger:
            "花 \(amount.formatted()) 之後，未來 \(ForecastHorizon.label)的餘額最低會跌到 \(minBalance.formatted())。"
        }
    }
}
