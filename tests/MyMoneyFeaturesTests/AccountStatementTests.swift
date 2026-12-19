import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("帳戶月度明細")
struct AccountStatementTests {
    private let me = InMemoryAuthRepository.Member.sample.user.id
    private let mei = UserID("sample-mei")
    private let fixedToday = CalendarDay(year: 2026, month: 10, day: 15)

    private func makeTransaction(
        id: String,
        account: BankAccount = SampleAccounts.savings,
        type: TransactionType = .expense,
        category: TransactionCategory = .dining,
        amount: Int = 120,
        note: String = "午餐",
        date: CalendarDay,
        isShared: Bool = true,
        recorderID: UserID? = nil,
        recorderName: String? = "小美",
        balanceAfter: Int? = nil
    ) -> Transaction {
        Transaction(
            id: TransactionID(id),
            accountID: account.id,
            accountName: account.name,
            type: type,
            category: category,
            amount: Money(Decimal(amount)),
            note: note,
            date: date,
            isShared: isShared,
            recorderName: recorderName,
            recorderID: recorderID ?? me,
            balanceAfter: balanceAfter.map { Money(Decimal($0)) }
        )
    }

    private func makeDetail(
        account: Account = .bank(SampleAccounts.savings),
        accounts: [Account] = [.bank(SampleAccounts.savings), .cash(SampleAccounts.wallet)],
        transactions: [Transaction] = [],
        dataVersion: DataVersion = DataVersion(),
        onOpenTransactions: (@MainActor () -> Void)? = nil
    ) async -> (AccountDetailModel, InMemoryTransactionRepository, InMemoryAccountRepository) {
        let accountRepo = InMemoryAccountRepository(accounts: accounts, summary: SampleAccounts.summary)
        let txRepo = InMemoryTransactionRepository(transactions: transactions)
        let context = SessionContext(
            dataVersion: dataVersion, defaults: UserDefaults.isolated(),
            locale: Locale(identifier: "zh_Hant_TW"), today: { self.fixedToday }, userID: me
        )
        let accountsModel = AccountsModel(
            repository: accountRepo, transactions: txRepo, currentUser: me, context: context
        )
        await accountsModel.load()
        let detail = accountsModel.makeAccountDetail(for: account, onOpenTransactions: onOpenTransactions)
        return (detail, txRepo, accountRepo)
    }

    @Test("初始載入預設為台灣時間本月，以 scope=all、accountID、整月起迄日與 limit 100 並行載入分頁與小計")
    func initialLoadFetchesCurrentMonthStatement() async throws {
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let oct15 = CalendarDay(year: 2026, month: 10, day: 15)
        let sep20 = CalendarDay(year: 2026, month: 9, day: 20)
        let txs = [
            makeTransaction(id: "income", type: .income, category: .salary, amount: 45000, note: "薪水", date: oct10, balanceAfter: 55000),
            makeTransaction(id: "expense", type: .expense, category: .dining, amount: 300, note: "晚餐", date: oct15, balanceAfter: 54700),
            makeTransaction(id: "other-month", type: .expense, category: .dining, amount: 999, note: "上個月", date: sep20),
            Transaction(
                id: TransactionID("other-account"), accountID: SampleAccounts.wallet.id, accountName: SampleAccounts.wallet.name,
                type: .expense, category: .dining, amount: Money(500), note: "別的帳戶", date: oct15, isShared: false,
                recorderName: nil
            ),
        ]
        let (detail, txRepo, _) = await makeDetail(transactions: txs)

        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 10))
        #expect(detail.currentMonth == CalendarMonth(year: 2026, month: 10))
        #expect(!detail.canGoToNextMonth)

        await detail.refreshIfStale()

        #expect(detail.statementPhase == .loaded)
        #expect(detail.statementTotalIncome == Money(45000))
        #expect(detail.statementTotalExpense == Money(300))
        #expect(detail.statementNet == Money(44700))
        #expect(detail.statementCount == 2)
        #expect(detail.statementDays.map(\.date) == [oct15, oct10])

        let firstRow = try #require(detail.statementDays.first?.transactions.first)
        let content = detail.content(of: firstRow)
        #expect(content.balanceText == "餘額 $54,700")
        #expect(content.spokenRecorder == nil, "自己記的收支 VoiceOver 不念記帳人")

        let pageReqs = await txRepo.pageRequests
        let summaryReqs = await txRepo.summaryRequests
        #expect(pageReqs.count == 1)
        #expect(summaryReqs.count == 1)
        let expectedQuery = TransactionQuery(
            scope: .all,
            from: CalendarDay(year: 2026, month: 10, day: 1),
            to: CalendarDay(year: 2026, month: 10, day: 31),
            accountID: SampleAccounts.savings.id
        )
        #expect(pageReqs.first?.query == expectedQuery)
        #expect(pageReqs.first?.cursor == nil)
        #expect(pageReqs.first?.limit == 100)
        #expect(summaryReqs.first == expectedQuery)
    }

    @Test("切換上下月與指定月份；不允許切到未來月份")
    func switchMonthsAndBlockFutureMonth() async {
        let sep05 = CalendarDay(year: 2026, month: 9, day: 5)
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let txs = [
            makeTransaction(id: "sep", amount: 250, note: "九月", date: sep05),
            makeTransaction(id: "oct", amount: 120, note: "十月", date: oct10),
        ]
        let (detail, txRepo, _) = await makeDetail(transactions: txs)
        await detail.refreshIfStale()

        // 嘗試切到未來月份：無效，不發新請求
        await detail.selectMonth(CalendarMonth(year: 2026, month: 11))
        await detail.goToNextMonth()
        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 10))
        #expect(await txRepo.pageRequests.count == 1)

        // 切到上個月（9 月）
        await detail.goToPreviousMonth()
        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 9))
        #expect(detail.canGoToNextMonth)
        #expect(detail.statementCount == 1)
        #expect(detail.statementTotalExpense == Money(250))

        let sepReq = await txRepo.pageRequests.last
        #expect(sepReq?.query.from == CalendarDay(year: 2026, month: 9, day: 1))
        #expect(sepReq?.query.to == CalendarDay(year: 2026, month: 9, day: 30))

        // 切回下個月（10 月）
        await detail.goToNextMonth()
        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 10))
        #expect(!detail.canGoToNextMonth)
        #expect(detail.statementTotalExpense == Money(120))
    }

    @Test("快速切換月份時，較晚回來的舊月份結果不會覆蓋新月份")
    func staleMonthResponseIsDiscarded() async {
        let sep05 = CalendarDay(year: 2026, month: 9, day: 5)
        let aug05 = CalendarDay(year: 2026, month: 8, day: 5)
        let txs = [
            makeTransaction(id: "sep", amount: 900, note: "九月", date: sep05),
            makeTransaction(id: "aug", amount: 800, note: "八月", date: aug05),
        ]
        let (detail, txRepo, _) = await makeDetail(transactions: txs)
        await detail.refreshIfStale()

        let gate = Gate()
        await txRepo.holdNextQuery(at: gate)

        let slowSep = Task { await detail.selectMonth(CalendarMonth(year: 2026, month: 9)) }
        await gate.waitUntilReached()

        // 9 月還沒回來就切去 8 月
        await detail.selectMonth(CalendarMonth(year: 2026, month: 8))
        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 8))
        #expect(detail.statementTotalExpense == Money(800))

        // 放行舊的 9 月回應，不應該覆蓋 8 月的結果
        await gate.open()
        await slowSep.value
        #expect(detail.selectedMonth == CalendarMonth(year: 2026, month: 8))
        #expect(detail.statementTotalExpense == Money(800))
    }

    @Test("超過單頁 100 筆時可分頁載入更多明細，載入中狀態可觀察，失敗保留已載入並可重試")
    func loadMorePaginationAndRetry() async {
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let txs = (1...125).map { index in
            makeTransaction(id: "tx-\(index)", amount: 10, note: "筆數 \(index)", date: oct10)
        }
        let (detail, txRepo, _) = await makeDetail(transactions: txs)
        await detail.refreshIfStale()

        #expect(detail.statementCount == 125)
        #expect(detail.statementDays.flatMap(\.transactions).count == 100)
        #expect(detail.canLoadMoreStatement)
        #expect(!detail.isLoadingMoreStatement)
        #expect(detail.statementLoadMoreError == nil)

        // 先模擬載入更多失敗：已載入的 100 筆保留，仍可重試
        await txRepo.fail(with: .rejected("暫時無法載入"))
        await detail.loadMoreStatement()
        #expect(detail.statementDays.flatMap(\.transactions).count == 100)
        #expect(detail.canLoadMoreStatement)
        #expect(detail.statementLoadMoreError == "暫時無法載入")

        // 恢復正常並用 Gate 觀察載入中狀態
        await txRepo.clearFailure()
        let gate = Gate()
        await txRepo.holdNextQuery(at: gate)

        let loadMoreTask = Task { await detail.loadMoreStatement() }
        await gate.waitUntilReached()
        #expect(detail.isLoadingMoreStatement)
        #expect(detail.statementLoadMoreError == nil)

        await gate.open()
        await loadMoreTask.value

        #expect(!detail.isLoadingMoreStatement)
        #expect(detail.statementDays.flatMap(\.transactions).count == 125)
        #expect(!detail.canLoadMoreStatement)
        let lastReq = await txRepo.pageRequests.last
        #expect(lastReq?.cursor == "100")
        #expect(lastReq?.limit == 100)
    }

    @Test("載入失敗進入失敗狀態，重試後成功載入")
    func loadFailureAndRetry() async {
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let txs = [makeTransaction(id: "t1", amount: 500, note: "採買", date: oct10)]
        let (detail, txRepo, _) = await makeDetail(transactions: txs)

        await txRepo.fail(with: .rejected("伺服器忙碌"))
        await detail.refreshIfStale()
        #expect(detail.statementPhase == .failed("伺服器忙碌"))

        await txRepo.clearFailure()
        await detail.loadStatement()
        #expect(detail.statementPhase == .loaded)
        #expect(detail.statementCount == 1)
    }

    @Test("資料版本更新後 refreshIfStale 同步重載帳戶與月度明細")
    func dataVersionBumpReloadsStatement() async throws {
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let dataVersion = DataVersion()
        let (detail, txRepo, _) = await makeDetail(transactions: [], dataVersion: dataVersion)
        await detail.refreshIfStale()
        #expect(detail.statementCount == 0)

        try await txRepo.create(TransactionDraft(
            accountID: SampleAccounts.savings.id, type: .expense, category: .dining,
            amount: Money(180), note: "新記的", date: oct10, isShared: true
        ))
        dataVersion.bump()
        await detail.refreshIfStale()

        #expect(detail.statementCount == 1)
        #expect(detail.statementTotalExpense == Money(180))
    }

    @Test("現金與預留金子帳戶皆可查詢各自的帳戶月度明細")
    func cashAndReserveSubAccountStatements() async {
        let oct10 = CalendarDay(year: 2026, month: 10, day: 10)
        let reserve = BankAccount(
            id: AccountID("reserve-1"), name: "年度保險預留", colorHex: "#7C3AED",
            balance: Money(12000), isJointFund: false, ownerID: me,
            isReserve: true, parentAccountID: SampleAccounts.savings.id
        )
        let txs = [
            Transaction(
                id: TransactionID("cash-tx"), accountID: SampleAccounts.wallet.id, accountName: SampleAccounts.wallet.name,
                type: .expense, category: .dining, amount: Money(85), note: "早餐", date: oct10, isShared: false,
                recorderName: "Ray", recorderID: me
            ),
            makeTransaction(id: "reserve-tx", account: reserve, type: .income, category: .internalTransfer, amount: 3000, note: "轉入預留", date: oct10),
        ]

        let (cashDetail, _, _) = await makeDetail(
            account: .cash(SampleAccounts.wallet),
            accounts: [.cash(SampleAccounts.wallet), .bank(SampleAccounts.savings), .bank(reserve)],
            transactions: txs
        )
        await cashDetail.refreshIfStale()
        #expect(cashDetail.statementCount == 1)
        #expect(cashDetail.statementTotalExpense == Money(85))

        let (reserveDetail, _, _) = await makeDetail(
            account: .bank(reserve),
            accounts: [.cash(SampleAccounts.wallet), .bank(SampleAccounts.savings), .bank(reserve)],
            transactions: txs
        )
        await reserveDetail.refreshIfStale()
        #expect(reserveDetail.statementCount == 1)
        #expect(reserveDetail.statementTotalIncome == Money(3000))
    }

    @Test("前往收支明細回呼：有注入時 canOpenTransactions 為 true 並可觸發")
    func openTransactionsCallback() async {
        var opened = false
        let (withCallback, _, _) = await makeDetail(onOpenTransactions: { opened = true })
        #expect(withCallback.canOpenTransactions)
        withCallback.openTransactions()
        #expect(opened)

        let (withoutCallback, _, _) = await makeDetail(onOpenTransactions: nil)
        #expect(!withoutCallback.canOpenTransactions)
    }
}
