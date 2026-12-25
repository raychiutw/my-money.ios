import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 記一筆的「帶入」一列(#413):常用記帳選項與週期項目合在同一個下拉選單裡。
@MainActor
@Suite("記一筆「帶入」選單")
struct BringInMenuTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)

    private let coffee = QuickEntryPreset(
        id: QuickEntryPresetID("p1"), name: "早餐咖啡", type: .expense, category: .dining, amount: Money(65),
        note: "美式", isShared: false, accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name
    )

    private func model(presets: [QuickEntryPreset], withRecurring: Bool) async -> QuickEntryModel {
        let model = QuickEntryModel(
            transactions: InMemoryTransactionRepository(transactions: []),
            accounts: InMemoryAccountRepository(accounts: SampleAccounts.all, summary: .zero),
            recurring: withRecurring ? .sample(includesFamilyEntries: true) : InMemoryRecurringRepository(items: []),
            quickPresets: InMemoryQuickEntryPresetRepository(presets: presets),
            dataVersion: DataVersion(),
            today: { today }
        )
        model.startNewEntry()
        await model.prepare()
        await model.loadRecurringPresets()
        await model.loadQuickPresets()
        return model
    }

    @Test("兩個區段:常用記帳選項、目前類型的週期項目")
    func composition() async {
        let entry = await model(presets: [coffee], withRecurring: true)

        #expect(entry.bringInMenu.quickPresets == [coffee])
        #expect(entry.bringInMenu.recurringItems.map(\.name) == ["房租", "年繳保費", "網路費"])
        #expect(!entry.bringInMenu.isEmpty)

        entry.type = .income
        #expect(entry.bringInMenu.recurringItems.map(\.name) == ["薪水"], "週期項目跟著收支類型")
    }

    @Test("兩個區段都沒有就整列不顯示")
    func emptyHidesTheRow() async {
        let entry = await model(presets: [], withRecurring: false)

        #expect(entry.bringInMenu.isEmpty)
    }

    @Test("只有一邊有內容時另一個區段是空的")
    func oneSectionOnly() async {
        let onlyPresets = await model(presets: [coffee], withRecurring: false)
        #expect(onlyPresets.bringInMenu.recurringItems.isEmpty && !onlyPresets.bringInMenu.isEmpty)
        let onlyRecurring = await model(presets: [], withRecurring: true)
        #expect(onlyRecurring.bringInMenu.quickPresets.isEmpty && !onlyRecurring.bringInMenu.isEmpty)
    }

    @Test("一列上顯示目前帶入的名稱:套用常用就是常用的名稱,選週期項目就是項目名稱,沒套用是 nil;兩者互斥")
    func selectionTitle() async {
        let entry = await model(presets: [coffee], withRecurring: true)
        #expect(entry.bringInMenu.selectionTitle == nil)

        entry.applyQuickPreset(coffee)
        #expect(entry.bringInMenu.selectionTitle == "早餐咖啡")

        entry.selectedPresetID = RecurringItemID("sample-rent")
        #expect(entry.bringInMenu.selectionTitle == "房租")
        #expect(entry.activeQuickPresetID == nil, "選了週期項目,常用的標記就清掉")
    }

    @Test("「不套用」清掉標記但保留已填的內容")
    func clearKeepsFilledValues() async {
        let entry = await model(presets: [coffee], withRecurring: true)
        entry.applyQuickPreset(coffee)

        entry.clearBringIn()

        #expect(entry.bringInMenu.selectionTitle == nil)
        #expect(entry.amountText == "65" && entry.note == "美式")
    }
}
