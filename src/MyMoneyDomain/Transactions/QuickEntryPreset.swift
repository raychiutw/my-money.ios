import Foundation

/// 常用記帳選項的 ID，由後端產生。
public struct QuickEntryPresetID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 個人專屬「常用記帳選項」（上游 `b3c0a9e`、ADR-0049）：
/// 僅建立者本人可見，包含名稱、收支類型、標準分類、歸屬，以及選填的預設金額、預設備註與常用帳戶。
public struct QuickEntryPreset: Hashable, Sendable, Identifiable {
    public let id: QuickEntryPresetID
    public let name: String
    public let type: TransactionType
    public let category: TransactionCategory
    /// 選填預設金額；`nil` 表示每次套用時手動輸入。
    public let amount: Money?
    /// 選填預設備註；空字串時套用 `name`。
    public let note: String
    /// 家庭公帳為 `true`，個人私帳為 `false`。
    public let isShared: Bool
    /// 選填常用帳戶；`nil` 或帳戶已不可用時套用會清空帳戶欄強制手動選擇。
    public let accountID: AccountID?
    public let accountName: String?
    public let sortOrder: Int

    public init(
        id: QuickEntryPresetID,
        name: String,
        type: TransactionType,
        category: TransactionCategory,
        amount: Money? = nil,
        note: String = "",
        isShared: Bool = true,
        accountID: AccountID? = nil,
        accountName: String? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.category = category
        self.amount = amount
        self.note = note
        self.isShared = isShared
        self.accountID = accountID
        self.accountName = accountName
        self.sortOrder = sortOrder
    }
}

/// 建立或編輯常用記帳選項時送出的內容。
public struct QuickEntryPresetDraft: Hashable, Sendable {
    public var name: String
    public var type: TransactionType
    public var category: TransactionCategory
    public var amount: Money?
    public var note: String
    public var isShared: Bool
    public var accountID: AccountID?

    public init(
        name: String,
        type: TransactionType,
        category: TransactionCategory,
        amount: Money? = nil,
        note: String = "",
        isShared: Bool = true,
        accountID: AccountID? = nil
    ) {
        self.name = name
        self.type = type
        self.category = category
        self.amount = amount
        self.note = note
        self.isShared = isShared
        self.accountID = accountID
    }
}

/// 常用記帳選項的存取介面（`/quick-presets`）。
public protocol QuickEntryPresetRepository: Sendable {
    func presets() async throws -> [QuickEntryPreset]
    func create(_ draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset
    func update(_ id: QuickEntryPresetID, with draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset
    func delete(_ id: QuickEntryPresetID) async throws
    func reorder(_ ids: [QuickEntryPresetID]) async throws
}
