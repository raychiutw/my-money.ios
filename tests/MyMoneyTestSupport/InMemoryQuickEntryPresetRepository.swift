import Foundation
import MyMoneyDomain

/// 測試與 `-uiTesting` 用的記憶體內常用記帳選項 repository。
public actor InMemoryQuickEntryPresetRepository: QuickEntryPresetRepository {
    private var stored: [QuickEntryPreset]
    private var accountNames: [AccountID: String]
    private var nextID = 1
    public private(set) var fetchCount = 0
    public private(set) var createdDrafts: [QuickEntryPresetDraft] = []
    public private(set) var updatedCalls: [(id: QuickEntryPresetID, draft: QuickEntryPresetDraft)] = []
    public private(set) var deletedIDs: [QuickEntryPresetID] = []
    public private(set) var reorderedIDs: [[QuickEntryPresetID]] = []

    private var listError: (any Error)?
    private var createError: (any Error)?
    private var updateError: (any Error)?
    private var deleteError: (any Error)?
    private var reorderError: (any Error)?
    private var gate: Gate?

    public init(
        presets: [QuickEntryPreset] = [],
        accountNames: [AccountID: String] = [
            SampleAccounts.savings.id: SampleAccounts.savings.name,
            SampleAccounts.card.id: SampleAccounts.card.name,
            SampleAccounts.wallet.id: SampleAccounts.wallet.name,
            SampleAccounts.meiJointFund.id: SampleAccounts.meiJointFund.name,
        ]
    ) {
        stored = presets
        self.accountNames = accountNames
    }

    public static func sample() -> InMemoryQuickEntryPresetRepository {
        InMemoryQuickEntryPresetRepository(presets: [
            QuickEntryPreset(
                id: QuickEntryPresetID("preset-coffee"),
                name: "早餐咖啡",
                type: .expense,
                category: .dining,
                amount: Money(65),
                note: "超商美式",
                isShared: false,
                accountID: SampleAccounts.savings.id,
                accountName: SampleAccounts.savings.name,
                sortOrder: 0
            ),
            QuickEntryPreset(
                id: QuickEntryPresetID("preset-grocery"),
                name: "超市採買",
                type: .expense,
                category: TransactionCategory("生活"),
                amount: nil,
                note: "",
                isShared: true,
                accountID: nil,
                accountName: nil,
                sortOrder: 1
            ),
        ])
    }

    public func failList(with error: any Error) { listError = error }
    public func failCreate(with error: any Error) { createError = error }
    public func failUpdate(with error: any Error) { updateError = error }
    public func failDelete(with error: any Error) { deleteError = error }
    public func failReorder(with error: any Error) { reorderError = error }
    public func recover() {
        listError = nil
        createError = nil
        updateError = nil
        deleteError = nil
        reorderError = nil
    }

    public func pause(on gate: Gate) { self.gate = gate }

    public func presets() async throws -> [QuickEntryPreset] {
        await gate?.pass()
        fetchCount += 1
        if let listError { throw listError }
        return stored
    }

    public func create(_ draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset {
        await gate?.pass()
        if let createError { throw createError }
        createdDrafts.append(draft)
        let id = QuickEntryPresetID("preset-\(nextID)")
        nextID += 1
        let preset = QuickEntryPreset(
            id: id,
            name: draft.name,
            type: draft.type,
            category: draft.category,
            amount: draft.amount,
            note: draft.note,
            isShared: draft.isShared,
            accountID: draft.accountID,
            accountName: draft.accountID.flatMap { accountNames[$0] },
            sortOrder: stored.count
        )
        stored.append(preset)
        return preset
    }

    public func update(_ id: QuickEntryPresetID, with draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset {
        await gate?.pass()
        if let updateError { throw updateError }
        updatedCalls.append((id, draft))
        guard let index = stored.firstIndex(where: { $0.id == id }) else {
            throw RepositoryError.rejected("找不到該常用記帳選項")
        }
        let updated = QuickEntryPreset(
            id: id,
            name: draft.name,
            type: draft.type,
            category: draft.category,
            amount: draft.amount,
            note: draft.note,
            isShared: draft.isShared,
            accountID: draft.accountID,
            accountName: draft.accountID.flatMap { accountNames[$0] },
            sortOrder: stored[index].sortOrder
        )
        stored[index] = updated
        return updated
    }

    public func delete(_ id: QuickEntryPresetID) async throws {
        await gate?.pass()
        if let deleteError { throw deleteError }
        deletedIDs.append(id)
        guard let index = stored.firstIndex(where: { $0.id == id }) else {
            throw RepositoryError.rejected("找不到該常用記帳選項")
        }
        stored.remove(at: index)
    }

    public func reorder(_ ids: [QuickEntryPresetID]) async throws {
        await gate?.pass()
        if let reorderError { throw reorderError }
        reorderedIDs.append(ids)
        let byID = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
        var reordered: [QuickEntryPreset] = []
        for (index, id) in ids.enumerated() {
            if let item = byID[id] {
                reordered.append(QuickEntryPreset(
                    id: item.id, name: item.name, type: item.type, category: item.category,
                    amount: item.amount, note: item.note, isShared: item.isShared,
                    accountID: item.accountID, accountName: item.accountName, sortOrder: index
                ))
            }
        }
        let idSet = Set(ids)
        for item in stored where !idSet.contains(item.id) {
            reordered.append(item)
        }
        stored = reordered
    }
}
