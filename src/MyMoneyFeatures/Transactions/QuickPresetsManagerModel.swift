import Foundation
import MyMoneyDomain
import Observation
import SwiftUI

/// 常用記帳選項兩層式管理頁的主畫面 model（上游 `b3c0a9e`、ADR-0049）：
/// 支援拖曳排序（樂觀更新、失敗回滾）、點列編輯、左滑二次確認刪除與新增。
@MainActor
@Observable
public final class QuickPresetsManagerModel: Identifiable {
    public private(set) var presets: [QuickEntryPreset]
    public private(set) var accounts: [Account]
    public private(set) var isLoading = false
    public private(set) var isDeleting = false
    public var pendingDelete: QuickEntryPreset?
    public var errorMessage: String?

    @ObservationIgnored private let repository: any QuickEntryPresetRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let onChanged: (@MainActor ([QuickEntryPreset]) -> Void)?

    public init(
        repository: any QuickEntryPresetRepository,
        accounts: any AccountRepository,
        initialPresets: [QuickEntryPreset] = [],
        initialAccounts: [Account] = [],
        onChanged: (@MainActor ([QuickEntryPreset]) -> Void)? = nil
    ) {
        self.repository = repository
        accountRepository = accounts
        presets = initialPresets
        self.accounts = initialAccounts
        self.onChanged = onChanged
    }

    /// 載入最新常用記帳選項與帳戶清單。
    public func load() async {
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            async let fetchedPresets = repository.presets()
            async let fetchedAccounts = accountRepository.accounts()
            presets = try await fetchedPresets
            accounts = (try? await fetchedAccounts) ?? accounts
            onChanged?(presets)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 原生拖曳排序：先樂觀套用新順序並通知父畫面，失敗時回滾至原本順序並顯示錯誤。
    public func move(from source: IndexSet, to destination: Int) async {
        let previous = presets
        var next = presets
        next.move(fromOffsets: source, toOffset: destination)
        guard next.map(\.id) != previous.map(\.id) else { return }
        errorMessage = nil
        presets = next
        onChanged?(next)
        do {
            try await repository.reorder(next.map(\.id))
        } catch {
            presets = previous
            onChanged?(previous)
            errorMessage = error.localizedDescription
        }
    }

    public func requestDelete(_ preset: QuickEntryPreset) {
        pendingDelete = preset
    }

    public func confirmDelete() async {
        guard let target = pendingDelete else { return }
        await confirmDelete(target)
    }

    /// 刪除指定的選項(畫面從 alert 帶進來,不依賴 `pendingDelete` 還在不在)。
    public func confirmDelete(_ target: QuickEntryPreset) async {
        isDeleting = true
        defer { isDeleting = false }
        errorMessage = nil
        do {
            try await repository.delete(target.id)
            presets.removeAll { $0.id == target.id }
            pendingDelete = nil
            onChanged?(presets)
        } catch {
            pendingDelete = nil
            errorMessage = error.localizedDescription
        }
    }

    public func makeCreateEditor() -> QuickPresetEditorModel {
        QuickPresetEditorModel(
            editing: nil,
            repository: repository,
            accounts: accountRepository,
            initialAccounts: accounts
        ) { [weak self] saved in
            guard let self else { return }
            self.presets.append(saved)
            self.onChanged?(self.presets)
        }
    }

    public func makeEditEditor(for preset: QuickEntryPreset) -> QuickPresetEditorModel {
        QuickPresetEditorModel(
            editing: preset,
            repository: repository,
            accounts: accountRepository,
            initialAccounts: accounts
        ) { [weak self] saved in
            guard let self else { return }
            if let index = self.presets.firstIndex(where: { $0.id == saved.id }) {
                self.presets[index] = saved
            } else {
                self.presets.append(saved)
            }
            self.onChanged?(self.presets)
        }
    }
}

/// 新增或編輯單一常用記帳選項的獨立表單 model（含 `JointAccountGuard` 防線）。
@MainActor
@Observable
public final class QuickPresetEditorModel: Submitting, JointAccountGuarded, Identifiable {
    public private(set) var accounts: [Account]
    public let title: String

    /// 家庭公帳（預設）或個人私帳。改成私帳時，已選的家庭公用帳戶會被清空並顯示提示（`JointAccountGuard`）。
    public var isShared: Bool {
        didSet {
            guard isShared != oldValue else { return }
            enforceJointAccountGuard()
        }
    }

    public var selectableAccounts: [Account] { JointAccountGuard.selectable(accounts, isShared: isShared) }
    public package(set) var accountNotice: String?

    public var type: TransactionType {
        didSet {
            guard type != oldValue else { return }
            category = type == .expense ? .dining : .salary
        }
    }

    public var name: String
    public var category: TransactionCategory
    /// 選填預設金額；留空代表每次套用時手動輸入。
    public var amountText: String
    /// 選填預設備註；留空時套用 `name`。
    public var note: String
    public var accountID: AccountID? {
        didSet {
            if accountID != nil { accountNotice = nil }
        }
    }

    public var categories: [TransactionCategory] {
        let fixed = type == .expense ? TransactionCategory.expenseCategories : TransactionCategory.incomeCategories
        return fixed.contains(category) ? fixed : fixed + [category]
    }

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    @ObservationIgnored private let editingID: QuickEntryPresetID?
    @ObservationIgnored private let repository: any QuickEntryPresetRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let onSaved: @MainActor (QuickEntryPreset) -> Void

    public init(
        editing preset: QuickEntryPreset?,
        repository: any QuickEntryPresetRepository,
        accounts: any AccountRepository,
        initialAccounts: [Account] = [],
        onSaved: @escaping @MainActor (QuickEntryPreset) -> Void
    ) {
        editingID = preset?.id
        title = preset == nil ? "新增常用選項" : "編輯常用選項"
        name = preset?.name ?? ""
        type = preset?.type ?? .expense
        category = preset?.category ?? .dining
        amountText = preset?.amount.map { "\($0.amount)" } ?? ""
        note = preset?.note ?? ""
        isShared = preset?.isShared ?? true
        accountID = preset?.accountID
        self.accounts = initialAccounts
        self.repository = repository
        accountRepository = accounts
        self.onSaved = onSaved
    }

    public func prepare() async {
        do {
            accounts = try await accountRepository.accounts()
        } catch {
            errorMessage = error.localizedDescription
        }
        if let accountID, !accounts.contains(where: { $0.id == accountID }) {
            self.accountID = nil
        }
        enforceJointAccountGuard()
    }

    public func chooseCategory(_ category: TransactionCategory) {
        self.category = category
    }

    public func save() async -> Bool {
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "請填寫常用選項名稱"
            return false
        }
        let parsedAmount: Money?
        let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAmount.isEmpty {
            parsedAmount = nil
        } else {
            guard let valid = positiveAmount(trimmedAmount, label: "預設金額") else { return false }
            parsedAmount = valid
        }

        let draft = QuickEntryPresetDraft(
            name: trimmedName,
            type: type,
            category: category,
            amount: parsedAmount,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            isShared: isShared,
            accountID: accountID
        )

        guard let saved = await submitting(failure: "儲存失敗", { [editingID, repository] in
            if let editingID {
                try await repository.update(editingID, with: draft)
            } else {
                try await repository.create(draft)
            }
        }) else { return false }

        onSaved(saved)
        return true
    }
}
