import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 一年內週期準備金池與預留不足往後平攤追補(上游 ADR 0047、0048、#378):數字全是後端的值。
@MainActor
@Suite("週期收支的準備金池")
struct RecurringReservePoolTests {
    private let insuranceID = RecurringItemID("sample-insurance")

    private func loaded(pool: RecurringReservePool?, insurance: RecurringSettlement? = nil) async -> RecurringModel {
        let repository = InMemoryRecurringRepository.sample()
        await repository.setPool(pool)
        if let insurance { await repository.setSettlement(insurance, for: insuranceID) }
        let model = RecurringModel(
            repository: repository, accounts: InMemoryAccountRepository.sample(), dataVersion: DataVersion(), defaults: .isolated()
        )
        await model.load()
        return model
    }

    private let shortfall = RecurringReservePool(
        baseRemainingMonthlyExpense: Money(14000), remainingMonthlyExpense: Money(24000), catchupMonthlyAdd: Money(10000),
        accumulatedSinkingFund: Money(22000), actualReserveBalance: .zero, reserveShortfall: Money(20000),
        annualTotalExpense: Money(168000), annualSettledExpense: Money(12000), annualRemainingExpense: Money(156000)
    )

    private func insurance(
        baseRemaining: Int? = 2000, catchup: Int, shortfall: Int, remaining: Int, settled: Bool = false
    ) -> RecurringSettlement {
        RecurringSettlement(
            isSettled: settled, source: settled ? .manual : nil, settledAmount: .zero, monthlyShare: Money(2000),
            baseRemainingMonthlyShare: baseRemaining.map { Money(Decimal($0)) },
            remainingMonthlyShare: Money(Decimal(remaining)),
            sinkingFund: RecurringSinkingFund(
                accumulatedMonths: 11, accumulatedFund: Money(22000), shortfall: Money(Decimal(shortfall)),
                catchupMonthlyAdd: Money(Decimal(catchup)), remainingMonthsToDue: 2
            )
        )
    }

    @Test("摘要：本月預留是主數字，不足平攤大於 0 才列且用警示色，另列每月平均、一年內總額／已繳／尚待支付、預留金已存與缺口")
    func summary() async throws {
        let model = await loaded(pool: shortfall)

        #expect(model.reservePool?.baseRemainingMonthlyExpense == Money(14000))
        #expect(model.reservePoolRows.map(\.title) == [
            "不足平攤", "每月平均", "一年內週期支出", "已繳", "尚待支付", "預留金帳戶已存", "預留缺口",
        ])
        let catchupRow = try #require(model.reservePoolRows.first { $0.title == "不足平攤" })
        #expect(catchupRow.amount == Money(10000))
        #expect(catchupRow.isWarning)
        #expect(model.reservePoolRows.first { $0.title == "預留缺口" }?.isWarning == true)
    }

    @Test("沒有不足平攤與缺口時不列那兩項;舊的後端沒有準備金池")
    func withoutShortfall() async {
        let enough = RecurringReservePool(
            baseRemainingMonthlyExpense: Money(14000), remainingMonthlyExpense: Money(14000), catchupMonthlyAdd: .zero,
            accumulatedSinkingFund: Money(22000), actualReserveBalance: Money(30000), reserveShortfall: .zero,
            annualTotalExpense: Money(168000), annualSettledExpense: .zero, annualRemainingExpense: Money(168000)
        )
        let model = await loaded(pool: enough)
        #expect(!model.reservePoolRows.contains { $0.title == "不足平攤" || $0.title == "預留缺口" })

        let old = await loaded(pool: nil)
        #expect(old.reservePool == nil)
        #expect(old.reservePoolRows.isEmpty)
    }

    @Test("長週期項目：應留準備金、本月預留，以及大於 0 時的不足平攤")
    func longCycleNotes() async throws {
        let model = await loaded(pool: shortfall, insurance: insurance(baseRemaining: 2000, catchup: 10000, shortfall: 20000, remaining: 12000))
        let item = try #require(model.items.first { $0.id == insuranceID })

        #expect(model.reserveNotes(for: item) == [
            "應留準備金 $22,000(已累 11 個月)",
            "本月預留 $2,000",
            "不足平攤 $10,000(缺口 $20,000・平攤 2 個月)",
        ])
    }

    @Test("舊回應沒有 baseRemainingMonthlyShare 時安全 fallback 出本月預留")
    func longCycleNotesLegacyFallback() async throws {
        let model = await loaded(pool: shortfall, insurance: insurance(baseRemaining: nil, catchup: 10000, shortfall: 20000, remaining: 12000))
        let item = try #require(model.items.first { $0.id == insuranceID })

        #expect(model.reserveNotes(for: item) == [
            "應留準備金 $22,000(已累 11 個月)",
            "本月預留 $2,000",
            "不足平攤 $10,000(缺口 $20,000・平攤 2 個月)",
        ])
    }

    @Test("沒有不足平攤時只列應留準備金與本月預留;已繳或每月項目沒有準備金提示")
    func notesWithoutCatchup() async throws {
        let model = await loaded(pool: shortfall, insurance: insurance(baseRemaining: 2000, catchup: 0, shortfall: 0, remaining: 2000))
        let item = try #require(model.items.first { $0.id == insuranceID })
        #expect(model.reserveNotes(for: item) == [
            "應留準備金 $22,000(已累 11 個月)",
            "本月預留 $2,000",
        ])

        let rent = try #require(model.items.first { $0.name == "房租" })
        #expect(model.reserveNotes(for: rent).isEmpty)

        let settled = await loaded(pool: shortfall, insurance: insurance(baseRemaining: 0, catchup: 10000, shortfall: 20000, remaining: 0, settled: true))
        #expect(settled.reserveNotes(for: item).isEmpty)
    }
}
