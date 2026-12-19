import Foundation
import MyMoneyDomain
import Observation

/// 一個墊付帳戶底下的待報銷明細(上游 `42149e7`:報銷彈窗依墊付帳戶分組)。名稱相同但類型不同的帳戶是不同的組。
public struct AdvanceGroup: Identifiable, Equatable {
    public struct ID: Hashable, Sendable {
        public let name: String
        public let kind: AccountKind?
    }

    public let id: ID
    public let items: [AdvanceItem]
    /// 這一組已勾選幾筆。
    public let selectedCount: Int

    public var title: String { id.name }
    /// 小計是淨額:公帳退款算負項。
    public var subtotal: Money { items.reduce(.zero) { $0 + $1.signedAmount } }
    public var isFullySelected: Bool { selectedCount == items.count }
}

/// 雙向報銷沖帳的 sheet(上游 `0a696ff`):正向從家庭共同基金撥款給成員,負淨額自動切換為「繳回共同基金」(個人帳戶 → 家庭共同基金)。
///
/// 有待報銷明細時(上游 `d0424df`)逐筆勾選要結清的代墊:預設全選、依墊付帳戶分組、金額跟著勾選淨額走、送出帶被勾選的 ID;
/// 沒有明細的待報銷(舊資料)維持手動輸入金額。
///
/// `fromAccountID` 固定存家庭共同基金帳戶,`toAccountID` 固定存成員個人帳戶;切換正反向模式時不遺失已選帳戶,送出反向時才對調。
@MainActor
@Observable
public final class ReimbursementModel: Submitting {
    public let advance: HouseholdAdvance
    public private(set) var fundAccounts: [Account] = []
    /// 本人的個人帳戶(只有操作自己的沖帳時載入,用來在「繳回共同基金」模式顯示扣款個人帳戶的可用餘額)。
    public private(set) var personalAccounts: [Account] = []
    public let receivingAccounts: [ReceivingAccount]
    /// 家庭共同基金帳戶(正向為撥款公帳,反向為收款公帳)。
    public var fromAccountID: AccountID?
    /// 成員個人帳戶(正向為收款帳戶,反向為繳回扣款帳戶)。
    public var toAccountID: AccountID?
    public var amountText: String
    /// 勾選要結清的代墊明細 ID(有明細時才有意義)。
    public private(set) var selectedIDs: Set<TransactionID>
    public var date: CalendarDay
    public var note: String

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    @ObservationIgnored private let households: any HouseholdRepository
    @ObservationIgnored private let accounts: any AccountRepository
    @ObservationIgnored private let currentUser: UserID?
    @ObservationIgnored private let dataVersion: DataVersion
    @ObservationIgnored private let today: () -> CalendarDay
    @ObservationIgnored private let locale: Locale
    /// 撥款帳戶與收款帳戶各自記住上次選的(#273、#279);`nil` 是不記。
    @ObservationIgnored private let fundMemory: AccountMemory?
    @ObservationIgnored private let receivingMemory: AccountMemory?
    @ObservationIgnored private var didRecall = false

    private var disburseDefaultNote: String { "家庭基金撥款報銷 \(advance.memberName) 代墊公帳" }
    private var returnDefaultNote: String { "\(advance.memberName) 繳回公帳收入／退款至家庭共同基金" }

    init(
        advance: HouseholdAdvance,
        households: any HouseholdRepository,
        accounts: any AccountRepository,
        currentUser: UserID? = nil,
        dataVersion: DataVersion,
        locale: Locale = .autoupdatingCurrent,
        fundMemory: AccountMemory? = nil,
        receivingMemory: AccountMemory? = nil,
        today: @escaping () -> CalendarDay
    ) {
        self.fundMemory = fundMemory
        self.receivingMemory = receivingMemory
        self.today = today
        self.locale = locale
        self.advance = advance
        self.households = households
        self.accounts = accounts
        self.currentUser = currentUser
        self.dataVersion = dataVersion
        receivingAccounts = advance.receivingAccounts
        // 收款帳戶不預選收款成員的第一個可收款帳戶:要使用者自己選(上游 ADR 0011，#113);
        // 唯一的例外是使用者自己上次報銷選的帳戶(#279,見 `AccountMemory`),而且它要是這位成員的可收款帳戶。
        toAccountID = receivingMemory?.recall(amongIDs: advance.receivingAccounts.map(\.id))
        amountText = "\(advance.pendingReimbursement.amount)"
        selectedIDs = Set(advance.advanceItems.map(\.id))
        date = today()
        note = ""
        syncAmountAndNote()
        if !usesItemSelection { note = disburseDefaultNote }
    }

    /// 勾選明細淨額為負(公帳收入／退款大於代墊支出):自動切換為「繳回共同基金」模式(上游 `0a696ff`)。
    public var isReturnMode: Bool { usesItemSelection && selectedAmount < .zero }

    /// 有勾選明細但正負剛好相抵為 0:不動資金,直接用「標記已額外處理」移出待報銷。
    public var isZeroNet: Bool { usesItemSelection && !selectedIDs.isEmpty && selectedAmount == .zero }

    /// 嚴守私帳主權:反向繳回須從成員個人帳戶扣款,非本人操作時阻擋送出。
    public var isReturnBlockedByOwner: Bool { isReturnMode && currentUser != advance.memberID }

    /// 畫面與送出用的正數金額(反向時取絕對值)。
    public var effectiveAmount: Money { isReturnMode ? .zero - selectedAmount : selectedAmount }

    /// 可用餘額:正向顯示家庭共同基金餘額;反向且操作本人時顯示本人個人帳戶可用餘額,非本人不公開他人餘額。
    public var availableBalance: Money? {
        if isReturnMode {
            guard currentUser == advance.memberID else { return nil }
            return personalAccounts.first { $0.id == toAccountID }?.fundsBalance
        }
        return fundAccounts.first { $0.id == fromAccountID }?.fundsBalance
    }

    public var title: String {
        isReturnMode ? "由\(advance.memberName)繳回共同基金" : "從共同基金撥款報銷給\(advance.memberName)"
    }

    public var amountLabel: String { isReturnMode ? "繳回金額" : "報銷金額" }
    public var dateLabel: String { isReturnMode ? "繳回日期" : "撥款日期" }

    /// 成員沒有個人帳戶時的說明;這時不能送出。
    public var receivingAccountsNote: String? {
        receivingAccounts.isEmpty ? "\(advance.memberName) 還沒有可收款的個人帳戶(\(Terms.bankAccount)或\(Terms.cash))" : nil
    }

    /// 非本人操作負淨額時的私帳主權說明。
    public var returnBlockedNote: String? {
        guard isReturnBlockedByOwner else { return nil }
        return "反向繳回共同基金將從 \(advance.memberName) 的個人私帳帳戶扣款，依私帳主權規範僅限 \(advance.memberName) 本人操作（或使用「標記已額外處理」）。"
    }

    public var canSubmit: Bool {
        !receivingAccounts.isEmpty && !isSaving && !isReturnBlockedByOwner
            && (!usesItemSelection || (!selectedIDs.isEmpty && !isZeroNet))
    }

    /// 表單內直接「標記已額外處理」:有勾選待報銷明細且不在送出中即可使用。
    public var canMarkSettled: Bool {
        usesItemSelection && !selectedIDs.isEmpty && !isSaving
    }

    // MARK: 逐筆勾選

    /// 有待報銷明細才逐筆勾選;沒有明細的待報銷(舊資料)維持手動輸入金額。
    public var usesItemSelection: Bool { !advance.advanceItems.isEmpty }

    /// 待報銷明細依墊付帳戶分組，順序照明細第一次出現的順序。
    public var groups: [AdvanceGroup] {
        var order: [AdvanceGroup.ID] = []
        var byGroup: [AdvanceGroup.ID: [AdvanceItem]] = [:]
        for item in advance.advanceItems {
            let id = AdvanceGroup.ID(name: item.accountName, kind: item.accountKind)
            if byGroup[id] == nil { order.append(id) }
            byGroup[id, default: []].append(item)
        }
        return order.map { id in
            let items = byGroup[id] ?? []
            return AdvanceGroup(id: id, items: items, selectedCount: items.filter { selectedIDs.contains($0.id) }.count)
        }
    }

    /// 只有一個墊付帳戶時不需要整組勾選與「僅選此帳戶」。
    public var hasMultipleGroups: Bool { groups.count > 1 }

    /// 勾選明細的淨額:支出減公帳退款(上游 ADR 0027);報銷金額跟著它走。
    public var selectedAmount: Money {
        advance.advanceItems.filter { selectedIDs.contains($0.id) }.reduce(.zero) { $0 + $1.signedAmount }
    }

    public func isSelected(_ id: TransactionID) -> Bool { selectedIDs.contains(id) }

    /// 勾選清單裡一筆明細的「日期 時間」，跟家庭頁的代墊明細同一個格式，例如「9月27日 03:57」(台灣時間)。
    public func itemDateText(_ item: AdvanceItem) -> String {
        [item.date.text(today: today(), locale: locale), item.recordedAt.map(RecordedTime.clockText(of:))]
            .compactMap { $0 }.joined(separator: " ")
    }

    public func toggle(_ id: TransactionID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        syncAmountAndNote()
    }

    /// 整組勾選或取消。
    public func setGroup(_ id: AdvanceGroup.ID, selected: Bool) {
        let ids = advance.advanceItems.filter { AdvanceGroup.ID(name: $0.accountName, kind: $0.accountKind) == id }.map(\.id)
        if selected { selectedIDs.formUnion(ids) } else { selectedIDs.subtract(ids) }
        syncAmountAndNote()
    }

    /// 「僅選此帳戶」:清空其他帳戶，只保留這個帳戶的全部。
    public func selectOnly(_ id: AdvanceGroup.ID) {
        selectedIDs = Set(advance.advanceItems.filter { AdvanceGroup.ID(name: $0.accountName, kind: $0.accountKind) == id }.map(\.id))
        syncAmountAndNote()
    }

    /// 有明細時金額欄與預設備註跟著勾選連動(使用者手動改過備註則保留)。
    private func syncAmountAndNote() {
        guard usesItemSelection else { return }
        amountText = "\(effectiveAmount.amount)"
        if note.isEmpty || note == disburseDefaultNote || note == returnDefaultNote {
            note = isReturnMode ? returnDefaultNote : disburseDefaultNote
        }
    }

    /// 載入家庭共同基金帳戶;若為本人也一併載入個人帳戶以顯示反向繳回的可用餘額。
    public func load() async {
        do {
            fundAccounts = try await accounts.accounts(scope: .household).filter(Self.holdsMoney)
            if currentUser == advance.memberID {
                personalAccounts = try await accounts.accounts(scope: .personal).filter(Self.holdsMoney)
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // 只在打開的那一次帶入撥款帳戶:從帳戶清單頁返回時 `.task` 會再跑，不能把使用者剛清掉或改選的帳戶補回來。
        guard !didRecall else { return }
        didRecall = true
        if fromAccountID == nil { fromAccountID = fundMemory?.recall(among: fundAccounts) }
    }

    /// 送出;成功時回傳後端的訊息(畫面關閉 sheet 並顯示),並遞增資料版本讓其他畫面重抓。
    public func submit() async -> String? {
        errorMessage = nil
        if isReturnBlockedByOwner {
            errorMessage = "反向繳回共同基金須由該成員本人操作（不可動支他人個人私帳帳戶）"
            return nil
        }
        guard let fromAccountID else {
            errorMessage = "請選擇家庭共同基金帳戶"
            return nil
        }
        guard let toAccountID else {
            errorMessage = isReturnMode ? "請選擇扣款個人帳戶" : "請選擇收款個人帳戶"
            return nil
        }
        let amount: Money
        let advanceIDs: [TransactionID]
        if usesItemSelection {
            guard !selectedIDs.isEmpty else {
                errorMessage = "請至少勾選一筆要報銷的代墊明細"
                return nil
            }
            guard !isZeroNet else {
                errorMessage = "勾選項目正負相抵為 $0，請直接使用「標記已額外處理」移出清單"
                return nil
            }
            amount = effectiveAmount
            advanceIDs = advance.advanceItems.map(\.id).filter { selectedIDs.contains($0) }
        } else {
            guard let manual = positiveAmount(amountText, label: "報銷金額") else { return nil }
            amount = manual
            advanceIDs = []
        }
        let direction: ReimbursementDirection = isReturnMode ? .return : .disburse
        let sentFrom = isReturnMode ? toAccountID : fromAccountID
        let sentTo = isReturnMode ? fromAccountID : toAccountID
        let failureMessage = isReturnMode ? "繳回共同基金失敗" : "撥款報銷失敗"
        guard let message = await submitting(failure: failureMessage, {
            try await households.reimburse(Reimbursement(
                memberID: advance.memberID, fromAccountID: sentFrom, toAccountID: sentTo, amount: amount,
                date: date, note: note.trimmingCharacters(in: .whitespacesAndNewlines), advanceIDs: advanceIDs,
                direction: direction
            ))
        }) else { return nil }
        dataVersion.bump()
        fundMemory?.remember(fromAccountID)
        receivingMemory?.remember(toAccountID)
        return message
    }

    /// 在報銷表單內直接把勾選的待報銷明細標記為已額外處理(不動共同基金、不產生流水)。
    public func markSettled() async -> String? {
        errorMessage = nil
        let ids = advance.advanceItems.map(\.id).filter { selectedIDs.contains($0) }
        guard !ids.isEmpty else {
            errorMessage = "請至少勾選一筆要標記已額外處理的代墊明細"
            return nil
        }
        guard let message = await submitting(failure: "標記已額外處理失敗", {
            try await households.markAdvancesSettled(for: advance.memberID, ids: ids)
        }) else { return nil }
        dataVersion.bump()
        return message
    }

    private static func holdsMoney(_ account: Account) -> Bool {
        account.fundsBalance != nil
    }
}
