import Foundation
import MyMoneyDomain

/// 不連網路的週期收支，記下新增、編輯、刪除的內容。
public actor InMemoryRecurringRepository: RecurringRepository {
    /// UI 測試的骨架屏要停留夠久(#204 核對):主要的讀取先等這麼久。每次查詢各自 sleep,不用 `Gate`(它的取消會放行所有等待者)。
    private var loadDelay: Duration?

    public func setLoadDelay(_ delay: Duration?) {
        loadDelay = delay
    }

    private var stored: [RecurringItem]
    private let currentUser: UserID?
    private let gate: Gate?
    private var failure: RepositoryError?
    private var amortizationFailure: RepositoryError?

    public private(set) var createdDrafts: [RecurringDraft] = []
    public private(set) var updatedDrafts: [RecurringItemID: RecurringDraft] = [:]
    public private(set) var deletedIDs: [RecurringItemID] = []

    public struct SettleRequest: Hashable, Sendable {
        public let id: RecurringItemID
        public let settled: Bool
        public let month: CalendarMonth

        public init(id: RecurringItemID, settled: Bool, month: CalendarMonth) {
            self.id = id
            self.settled = settled
            self.month = month
        }
    }

    /// 每次標記或取消本期已繳送出的內容;`settlements` 是目前每一項的已繳狀態(沒有就是未繳)。
    public private(set) var settleRequests: [SettleRequest] = []
    private var settlements: [RecurringItemID: RecurringSettlement] = [:]
    private var settleGate: Gate?
    private var pool: RecurringReservePool?

    /// 準備金池(上游 ADR 0047、0048);沒設是 `nil`(舊的後端)。
    public func setPool(_ pool: RecurringReservePool?) {
        self.pool = pool
    }

    /// `items(scope:)` 被呼叫的次數，用來確認有沒有重抓。
    public private(set) var fetchCount = 0
    /// 每次查詢帶的視角，用來確認一律明確帶 `scope`。
    public private(set) var requestedItemScopes: [ViewScope] = []
    public private(set) var requestedAmortizationScopes: [ViewScope] = []

    /// `exportCSV` 回傳的內容(UTF-8 加 BOM,跟後端一樣)。
    public static let sampleCSV = Data("\u{FEFF}名稱,類型,金額,週期,扣款/入帳日,帳戶\n".utf8)

    private static let me = InMemoryAuthRepository.Member.sample.user

    /// 房租(每月，家庭公帳)、年繳保費(每年，個人私帳，沒有關聯帳戶)、薪水(每月收入，個人私帳)——都是範例帳號建立的。
    public static let sampleItems = [
        RecurringItem(
            id: RecurringItemID("sample-rent"), name: "房租", type: .expense, category: TransactionCategory("居家水電"),
            amount: Money(12000), cycle: .monthly, dayOfCycle: 5, accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name, isShared: true, ownerID: me.id, ownerName: me.name
        ),
        RecurringItem(
            id: RecurringItemID("sample-insurance"), name: "年繳保費", type: .expense, category: TransactionCategory("保險稅費"),
            amount: Money(24000), cycle: .annual, dayOfCycle: 15, accountID: nil, accountName: nil,
            ownerID: me.id, ownerName: me.name
        ),
        RecurringItem(
            id: RecurringItemID("sample-salary"), name: "薪水", type: .income, category: .salary,
            amount: Money(45000), cycle: .monthly, dayOfCycle: 25, accountID: SampleAccounts.savings.id,
            accountName: SampleAccounts.savings.name, ownerID: me.id, ownerName: me.name
        ),
    ]

    /// 家人(小美)建立的家庭公帳項目(`-uiTestingFamilyEntries`):一般成員點不開，家庭管理員改得了。
    public static let meiInternet = RecurringItem(
        id: RecurringItemID("sample-mei-internet"), name: "網路費", type: .expense, category: TransactionCategory("數位訂閱"),
        amount: Money(899), cycle: .monthly, dayOfCycle: 12, accountID: nil, accountName: nil,
        isShared: true, ownerID: UserID("sample-mei"), ownerName: "小美"
    )

    /// `currentUser`:登入的人，用來判斷視角(「個人私帳」只留自己建立的);不給時所有項目都算自己的。
    /// `gate`:查詢停在這裡直到放行(觀察換視角時舊回應被丟掉)。
    public init(items: [RecurringItem], currentUser: UserID? = nil, gate: Gate? = nil) {
        stored = items
        self.currentUser = currentUser
        self.gate = gate
    }

    public static func sample(includesFamilyEntries: Bool = false) -> InMemoryRecurringRepository {
        InMemoryRecurringRepository(
            items: sampleItems + (includesFamilyEntries ? [meiInternet] : []), currentUser: me.id
        )
    }

    /// 跟後端一樣依視角篩選:全部是我建立的加上家庭公帳;家庭公帳是所有家庭公帳;個人私帳是我建立的個人私帳。
    private func visible(in scope: ViewScope) -> [RecurringItem] {
        func isMine(_ item: RecurringItem) -> Bool {
            currentUser == nil || item.ownerID == nil || item.ownerID == currentUser
        }
        return stored.filter { item in
            switch scope {
            case .all: isMine(item) || item.isShared
            case .household: item.isShared
            case .personal: isMine(item) && !item.isShared
            }
        }
    }

    public func items(scope: ViewScope) async throws -> [RecurringItem] {
        if let loadDelay { try await Task.sleep(for: loadDelay) }
        fetchCount += 1
        requestedItemScopes.append(scope)
        await gate?.pass()
        if gate != nil { try Task.checkCancellation() }
        if let failure { throw failure }
        return visible(in: scope)
    }

    /// 跟後端一樣把每一項的每月平均加總(測試用的替身，給 UI 測試在新增、刪除後看到合計改變)。
    public func amortization(scope: ViewScope) async throws -> RecurringAmortization {
        requestedAmortizationScopes.append(scope)
        if let failure = failure ?? amortizationFailure { throw failure }
        let visible = visible(in: scope)
        func total(_ type: TransactionType) -> Money {
            visible.filter { $0.type == type }.reduce(.zero) { $0 + $1.monthlyAmortization }
        }
        var shown: [RecurringItemID: RecurringSettlement] = [:]
        for item in visible {
            shown[item.id] = settlements[item.id]
                ?? RecurringSettlement(isSettled: false, source: nil, settledAmount: .zero, monthlyShare: item.monthlyAmortization)
        }
        return RecurringAmortization(monthlyExpense: total(.expense), monthlyIncome: total(.income), settlements: shown, pool: pool)
    }

    /// 跟後端一樣：標記是手動已繳(本期已繳金額是整期);取消回到未繳。
    public func setSettled(_ settled: Bool, for item: RecurringItem, month: CalendarMonth) async throws {
        settleRequests.append(SettleRequest(id: item.id, settled: settled, month: month))
        if let settleGate { await settleGate.pass() }
        if let failure { throw failure }
        settlements[item.id] = settled
            ? RecurringSettlement(isSettled: true, source: .manual, settledAmount: item.monthlyAmortization, monthlyShare: item.monthlyAmortization)
            : nil
    }

    /// 直接設定某一項的已繳狀態(例如記帳自動比對、每週只繳了一部分)。
    public func setSettlement(_ settlement: RecurringSettlement?, for id: RecurringItemID) {
        settlements[id] = settlement
    }

    /// 之後的標記與取消先停在這個 gate。
    public func holdSettling(at gate: Gate?) {
        settleGate = gate
    }

    public func create(_ draft: RecurringDraft) async throws {
        if let failure { throw failure }
        createdDrafts.append(draft)
        stored.append(Self.item(
            RecurringItemID("in-memory-recurring-\(createdDrafts.count)"), from: draft,
            ownerID: currentUser, ownerName: currentUser == nil ? nil : Self.me.name
        ))
    }

    public func update(_ id: RecurringItemID, with draft: RecurringDraft) async throws {
        if let failure { throw failure }
        updatedDrafts[id] = draft
        stored = stored.map { existing in
            guard existing.id == id else { return existing }
            // 編輯不改歸屬與建立者(後端 PUT 沒帶 is_shared 時沿用原值)。
            return Self.item(id, from: draft, isShared: existing.isShared, ownerID: existing.ownerID, ownerName: existing.ownerName)
        }
    }

    public func delete(_ id: RecurringItemID) async throws {
        if let failure { throw failure }
        deletedIDs.append(id)
        stored.removeAll { $0.id == id }
    }

    public func exportCSV() async throws -> Data {
        if let failure { throw failure }
        return Self.sampleCSV
    }

    /// 後端建立或更新後的項目;帳戶名稱只認得範例的活存帳戶。
    private static func item(
        _ id: RecurringItemID, from draft: RecurringDraft, isShared: Bool = false, ownerID: UserID? = nil, ownerName: String? = nil
    ) -> RecurringItem {
        RecurringItem(
            id: id, name: draft.name, type: draft.type, category: draft.category, amount: draft.amount, cycle: draft.cycle,
            dayOfCycle: draft.dayOfCycle, monthOfCycle: draft.monthOfCycle, accountID: draft.accountID,
            accountName: draft.accountID == SampleAccounts.savings.id ? SampleAccounts.savings.name : nil,
            isShared: isShared, ownerID: ownerID, ownerName: ownerName
        )
    }

    /// 之後的請求都以這個錯誤失敗。
    public func fail(with error: RepositoryError) {
        failure = error
    }

    /// 只有每月平均(`amortization()`)以這個錯誤失敗。
    public func failAmortization(with error: RepositoryError) {
        amortizationFailure = error
    }
}
