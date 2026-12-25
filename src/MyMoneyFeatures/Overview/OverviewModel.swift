import Foundation
import MyMoneyDomain
import Observation

/// 總覽 tab 的 model(parity.md「總覽」)。
@MainActor
@Observable
public final class OverviewModel {
    public typealias Phase = LoadPhase

    /// 預設全部;選過的視角記在 UserDefaults。
    public var scope: ViewScope {
        didSet { scopeMemory.save(scope) }
    }

    public private(set) var phase: Phase = .loading
    public private(set) var summary: BalanceSummary?
    public private(set) var cashWallets: [CashWallet] = []
    public private(set) var bankAccounts: [BankAccount] = []
    public private(set) var creditCards: [CreditCard] = []

    public private(set) var monthIncome: Money = .zero
    public private(set) var monthExpense: Money = .zero
    /// 超支警告：每個超支的分類一列(#75),順序跟後端一樣。
    public private(set) var overBudgets: [OverBudget] = []
    /// 目前視角本月的每月總預算摘要(功能入口「預算管理」的數字);載入失敗是 `nil`。
    public private(set) var budgetSummary: BudgetSummary?

    /// 正在送出「已繳」的事件識別碼(#189):送出期間那一筆的圓圈停用，避免連點。
    public private(set) var settlingKeys: Set<String> = []
    /// 勾選或取消已繳失敗時，後端的訊息。
    public private(set) var settleError: String?

    /// 標示或取消一筆預定收支的「已繳」(上游 ADR 0018，#189)，跟預測頁是同一個功能:送出成功後遞增資料版本(預測頁等其他畫面
    /// 跟著重抓)並重抓首頁——已繳事件從逐日餘額、最低餘額排除由後端算，client 不重算。
    /// 沒有識別碼或不能勾選的事件、正在送出的事件都不送。
    public func setSettled(_ settled: Bool, for event: ForecastEvent) async {
        guard let repository = forecastRepository, let key = event.key, event.canSettle, !settlingKeys.contains(key) else { return }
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
        dataVersion.bump()
        await load()
    }

    /// 使用者看過「無法更新已繳狀態」的提示之後清掉。
    public func clearSettleError() {
        settleError = nil
    }

    // 功能入口(#178、#196)的資料來源:獨立載入，失敗就是 `nil`，只有那一格沒有數字，不影響首頁其他部分。
    private(set) var goals: [SavingsGoal]?

    /// 後端算好的 12 個月現金流預測，給首頁的走勢圖用(#116)。只有視角是「全部」時有值(預測是整體的現金流，
    /// 不分家庭公帳或個人);載入失敗時是 `nil`，不影響總覽的其他區塊。
    public private(set) var forecast: CashFlowForecast?

    /// 走勢圖的呈現資料:零線位置、紅色切換點等。
    public var forecastTrend: ForecastTrend? { forecast.map(ForecastTrend.init(forecast:)) }

    /// 走勢線下面的說明(#321):淨可用餘額是負的、預測的最低餘額卻不是負的,兩邊正負不同容易被當成錯誤,才說明原因;其他情況沒有。
    /// 兩個數字都是後端的值(淨可用餘額與預測的 `minBalance`),不在 client 重算;沒有逐日餘額(走勢線不會畫)時也不顯示。
    public var forecastTrendNote: String? {
        guard let summary, let forecast, !forecast.dailyBalances.isEmpty, summary.availableBalance < .zero, forecast.minBalance >= .zero
        else { return nil }
        return "預測已含未來收入與信用卡繳款日，所以和上面的淨可用餘額不同"
    }

    /// 走勢圖的 VoiceOver 摘要，例如「未來 12 個月預測餘額，最低餘額 53,440 元，10月5日，不會透支」。
    public var forecastSummary: String? {
        forecastTrend?.spokenSummary(today: today(), locale: locale)
    }

    /// 全部常用記帳選項（上游 `b3c0a9e`、`f2f41dd`，ADR-0049；嚴格個人私有，依視角過濾顯示）。
    public private(set) var quickPresets: [QuickEntryPreset] = []
    /// 總覽常用記帳選項區塊是否展開：每次開啟預設收合（不跨啟動記憶）。
    public var isQuickPresetsExpanded = false
    /// 是否有注入常用記帳選項 repository（供畫面決定是否顯示區塊）。
    public var supportsQuickPresets: Bool { quickPresetsRepository != nil }

    /// 依目前視角過濾後的常用記帳選項：`all` 全部、`household` 只列公帳、`personal` 只列私帳。
    public var scopedQuickPresets: [QuickEntryPreset] {
        switch scope {
        case .all: quickPresets
        case .household: quickPresets.filter(\.isShared)
        case .personal: quickPresets.filter { !$0.isShared }
        }
    }

    /// 總覽常用記帳選項區塊標題，收合與展開時皆顯示目前視角下的筆數。
    public var quickPresetsHeaderTitle: String {
        "常用記帳選項 (\(scopedQuickPresets.count))"
    }

    /// 總覽常用記帳選項右側管理按鈕文字：目前視角無選項顯示「設定常用」，否則顯示「管理常用」。
    public var quickPresetsManageButtonTitle: String {
        scopedQuickPresets.isEmpty ? "設定常用" : "管理常用"
    }

    /// 展開後無可顯示選項時的空狀態引導文案（區分完全無範本與該視角無對應選項）。
    public var quickPresetsEmptyMessage: String {
        if quickPresets.isEmpty {
            return "建立常用記帳選項（如早餐、加油、超市採買），日後一鍵帶入快速記帳"
        }
        let scopeName = scope == .household ? OwnershipName.household : OwnershipName.personal
        return "目前「\(scopeName)」視角下無對應常用選項"
    }

    /// 管理畫面更新常用選項後即時同步回總覽。
    public func syncQuickPresets(_ updated: [QuickEntryPreset]) {
        quickPresets = updated
        hasLoadedQuickPresets = true
    }

    /// 開啟常用記帳選項管理 sheet（回傳 `nil` 表示未注入 repository）。
    public func makeQuickPresetsManager() -> QuickPresetsManagerModel? {
        guard let quickPresetsRepository else { return nil }
        let initialAccounts: [Account] = scope == .all
            ? cashWallets.map(Account.cash) + bankAccounts.map(Account.bank) + creditCards.map(Account.creditCard)
            : []
        return QuickPresetsManagerModel(
            repository: quickPresetsRepository,
            accounts: accountRepository,
            initialPresets: quickPresets,
            initialAccounts: initialAccounts
        ) { [weak self] updated in
            self?.syncQuickPresets(updated)
        }
    }

    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let transactionRepository: any TransactionRepository
    @ObservationIgnored private let statisticsRepository: any StatisticsRepository
    @ObservationIgnored private let goalRepository: any SavingsGoalRepository
    @ObservationIgnored private let forecastRepository: (any ForecastRepository)?
    @ObservationIgnored private let quickPresetsRepository: (any QuickEntryPresetRepository)?
    @ObservationIgnored private let context: SessionContext
    public var dataVersion: DataVersion { context.dataVersion }
    @ObservationIgnored private let permissions: PermissionsModel?
    private var defaults: UserDefaults { context.defaults }
    var today: () -> CalendarDay { context.today }
    var locale: Locale { context.locale }
    @ObservationIgnored private var freshness = LoadFreshness<ViewScope>()
    @ObservationIgnored private var hasLoadedQuickPresets = false

    /// 畫面的 `.task(id:)` 與 `refreshIfStale()` 共用的重載鍵:檢視範圍或資料版本變了就要重載。
    public var reloadKey: ReloadKey<ViewScope> { ReloadKey(scope: scope, version: dataVersion.value) }

    @ObservationIgnored private var scopeMemory: ScopeMemory<ViewScope> { ScopeMemory(defaults: defaults, key: "overview.scope") }

    public init(
        accounts: any AccountRepository,
        transactions: any TransactionRepository,
        statistics: any StatisticsRepository,
        goals: any SavingsGoalRepository,
        forecast: (any ForecastRepository)? = nil,
        quickPresets: (any QuickEntryPresetRepository)? = nil,
        permissions: PermissionsModel? = nil,
        context: SessionContext
    ) {
        accountRepository = accounts
        transactionRepository = transactions
        statisticsRepository = statistics
        goalRepository = goals
        forecastRepository = forecast
        quickPresetsRepository = quickPresets
        self.context = context
        self.permissions = permissions
        scope = ScopeMemory<ViewScope>(defaults: context.defaults, key: "overview.scope").load()
    }

    /// 個別參數的寫法(測試與預覽用),轉成 `SessionContext`。
    public convenience init(
        accounts: any AccountRepository,
        transactions: any TransactionRepository,
        statistics: any StatisticsRepository,
        goals: any SavingsGoalRepository,
        forecast: (any ForecastRepository)? = nil,
        quickPresets: (any QuickEntryPresetRepository)? = nil,
        dataVersion: DataVersion,
        permissions: PermissionsModel? = nil,
        defaults: UserDefaults,
        today: @escaping () -> CalendarDay = { CalendarDay.today() },
        locale: Locale = .autoupdatingCurrent
    ) {
        self.init(
            accounts: accounts, transactions: transactions, statistics: statistics, goals: goals, forecast: forecast,
            quickPresets: quickPresets,
            permissions: permissions,
            context: SessionContext(dataVersion: dataVersion, defaults: defaults, locale: locale, today: today)
        )
    }

    public var monthNet: Money { monthIncome - monthExpense }

    /// 骨架屏的形狀記憶(#201、#208):數字磚(`tiles`)與功能入口格(`entries`)載入完成時記下並排或單欄,骨架用同一種。
    /// 存在這個 model 的 `defaults`(UI 測試的每次啟動都會清掉)。
    public var skeletonShape: SkeletonShapeMemory { SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.overview") }

    /// 標題隨視角改變;「個人私帳」是我記的全部(parity 刻意偏離第 9 項)。
    public var netTitle: String {
        switch scope {
        case .all: "當月淨收支"
        case .household: "當月淨收支(\(OwnershipName.household))"
        case .personal: "當月淨收支(\(OwnershipName.personal))"
        }
    }

    public var overBudgetTitle: String { "有 \(overBudgets.count) 個分類支出已超出預算" }

    /// 超支提示的畫面文字(#117):精簡的「N 個分類超支」;VoiceOver 念 `overBudgetTitle` 的完整一句。
    public var overBudgetChipTitle: String { "\(overBudgets.count) 個分類超支" }

    /// 信用卡待繳磚(#117):所有信用卡的已出帳待繳款加未出帳款，用後端的合計(跟帳戶頁的信用卡待繳總額同一個算法)。
    public var totalCardDue: Money? { summary.map { $0.billedDebtTotal + $0.unbilledDebtTotal } }

    /// 三格數字磚(#127):畫面標籤用簡稱，VoiceOver 念 `GLOSSARY.md` 的正名(視角也只寫在 VoiceOver，畫面上的標籤才不會被截斷)。
    /// 還沒載入時是空的。
    public var summaryTiles: [SummaryTile] {
        guard let summary else { return [] }
        let cardDue = totalCardDue ?? .zero
        return [
            SummaryTile(
                title: "可支配現金", spokenTitle: "真實可支配現金", presentation: .stock(summary.disposableCash),
                details: disposableParts(summary).map { "\($0.short) \($0.amount.formatted())" },
                spokenDetails: disposableParts(summary).map { "\($0.spoken) \($0.amount.spokenText)" }.joined(separator: "，")
            ),
            SummaryTile(
                title: "當月淨收支", spokenTitle: netTitle, presentation: .net(monthNet),
                details: ["收入 \(monthIncome.formatted(flow: .inflow))", "支出 \(monthExpense.formatted(flow: .outflow))"],
                spokenDetails: "收入 \(monthIncome.spokenText)，支出 \(monthExpense.spokenText)"
            ),
            SummaryTile(
                title: "信用卡待繳", spokenTitle: "信用卡待繳", presentation: .outflow(cardDue),
                details: cardTileDetails, spokenDetails: cardTileSpokenDetails
            ),
        ]
    }

    /// 真實可支配現金從淨可用餘額扣掉的項目(上游 ADR 0046～0048、`38216c8`),都是後端的值。
    /// 本月預留與目標預留一定列出;預留金、不足平攤與剩餘預算大於 0 才列，沒用到這些功能的人版面仍是兩行。
    private func disposableParts(_ summary: BalanceSummary) -> [(short: String, spoken: String, amount: Money)] {
        var parts: [(short: String, spoken: String, amount: Money)] = []
        if summary.reserveBalanceTotal > .zero { parts.append(("預留金", "預留金帳戶", summary.reserveBalanceTotal)) }
        parts.append(("本月預留", "週期支出本月預留", summary.baseRecurringReserveThisMonth))
        if summary.catchupMonthlyAdd > .zero { parts.append(("不足平攤", "不足平攤", summary.catchupMonthlyAdd)) }
        parts.append(("目標預留", "儲蓄目標每月預留", summary.monthlySavingsReserve))
        if summary.remainingBudget > .zero { parts.append(("預算剩餘", "本月剩餘預算", summary.remainingBudget)) }
        return parts
    }

    /// 帳戶卡片最多幾張;其餘用「管理」到帳戶頁(#117)。
    public static let accountCardLimit = 6

    /// 總覽的帳戶卡片:順序跟帳戶頁一樣(現金錢包、銀行存款帳戶、信用卡)，最多 `accountCardLimit` 張。
    public var accountCards: [OverviewAccountCard] {
        // 活存帳戶的待扣卡費(上游 `3d09060`):綁在它身上的卡的彙總,跟帳戶頁同一個 `BankDebitPreview`;脫敏的他人私卡不計入。
        let visibleCards = creditCards.filter { !(permissions?.current.isMasked($0) ?? $0.isMasked) }
        let all = cashWallets.map(OverviewAccountCard.init)
            + bankAccounts.map { OverviewAccountCard($0, debit: BankDebitPreview.make(for: $0, cards: visibleCards)) }
            + creditCards.map { card in
                // 公帳視角裡的個人卡是「私卡代墊」(上游 ADR 0015);他人的卡脫敏。
                OverviewAccountCard(
                    card, isPrivateCardAdvance: scope.accountScope == .household && !card.isJointFund,
                    isMasked: permissions?.current.isMasked(card) ?? card.isMasked
                )
            }
        return Array(all.prefix(Self.accountCardLimit))
    }

    /// 還有帳戶沒有顯示在卡片上。
    public var hasMoreAccounts: Bool {
        cashWallets.count + bankAccounts.count + creditCards.count > Self.accountCardLimit
    }


    /// 載入總覽的所有區塊。當月淨收支用當月的收支趨勢(後端排除「信用卡還款」);預算額度帶入明確的當月。
    public func load() async {
        let key = reloadKey
        let scope = key.scope
        let day = today()
        let month = CalendarMonth(day)
        do {
            async let summary = accountRepository.balanceSummary(scope: scope.accountScope)
            async let accounts = accountRepository.accounts(scope: scope.accountScope)
            async let summaries = statisticsRepository.monthlySummaries(year: month.year, scope: scope)
            // 儲蓄目標不隨視角變動(上游 2adbc5d、ADR 0023「按需請求」):同一份資料版本只換視角時沿用，不重抓。
            // 預算上游 ADR 0046 起分公帳與私帳兩層、隨視角變動，每次都抓(#373)。
            let keepsScopeInvariant = phase == .loaded && freshness.version == key.version
            async let budgets = statisticsRepository.budgets(month: month, scope: scope)
            // 以下是額外的資料來源(走勢圖、功能入口的關鍵數字、常用記帳選項):失敗不能讓整個總覽失敗，所以不 throw，失敗就是那一項沒有值。
            async let forecast = Self.fetchForecast(forecastRepository, scope: scope)
            let previousGoals = goals
            async let goals = keepsScopeInvariant && previousGoals != nil ? previousGoals : try? await goalRepository.goals()
            let previousQuickPresets = quickPresets
            let reuseQuickPresets = keepsScopeInvariant && hasLoadedQuickPresets
            async let fetchedQuickPresets: [QuickEntryPreset]? = reuseQuickPresets
                ? previousQuickPresets
                : Self.fetchQuickPresets(quickPresetsRepository)
            let (loadedSummary, loadedAccounts, loadedSummaries, loadedBudgets) = try await (summary, accounts, summaries, budgets)
            let (loadedForecast, loadedGoals, loadedQuickPresets) = await (forecast, goals, fetchedQuickPresets)
            // 被取消(換了視角)或已經過期的結果不套用。
            guard !Task.isCancelled, scope == self.scope else { return }
            self.summary = loadedSummary
            cashWallets = loadedAccounts.compactMap { if case .cash(let wallet) = $0 { wallet } else { nil } }
            bankAccounts = loadedAccounts.compactMap { if case .bank(let account) = $0 { account } else { nil } }
            creditCards = loadedAccounts.compactMap { if case .creditCard(let card) = $0 { card } else { nil } }
            let thisMonth = loadedSummaries.first { $0.month == month }
            monthIncome = thisMonth?.income ?? .zero
            monthExpense = thisMonth?.expense ?? .zero
            overBudgets = loadedBudgets.budgets.filter(\.isOver).map(OverBudget.init)
            budgetSummary = loadedBudgets.summary
            self.goals = loadedGoals
            self.forecast = loadedForecast
            if let loadedQuickPresets {
                quickPresets = loadedQuickPresets
                hasLoadedQuickPresets = true
            }
            freshness.markLoaded(key)
            phase = .loaded
        } catch {
            // 被取消的載入不是載入失敗;下一次載入會更新畫面。
            guard !Task.isCancelled, scope == self.scope else { return }
            phase = .failure(error)
        }
    }

    /// 用目前視角的預測(上游 ADR 0016:預測依視角分流);失敗是 `nil`，不影響其他區塊。
    private static func fetchForecast(_ repository: (any ForecastRepository)?, scope: ViewScope) async -> CashFlowForecast? {
        guard let repository else { return nil }
        return try? await repository.forecast(scope: scope)
    }

    /// 載入常用記帳選項：失敗回 `nil`，不影響總覽其他區塊，下次載入時可再重試。
    private static func fetchQuickPresets(_ repository: (any QuickEntryPresetRepository)?) async -> [QuickEntryPreset]? {
        guard let repository else { return nil }
        return try? await repository.presets()
    }

    /// 資料版本或視角在上一次載入之後改變過，才重新載入;從首頁 push 的畫面(週期收支等)返回時沒變就不重抓。
    public func refreshIfStale() async {
        guard freshness.isStale(reloadKey) else { return }
        await load()
    }
}

/// 總覽的一格數字磚(#127)。
public struct SummaryTile: Identifiable, Hashable, Sendable {
    /// 畫面上的簡稱。
    public let title: String
    /// VoiceOver 念的正名。
    public let spokenTitle: String
    /// 數字的呈現(#202、#208、#409):可支配現金是存量(負才紅)、當月淨收支依正負帶 +/−(正數綠)、信用卡待繳是帶 − 的流量(一般色)。
    public let presentation: AmountPresentation
    public var amount: Money { presentation.amount }
    public var text: String { presentation.text }
    public var tone: AmountTone { presentation.tone }
    /// 用警示色(負數的可支配現金與淨收支、有待繳的信用卡)。
    public var isWarning: Bool { tone == .negative }
    /// 磚上的兩行組成明細(#178);VoiceOver 念 `spokenDetails`。
    public let details: [String]
    public let spokenDetails: String

    public var id: String { title }
}

/// 總覽帳戶卡片的一張(#117、#190):名稱加大金額，底下小字:信用卡兩行(代墊與私帳、未出帳與繳款日)，現金與活存帳戶一行歸屬。
/// 信用卡的金額是信用卡待繳總額，有待繳時用警示色。點了看該帳戶的記帳(`choice`)。
public struct OverviewAccountCard: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case cash
        case bank
        case creditCard(CreditCard)
    }

    public let id: AccountID
    public let name: String
    public let colorHex: String
    public let amount: Money
    public let kind: Kind
    /// 金額底下的小字(#190);警示的行(例如活存帳戶存款不足扣已出帳卡費)用紅字。
    public let detailNotes: [CardNote]

    public var detailLines: [String] { detailNotes.map(\.text) }
    public var warningLines: [String] { detailNotes.filter(\.isWarning).map(\.text) }
    /// VoiceOver 念的整句。
    public let spokenText: String

    init(_ wallet: CashWallet) {
        let ownership = OwnershipName.title(isShared: wallet.isJointFund)
        (id, name, colorHex, amount, kind) = (wallet.id, wallet.name, wallet.colorHex, wallet.balance, .cash)
        detailNotes = [CardNote(text: ownership)]
        spokenText = "\(wallet.name)，\(Terms.cash)，\(ownership)，餘額 \(wallet.balance.spokenText)"
    }

    init(_ account: BankAccount, debit: BankDebitPreview? = nil) {
        let ownership = OwnershipName.title(isShared: account.isJointFund)
        (id, name, colorHex, amount, kind) = (account.id, account.name, account.colorHex, account.balance, .bank)
        // 有卡綁定它:多兩行待扣卡費(不足時再一行警示)。
        detailNotes = [CardNote(text: ownership)] + (debit?.notes ?? [])
        spokenText = "\(account.name)，\(Terms.bankAccount)，\(ownership)，餘額 \(account.balance.spokenText)"
            + (debit.map { "，\($0.spokenText)" } ?? "")
    }

    /// 公帳視角裡的個人卡是「私卡代墊」(上游 ADR 0015)，不拆代墊與私帳;他人的卡脫敏，只有家庭代墊待繳額是真的。
    init(_ card: CreditCard, isPrivateCardAdvance: Bool = false, isMasked: Bool = false) {
        (id, name, colorHex, amount, kind) = (card.id, card.name, card.colorHex, card.totalDue, .creditCard(card))
        let notes: [CardNote]
        let spoken: String
        if isPrivateCardAdvance {
            notes = (
                [["私卡代墊", isMasked ? card.ownerName.map { "持卡人 \($0)" } : nil].compactMap { $0 }.joined(separator: "・")]
                    + (card.paymentDueDay.map { ["每月 \($0) 日繳款"] } ?? [])
            ).map { CardNote(text: $0) }
            spoken = card.spokenAdvanceSummary(isMasked: isMasked)
        } else {
            let summary = card.homeSummary()
            notes = summary.lines.map { CardNote(text: $0) }
            spoken = summary.spoken
        }
        // 第三行是預設扣款帳戶(上游 `f8b9cae`);脫敏的卡沒有。
        let payment = card.paymentAccountLine(isMasked: isMasked || card.isMasked)
        detailNotes = notes + (payment.map { [$0.note] } ?? [])
        spokenText = spoken + (payment.map { "，\($0.spoken)" } ?? "")
    }

    /// 點了卡片要帶入記帳篩選的帳戶(#190)。
    public var choice: AccountChoice { AccountChoice(id: id, name: name) }

    /// 卡片上的類型圖示(用帳戶的代表色)。
    public var symbolName: String {
        switch kind {
        case .cash: "wallet.bifold"
        case .bank: "building.columns"
        case .creditCard: "creditcard"
        }
    }

    public var isCreditCard: Bool {
        if case .creditCard = kind { true } else { false }
    }

    /// 信用卡有待繳款:金額用警示色。
    public var isDue: Bool { isCreditCard && amount > .zero }

    /// 金額的呈現(#202、#208):信用卡待繳是負數(後端的值是正數),現金與活存帳戶是存量照原樣、負的餘額紅色。
    public var presentation: AmountPresentation {
        isCreditCard ? .outflow(amount) : .stock(amount)
    }

    public var amountText: String { presentation.text }
    public var tone: AmountTone { presentation.tone }
}

/// 超支警告的一列：分類名稱和超支金額(#75)。已花、預算額度在統計頁的預算額度。
public struct OverBudget: Identifiable, Hashable, Sendable {
    public let category: TransactionCategory
    /// 超支金額：已花減預算額度(web 的 Dashboard 也是這樣算)。
    public let overspent: Money

    public init(category: TransactionCategory, overspent: Money) {
        self.category = category
        self.overspent = overspent
    }

    /// 超支用後端的 `over` 判斷，這裡只算超出多少。
    init(_ budget: Budget) {
        self.init(category: budget.category, overspent: budget.spent - budget.amount)
    }

    public var id: String { category.name }
}

extension ViewScope {
    /// 視角套用到淨可用餘額和帳戶一覽時的帳戶檢視範圍：web 的總覽兩者帶同一個 `scope`,
    /// 所以「個人」視角(我記的全部交易記錄)看的是我的個人私帳帳戶。
    var accountScope: AccountScope {
        switch self {
        case .all: .all
        case .household: .household
        case .personal: .personal
        }
    }
}

extension AccountScope {
    /// 帳戶一覽在這個範圍一個帳戶都沒有時的標題(web 的 Dashboard 依範圍顯示不同的空狀態)。
    public var emptyAccountsTitle: String {
        switch self {
        case .all: "尚未建立帳戶"
        case .household: "目前無\(OwnershipName.household)帳戶"
        case .personal: "目前無\(OwnershipName.personal)帳戶"
        }
    }

    /// 空狀態的說明，附「前往帳戶管理」。
    public var emptyAccountsHint: String {
        switch self {
        case .household: "至帳戶管理將帳戶歸屬設為\(OwnershipName.household)即可在此呈現"
        case .all, .personal: "至帳戶管理新增你的\(Terms.bankAccount)、\(Terms.cash)或信用卡"
        }
    }
}
