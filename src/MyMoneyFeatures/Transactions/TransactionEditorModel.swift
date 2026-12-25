import Foundation
import MyMoneyDomain
import Observation

/// 編輯一筆交易記錄的 sheet(parity.md「交易」)。家人記的也能編輯;「信用卡還款」不能編輯(不會建立這個 model)。
@MainActor
@Observable
public final class TransactionEditorModel: Submitting, JointAccountGuarded {
    public private(set) var accounts: [Account] = []

    /// 改成私帳時,已選的家庭公用帳戶會被清空並寫提示(`JointAccountGuard`);成對系統紀錄不受影響。
    public var isShared: Bool {
        didSet {
            guard isShared != oldValue else { return }
            enforceJointAccountGuard()
        }
    }

    /// 目前歸屬可以選的帳戶:家庭公帳是完整清單,個人私帳不列家庭公用帳戶。
    public var selectableAccounts: [Account] { JointAccountGuard.selectable(accounts, isShared: isShared) }

    /// 帳戶欄位旁邊的提示:已選的公用帳戶因為改成私帳(或歷史異常的紀錄)被清空時才有;重新選了帳戶或改回公帳就消失。
    public package(set) var accountNotice: String?

    /// 成對系統紀錄鎖定帳戶,不處理(後端的成對編輯在防線之前就處理完了)。
    var isExemptFromJointAccountGuard: Bool { isStructureLocked }

    /// 切換收支時重設分類，跟記一筆一樣。
    public var type: TransactionType {
        didSet {
            guard type != oldValue else { return }
            category = type == .expense ? .dining : .salary
        }
    }

    public var category: TransactionCategory
    public var amountText: String
    public var note: String
    public var date: CalendarDay
    public var accountID: AccountID? {
        didSet {
            // 切到非信用卡的帳戶:「列入下期帳單」收起並重設(上游 ADR 0020)。
            if !isCreditCardSelected { defersToNextStatement = false }
            if accountID != nil { accountNotice = nil }
        }
    }

    /// 列入下期帳單;只有選了信用卡才有。編輯時一開始是原本的狀態(延至下期的交易是勾選的)。
    public var defersToNextStatement: Bool

    public var isCreditCardSelected: Bool {
        accounts.first { $0.id == accountID }?.kind == .creditCard
    }

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    public let title = "編輯\(Terms.transactions)"

    /// 建立時間(後端的 `created_at`,台灣時間):唯讀,不能改;沒有資料不顯示(#290)。修改時間見 `updatedAtText`(上游 #163)。
    public var createdAtText: String? {
        recordedAt.map { "\($0.formatted(Date.FormatStyle.taipei(locale).year().month().day())) \(RecordedTime.clockText(of: $0))" }
    }

    /// 修改時間(後端的 `updated_at`,台灣時間,#326):唯讀;沒修改過(或舊回應)不顯示。
    public var updatedAtText: String? {
        updatedAt.map { "\($0.formatted(Date.FormatStyle.taipei(locale).year().month().day())) \(RecordedTime.clockText(of: $0))" }
    }

    public var categories: [TransactionCategory] {
        let fixed = type == .expense ? TransactionCategory.expenseCategories : TransactionCategory.incomeCategories
        // 機器人記帳可能寫入清單以外的分類;編輯時保留原本的分類可選。
        return fixed.contains(category) ? fixed : fixed + [category]
    }

    /// 成對系統紀錄(上游 ADR 0031):帳戶、分類、收支方向鎖定,只有金額、日期、備註能改;一般交易沒有鎖。
    public var isStructureLocked: Bool { locked != nil }

    /// 編輯模式且原交易非系統分類時，於表單底部提供「複製為新收支」（上游 `20285f4`）。
    public var canDuplicate: Bool { !isStructureLocked }

    /// 鎖定的帳戶名稱:來自交易本身,表單一打開(帳戶清單還沒載入)就有。
    public var lockedAccountName: String? { isStructureLocked ? lockedAccountDisplay : nil }

    /// 鎖定時畫面上的說明;沒鎖是 `nil`。
    public var lockedNotice: String? {
        isStructureLocked ? "帳戶與收支方向不能更改，選錯請刪除這筆後重新記帳" : nil
    }

    /// 編輯既有交易時分類一開始就是鎖定的，不依備註推薦，所以沒有提示(上游的 `handleOpenEdit` 也一樣)。
    public var categoryHintText: String? { nil }

    /// 使用者手動選分類。
    public func chooseCategory(_ category: TransactionCategory) {
        self.category = category
    }

    /// 編輯一開始就是原本的帳戶與分類，沒有「新的一筆」要重設。
    public func startNewEntry() {}

    /// 編輯不依備註推薦，不需要歷史。
    public func loadNoteHistory() async {}

    /// 編輯不顯示「帶入週期項目」(上游只在新增模式有)。
    public var presetCandidates: [RecurringItem] { [] }
    public var presetTitle: String { "" }
    public var selectedPresetID: RecurringItemID? {
        get { nil }
        set {}
    }

    public func loadRecurringPresets() async {}
    public func clearBringIn() {}

    /// 編輯模式不顯示常用記帳選項與「同時存為常用記帳選項」。
    public var supportsQuickPresets: Bool { false }
    public var quickPresets: [QuickEntryPreset] { [] }
    public var activeQuickPresetID: QuickEntryPresetID? { nil }
    public var saveAsQuickPreset: Bool {
        get { false }
        set {}
    }
    public var amountFocusToken: Int { 0 }
    public func loadQuickPresets() async {}
    public func applyQuickPreset(_ preset: QuickEntryPreset) {}
    public func makeQuickPresetsManager() -> QuickPresetsManagerModel? { nil }

    @ObservationIgnored private let recordedAt: Date?
    @ObservationIgnored private let updatedAt: Date?
    @ObservationIgnored private let lockedAccountDisplay: String?
    /// 原本是不是「列入下期帳單」:鎖定的系統紀錄一律原樣送出。
    @ObservationIgnored private let originalDefers: Bool
    /// 成對系統紀錄原本的帳戶、收支方向與分類:儲存時原樣送出(後端不接受改這三項)。
    @ObservationIgnored private let locked: (accountID: AccountID, type: TransactionType, category: TransactionCategory)?
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let id: TransactionID
    @ObservationIgnored private let transactions: any TransactionRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let dataVersion: DataVersion

    public init(
        editing transaction: Transaction,
        transactions: any TransactionRepository,
        accounts: any AccountRepository,
        dataVersion: DataVersion,
        locale: Locale = .autoupdatingCurrent
    ) {
        recordedAt = transaction.recordedAt
        updatedAt = transaction.updatedAt
        lockedAccountDisplay = transaction.accountName
        originalDefers = transaction.billing == .deferred
        locked = transaction.isSystemRecord ? (transaction.accountID, transaction.type, transaction.category) : nil
        self.locale = locale
        id = transaction.id
        isShared = transaction.isShared
        type = transaction.type
        category = transaction.category
        amountText = "\(transaction.amount.amount)"
        note = transaction.note
        date = transaction.date
        accountID = transaction.accountID
        defersToNextStatement = transaction.billing == .deferred
        self.transactions = transactions
        accountRepository = accounts
        self.dataVersion = dataVersion
    }

    /// 打開 sheet 時呼叫：載入資產帳戶(家人的資產帳戶也在裡面)。
    public func prepare() async {
        do {
            accounts = try await accountRepository.accounts()
        } catch {
            errorMessage = error.localizedDescription
        }
        // 歷史上已經存在的「私帳記在公用帳戶」:不自動改寫,打開時視為未選、要使用者改選個人帳戶或改成公帳(上游 CONTEXT)。
        enforceJointAccountGuard()
    }

    /// 儲存;成功時回傳 `true`(sheet 關閉)並遞增資料版本。
    public func save() async -> Bool {
        errorMessage = nil
        guard let accountID else {
            errorMessage = "請先建立並選擇帳戶"
            return false
        }
        guard let amount = positiveAmount(amountText, label: "金額") else { return false }
        guard await submitting(failure: "操作失敗", {
            try await transactions.update(id, with: TransactionDraft(
                accountID: locked?.accountID ?? accountID,
                type: locked?.type ?? type,
                category: locked?.category ?? category,
                amount: amount,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                date: date,
                isShared: isShared,
                defersToNextStatement: locked == nil ? (isCreditCardSelected && defersToNextStatement) : originalDefers
            ))
        }) != nil else { return false }
        dataVersion.bump()
        return true
    }
}
