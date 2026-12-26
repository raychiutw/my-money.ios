import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("信用卡本期明細(結帳週期、上期延入、摘要、前往記帳;#422)")
struct CreditCardCycleTests {
    private let me = UserID("me")
    private let today = CalendarDay(year: 2026, month: 12, day: 26)

    private func day(_ y: Int, _ m: Int, _ d: Int) -> CalendarDay { CalendarDay(year: y, month: m, day: d) }

    private func card(statementDay: Int? = 15) -> CreditCard {
        CreditCard(
            id: AccountID("card"), name: "iOS 測試信用卡", colorHex: "#FFD4A0", billedDebt: .zero, unbilledDebt: Money(1000),
            creditLimit: nil, statementDay: statementDay, paymentDueDay: 5
        )
    }

    private func tx(
        _ id: String, _ amount: Int, _ date: CalendarDay, type: TransactionType = .expense,
        category: TransactionCategory = .dining, billing: BillingStatus = .unbilled
    ) -> Transaction {
        Transaction(
            id: TransactionID(id), accountID: AccountID("card"), accountName: "iOS 測試信用卡", type: type, category: category,
            amount: Money(Decimal(amount)), note: id, date: date, isShared: false, recorderName: nil, recorderID: me, billing: billing
        )
    }

    /// 錄自 prod 的形狀(`transactions-cycle-current-with-prior-deferred`):12/10 上期延入 300、12/20 一般 500、12/22 本期延至下期 200。
    private var sample: [Transaction] {
        [
            tx("prior", 300, day(2026, 12, 10), billing: .deferred),
            tx("normal", 500, day(2026, 12, 20)),
            tx("deferred", 200, day(2026, 12, 22), billing: .deferred),
        ]
    }

    private func make(
        _ card: CreditCard, transactions: [Transaction], isMasked: Bool = false, pageSize: Int = 100, maxPages: Int = 50,
        onOpenLedger: @escaping @MainActor (LedgerFilterRequest) -> Void = { _ in }
    ) -> (CreditCardCycleModel, InMemoryTransactionRepository) {
        let repository = InMemoryTransactionRepository(transactions: transactions)
        let model = CreditCardCycleModel(
            card: card, isMasked: isMasked, repository: repository, currentUser: me,
            context: SessionContext(defaults: UserDefaults.isolated(), locale: Locale(identifier: "zh_Hant_TW"), today: { today }),
            pageSize: pageSize, maxPages: maxPages, onOpenLedger: onOpenLedger
        )
        return (model, repository)
    }

    @Test("明細多到抓滿頁數上限還有下一頁:顯示失敗,不拿截斷的明細加總(摘要是客戶端加總,少抓一頁數字就錯)")
    func hittingThePageLimitFailsInsteadOfSummingTruncatedRows() async {
        let (model, _) = make(card(), transactions: sample, pageSize: 1, maxPages: 2)

        await model.load()

        guard case .failed = model.phase else {
            Issue.record("抓滿上限仍有下一頁卻是 \(model.phase)")
            return
        }
        #expect(model.summary == nil)
    }

    @Test("頁數剛好夠:最後一頁沒有下一頁就正常載入")
    func exactlyEnoughPagesLoads() async {
        let (model, _) = make(card(), transactions: sample, pageSize: 1, maxPages: 3)

        await model.load()

        #expect(model.phase == .loaded)
        #expect(model.summary != nil)
    }

    @Test("預設是進行中週期 12/16 到 1/15,查詢帶帳戶、起訖日與 include_prior_deferred,沒有結帳日參數")
    func currentCycleQuery() async {
        let (model, repository) = make(card(), transactions: sample)
        await model.load()

        #expect(model.cycle.start == day(2026, 12, 16))
        #expect(model.cycle.end == day(2027, 1, 15))
        #expect(model.isCurrent)
        let expected = TransactionQuery(
            scope: .all, from: day(2026, 12, 16), to: day(2027, 1, 15), accountID: AccountID("card"), includePriorDeferred: true
        )
        #expect(await repository.pageQueries.first == expected)
    }

    @Test("上期延入獨立成區(每筆保有原始消費日),本期收支另一區,延至下期的項目留在本期清單")
    func sections() async {
        let (model, _) = make(card(), transactions: sample)
        await model.load()

        #expect(model.priorDeferred.map(\.id.rawValue) == ["prior"])
        #expect(model.priorDeferred.first?.date == day(2026, 12, 10))
        #expect(model.days.flatMap(\.transactions).map(\.id.rawValue) == ["deferred", "normal"])
        #expect(model.currentCount == 2)
        #expect(model.isDeferredInCycle(sample[2]))
        #expect(!model.isDeferredInCycle(sample[1]))
    }

    @Test("摘要:刷卡 800(含上期延入、不含本期延至下期)、淨消費 800,不重複計入本期延至下期")
    func summaryNumbers() async {
        let (model, _) = make(card(), transactions: sample)
        await model.load()

        #expect(model.summary?.purchaseTotal == Money(800))
        #expect(model.summary?.netSpending == Money(800))
    }

    @Test("往前不限期數,往後最多到進行中;不能切到未來;非本期可回到本期")
    func navigationBounds() async {
        let (model, repository) = make(card(), transactions: sample)
        await model.load()
        #expect(!model.canGoToNext)

        await model.goToNext()
        #expect(model.cycle.end == day(2027, 1, 15), "已是進行中,往後無效")
        #expect(await repository.pageRequests.count == 1, "無效切換不發請求")

        await model.goToPrevious()
        await model.goToPrevious()
        #expect(model.cycle.start == day(2026, 10, 16))
        #expect(model.cycle.end == day(2026, 11, 15))
        #expect(!model.isCurrent)
        #expect(model.canGoToNext)

        await model.goToCurrent()
        #expect(model.isCurrent)
        #expect(model.cycle.end == day(2027, 1, 15))
    }

    @Test("結帳日當天:今天是 12/15 時,進行中週期以 12/15 結束")
    func statementDayBelongsToEndingCycle() async {
        let repository = InMemoryTransactionRepository(transactions: [])
        let model = CreditCardCycleModel(
            card: card(), isMasked: false, repository: repository, currentUser: me,
            context: SessionContext(defaults: UserDefaults.isolated(), today: { CalendarDay(year: 2026, month: 12, day: 15) }),
            onOpenLedger: { _ in }
        )
        #expect(model.cycle.end == day(2026, 12, 15))
        #expect(model.cycle.start == day(2026, 11, 16))
    }

    @Test("歷史週期:查詢帶結帳日(週期迄日),不含進行中才有的上期延入規則由後端決定")
    func historicalCycleSendsStatementDate() async {
        let (model, repository) = make(card(), transactions: sample)
        await model.load()
        await model.goToPrevious()

        let query = await repository.pageQueries.last
        #expect(query?.cycleStatementDate == day(2026, 12, 15))
        #expect(query?.includePriorDeferred == true)
        #expect(query?.from == day(2026, 11, 16))
        #expect(query?.to == day(2026, 12, 15))
    }

    @Test("還款另列,不計入淨消費")
    func repaymentSeparate() async {
        let rows = sample + [tx("pay", 300, day(2026, 12, 21), type: .income, category: .creditCardRepayment)]
        let (model, _) = make(card(), transactions: rows)
        await model.load()

        #expect(model.summary?.repaymentTotal == Money(300))
        #expect(model.summary?.netSpending == Money(800))
    }

    @Test("沒設結帳日:退回自然月、不送含上期延入,並提示與設定入口")
    func naturalMonthFallback() async {
        let (model, repository) = make(card(statementDay: nil), transactions: sample)
        await model.load()

        #expect(model.cycle.isNaturalMonth)
        #expect(model.cycle.start == day(2026, 12, 1))
        #expect(model.cycle.end == day(2026, 12, 31))
        #expect(model.naturalMonthNotice == "未設定結帳日，以自然月顯示")
        #expect(await repository.pageQueries.first?.includePriorDeferred == false)
        #expect(model.priorDeferred.isEmpty)
    }

    @Test("有結帳日時沒有自然月提示")
    func noNoticeWithStatementDay() {
        let (model, _) = make(card(), transactions: [])
        #expect(model.naturalMonthNotice == nil)
    }

    @Test("脫敏的他人私卡:只列後端給的公帳代墊、加註、不顯示總額")
    func maskedCard() async {
        let (model, _) = make(card(), transactions: sample, isMasked: true)
        await model.load()

        #expect(model.summary == nil)
        #expect(model.maskedNotice == "僅顯示公帳代墊")
        #expect(!model.days.isEmpty)
    }

    @Test("一般卡沒有脫敏加註")
    func unmaskedHasNoNotice() {
        let (model, _) = make(card(), transactions: [])
        #expect(model.maskedNotice == nil)
    }

    @Test("前往記帳:進行中週期帶這張卡、起訖日與含上期延入,沒有結帳日")
    func openLedgerCurrent() async {
        var received: [LedgerFilterRequest] = []
        let (model, _) = make(card(), transactions: sample) { received.append($0) }
        await model.load()
        model.openLedger()

        #expect(received == [LedgerFilterRequest(
            account: AccountChoice(id: AccountID("card"), name: "iOS 測試信用卡"),
            from: day(2026, 12, 16), to: day(2027, 1, 15), includePriorDeferred: true
        )])
    }

    @Test("前往記帳:歷史週期多帶結帳日(週期迄日)")
    func openLedgerHistorical() async {
        var received: [LedgerFilterRequest] = []
        let (model, _) = make(card(), transactions: sample) { received.append($0) }
        await model.load()
        await model.goToPrevious()
        model.openLedger()

        #expect(received.first?.cycleStatementDate == day(2026, 12, 15))
        #expect(received.first?.from == day(2026, 11, 16))
        #expect(received.first?.includePriorDeferred == true)
    }

    @Test("前往記帳:自然月不帶含上期延入")
    func openLedgerNaturalMonth() async {
        var received: [LedgerFilterRequest] = []
        let (model, _) = make(card(statementDay: nil), transactions: sample) { received.append($0) }
        await model.load()
        model.openLedger()

        #expect(received.first?.includePriorDeferred == false)
        #expect(received.first?.cycleStatementDate == nil)
    }

    @Test("標題與 VoiceOver 念出週期範圍;本期加「本期」")
    func titles() {
        let (model, _) = make(card(), transactions: [])
        #expect(model.rangeTitle == "2026年12月16日 ～ 2027年1月15日")
        #expect(model.periodBadge == "本期")
        #expect(model.spokenRange == "結帳週期，2026年12月16日 至 2027年1月15日，本期")
    }
}
