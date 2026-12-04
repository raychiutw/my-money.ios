import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 週期收支的本期已繳(上游 ADR 0047、#376):後端判斷已繳(記帳自動比對或手動標記)，iOS 只顯示與送出標記。
@MainActor
@Suite("週期收支的本期已繳")
struct RecurringSettlementTests {
    private let today = CalendarDay(year: 2026, month: 9, day: 28)
    private let me = InMemoryAuthRepository.Member.sample.user.id

    private func loaded(
        _ repository: InMemoryRecurringRepository = .sample(includesFamilyEntries: true),
        role: HouseholdRole? = nil,
        dataVersion: DataVersion = DataVersion()
    ) async -> (RecurringModel, InMemoryRecurringRepository) {
        let model = RecurringModel(
            repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: dataVersion,
            permissions: role.map { PermissionsModel(userID: me, role: $0) }, defaults: .isolated(), today: { today }
        )
        await model.load()
        return (model, repository)
    }

    private func item(_ name: String, in model: RecurringModel) throws -> RecurringItem {
        try #require(model.items.first { $0.name == name })
    }

    @Test("標記本期已繳：帶台灣時間的本月;成功後重抓、資料版本遞增(預測當月那一筆也是已繳)")
    func settle() async throws {
        let dataVersion = DataVersion()
        let (model, repository) = await loaded(dataVersion: dataVersion)
        let rent = try item("房租", in: model)
        #expect(model.settleActionTitle(for: rent) == "標記本期已繳")
        #expect(model.settlementText(for: rent) == nil)

        await model.toggleSettled(rent)

        #expect(await repository.settleRequests == [.init(id: rent.id, settled: true, month: CalendarMonth(year: 2026, month: 9))])
        #expect(dataVersion.value == 1)
        #expect(model.settlementText(for: rent) == "本期已繳・已豁免預留")
        #expect(model.settleActionTitle(for: rent) == "取消本期已繳")

        await model.toggleSettled(rent)
        #expect(await repository.settleRequests.last?.settled == false)
        #expect(model.settlementText(for: rent) == nil)
    }

    @Test("來源是記帳自動比對時寫「記帳自動匹配」;週期收入寫「本期已入帳」")
    func sourceTexts() async throws {
        let repository = InMemoryRecurringRepository.sample()
        await repository.setSettlement(
            RecurringSettlement(isSettled: true, source: .transaction, settledAmount: Money(12000), monthlyShare: Money(12000)),
            for: RecurringItemID("sample-rent")
        )
        await repository.setSettlement(
            RecurringSettlement(isSettled: true, source: .manual, settledAmount: Money(45000), monthlyShare: Money(45000)),
            for: RecurringItemID("sample-salary")
        )
        let (model, _) = await loaded(repository)

        #expect(model.settlementText(for: try item("房租", in: model)) == "本期已繳・記帳自動匹配")
        let salary = try item("薪水", in: model)
        #expect(model.settlementText(for: salary) == "本期已入帳")
        #expect(model.settleActionTitle(for: salary) == "取消本期已入帳")
    }

    @Test("每週項目本月只繳了一部分：寫本月已繳金額與上限(後端的 monthly_share)")
    func weeklyPartial() async throws {
        let breakfast = RecurringItem(
            id: RecurringItemID("weekly"), name: "早餐", type: .expense, amount: Money(700), cycle: .weekly, dayOfCycle: 5,
            accountID: nil, accountName: nil
        )
        let repository = InMemoryRecurringRepository(items: [breakfast])
        await repository.setSettlement(
            RecurringSettlement(isSettled: false, source: .transaction, settledAmount: Money(1400), monthlyShare: Money(2800)),
            for: breakfast.id
        )
        let (model, _) = await loaded(repository)

        #expect(model.settlementText(for: breakfast) == "本月已繳 $1,400／$2,800")
        #expect(model.amortizationText(for: breakfast) == "$2,800／月", "換算每月平均用後端的 monthly_share")
    }

    @Test("送出期間那一項停用;後端拒絕時照顯示訊息，資料版本不變")
    func submittingAndFailure() async throws {
        let dataVersion = DataVersion()
        let (model, repository) = await loaded(dataVersion: dataVersion)
        let rent = try item("房租", in: model)
        let gate = Gate()
        await repository.holdSettling(at: gate)

        let task = Task { await model.toggleSettled(rent) }
        await gate.waitUntilReached()
        #expect(model.isSettling(rent))
        await repository.fail(with: .rejected("權限不足：個人私帳週期項目僅限建立者本人標記已繳"))
        await gate.open()
        await task.value

        #expect(!model.isSettling(rent))
        #expect(model.alertMessage == "權限不足：個人私帳週期項目僅限建立者本人標記已繳")
        #expect(dataVersion.value == 0)
    }

    @Test("不能改的項目(家人建立的家庭公帳，自己不是家庭管理員)沒有標記已繳")
    func permission() async throws {
        let (member, _) = await loaded(role: .member)
        #expect(!member.canSettle(try item("網路費", in: member)))
        #expect(member.canSettle(try item("房租", in: member)))

        let (admin, _) = await loaded(role: .admin)
        #expect(admin.canSettle(try item("網路費", in: admin)))
    }
}
