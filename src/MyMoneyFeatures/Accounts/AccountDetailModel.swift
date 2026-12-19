import Foundation
import MyMoneyDomain
import Observation

/// 現金與活存帳戶詳細頁的 model:跟信用卡詳細頁同一個作法(從帳戶頁 push、由路由建立、資料版本改變就重新取得)。
/// 資訊只用現有欄位:餘額、歸屬、活存帳戶的待扣卡費預覽;動作都在 ⋯ 選單(轉帳、編輯、刪除)。
@MainActor
@Observable
public final class AccountDetailModel: Alerting {
    /// 目前的帳戶(現金或活存)。
    public private(set) var account: Account
    /// 活存帳戶的待扣卡費預覽;沒有卡綁定它、或是現金時是 `nil`。
    public private(set) var debitPreview: BankDebitPreview?
    public private(set) var bankAccounts: [BankAccount]

    /// 刪除失敗時顯示的訊息(alert)。
    public var alertMessage: String?
    /// 轉帳成功時顯示的訊息(後端回傳的原文)。
    public var noticeMessage: String?
    /// 重新取得時，這個帳戶已經不在這個帳戶檢視範圍(被刪除，或歸屬改了):畫面回到上一頁。
    public private(set) var isGone = false

    // MARK: 帳戶月度明細(上游 `b973da2`、#402)

    /// 月度明細單頁上限(與上游一致)。
    static let statementPageSize = 100

    /// 目前檢視的月份(預設台灣時間本月)。
    public private(set) var selectedMonth: CalendarMonth

    /// 帳戶月度明細載入狀態。
    public private(set) var statementPhase: LoadPhase = .loading

    /// 已載入的當月明細列(由新到舊)。
    private var statementTransactions: [Transaction] = []
    /// 當月區間小計(後端全量加總)。
    private var statementSummary: RangeSummary = .empty
    /// 下一頁游標;沒有下一頁時為 `nil`。
    private var statementNextCursor: String?
    /// 正在載入更多明細。
    public private(set) var isLoadingMoreStatement = false
    /// 載入更多明細失敗時的錯誤訊息(保留已載入的明細，可重試)。
    public private(set) var statementLoadMoreError: String?
    @ObservationIgnored private var statementLoadedQuery: TransactionQuery?

    @ObservationIgnored private let scope: AccountScope
    @ObservationIgnored private let repository: any AccountRepository
    @ObservationIgnored private let transactionsRepository: (any TransactionRepository)?
    @ObservationIgnored private let currentUser: UserID?
    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private let permissions: PermissionsModel?
    @ObservationIgnored private let onOpenTransactions: (@MainActor () -> Void)?
    @ObservationIgnored private var freshness = LoadFreshness<Unscoped>()
    @ObservationIgnored private var hasLoadedStatement = false
    @ObservationIgnored private var statementToken = 0

    public var dataVersion: DataVersion { context.dataVersion }
    private var today: () -> CalendarDay { context.today }
    private var locale: Locale { context.locale }
    public var reloadKey: ReloadKey<Unscoped> { ReloadKey(version: dataVersion.value) }

    init(
        account: Account,
        debitPreview: BankDebitPreview?,
        bankAccounts: [BankAccount],
        loadedVersion: Int?,
        scope: AccountScope,
        repository: any AccountRepository,
        transactions: (any TransactionRepository)? = nil,
        currentUser: UserID? = nil,
        permissions: PermissionsModel?,
        context: SessionContext,
        onOpenTransactions: (@MainActor () -> Void)? = nil
    ) {
        self.account = account
        self.debitPreview = debitPreview
        self.bankAccounts = bankAccounts
        self.scope = scope
        self.repository = repository
        self.transactionsRepository = transactions
        self.currentUser = currentUser ?? context.userID
        self.permissions = permissions
        self.context = context
        self.onOpenTransactions = onOpenTransactions
        self.selectedMonth = CalendarMonth(context.today())
        if let loadedVersion { freshness.markLoaded(ReloadKey(version: loadedVersion)) }
    }

    public var canModify: Bool { permissions?.current.canModify(account) ?? true }

    /// 資訊列:餘額(現金叫「現金餘額」)與歸屬。
    public var rows: [CardDetailRow] {
        let balance = account.fundsBalance ?? .zero
        let title: String = if case .cash = account { "\(Terms.cash)餘額" } else { "餘額" }
        return [
            CardDetailRow(title, balance.formatted()),
            CardDetailRow("歸屬", OwnershipName.title(isShared: account.isJointFund)),
        ]
    }

    /// ⋯ 選單的項目，跟帳戶頁的列一樣;預留子帳戶的新增與轉入只在帳戶頁(那裡才看得到主帳戶與子帳戶的分組)。
    public var menuItems: [AccountMenuItem] {
        AccountMenuItem.items(for: account, canModify: canModify, canOperate: false, paymentPresets: [], showsRollover: false)
            .filter { $0 != .addReserve && $0 != .transferToReserve }
    }

    /// 轉帳的 sheet:這個帳戶是轉入，轉出留給使用者選(上游 ADR 0011)。
    public func makeTransfer() -> TransferModel {
        TransferModel(
            repository: repository, dataVersion: dataVersion, today: today, preferredTo: account.id,
            fromMemory: context.accountMemory(.transferFrom), toMemory: context.accountMemory(.transferTo)
        )
    }

    public func makeEditor() -> AccountEditorModel {
        AccountEditorModel(editing: account, bankAccounts: bankAccounts, repository: repository, dataVersion: dataVersion)
    }

    public var deleteConfirmation: String {
        "確定要刪除帳戶「\(account.name)」嗎？這個帳戶的\(Terms.transactions)也會一併刪除！"
    }

    /// 刪除;成功後遞增資料版本(帳戶頁與其他畫面重抓，這一頁取得時發現帳戶不見而回到上一頁)。
    public func delete() async {
        guard canModify else { return }
        _ = await commit(dataVersion) { try await repository.delete(account.id) }
    }

    /// 今天所在的月份(台灣時間)，也是月度明細能切到的最晚月份。
    public var currentMonth: CalendarMonth { CalendarMonth(today()) }

    /// 月份標題，例如「2026年10月」。
    public var monthTitle: String { selectedMonth.text(locale: locale) }

    /// 不開放切到未來月份。
    public var canGoToNextMonth: Bool { selectedMonth < currentMonth }

    public func goToPreviousMonth() async {
        await selectMonth(selectedMonth.previous)
    }

    public func goToNextMonth() async {
        guard canGoToNextMonth else { return }
        await selectMonth(selectedMonth.next)
    }

    /// 切換至指定月份；超過本月或已經是該月則忽略。
    public func selectMonth(_ month: CalendarMonth) async {
        guard month <= currentMonth, month != selectedMonth else { return }
        selectedMonth = month
        await loadStatement()
    }

    public var statementTotalIncome: Money { statementSummary.totalIncome }
    public var statementTotalExpense: Money { statementSummary.totalExpense }
    public var statementNet: Money { statementTotalIncome - statementTotalExpense }
    public var statementCount: Int { statementSummary.count }

    /// 當月明細依日期分組(由新到舊)，附後端每日小計。
    public var statementDays: [TransactionDay] {
        var order: [CalendarDay] = []
        var byDay: [CalendarDay: [Transaction]] = [:]
        let totals = Dictionary(statementSummary.byDay.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        for transaction in statementTransactions {
            if byDay[transaction.date] == nil { order.append(transaction.date) }
            byDay[transaction.date, default: []].append(transaction)
        }
        let today = today()
        return order.sorted(by: >).map { date in
            let items = byDay[date] ?? []
            let total = totals[date]
            return TransactionDay(
                date: date, title: date.headerText(today: today, locale: locale), transactions: items,
                income: total?.income ?? .zero, expense: total?.expense ?? .zero
            )
        }
    }

    /// 純檢視模式的一列收支明細內容(含完成後餘額)。
    public func content(of transaction: Transaction) -> TransactionRowContent {
        TransactionRowContent(transaction, viewer: currentUser)
    }

    /// 是否提供「前往收支明細」入口。
    public var canOpenTransactions: Bool { onOpenTransactions != nil }

    /// 觸發前往收支明細頁的導覽回呼。
    public func openTransactions() {
        onOpenTransactions?()
    }

    private var statementQuery: TransactionQuery {
        let from = CalendarDay(year: selectedMonth.year, month: selectedMonth.month, day: 1)
        let to = CalendarDay(year: selectedMonth.year, month: selectedMonth.month, day: selectedMonth.dayCount)
        return TransactionQuery(scope: .all, from: from, to: to, accountID: account.id)
    }

    /// 是否還有下一頁明細可以載入。
    public var canLoadMoreStatement: Bool { statementNextCursor != nil }

    /// 並行載入目前月份的帳戶收支明細(limit 100)與當月區間小計。
    public func loadStatement() async {
        guard let transactionsRepository else {
            statementPhase = .loaded
            hasLoadedStatement = true
            return
        }
        let query = statementQuery
        statementToken += 1
        let token = statementToken
        statementPhase = .loading
        isLoadingMoreStatement = false
        statementLoadMoreError = nil
        do {
            async let firstPage = transactionsRepository.page(query, cursor: nil, limit: Self.statementPageSize)
            async let rangeTotals = transactionsRepository.rangeSummary(query)
            let (page, range) = try await (firstPage, rangeTotals)
            guard token == statementToken, !Task.isCancelled else { return }
            statementTransactions = page.transactions
            statementSummary = range
            statementNextCursor = page.nextCursor
            statementLoadedQuery = query
            hasLoadedStatement = true
            statementPhase = .loaded
        } catch {
            guard token == statementToken, !Task.isCancelled else { return }
            statementPhase = .failure(error)
        }
    }

    /// 分頁載入下一頁帳戶月度明細，接在已載入的後面。失敗時保留已載入的明細，可重試。
    public func loadMoreStatement() async {
        guard let transactionsRepository, let cursor = statementNextCursor, let query = statementLoadedQuery,
              !isLoadingMoreStatement else { return }
        let token = statementToken
        isLoadingMoreStatement = true
        statementLoadMoreError = nil
        defer { isLoadingMoreStatement = false }
        do {
            let page = try await transactionsRepository.page(query, cursor: cursor, limit: Self.statementPageSize)
            guard token == statementToken, !Task.isCancelled else { return }
            let known = Set(statementTransactions.map(\.id))
            statementTransactions += page.transactions.filter { !known.contains($0.id) }
            statementNextCursor = page.nextCursor
        } catch {
            guard token == statementToken, !Task.isCancelled else { return }
            statementLoadMoreError = error.localizedDescription
        }
    }

    /// 資料版本在上一次取得之後改變過，才重新取得帳戶；首次進入或版本更新時同時載入當月明細。
    public func refreshIfStale() async {
        let isStale = freshness.isStale(reloadKey)
        if isStale {
            await loadAccount()
        }
        guard !isGone else { return }
        if isStale || !hasLoadedStatement {
            await loadStatement()
        }
    }

    public func load() async {
        await loadAccount()
        guard !isGone else { return }
        await loadStatement()
    }

    private func loadAccount() async {
        let key = reloadKey
        do {
            let accounts = try await repository.accounts(scope: scope)
            guard !Task.isCancelled else { return }
            guard let fresh = accounts.first(where: { $0.id == account.id }) else {
                isGone = true
                return
            }
            account = fresh
            bankAccounts = accounts.compactMap { if case .bank(let bank) = $0 { bank } else { nil } }
            if case .bank(let bank) = fresh {
                let cards = accounts.compactMap { if case .creditCard(let card) = $0 { card } else { nil } }
                debitPreview = BankDebitPreview.make(for: bank, cards: cards.filter { !(permissions?.current.isMasked($0) ?? $0.isMasked) })
            }
            freshness.markLoaded(key)
        } catch {
            guard !Task.isCancelled else { return }
            alertMessage = error.localizedDescription
        }
    }
}
