import Foundation
import MyMoneyDomain
import Observation

/// 信用卡「本期明細」的 model(#422,上游 ADR 0051、「信用卡結帳週期明細彈窗」):以結帳日切分的週期檢視。
///
/// 預設進行中的週期,往前不限、往後最多到進行中,非本期可回到本期。進行中的週期頂端有「上期延入」一區
/// (日期早於週期起日的款項,由後端決定納入哪些);本期內已延至下期的項目留在清單並標示。
/// 清單來自後端 `GET /transactions`(`include_prior_deferred`、歷史週期帶 `cycle_statement_date`);
/// 摘要的來源與限制見 `CycleStatementSummary`。沒設結帳日退回自然月;脫敏的他人私卡只列後端給的公帳代墊、不顯示總額。
@MainActor
@Observable
public final class CreditCardCycleModel {

    public private(set) var card: CreditCard
    public private(set) var cycle: StatementCycle
    public private(set) var phase: LoadPhase = .loading

    /// 上期延入款(日期早於週期起日),由新到舊。
    public private(set) var priorDeferred: [Transaction] = []
    /// 本期區間內的收支依日期分組(由新到舊)。
    public private(set) var days: [TransactionDay] = []
    /// 摘要;脫敏的他人私卡不顯示總額,所以是 `nil`。
    public private(set) var summary: CycleStatementSummary?

    @ObservationIgnored private let isMasked: Bool
    @ObservationIgnored private let repository: any TransactionRepository
    @ObservationIgnored private let currentUser: UserID?
    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private let onOpenLedger: @MainActor (LedgerFilterRequest) -> Void
    /// 單頁筆數;週期明細要全部載入才能加總,一頁一頁抓到沒有下一頁為止。
    @ObservationIgnored private let pageSize: Int
    /// 頁數上限(防止後端游標不前進的無限迴圈);抓滿還有下一頁就失敗,不拿截斷的明細加總。
    @ObservationIgnored private let maxPages: Int
    @ObservationIgnored private var token = 0

    public init(
        card: CreditCard,
        isMasked: Bool,
        repository: any TransactionRepository,
        currentUser: UserID?,
        context: SessionContext,
        pageSize: Int = 100,
        maxPages: Int = 50,
        onOpenLedger: @escaping @MainActor (LedgerFilterRequest) -> Void
    ) {
        self.card = card
        self.isMasked = isMasked
        self.repository = repository
        self.currentUser = currentUser ?? context.userID
        self.context = context
        self.onOpenLedger = onOpenLedger
        self.pageSize = pageSize
        self.maxPages = maxPages
        self.cycle = StatementCycle.current(on: context.today(), statementDay: card.statementDay)
    }

    private var currentCycle: StatementCycle {
        StatementCycle.current(on: context.today(), statementDay: card.statementDay)
    }

    /// 目前看的是進行中的週期。
    public var isCurrent: Bool { cycle == currentCycle }

    /// 不開放切到未來的週期。
    public var canGoToNext: Bool { !isCurrent }

    /// 例如「2026年12月16日 ～ 2027年1月15日」。
    public var rangeTitle: String { "\(Self.text(cycle.start)) ～ \(Self.text(cycle.end))" }

    /// 進行中的週期加「本期」。
    public var periodBadge: String? { isCurrent ? "本期" : nil }

    /// VoiceOver 念週期範圍(含是否本期)。
    public var spokenRange: String {
        let base = "結帳週期，\(Self.text(cycle.start)) 至 \(Self.text(cycle.end))"
        return isCurrent ? "\(base)，本期" : base
    }

    /// 沒設結帳日:提示以自然月顯示(畫面再附設定入口)。
    public var naturalMonthNotice: String? {
        cycle.isNaturalMonth ? "未設定結帳日，以自然月顯示" : nil
    }

    /// 脫敏的他人私卡:標題加註,只列公帳代墊。
    public var maskedNotice: String? { isMasked ? "僅顯示公帳代墊" : nil }

    /// 有編輯權限才給設定入口由畫面決定;這裡只說「沒設結帳日」。
    public var needsStatementDay: Bool { card.statementDay == nil }

    /// 本期收支的筆數(不含上期延入)。
    public var currentCount: Int { days.reduce(0) { $0 + $1.transactions.count } }

    /// 本期區間內已延至下期的項目:留在清單,標示並不計入淨消費。
    public func isDeferredInCycle(_ transaction: Transaction) -> Bool {
        CycleStatementSummary.isDeferredWithinCycle(transaction, cycleStart: cycle.start)
    }

    public func content(of transaction: Transaction) -> TransactionRowContent {
        TransactionRowContent(transaction, viewer: currentUser)
    }

    /// 上期延入款的原始消費日,例如「12/10」。
    public func originalDateText(of transaction: Transaction) -> String {
        "\(transaction.date.month)/\(transaction.date.day)"
    }

    public func goToPrevious() async {
        cycle = cycle.previous
        await load()
    }

    public func goToNext() async {
        guard canGoToNext else { return }
        cycle = cycle.next
        await load()
    }

    public func goToCurrent() async {
        guard !isCurrent else { return }
        cycle = currentCycle
        await load()
    }

    /// 卡的結帳日在別處改了:回到新的進行中週期重載。
    public func update(card: CreditCard) async {
        guard card.statementDay != self.card.statementDay else { self.card = card; return }
        self.card = card
        cycle = currentCycle
        await load()
    }

    /// 自然月沒有上期延入的概念,其餘週期都併入。本期明細的查詢與「前往記帳」共用這兩個判斷,清單才會一致。
    private var includesPriorDeferred: Bool { !cycle.isNaturalMonth }

    /// 歷史週期另帶結帳日(週期迄日);進行中的週期與自然月不帶。
    private var statementDate: CalendarDay? { includesPriorDeferred && !isCurrent ? cycle.end : nil }

    /// 這個週期送給後端的條件。
    private var query: TransactionQuery {
        TransactionQuery(
            scope: .all, from: cycle.start, to: cycle.end, accountID: card.id,
            includePriorDeferred: includesPriorDeferred, cycleStatementDate: statementDate
        )
    }

    /// 載入這個週期的全部明細(一頁一頁抓完)並分區、加總。
    public func load() async {
        token += 1
        let mine = token
        let query = query
        let start = cycle.start
        phase = .loading
        do {
            var rows: [Transaction] = []
            var cursor: String?
            var finished = false
            for _ in 0..<maxPages {
                let page = try await repository.page(query, cursor: cursor, limit: pageSize)
                rows += page.transactions
                guard let next = page.nextCursor else {
                    finished = true
                    break
                }
                cursor = next
            }
            // 摘要是客戶端加總,少抓一頁數字就錯:抓滿上限還有下一頁就當作失敗。
            guard finished else { throw RepositoryError.rejected("這個週期的明細太多，無法完整載入") }
            guard mine == token, !Task.isCancelled else { return }
            apply(rows, cycleStart: start)
            phase = .loaded
        } catch {
            guard mine == token, !Task.isCancelled else { return }
            phase = .failure(error)
        }
    }

    private func apply(_ rows: [Transaction], cycleStart: CalendarDay) {
        priorDeferred = rows.filter { $0.date < cycleStart }.sorted { $0.date > $1.date }
        let inCycle = rows.filter { $0.date >= cycleStart }
        summary = isMasked ? nil : CycleStatementSummary(transactions: rows, cycleStart: cycleStart)
        var order: [CalendarDay] = []
        var byDay: [CalendarDay: [Transaction]] = [:]
        for transaction in inCycle {
            if byDay[transaction.date] == nil { order.append(transaction.date) }
            byDay[transaction.date, default: []].append(transaction)
        }
        let today = context.today()
        days = order.sorted(by: >).map { date in
            TransactionDay(
                date: date, title: date.headerText(today: today, locale: context.locale),
                transactions: byDay[date] ?? [], income: .zero, expense: .zero
            )
        }
    }

    /// 「前往記帳」:帶這張卡、週期起訖日與含上期延入(歷史週期另帶結帳日);自然月不含上期延入。
    public func openLedger() {
        onOpenLedger(LedgerFilterRequest(
            account: AccountChoice(id: card.id, name: card.name), from: cycle.start, to: cycle.end,
            includePriorDeferred: includesPriorDeferred, cycleStatementDate: statementDate
        ))
    }

    private static func text(_ day: CalendarDay) -> String { "\(day.year)年\(day.month)月\(day.day)日" }
}
