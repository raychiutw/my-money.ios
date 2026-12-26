import Foundation
import MyMoneyDomain

/// 不連網路的收支明細：依起迄日篩選、依 limit / offset 分頁，並記下每一次查詢。
///
/// 視角的篩選是後端的規則，這裡不模擬(ADR-0001:不在 client 端重算規則)。
public actor InMemoryTransactionRepository: TransactionRepository {
    /// UI 測試的骨架屏要停留夠久(#204 核對):查詢先等這麼久(每次查詢各自 sleep,不用 `Gate`)。
    private var loadDelay: Duration?

    public func setLoadDelay(_ delay: Duration?) {
        loadDelay = delay
    }

    public struct Query: Equatable, Sendable {
        public let from: CalendarDay?
        public let to: CalendarDay?
        public let scope: ViewScope
        public let accountID: AccountID?
        public let limit: Int
        public let offset: Int
    }

    private var stored: [Transaction]
    private var failure: RepositoryError?
    private var nextQueryGate: Gate?

    public struct ExportQuery: Equatable, Sendable {
        public let from: CalendarDay
        public let to: CalendarDay

        public init(from: CalendarDay, to: CalendarDay) {
            self.from = from
            self.to = to
        }
    }

    public private(set) var queries: [Query] = []
    /// 後端篩選的分頁與統計(#317):記下每一次的查詢條件、游標與 limit,測試用來確認送出的內容。
    public private(set) var pageRequests: [(query: TransactionQuery, cursor: String?, limit: Int)] = []
    public private(set) var summaryRequests: [TransactionQuery] = []
    /// 每次後端篩選分頁的查詢條件(第一頁與下一頁都算)。
    public var pageQueries: [TransactionQuery] { pageRequests.map(\.query) }
    public private(set) var createdDrafts: [TransactionDraft] = []
    public private(set) var updatedDrafts: [TransactionID: TransactionDraft] = [:]
    public private(set) var deletedIDs: [TransactionID] = []
    public private(set) var exportQueries: [ExportQuery] = []

    /// `exportCSV` 回傳的內容(UTF-8 加 BOM,跟後端一樣)。
    public static let sampleCSV = Data("\u{FEFF}日期,類型,分類,金額,備註,帳戶\n".utf8)

    public init(transactions: [Transaction]) {
        stored = transactions
    }

    /// 下一次查詢停在 `gate`,直到測試放行;之後的查詢照常回應。用來重現「舊的查詢比新的晚回來」。
    public func holdNextQuery(at gate: Gate) {
        nextQueryGate = gate
    }

    /// 跟後端一樣(上游 ADR 0035):視角不模擬;起迄日、帳戶、分類、類型、關鍵字(不分大小寫比對備註、分類、帳戶名稱、記帳人名稱)篩選,
    /// 日期由新到舊、同一天後記的在前;游標是下一頁起點的位置。
    private func matching(_ query: TransactionQuery) -> [Transaction] {
        let needle = query.keyword?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return stored.enumerated()
            .filter { item in
                let transaction = item.element
                // 含上期延入(上游 ADR 0051):帳戶加起日都有時,併入日期早於起日、未出帳且延至下期的款項(進行中週期)。
                let isPriorDeferred = query.includePriorDeferred && query.accountID != nil && query.cycleStatementDate == nil
                    && query.from.map { transaction.date < $0 } == true && transaction.billing == .deferred
                if !isPriorDeferred {
                    guard (query.from.map { $0 <= transaction.date } ?? true), (query.to.map { transaction.date <= $0 } ?? true) else { return false }
                }
                guard query.accountID.map({ $0 == transaction.accountID }) ?? true else { return false }
                guard query.category.map({ $0 == transaction.category }) ?? true else { return false }
                guard query.type.map({ $0 == transaction.type }) ?? true else { return false }
                guard !needle.isEmpty else { return true }
                return [transaction.note, transaction.category.name, transaction.accountName ?? "", transaction.recorderName ?? ""]
                    .contains { $0.lowercased().contains(needle) }
            }
            .sorted { ($0.element.date, $0.offset) > ($1.element.date, $1.offset) }
            .map(\.element)
    }

    public func page(_ query: TransactionQuery, cursor: String?, limit: Int) async throws -> TransactionPage {
        if let loadDelay { try await Task.sleep(for: loadDelay) }
        pageRequests.append((query, cursor, limit))
        if let gate = nextQueryGate {
            nextQueryGate = nil
            await gate.pass()
        }
        if let failure { throw failure }
        let all = matching(query)
        let start = cursor.flatMap(Int.init) ?? 0
        let end = min(start + limit, all.count)
        let rows = start < end ? Array(all[start..<end]) : []
        return TransactionPage(transactions: rows, nextCursor: end < all.count ? String(end) : nil)
    }

    public func rangeSummary(_ query: TransactionQuery) async throws -> RangeSummary {
        summaryRequests.append(query)
        if let failure { throw failure }
        let all = matching(query)
        var byDay: [CalendarDay: (income: Money, expense: Money)] = [:]
        for transaction in all {
            var day = byDay[transaction.date] ?? (.zero, .zero)
            if transaction.type == .income { day.income = day.income + transaction.amount } else { day.expense = day.expense + transaction.amount }
            byDay[transaction.date] = day
        }
        return RangeSummary(
            totalIncome: byDay.values.reduce(.zero) { $0 + $1.income }, totalExpense: byDay.values.reduce(.zero) { $0 + $1.expense },
            count: all.count,
            byDay: byDay.keys.sorted(by: >).map { RangeSummary.Day(date: $0, income: byDay[$0]!.income, expense: byDay[$0]!.expense) }
        )
    }

    public func transactions(
        from: CalendarDay?, to: CalendarDay?, scope: ViewScope, accountID: AccountID?, limit: Int, offset: Int
    ) async throws -> [Transaction] {
        if let loadDelay { try await Task.sleep(for: loadDelay) }
        queries.append(Query(from: from, to: to, scope: scope, accountID: accountID, limit: limit, offset: offset))
        if let gate = nextQueryGate {
            nextQueryGate = nil
            await gate.pass()
        }
        if let failure { throw failure }
        // 跟後端一樣日期由新到舊;同一天後記的在前。
        let inPeriod = stored.enumerated()
            .filter { item in
                (from.map { $0 <= item.element.date } ?? true) && (to.map { item.element.date <= $0 } ?? true)
                    // 帳戶篩選是後端的規則(上游 ADR 0019):只回這個帳戶的收支明細。
                    && (accountID.map { $0 == item.element.accountID } ?? true)
            }
            .sorted { ($0.element.date, $0.offset) > ($1.element.date, $1.offset) }
            .map(\.element)
        return Array(inPeriod.dropFirst(offset).prefix(limit))
    }

    public func create(_ draft: TransactionDraft) async throws {
        if let failure { throw failure }
        createdDrafts.append(draft)
        stored.append(Transaction(
            id: TransactionID("in-memory-transaction-\(createdDrafts.count)"),
            accountID: draft.accountID,
            accountName: nil,
            type: draft.type,
            category: draft.category,
            amount: draft.amount,
            note: draft.note,
            date: draft.date,
            isShared: draft.isShared,
            recorderName: InMemoryAuthRepository.Member.sample.user.name,
            recorderID: InMemoryAuthRepository.Member.sample.user.id,
            billing: draft.defersToNextStatement ? .deferred : .unbilled,
            // 跟後端一樣:建立當下自動記下時間(使用者只選日期,上游 718ace9、#207)。
            recordedAt: Date()
        ))
    }

    public func update(_ id: TransactionID, with draft: TransactionDraft) async throws {
        if let failure { throw failure }
        updatedDrafts[id] = draft
        stored = stored.map { transaction in
            guard transaction.id == id else { return transaction }
            return Transaction(
                id: id,
                accountID: draft.accountID,
                accountName: transaction.accountName,
                type: draft.type,
                category: draft.category,
                amount: draft.amount,
                note: draft.note,
                date: draft.date,
                isShared: draft.isShared,
                recorderName: transaction.recorderName,
                recorderID: transaction.recorderID,
                billing: draft.defersToNextStatement ? .deferred : transaction.billing,
                // 跟後端一樣:編輯收支保留原建立時間。
                recordedAt: transaction.recordedAt
            )
        }
    }

    public func delete(_ id: TransactionID) async throws {
        if let failure { throw failure }
        deletedIDs.append(id)
        stored.removeAll { $0.id == id }
    }

    public func exportCSV(from: CalendarDay, to: CalendarDay) async throws -> Data {
        exportQueries.append(ExportQuery(from: from, to: to))
        if let failure { throw failure }
        return Self.sampleCSV
    }

    /// 每個月的收入與支出，不排除任何分類，跟後端的收支趨勢一樣(上游 a09e923;給 UI 測試用的統計替身;不模擬視角)。
    public func monthlySummaries(year: Int) -> [MonthlySummary] {
        let byMonth = Dictionary(grouping: stored.filter { $0.date.year == year }) {
            CalendarMonth($0.date)
        }
        return byMonth.keys.sorted().map { month in
            let items = byMonth[month] ?? []
            func total(_ type: TransactionType) -> Money {
                items.filter { $0.type == type }.reduce(.zero) { $0 + $1.amount }
            }
            return MonthlySummary(month: month, income: total(.income), expense: total(.expense))
        }
    }

    /// 之後的請求都以這個錯誤失敗。
    /// 之後的查詢恢復正常。
    public func clearFailure() {
        failure = nil
    }

    public func fail(with error: RepositoryError) {
        failure = error
    }
}

/// 畫面 model 測試與 UI 測試共用的收支明細。日期相對於「今天」,UI 測試在任何一天跑都落在本月。
public enum SampleTransactions {
    /// 以台灣時間的今天產生(給 `-uiTesting` 的 composition root 用)。
    public static func makeForToday(
        includeFamilyEntries: Bool = false, includeCardBilling: Bool = false, includeLongRows: Bool = false
    ) -> [Transaction] {
        make(
            today: CalendarDay.today(), includeFamilyEntries: includeFamilyEntries, includeCardBilling: includeCardBilling,
            includeLongRows: includeLongRows
        )
    }

    /// `includeFamilyEntries`:多兩筆「家庭公帳、家人(小美)記的」交易，一筆名稱短、一筆備註很長(交易列版型的 UI 測試，#128)。
    /// `includeCardBilling`:信用卡多兩筆消費，一筆「已出帳」、一筆「延至下期」(收支明細列的帳單狀態標籤，#188)。
    /// `includeLongRows`:列版面最長的內容組合(公帳三態、帳單狀態、長帳戶名稱、長記帳人、沒有備註的系統紀錄長標題),
    /// 驗證收支明細列在任何字級都不會比螢幕寬(#246)。
    public static func make(
        today: CalendarDay, includeFamilyEntries: Bool = false, includeCardBilling: Bool = false, includeLongRows: Bool = false
    ) -> [Transaction] {
        let first = today.firstOfMonth
        let tenth = min(today, CalendarDay(year: today.year, month: today.month, day: 10))
        let family: [Transaction] = includeFamilyEntries
            ? [
                familyTransaction("family-short", "晚餐-水煎包", 85, today),
                familyTransaction("family-long", "週末全家一起去大賣場採買下週要用的食材和日用品還有小孩的文具", 2380, today),
            ]
            : []
        let cardBilling: [Transaction] = includeCardBilling
            ? [
                cardTransaction("card-billed", "上期晚餐", 640, first, .billed),
                cardTransaction("card-deferred", "延遲請款的機票", 5200, today, .deferred),
            ]
            : []
        let longRows: [Transaction] = includeLongRows ? Self.longRows(today) : []
        return longRows + family + cardBilling + [
            transaction("sample-income", .income, .salary, 45000, "", first, shared: true, account: SampleAccounts.savings, balanceAfter: 55120),
            transaction("sample-repayment", .expense, .creditCardRepayment, 5000, "繳納【iOS 測試信用卡】卡費", tenth,
                        shared: true, account: SampleAccounts.savings, balanceAfter: 50120),
            // 存款目前的餘額就是最新一筆完成後的餘額;往前每一筆加回後面那筆的淨變動(後端反推的規則)。
            transaction("sample-lunch", .expense, .dining, 120, "午餐", today, shared: true, account: SampleAccounts.savings, balanceAfter: 50000),
            transaction("sample-headphones", .expense, TransactionCategory("購物"), 880, "耳機", today, shared: false,
                        accountName: SampleAccounts.card.name, accountID: SampleAccounts.card.id),
        ]
    }

    private static func longRows(_ day: CalendarDay) -> [Transaction] {
        func row(
            _ id: String, _ note: String, _ category: TransactionCategory, _ amount: Int, account: String,
            payment: HouseholdPayment, recorder: String?, billing: BillingStatus = .unbilled, hour: Int, balanceAfter: Int? = nil
        ) -> Transaction {
            Transaction(
                id: TransactionID(id), accountID: SampleAccounts.savings.id, accountName: account, type: .expense, category: category,
                amount: Money(Decimal(amount)), note: note, date: day, isShared: true, recorderName: recorder, recorderID: nil,
                billing: billing, recordedAt: clock(day, hour, 5), householdPayment: payment,
                balanceAfter: balanceAfter.map { Money(Decimal($0)) }
            )
        }
        return [
            row("long-pending", "早餐-美而美", .dining, 270, account: "洋蔥現金", payment: .advancePending, recorder: "洋蔥", hour: 18),
            row(
                "long-card", "午餐-八方雲集", .dining, 1320, account: "玉山信用卡 (玉山 U Bear 數位生活聯名卡)",
                payment: .advancePending, recorder: "洋蔥爸爸的備用帳號", billing: .deferred, hour: 17
            ),
            // 最長的餘額:七位數的負數(透支),驗證餘額行在任何字級都不會被截斷(#386)。
            row("long-reimbursed", "晚餐", .dining, 211, account: "玉山 U Bear", payment: .advanceReimbursed, recorder: "Ray", hour: 16,
                balanceAfter: -1_234_567),
            row(
                "long-system", "家庭共同基金撥款報銷 洋蔥代墊公帳 (撥款至 洋蔥街口帳戶)", .advanceReimbursement, 5440,
                account: "洋蔥玉山-共同基金", payment: .jointFund, recorder: nil, hour: 15
            ),
        ]
    }

    /// 信用卡的個人私帳消費，帶帳單狀態。
    private static func cardTransaction(
        _ id: String, _ note: String, _ amount: Int, _ date: CalendarDay, _ billing: BillingStatus
    ) -> Transaction {
        Transaction(
            id: TransactionID(id), accountID: SampleAccounts.card.id, accountName: SampleAccounts.card.name, type: .expense,
            category: TransactionCategory("購物"), amount: Money(Decimal(amount)), note: note, date: date, isShared: false,
            recorderName: InMemoryAuthRepository.Member.sample.user.name, recorderID: InMemoryAuthRepository.Member.sample.user.id,
            billing: billing, recordedAt: clock(date, 13, 5)
        )
    }

    /// 家庭公帳、小美記的支出。
    private static func familyTransaction(_ id: String, _ note: String, _ amount: Int, _ date: CalendarDay) -> Transaction {
        Transaction(
            id: TransactionID(id), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name, type: .expense,
            category: .dining, amount: Money(Decimal(amount)), note: note, date: date, isShared: true, recorderName: "小美",
            recorderID: UserID("sample-mei"), recordedAt: clock(date, 9, 41)
        )
    }

    /// 台灣時間某天的幾點幾分(範例收支的記錄時間)。
    static func clock(_ day: CalendarDay, _ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = CalendarDay.timeZone
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute)) ?? Date()
    }

    private static func transaction(
        _ id: String,
        _ type: TransactionType,
        _ category: TransactionCategory,
        _ amount: Int,
        _ note: String,
        _ date: CalendarDay,
        shared: Bool,
        account: BankAccount,
        balanceAfter: Int? = nil
    ) -> Transaction {
        transaction(id, type, category, amount, note, date, shared: shared, accountName: account.name, accountID: account.id, balanceAfter: balanceAfter)
    }

    private static func transaction(
        _ id: String,
        _ type: TransactionType,
        _ category: TransactionCategory,
        _ amount: Int,
        _ note: String,
        _ date: CalendarDay,
        shared: Bool,
        accountName: String,
        accountID: AccountID,
        balanceAfter: Int? = nil
    ) -> Transaction {
        Transaction(
            id: TransactionID(id),
            accountID: accountID,
            accountName: accountName,
            type: type,
            category: category,
            amount: Money(Decimal(amount)),
            note: note,
            date: date,
            isShared: shared,
            recorderName: InMemoryAuthRepository.Member.sample.user.name,
            recorderID: InMemoryAuthRepository.Member.sample.user.id,
            recordedAt: clock(date, 12, 30),
            balanceAfter: balanceAfter.map { Money(Decimal($0)) }
        )
    }
}
