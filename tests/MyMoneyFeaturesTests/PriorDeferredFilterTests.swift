import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("記帳頁「含上期延入」篩選(上游 ADR 0051、#426):可由外部帶入,標籤可關閉")
struct PriorDeferredFilterTests {
    private let today = CalendarDay(year: 2026, month: 12, day: 26)
    private let card = AccountChoice(id: AccountID("card-1"), name: "信用卡")
    private let from = CalendarDay(year: 2026, month: 12, day: 16)
    private let to = CalendarDay(year: 2027, month: 1, day: 15)

    private func make() async -> (TransactionsModel, InMemoryTransactionRepository) {
        let repository = InMemoryTransactionRepository(transactions: SampleTransactions.make(today: today))
        let model = TransactionsModel(repository: repository, dataVersion: DataVersion(), today: { today })
        await model.load()
        return (model, repository)
    }

    @Test("帶入帳戶、起訖日與含上期延入:清單與區間統計都用同一組條件查詢(後端算,不在客戶端重算)")
    func showSendsOneQueryToListAndSummary() async {
        let (model, repository) = await make()

        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        let expected = TransactionQuery(scope: .all, from: from, to: to, accountID: card.id, includePriorDeferred: true)
        #expect(await repository.pageQueries.last == expected)
        #expect(await repository.summaryRequests.last == expected)
        #expect(model.includesPriorDeferred)
        #expect(model.isFilterActive)
    }

    @Test("歷史週期:結帳日一併送出")
    func showSendsCycleStatementDate() async {
        let (model, repository) = await make()
        let statement = CalendarDay(year: 2026, month: 12, day: 15)

        await model.show(LedgerFilterRequest(
            account: card, from: from, to: to, includePriorDeferred: true, cycleStatementDate: statement
        ))

        #expect(await repository.pageQueries.last?.cycleStatementDate == statement)
        #expect(await repository.summaryRequests.last?.cycleStatementDate == statement)
    }

    @Test("與既有篩選並存:關鍵字照樣一起送")
    func coexistsWithKeyword() async {
        let (model, repository) = await make()
        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        model.keyword = "午餐"
        await model.search()

        let query = await repository.pageQueries.last
        #expect(query?.keyword == "午餐")
        #expect(query?.includePriorDeferred == true)
        #expect(query?.accountID == card.id)
    }

    @Test("關閉標籤:回到一般日期篩選(帳戶與起訖日不變、不再送含上期延入與結帳日),並重新查詢清單與統計")
    func dismissReturnsToPlainDateFilter() async {
        let (model, repository) = await make()
        await model.show(LedgerFilterRequest(
            account: card, from: from, to: to, includePriorDeferred: true, cycleStatementDate: CalendarDay(year: 2026, month: 12, day: 15)
        ))

        await model.dismissPriorDeferred()

        let plain = TransactionQuery(scope: .all, from: from, to: to, accountID: card.id)
        #expect(await repository.pageQueries.last == plain)
        #expect(await repository.summaryRequests.last == plain)
        #expect(!model.includesPriorDeferred)
    }

    @Test("沒有含上期延入時關閉什麼都不做,不多查詢")
    func dismissWithoutTagDoesNothing() async {
        let (model, repository) = await make()
        let before = await repository.pageRequests.count

        await model.dismissPriorDeferred()

        #expect(await repository.pageRequests.count == before)
    }

    @Test("換月份就不再是那個週期:含上期延入與結帳日清掉,帳戶留著")
    func changingMonthClearsTag() async {
        let (model, repository) = await make()
        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        await model.selectMonth(CalendarMonth(year: 2026, month: 11))

        let query = await repository.pageQueries.last
        #expect(query?.includePriorDeferred == false)
        #expect(query?.accountID == card.id)
        #expect(!model.includesPriorDeferred)
    }

    @Test("篩選 sheet 改了帳戶或日期再套用:含上期延入清掉;只改類型則保留")
    func filterSheetClearsOnlyWhenRangeChanges() async {
        let (model, repository) = await make()
        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        model.editFilter()
        model.filterDraft.type = .expense
        await model.applyFilter()
        #expect(model.includesPriorDeferred)
        #expect(await repository.pageQueries.last?.includePriorDeferred == true)

        model.editFilter()
        model.filterDraft.from = CalendarDay(year: 2026, month: 12, day: 1)
        await model.applyFilter()
        #expect(!model.includesPriorDeferred)
        #expect(await repository.pageQueries.last?.includePriorDeferred == false)
    }

    @Test("以其他入口(首頁帳戶卡)切到帳戶時,不帶含上期延入")
    func showAccountDropsTag() async {
        let (model, _) = await make()
        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        await model.showAccount(card)

        #expect(!model.includesPriorDeferred)
    }

    @Test("篩選描述與標籤文字:VoiceOver 讀出「含上期延入」與關閉動作;描述裡也有")
    func spokenText() async {
        let (model, _) = await make()
        await model.show(LedgerFilterRequest(account: card, from: from, to: to, includePriorDeferred: true))

        #expect(model.priorDeferredTagTitle == "含上期延入")
        #expect(model.priorDeferredDismissLabel == "關閉含上期延入")
        #expect(model.priorDeferredDismissHint == "回到一般日期篩選")
        #expect(model.filterSummary.contains("含上期延入"))
    }
}
