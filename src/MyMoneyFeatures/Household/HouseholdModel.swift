import Foundation
import MyMoneyDomain
import Observation

/// 家庭 tab(parity.md「家庭」)。
@MainActor
@Observable
public final class HouseholdModel {
    public typealias Phase = LoadPhase

    public private(set) var phase: Phase = .loading
    public private(set) var household: Household?
    /// 最近一次產生的邀請碼(sheet 顯示)。
    public var invitation: HouseholdInvitation?

    public var createName = ""
    public var joinCode = ""
    /// 操作失敗時顯示的訊息(alert)。
    public var alertMessage: String?
    /// 操作成功時顯示的訊息(例如撥款報銷的結果)。
    public var noticeMessage: String?
    public private(set) var isWorking = false
    /// 撥款沖帳紀錄正在刪除:這段期間再按不會多送一次(第二次會得到 404)。
    @ObservationIgnored private var isDeletingReimbursement = false
    /// 邀請碼還在產生中;這段期間再按「邀請」不會多產生一組。
    public private(set) var isInviting = false

    /// 每位成員的家庭公帳代墊統計(web 的「家庭公帳代墊與報銷中心」)。
    public private(set) var advances: [HouseholdAdvance] = []
    /// 各成員本月的公帳代墊(`GET /statistics/household-shares`，#121):長條圖與分攤建議的資料。
    /// 取不到(沒有統計資料來源或取得失敗)時是空的，家庭頁其餘區塊照常顯示。
    public private(set) var shares: [HouseholdShare] = []

    @ObservationIgnored private let repository: any HouseholdRepository
    @ObservationIgnored private let accounts: any AccountRepository
    @ObservationIgnored private let statistics: (any StatisticsRepository)?
    @ObservationIgnored private let currentUser: UserID?
    /// 載入家庭之後同步角色，帳戶頁、交易頁的編輯權限跟著改(上游 ADR 0013、#133)。
    @ObservationIgnored private let permissions: PermissionsModel?
    @ObservationIgnored private let context: SessionContext
    private var dataVersion: DataVersion { context.dataVersion }
    private var today: () -> CalendarDay { context.today }
    private var locale: Locale { context.locale }
    private var defaults: UserDefaults { context.defaults }

    /// 骨架屏的形狀(#204):上次載入時有沒有家庭、幾位成員;沒有記錄時畫成還沒加入(沒有家庭的人比較多)。
    public enum SkeletonShape: Equatable, Sendable {
        case notJoined
        /// `hasMyAdvance`:上次有我自己的代墊統計(三格數字磚);沒有時整個區塊不畫。
        case joined(members: Int, hasMyAdvance: Bool)
    }

    public var skeletonShape: SkeletonShape {
        let memory = SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.household")
        guard memory.flag(for: "joined") == true else { return .notJoined }
        return .joined(members: memory.count(for: "members", default: 2), hasMyAdvance: memory.flag(for: "myAdvance") ?? true)
    }

    /// 骨架屏的形狀記憶(#204、#208):我的代墊三格磚(`tiles`)的排法、有沒有家庭、成員數。
    public var skeletonMemory: SkeletonShapeMemory { SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.household") }

    /// `locale` 決定日期的格式，預設跟著系統。
    public init(
        repository: any HouseholdRepository,
        accounts: any AccountRepository,
        statistics: (any StatisticsRepository)? = nil,
        currentUser: UserID? = nil,
        permissions: PermissionsModel? = nil,
        context: SessionContext
    ) {
        self.repository = repository
        self.accounts = accounts
        self.statistics = statistics
        self.currentUser = currentUser
        self.permissions = permissions
        self.context = context
    }

    /// 個別參數的寫法(測試與預覽用),轉成 `SessionContext`。
    public convenience init(
        repository: any HouseholdRepository,
        accounts: any AccountRepository,
        statistics: (any StatisticsRepository)? = nil,
        currentUser: UserID? = nil,
        permissions: PermissionsModel? = nil,
        dataVersion: DataVersion,
        defaults: UserDefaults = .standard,
        locale: Locale = .autoupdatingCurrent,
        today: @escaping () -> CalendarDay = { CalendarDay.today() }
    ) {
        self.init(
            repository: repository, accounts: accounts, statistics: statistics, currentUser: currentUser, permissions: permissions,
            context: SessionContext(dataVersion: dataVersion, defaults: defaults, locale: locale, today: today)
        )
    }

    /// 代墊與報銷明細的日期，例如「9月27日」,不是今年的加上年份。
    public func dateText(_ day: CalendarDay) -> String {
        day.text(today: today(), locale: locale)
    }

    /// 代墊與報銷明細的「日期 時間」(上游 718ace9、#207),例如「9月27日 03:57」(台灣時間);沒有時間只有日期。
    public func dateTimeText(_ day: CalendarDay, _ time: Date?) -> String {
        [dateText(day), time.map(RecordedTime.clockText(of:))].compactMap { $0 }.joined(separator: " ")
    }

    /// 邀請碼的有效期限(台灣時間),例如「10月5日 下午3:00」,不是今年的加上年份。
    public func expiryText(of invitation: HouseholdInvitation) -> String {
        invitation.expiresAt.dateTimeText(today: today(), locale: locale)
    }

    /// 這位成員的代墊統計(成員詳細頁用，#246);後端沒有這位成員的紀錄時是 `nil`。
    public func advance(of memberID: UserID) -> HouseholdAdvance? {
        advances.first { $0.memberID == memberID }
    }

    /// 只要有待報銷明細即可進入雙向報銷沖帳(上游 `0a696ff`:正淨額報銷沖帳、負淨額繳回共同基金、零淨額結清沖帳);
    /// 上游 ADR 0013(#48):家庭管理員可以操作任何成員，一般成員只能操作自己，不知道登入的是誰時一般成員一律沒有入口。
    public func canReimburse(_ advance: HouseholdAdvance) -> Bool {
        !advance.advanceItems.isEmpty && (household?.myRole == .admin || advance.memberID == currentUser)
    }

    /// 成員選單的雙向沖帳入口文案(上游 `0a696ff`):依待報銷淨額正負動態顯示「報銷沖帳」「繳回共同基金」「結清沖帳」。
    public func reimburseActionTitle(for advance: HouseholdAdvance) -> String {
        if advance.pendingReimbursement > .zero {
            Terms.reimburse
        } else if advance.pendingReimbursement < .zero {
            "繳回共同基金"
        } else {
            "結清沖帳"
        }
    }

    /// 待報銷是負的:公帳退款比待報銷的支出多，叫「公帳待抵扣」(上游 ADR 0029);這時不能撥款報銷。
    public func pendingStatusText(of advance: HouseholdAdvance) -> String? {
        advance.isOffsetPending ? "公帳待抵扣" : nil
    }

    /// 家庭頁成員列的狀態(也是 VoiceOver 念的):待報銷是負的叫「公帳待抵扣」,不能說成已結清。
    public func statusTitle(of advance: HouseholdAdvance) -> String { advance.statusTitle }

    /// 信用卡扣款的代墊明細標示出帳狀態(上游 ADR 0029):未出帳、已出帳、延至下期;現金與活存帳戶墊付的沒有。
    public func billingText(of item: AdvanceItem) -> String? { item.billingText }

    /// 已結清的明細怎麼結清的:共同基金撥款結清寫撥款日期與金額，繳回共同基金寫繳回日期與金額，已額外處理另寫;對不到沖帳紀錄時只寫「已報銷」。
    public func settlementText(of settled: SettledAdvanceItem, in advance: HouseholdAdvance) -> String {
        switch settled.settlement {
        case .handledSeparately:
            Terms.handledSeparately
        case .reimbursed:
            advance.reimbursementItem(settling: settled).map { item in
                let verb = item.direction == .return ? "繳回" : "撥款"
                return "\(dateText(item.date))\(verb) \(item.amount.formatted()) 結清"
            } ?? "已報銷"
        }
    }

    /// 解除報銷:該筆的記錄者(成員自己)或家庭管理員;後端對其他人回 403,所以不顯示入口(上游 ADR 0027)。
    public func canUnlink(_ settled: SettledAdvanceItem, in advance: HouseholdAdvance) -> Bool {
        household?.myRole == .admin || advance.memberID == currentUser
    }

    /// 標記已額外處理:要有待報銷明細;家庭管理員可以替任何成員做，一般成員只有自己的(上游 `fe90634`)。
    public func canMarkSettled(_ advance: HouseholdAdvance) -> Bool {
        !advance.advanceItems.isEmpty && (household?.myRole == .admin || advance.memberID == currentUser)
    }

    /// 撥款沖帳紀錄的編輯與刪除(上游 ADR 0031):家庭管理員或被報銷成員本人;後端對其他人回 403,所以不顯示入口。
    public func canModifyReimbursement(in advance: HouseholdAdvance) -> Bool {
        household?.myRole == .admin || advance.memberID == currentUser
    }

    /// 編輯一筆撥款沖帳紀錄的表單;沒有權限或舊回應沒有收款帳戶識別碼(送不出去)時是 `nil`。
    /// 儲存成功後資料版本遞增並重新載入。
    public func makeReimbursementEditor(for item: ReimbursementItem, in advance: HouseholdAdvance) -> ReimbursementEditModel? {
        guard canModifyReimbursement(in: advance), let accountID = item.accountID else { return nil }
        return ReimbursementEditModel(item: item, memberName: advance.memberName) { [weak self, repository] amount, date, note in
            try await repository.updateReimbursement(
                item.id, accountID: accountID, amount: amount, date: date, note: note, direction: item.direction
            )
            self?.dataVersion.bump()
            await self?.load()
        }
    }

    /// 刪除撥款沖帳紀錄(成對刪除、回滾餘額、被結清的代墊退回待報銷);失敗顯示後端的訊息。
    public func deleteReimbursement(_ item: ReimbursementItem, in advance: HouseholdAdvance) async {
        guard canModifyReimbursement(in: advance), !isDeletingReimbursement else { return }
        isDeletingReimbursement = true
        defer { isDeletingReimbursement = false }
        do {
            try await repository.deleteReimbursement(item.id)
        } catch {
            alertMessage = error.localizedDescription
            return
        }
        dataVersion.bump()
        await load()
    }

    /// 把已結清的代墊明細退回待報銷;成功顯示後端的訊息，資料版本遞增並重新載入。
    public func unlink(_ settled: SettledAdvanceItem) async {
        await commitAdvanceChange { [repository] in try await repository.unlinkAdvance(settled.id) }
    }

    /// 把勾選的公帳代墊直接移出待報銷(不動共同基金、不產生撥款流水)。
    public func markSettled(_ ids: [TransactionID], for advance: HouseholdAdvance) async {
        await commitAdvanceChange { [repository] in try await repository.markAdvancesSettled(for: advance.memberID, ids: ids) }
    }

    private func commitAdvanceChange(_ work: @escaping @Sendable () async throws -> String) async {
        do {
            noticeMessage = try await work()
        } catch {
            alertMessage = error.localizedDescription
            return
        }
        dataVersion.bump()
        await load()
    }

    /// 只有家庭管理員可以產生邀請碼(上游 ADR 0013,#47);一般成員呼叫會得到 403。
    public var canInvite: Bool { household?.myRole == .admin }

    public func makeReimbursement(for advance: HouseholdAdvance) -> ReimbursementModel {
        ReimbursementModel(
            advance: advance, households: repository, accounts: accounts, currentUser: currentUser, dataVersion: dataVersion,
            locale: locale, fundMemory: context.accountMemory(.reimbursementFund),
            receivingMemory: context.accountMemory(.reimbursementReceiving), today: today
        )
    }

    /// 名稱必填;還沒填好時停用按鈕(parity 刻意偏離第 23 項)。
    public var canCreate: Bool { !trimmedName.isEmpty && !isWorking }
    public var canJoin: Bool { !trimmedCode.isEmpty && !isWorking }

    public var memberCountText: String { "\(household?.members.count ?? 0) 位成員" }

    /// 離開與移除成員的確認訊息帶家庭名稱:「離開家庭」在中文裡像離開真正的家人，語氣比較重，
    /// 有名稱才看得出是 app 裡的家庭(ADR-0005)。家庭還沒載入時退回「這個家庭」。
    /// 上游 ADR 0035(#121)起:管理員離開時管理權自動交給下一位成員;最後一位成員離開時家庭會被刪除(#324)。
    public var leaveConfirmation: String {
        var text = "確定要退出\(familyNameForConfirmation)嗎？退出後將無法查看這個家庭的家庭公帳。"
        if let household {
            if household.members.count <= 1 {
                text += "你是最後一位成員，退出後這個家庭會被刪除。"
            } else if household.myRole == .admin {
                text += "你的管理權會自動交給下一位成員。"
            }
        }
        return text
    }

    public func removeConfirmation(for member: HouseholdMember) -> String {
        "確定要將「\(member.name)」移出\(familyNameForConfirmation)嗎？"
    }

    private var familyNameForConfirmation: String {
        household.map { "「\($0.name)」" } ?? "這個家庭"
    }

    /// 成員列 ⋯ 選單的項目(#274):明細、沖銷、標記處理，最後是移除。權限與可用性沿用各自的判斷;
    /// 沒有權限或用不到的項目直接不給(HIG Context menus:隱藏、不要變灰)。`advance` 是這位成員的代墊統計(沒有就沒有前三項)。
    public func memberMenuItems(for member: HouseholdMember?, advance: HouseholdAdvance?) -> [MemberMenuItem] {
        var items: [MemberMenuItem] = []
        if let advance {
            items.append(.details)
            if canReimburse(advance) { items.append(.reimburse) }
            if canMarkSettled(advance) { items.append(.markSettled) }
        }
        if let member, canRemove(member) { items.append(.remove) }
        return items
    }

    /// 只有家庭管理員看得到「移除」,而且只出現在一般成員上。
    public func canRemove(_ member: HouseholdMember) -> Bool {
        household?.myRole == .admin && member.role == .member
    }

    /// 某位成員某個歷史清單「載入更多」的狀態(上游 ADR 0051)。
    public enum HistoryLoadState: Equatable, Sendable {
        case idle
        case loading
        /// 載入失敗:已顯示的資料原封不動，按「重試」再取同一批。
        case failed(String)
    }

    private struct HistoryKey: Hashable {
        let memberID: UserID
        let list: AdvanceHistoryList
    }

    @ObservationIgnored private var historyStates: [HistoryKey: HistoryLoadState] = [:]
    /// 觀察用:`historyStates` 變動時畫面要更新。
    private var historyRevision = 0
    /// 重新載入(第一批)會讓還在飛的「載入更多」作廢,舊的結果不能接到新的第一批後面。
    @ObservationIgnored private var historyGeneration = 0

    public func historyLoadState(_ list: AdvanceHistoryList, of memberID: UserID) -> HistoryLoadState {
        _ = historyRevision
        return historyStates[HistoryKey(memberID: memberID, list: list)] ?? .idle
    }

    private func setHistoryState(_ state: HistoryLoadState, _ key: HistoryKey) {
        historyStates[key] = state
        historyRevision += 1
    }

    /// 後端說這個清單還有更多時才出現「載入更多」(只看後端的旗標，不在客戶端推算)。
    public func canLoadMoreHistory(_ list: AdvanceHistoryList, of advance: HouseholdAdvance) -> Bool {
        switch list {
        case .settled: advance.settledHasMore
        case .reimbursement: advance.reimbursementHasMore
        }
    }

    /// 載入這個清單的下一批(已結清與報銷單共用位移參數，所以用該清單已載入的筆數當位移)，接在後面;失敗不清掉已顯示的資料，可重試。
    public func loadMoreHistory(_ list: AdvanceHistoryList, of memberID: UserID) async {
        let key = HistoryKey(memberID: memberID, list: list)
        guard let current = advance(of: memberID), canLoadMoreHistory(list, of: current), historyLoadState(list, of: memberID) != .loading else { return }
        let offset = list == .settled ? current.settledItems.count : current.reimbursementItems.count
        let generation = historyGeneration
        setHistoryState(.loading, key)
        do {
            let page = try await repository.advances(historyOffset: offset, historyLimit: nil)
            guard generation == historyGeneration else { return }
            guard let fetched = page.first(where: { $0.memberID == memberID }), let index = advances.firstIndex(where: { $0.memberID == memberID }) else {
                setHistoryState(.idle, key)
                return
            }
            advances[index] = advances[index].appendingHistory(list, from: fetched)
            setHistoryState(.idle, key)
        } catch {
            guard generation == historyGeneration else { return }
            setHistoryState(.failed(error.localizedDescription), key)
        }
    }

    public func load() async {
        do {
            household = try await repository.current()
            permissions?.update(role: household?.myRole)
            historyGeneration += 1
            historyStates = [:]
            historyRevision += 1
            advances = household == nil ? [] : try await repository.advances()
            // 本月各成員的公帳代墊是額外的資料來源:取不到不能讓家庭頁失敗。
            shares = household == nil ? [] : await fetchShares()
            let memory = SkeletonShapeMemory(defaults: defaults, prefix: "skeleton.household")
            memory.record(flag: household != nil, for: "joined")
            memory.record(count: household?.members.count ?? 0, for: "members")
            memory.record(flag: myAdvance != nil, for: "myAdvance")
            phase = .loaded
        } catch {
            phase = .failure(error)
        }
    }

    private func fetchShares() async -> [HouseholdShare] {
        guard let statistics else { return [] }
        return (try? await statistics.householdShares(month: CalendarMonth(today()))) ?? []
    }

    /// 分攤建議(#121):剛好兩位成員有公帳代墊款時，平分後誰轉多少給誰;跟統計頁同一個算法(parity「前端常數」)。
    public var settlement: Settlement? { StatisticsModel.settlement(for: shares) }

    /// 長條圖的平均線:各成員本月公帳代墊的平均(四捨五入到整數)，只是顯示;沒有資料時是 `nil`。
    public var averageShare: Money? {
        guard !shares.isEmpty else { return nil }
        let total = shares.reduce(Money.zero) { $0 + $1.total }.amount
        var average = total / Decimal(shares.count)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &average, 0, .plain)
        return Money(rounded)
    }

    /// 登入的人在代墊統計裡的那一筆:我的累計代墊、已報銷、待報銷(後端的值)。
    public var myAdvance: HouseholdAdvance? {
        guard let currentUser else { return nil }
        return advances.first { $0.memberID == currentUser }
    }

    /// 成員的身分，例如「家庭管理員」「一般成員」;不是這個家庭的成員時是 `nil`。
    public func roleTitle(of userID: UserID) -> String? {
        household?.members.first { $0.userID == userID }?.role.title
    }

    public func create() async {
        guard canCreate else { return }
        await perform { [repository, trimmedName] in try await repository.create(name: trimmedName) }
    }

    public func join() async {
        guard canJoin else { return }
        await perform { [repository, trimmedCode] in try await repository.join(code: trimmedCode) }
    }

    /// 每按一次產生一組新的邀請碼。
    public func invite() async {
        guard !isInviting else { return }
        isInviting = true
        defer { isInviting = false }
        do {
            invitation = try await repository.invite()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public func leave() async {
        await perform { [repository] in try await repository.leave() }
    }

    public func remove(_ member: HouseholdMember) async {
        await perform { [repository] in try await repository.removeMember(member.userID) }
    }

    private var trimmedName: String { createName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { joinCode.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 建立、加入、離開、移除成功後，資料版本遞增:淨可用餘額、家庭公帳等資料的範圍都會跟著改變。
    private func perform(_ action: @escaping @Sendable () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await action()
        } catch {
            alertMessage = error.localizedDescription
            return
        }
        createName = ""
        joinCode = ""
        dataVersion.bump()
        await load()
    }
}

extension HouseholdRole {
    /// 成員列用的身分:列在「家庭」頁裡，不再重複「家庭」兩個字(#250)。
    public var memberRowTitle: String {
        switch self {
        case .admin: "管理員"
        case .member: "一般成員"
        }
    }

    public var title: String {
        switch self {
        case .admin: "家庭管理員"
        case .member: "一般成員"
        }
    }
}

extension HouseholdMember {
    /// 名稱的開頭字，英文轉大寫;沒有名稱時是「?」。
    public var initial: String { name.first.map { String($0).uppercased() } ?? "?" }
}

extension AdvanceItem {
    /// 信用卡扣款的代墊明細的出帳狀態文字(上游 ADR 0029);報銷沖帳的勾選列也用。
    var billingText: String? {
        switch billing {
        case nil: nil
        case .unbilled?: "未出帳"
        case .billed?: Terms.billed
        case .deferred?: Terms.deferredToNextStatement
        }
    }

    /// 明細標題:分類加備註;公帳退款前面標「退款」。
    var displayTitle: String {
        let base = note.isEmpty ? category.name : "\(category.name) · \(note)"
        return kind == .refund ? "退款 · \(base)" : base
    }
}

extension HouseholdAdvance {
    /// 成員列的狀態(也是 VoiceOver 念的):待報銷是負的叫「公帳待抵扣」,不能說成已結清。
    var statusTitle: String {
        if isOffsetPending { return "公帳待抵扣" }
        return isSettled ? "已全數結清" : "有待請款代墊"
    }
}
