import Foundation
import MyMoneyDomain
import Observation

/// 週期收支頁的 model(parity.md「週期收支」)。
@MainActor
@Observable
public final class RecurringModel: Alerting {
    public typealias Phase = LoadPhase

    public private(set) var phase: Phase = .loading
    public private(set) var items: [RecurringItem] = []
    private var amortization: RecurringAmortization = .zero
    /// 正在送出本期已繳的項目。
    private var settlingIDs: Set<RecurringItemID> = []

    /// 視角(上游 ADR 0016):預設全部;選過的視角記在 UserDefaults，下次沿用。
    public var scope: ViewScope {
        didSet { scopeMemory.save(scope) }
    }

    /// 刪除失敗時顯示的訊息(alert)。
    public var alertMessage: String?

    @ObservationIgnored private let repository: any RecurringRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let context: SessionContext
    public var dataVersion: DataVersion { context.dataVersion }
    /// 編輯權限(登入的人與家庭角色);沒有時所有項目都當作能改，交給後端的 403 把關。
    @ObservationIgnored private let permissions: PermissionsModel?
    private var defaults: UserDefaults { context.defaults }
    private var today: () -> CalendarDay { context.today }
    @ObservationIgnored private var freshness = LoadFreshness<ViewScope>()

    /// 畫面的 `.task(id:)` 與 `refreshIfStale()` 共用的重載鍵:檢視範圍或資料版本變了就要重載。
    public var reloadKey: ReloadKey<ViewScope> { ReloadKey(scope: scope, version: dataVersion.value) }

    @ObservationIgnored private var scopeMemory: ScopeMemory<ViewScope> { ScopeMemory(defaults: defaults, key: "recurring.scope") }

    /// 骨架屏各區塊的筆數(#204 核對):上次載入完成時的筆數;第一次沒有記錄時支出 3、收入 1。
    public struct SkeletonCounts: Equatable, Sendable {
        public let expenses: Int
        public let incomes: Int

        public init(expenses: Int, incomes: Int) {
            self.expenses = expenses
            self.incomes = incomes
        }
    }

    private var skeletonMemory: SkeletonShapeMemory { SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.recurring") }

    public var skeletonCounts: SkeletonCounts {
        SkeletonCounts(
            expenses: skeletonMemory.count(for: "expenses", default: 3), incomes: skeletonMemory.count(for: "incomes", default: 1)
        )
    }

    public init(
        repository: any RecurringRepository,
        accounts: any AccountRepository,
        permissions: PermissionsModel? = nil,
        context: SessionContext
    ) {
        self.repository = repository
        accountRepository = accounts
        self.context = context
        self.permissions = permissions
        scope = ScopeMemory<ViewScope>(defaults: context.defaults, key: "recurring.scope").load()
    }

    /// 個別參數的寫法(測試與預覽用),轉成 `SessionContext`。
    public convenience init(
        repository: any RecurringRepository,
        accounts: any AccountRepository,
        dataVersion: DataVersion,
        permissions: PermissionsModel? = nil,
        defaults: UserDefaults = .standard,
        today: @escaping () -> CalendarDay = { CalendarDay.today() }
    ) {
        self.init(
            repository: repository, accounts: accounts, permissions: permissions,
            context: SessionContext(dataVersion: dataVersion, defaults: defaults, today: today)
        )
    }

    public var expenses: [RecurringItem] { items.filter { $0.type == .expense } }
    public var incomes: [RecurringItem] { items.filter { $0.type == .income } }

    /// 週期支出的分攤平滑合計(後端算好)。
    public var monthlyExpense: Money { amortization.monthlyExpense }
    /// 週期收入的分攤平滑合計(後端算好)。
    public var monthlyIncome: Money { amortization.monthlyIncome }
    /// 每月週期淨額：週期收入減週期支出。
    public var monthlyNet: Money { monthlyIncome - monthlyExpense }

    /// 載入週期收支與分攤平滑。任一個失敗都顯示載入失敗，不把分攤平滑當成 0
    /// (web 用 `.catch(() => null)` 顯示 $0,parity 刻意偏離第 27 項)。重新載入時保留舊資料。
    public func load() async {
        let key = reloadKey
        let scope = key.scope
        do {
            async let items = repository.items(scope: scope)
            async let amortization = repository.amortization(scope: scope)
            let (loadedItems, loadedAmortization) = try await (items, amortization)
            // 被取消(換了視角)或已經過期的結果不套用。
            guard !Task.isCancelled, scope == self.scope else { return }
            self.items = loadedItems
            self.amortization = loadedAmortization
            freshness.markLoaded(key)
            skeletonMemory.record(count: expenses.count, for: "expenses")
            skeletonMemory.record(count: incomes.count, for: "incomes")
            phase = .loaded
        } catch {
            // 被取消的載入不是載入失敗;下一次載入會更新畫面。
            guard !Task.isCancelled, scope == self.scope else { return }
            phase = .failure(error)
        }
    }

    /// 資料版本或視角在上一次載入之後改變過，才重新載入。
    public func refreshIfStale() async {
        guard freshness.isStale(reloadKey) else { return }
        await load()
    }

    // MARK: 編輯權限(上游 ADR 0016)

    /// 這一項我能不能改:個人私帳只有建立者本人;家庭公帳是建立者本人或家庭管理員。
    public func canModify(_ item: RecurringItem) -> Bool {
        permissions?.current.canModify(item) ?? true
    }

    // MARK: 本期已繳(上游 ADR 0047、#376)

    /// 能不能標記本期已繳：跟編輯同一個權限(個人私帳只有建立者;家庭公帳是建立者或家庭管理員)。
    public func canSettle(_ item: RecurringItem) -> Bool { canModify(item) }

    /// 這一項的本期已繳狀態(後端的 `/recurring/amortize`);還沒載入或舊的後端是 `nil`。
    public func settlement(for item: RecurringItem) -> RecurringSettlement? {
        amortization.settlements[item.id]
    }

    /// 已繳時是 `true`(列的名稱與金額變淡)。
    public func isSettled(_ item: RecurringItem) -> Bool {
        settlement(for: item)?.isSettled ?? false
    }

    /// 列上的已繳狀態，例如「本期已繳・記帳自動匹配」「本期已繳・已豁免預留」「本期已入帳」;
    /// 每週項目本月只繳了一部分時是「本月已繳 $1,400／$2,800」(上限是後端的 `monthly_share`;web 的卡片沒有寫部分金額);沒繳是 `nil`。
    public func settlementText(for item: RecurringItem) -> String? {
        guard let settlement = settlement(for: item) else { return nil }
        let isIncome = item.type == .income
        if settlement.isSettled {
            let head = isIncome ? "本期已入帳" : "本期已繳"
            switch settlement.source {
            case .transaction: return "\(head)・記帳自動匹配"
            case .manual, nil: return isIncome ? head : "\(head)・已豁免預留"
            }
        }
        guard settlement.settledAmount > .zero else { return nil }
        return "\(isIncome ? "本月已入帳" : "本月已繳") \(settlement.settledAmount.formatted())／\(settlement.monthlyShare.formatted())"
    }

    /// 滑動動作與選單的標題。
    public func settleActionTitle(for item: RecurringItem) -> String {
        let noun = item.type == .income ? "本期已入帳" : "本期已繳"
        return isSettled(item) ? "取消\(noun)" : "標記\(noun)"
    }

    /// 金額下方的換算每月平均，例如「$2,000／月」:用後端的 `monthly_share`;還沒有時沿用本機的分攤。
    /// 只有週期不是每月的週期支出才有。
    public func amortizationText(for item: RecurringItem) -> String? {
        guard item.showsMonthlyAmortization else { return nil }
        return "\((settlement(for: item)?.monthlyShare ?? item.monthlyAmortization).formatted())／月"
    }

    /// 正在送出已繳的項目：送出期間那一項的動作停用。
    public func isSettling(_ item: RecurringItem) -> Bool { settlingIDs.contains(item.id) }

    /// 標記或取消本期已繳，月份一律是台灣時間的本月(明確帶，不依賴後端預設)。成功後遞增資料版本並重抓;
    /// 失敗照顯示後端訊息(例如 403)。
    public func toggleSettled(_ item: RecurringItem) async {
        guard canSettle(item), !settlingIDs.contains(item.id) else { return }
        let settled = !isSettled(item)
        let month = CalendarMonth(today())
        settlingIDs.insert(item.id)
        defer { settlingIDs.remove(item.id) }
        guard await commit(dataVersion, { try await repository.setSettled(settled, for: item, month: month) }) != nil else { return }
        await load()
    }

    // MARK: 一年內週期準備金池(上游 ADR 0047、0048、#378)

    /// 準備金池;舊的後端沒有時是 `nil`(摘要維持原樣)。
    public var reservePool: RecurringReservePool? { amortization.pool }

    /// 摘要裡本月預留以外的列;不足平攤與缺口大於 0 才列且用警示色。全部是後端的值。
    public var reservePoolRows: [ReservePoolRow] {
        guard let pool = reservePool else { return [] }
        var rows: [ReservePoolRow] = []
        if pool.catchupMonthlyAdd > .zero {
            rows.append(ReservePoolRow(title: "不足平攤", amount: pool.catchupMonthlyAdd, isWarning: true))
        }
        rows += [
            ReservePoolRow(title: "每月平均", amount: monthlyExpense),
            ReservePoolRow(title: "一年內週期支出", amount: pool.annualTotalExpense),
            ReservePoolRow(title: "已繳", amount: pool.annualSettledExpense),
            ReservePoolRow(title: "尚待支付", amount: pool.annualRemainingExpense),
            ReservePoolRow(title: "預留金帳戶已存", amount: pool.actualReserveBalance),
        ]
        if pool.reserveShortfall > .zero {
            rows.append(ReservePoolRow(title: "預留缺口", amount: pool.reserveShortfall, isWarning: true))
        }
        return rows
    }

    /// 長週期項目列上的準備金提示(沒繳時):應留準備金、本月預留，以及不足平攤大於 0 時才拆出顯示。
    public func reserveNotes(for item: RecurringItem) -> [String] {
        guard let settlement = settlement(for: item), !settlement.isSettled, let fund = settlement.sinkingFund,
              fund.accumulatedFund > .zero
        else { return [] }
        let baseReserve: Money = if let base = settlement.baseRemainingMonthlyShare {
            base
        } else if let remaining = settlement.remainingMonthlyShare {
            Money(max(.zero, remaining.amount - fund.catchupMonthlyAdd.amount))
        } else {
            settlement.monthlyShare
        }
        var notes = [
            "應留準備金 \(fund.accumulatedFund.formatted())(已累 \(fund.accumulatedMonths) 個月)",
            "本月預留 \(baseReserve.formatted())",
        ]
        if fund.catchupMonthlyAdd > .zero {
            notes.append(
                "不足平攤 \(fund.catchupMonthlyAdd.formatted())(缺口 \(fund.shortfall.formatted())・平攤 \(fund.remainingMonthsToDue) 個月)"
            )
        }
        return notes
    }

    /// 說明 alert 的標題。
    public let lockAlertTitle = "不能編輯這個週期收支"

    /// 點不開的項目為什麼不能編輯(點一下跳出的說明);可以改的是 `nil`。
    public func lockReason(for item: RecurringItem) -> String? {
        if canModify(item) { return nil }
        return item.isShared
            ? "他人建立的\(OwnershipName.household)，僅建立者或家庭管理員可以編輯、刪除"
            : "他人的\(OwnershipName.personal)，僅建立者本人可以編輯、刪除"
    }

    /// 點不開的項目的 VoiceOver 提示;可以改的是 `nil`。
    public func lockHint(for item: RecurringItem) -> String? {
        lockReason(for: item) == nil ? nil : "點兩下查看為什麼不能編輯"
    }

    public func deleteConfirmation(for item: RecurringItem) -> String {
        "確定要刪除週期收支「\(item.name)」嗎？"
    }

    /// 刪除;成功後遞增資料版本。
    public func delete(_ item: RecurringItem) async {
        _ = await commit(dataVersion) { try await repository.delete(item.id) }
    }

    /// 新增：歸屬預設隨視角(家庭公帳視角 → 家庭公帳，其他 → 個人私帳，跟 web 一致)。
    public func makeEditor() -> RecurringEditorModel {
        RecurringEditorModel(
            adding: (), sharedByDefault: scope == .household, repository: repository, accounts: accountRepository,
            dataVersion: dataVersion, accountMemory: context.accountMemory(.recurring)
        )
    }

    public func makeEditor(editing item: RecurringItem) -> RecurringEditorModel {
        RecurringEditorModel(editing: item, repository: repository, accounts: accountRepository, dataVersion: dataVersion)
    }

    /// 週期收支的 CSV,檔名跟 web 一樣是 `recurring-今天.csv`。
    public func csvExport() -> CSVExport {
        let repository = repository
        return CSVExport(fileName: "recurring-\(today().iso).csv") {
            try await repository.exportCSV()
        }
    }
}

extension RecurringItem {
    /// 確切時程，照上游 web 的 `formatScheduleLabel`(`feabed3`，#131):「每月 5 號扣款」「單數月 10 號扣款」
    /// 「每季 (1/4/7/10月) 5 號扣款」「每半年 (1/7月) 1 號入帳」「每年 5 月 15 號扣款」;收入寫「入帳」、支出寫「扣款」。
    public var scheduleText: String {
        let action = type == .expense ? "扣款" : "入帳"
        let month = cycle.clampedMonth(monthOfCycle)
        switch cycle {
        case .weekly: return "每\(Self.weekdayName(cycle.clampedDay(dayOfCycle)))\(action)"
        case .monthly: return "每月 \(dayOfCycle) 號\(action)"
        case .bimonthly: return "\(month == 1 ? "單數月" : "雙數月") \(dayOfCycle) 號\(action)"
        case .quarterly: return "每季 (\(cycle.monthList(from: month, separator: "/"))月) \(dayOfCycle) 號\(action)"
        case .semiannual: return "每半年 (\(cycle.monthList(from: month, separator: "/"))月) \(dayOfCycle) 號\(action)"
        case .annual: return "每年 \(month) 月 \(dayOfCycle) 號\(action)"
        }
    }

    /// 星期幾(1 = 週一 … 7 = 週日)的名稱，跟 web 的 `WEEKDAY_LABELS` 一樣。
    public static func weekdayName(_ day: Int) -> String {
        ["週一", "週二", "週三", "週四", "週五", "週六", "週日"][RecurringCycle.weekly.clampedDay(day) - 1]
    }

    /// 週期不是每月的週期支出才顯示分攤平滑;週期收入不顯示。
    public var showsMonthlyAmortization: Bool {
        type == .expense && cycle != .monthly
    }

    /// 列的第 2 行(副標行):將分類併入時程，例如「居家水電・每月 5 號扣款」，不額外拉高列高(上游 `a90d2b7`,#398)。
    public var subtitleText: String {
        "\(category.name)・\(scheduleText)"
    }

    /// 列的「建立者・歸屬」,例如「小美・家庭公帳」;自己建立的也顯示。不知道建立者時只有歸屬。
    public var ownerText: String {
        [ownerName, OwnershipName.title(isShared: isShared)].compactMap { $0 }.joined(separator: "・")
    }

    /// 列的資產帳戶名稱，不加「關聯扣款帳戶：」前綴;沒設就不顯示(DESIGN.md「列與欄位」,#77)。
    public var accountText: String? { accountName }

    /// 金額下方的每月分攤平滑，例如「$2,000／月」;只有週期不是每月的週期支出才有。
    public var amortizationText: String? {
        showsMonthlyAmortization ? "\(monthlyAmortization.formatted())／月" : nil
    }

    /// VoiceOver 把整列念成一句，例如「年繳保費，分類 保險稅費，週期支出 24,000 元，每年 1 月 15 號扣款，個人私帳，換算每月平均 2,000 元」。
    public var spokenText: String { spokenText(monthlyShare: nil) }

    /// 同上;換算每月平均有後端的 `monthly_share` 時用它。
    func spokenText(monthlyShare: Money?) -> String {
        var parts = [name, "分類 \(category.name)", "\(type == .income ? "週期收入" : "週期支出") \(amount.spokenText)", scheduleText]
        if let ownerName { parts.append("建立者 \(ownerName)") }
        parts.append(OwnershipName.title(isShared: isShared))
        if let accountText { parts.append("帳戶 \(accountText)") }
        if showsMonthlyAmortization { parts.append("\(Terms.monthlyAverage) \((monthlyShare ?? monthlyAmortization).spokenText)") }
        return parts.joined(separator: "，")
    }
}

extension RecurringCycle {
    /// 跟 web 的 `CYCLE_LABELS` 一樣。
    public var label: String {
        switch self {
        case .weekly: "每週"
        case .monthly: "每月"
        case .bimonthly: "每雙月"
        case .quarterly: "每季"
        case .semiannual: "每半年"
        case .annual: "每年"
        }
    }

    /// 從 `start` 月起每隔一期的月份，例如季繳從 2 月起是「2/5/8/11」。
    func monthList(from start: Int, separator: String) -> String {
        stride(from: start, through: 12, by: months).map(String.init).joined(separator: separator)
    }

    /// 週期選單的文字，例如「每季(3 個月)」。
    public var pickerLabel: String {
        self == .monthly || self == .weekly ? label : "\(label)(\(months) 個月)"
    }
}

/// 週期收支摘要裡準備金池的一列(後端的值)。
public struct ReservePoolRow: Hashable, Sendable {
    public let title: String
    public let amount: Money
    public var isWarning = false
}
