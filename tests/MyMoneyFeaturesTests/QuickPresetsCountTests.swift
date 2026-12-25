import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 「我的」→「常用記帳選項」一列右側的筆數(#414):跟著管理頁的新增、刪除更新。
@MainActor
@Suite("常用記帳選項筆數")
struct QuickPresetsCountTests {
    private let coffee = QuickEntryPreset(
        id: QuickEntryPresetID("p1"), name: "早餐咖啡", type: .expense, category: .dining, amount: Money(65),
        note: "美式", isShared: false, accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name
    )

    private func entry(presets: [QuickEntryPreset]) async -> QuickEntryModel {
        let model = QuickEntryModel(
            transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero),
            recurring: InMemoryRecurringRepository(items: []),
            quickPresets: InMemoryQuickEntryPresetRepository(presets: presets),
            dataVersion: DataVersion(),
            today: { CalendarDay(year: 2026, month: 12, day: 26) }
        )
        await model.loadQuickPresets()
        return model
    }

    @Test("沒有是「0 筆」,有就是筆數;VoiceOver 念「常用記帳選項,N 筆」")
    func text() async {
        let none = await entry(presets: [])
        #expect(none.quickPresetsCountText == "0 筆")
        #expect(none.quickPresetsRowSpokenText == "常用記帳選項,0 筆")

        let one = await entry(presets: [coffee])
        #expect(one.quickPresetsCountText == "1 筆")
        #expect(one.quickPresetsRowSpokenText == "常用記帳選項,1 筆")
    }

    @Test("在管理頁刪除之後,筆數同步變少")
    func deleteUpdatesCount() async throws {
        let model = await entry(presets: [coffee])
        let manager = try #require(model.makeQuickPresetsManager())

        manager.requestDelete(coffee)
        await manager.confirmDelete()

        #expect(model.quickPresetsCountText == "0 筆")
    }
}
