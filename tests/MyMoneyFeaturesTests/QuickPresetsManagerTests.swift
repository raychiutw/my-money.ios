import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("常用記帳選項管理介面與編輯表單")
struct QuickPresetsManagerTests {
    private let coffee = QuickEntryPreset(
        id: QuickEntryPresetID("p-coffee"),
        name: "早餐咖啡",
        type: .expense,
        category: .dining,
        amount: Money(65),
        note: "超商美式",
        isShared: false,
        accountID: SampleAccounts.savings.id,
        accountName: SampleAccounts.savings.name,
        sortOrder: 0
    )

    private let grocery = QuickEntryPreset(
        id: QuickEntryPresetID("p-grocery"),
        name: "超市採買",
        type: .expense,
        category: TransactionCategory("生活"),
        amount: nil,
        note: "",
        isShared: true,
        accountID: SampleAccounts.meiJointFund.id,
        accountName: SampleAccounts.meiJointFund.name,
        sortOrder: 1
    )

    private func makeManager(
        presets: [QuickEntryPreset] = [],
        accounts: [Account] = SampleAccounts.all + [.bank(SampleAccounts.meiJointFund)],
        onChanged: @escaping @MainActor ([QuickEntryPreset]) -> Void = { _ in }
    ) -> (
        manager: QuickPresetsManagerModel,
        repo: InMemoryQuickEntryPresetRepository
    ) {
        let repo = InMemoryQuickEntryPresetRepository(presets: presets)
        let accountsRepo = InMemoryAccountRepository(accounts: accounts, summary: .zero)
        let manager = QuickPresetsManagerModel(
            repository: repo,
            accounts: accountsRepo,
            initialPresets: presets,
            initialAccounts: accounts,
            onChanged: onChanged
        )
        return (manager, repo)
    }

    @Test("拖曳排序採樂觀更新並送出新順序；失敗時回滾至原順序並顯示錯誤")
    func optimisticReorderAndRollbackOnFailure() async {
        var syncedSnapshots: [[QuickEntryPresetID]] = []
        let (manager, repo) = makeManager(presets: [coffee, grocery]) { next in
            syncedSnapshots.append(next.map(\.id))
        }

        await manager.move(from: IndexSet(integer: 1), to: 0)

        #expect(manager.presets.map(\.id) == [grocery.id, coffee.id])
        #expect(await repo.reorderedIDs == [[grocery.id, coffee.id]])
        #expect(syncedSnapshots.last == [grocery.id, coffee.id])
        #expect(manager.errorMessage == nil)

        // 模擬後端排序失敗：應回滾回 [grocery, coffee]
        await repo.failReorder(with: RepositoryError.rejected("排序失敗"))
        await manager.move(from: IndexSet(integer: 1), to: 0)

        #expect(manager.presets.map(\.id) == [grocery.id, coffee.id])
        #expect(syncedSnapshots.last == [grocery.id, coffee.id])
        #expect(manager.errorMessage == "排序失敗")
    }

    @Test("二次確認刪除：先暫存待刪除項目，確認後刪除並同步清單")
    func deleteRequiresConfirmationAndSyncs() async {
        var latest: [QuickEntryPreset] = []
        let (manager, repo) = makeManager(presets: [coffee, grocery]) { latest = $0 }

        manager.requestDelete(coffee)
        #expect(manager.pendingDelete == coffee)
        #expect(manager.presets.count == 2)

        await manager.confirmDelete()

        #expect(manager.pendingDelete == nil)
        #expect(manager.presets == [grocery])
        #expect(latest == [grocery])
        #expect(await repo.deletedIDs == [coffee.id])
    }

    @Test("alert 收起時 pendingDelete 先被清成 nil,帶著選項確認仍然刪得掉(UI 測試抓到的競態)")
    func confirmDeleteWithTargetSurvivesClearedPending() async {
        let (manager, repo) = makeManager(presets: [coffee, grocery])
        manager.requestDelete(coffee)
        manager.pendingDelete = nil

        await manager.confirmDelete(coffee)

        #expect(manager.presets == [grocery])
        #expect(await repo.deletedIDs == [coffee.id])
    }

    @Test("新增常用選項表單：驗證名稱與金額、允許金額與帳戶留空，並遵守家庭公用帳戶防線")
    func createEditorValidationAndJointAccountGuard() async {
        var synced: [QuickEntryPreset] = []
        let (manager, repo) = makeManager(presets: [coffee]) { synced = $0 }
        let editor = manager.makeCreateEditor()
        await editor.prepare()

        #expect(editor.isShared)
        #expect(editor.type == .expense)
        #expect(editor.category == .dining)
        #expect(editor.accountID == nil)

        // 空白名稱被攔下
        editor.name = "   "
        #expect(!(await editor.save()))
        #expect(editor.errorMessage == "請填寫常用選項名稱")

        // 選家庭公用帳戶後切回私帳：觸發 JointAccountGuard 清空帳戶並提示
        editor.name = "午茶"
        editor.accountID = SampleAccounts.meiJointFund.id
        editor.isShared = false
        #expect(editor.accountID == nil)
        #expect(editor.accountNotice != nil)
        #expect(!editor.selectableAccounts.contains(where: { $0.id == SampleAccounts.meiJointFund.id }))

        // 負數或零金額被攔下
        editor.amountText = "0"
        #expect(!(await editor.save()))
        #expect(editor.errorMessage != nil)

        // 金額留空、不綁定帳戶：可正常建立
        editor.amountText = ""
        editor.note = ""
        #expect(await editor.save())
        #expect(manager.presets.count == 2)
        #expect(synced.count == 2)
        let draft = await repo.createdDrafts.first
        #expect(draft == QuickEntryPresetDraft(
            name: "午茶",
            type: .expense,
            category: .dining,
            amount: nil,
            note: "",
            isShared: false,
            accountID: nil
        ))
    }

    @Test("編輯常用選項表單：載入既定欄位，清空金額與帳戶時送出 nil")
    func editEditorClearsOptionalFields() async {
        var synced: [QuickEntryPreset] = []
        let (manager, repo) = makeManager(presets: [coffee]) { synced = $0 }
        let editor = manager.makeEditEditor(for: coffee)
        await editor.prepare()

        #expect(editor.name == "早餐咖啡")
        #expect(editor.amountText == "65")
        #expect(editor.note == "超商美式")
        #expect(!editor.isShared)
        #expect(editor.accountID == SampleAccounts.savings.id)

        editor.amountText = ""
        editor.accountID = nil
        editor.note = ""
        #expect(await editor.save())

        let updatedCall = await repo.updatedCalls.first
        #expect(updatedCall?.id == coffee.id)
        #expect(updatedCall?.draft.amount == nil)
        #expect(updatedCall?.draft.accountID == nil)
        #expect(manager.presets.first?.amount == nil)
        #expect(manager.presets.first?.accountID == nil)
        #expect(synced.first?.amount == nil)
    }
}
