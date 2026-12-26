import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

/// 已結清與報銷單「載入更多」(上游 ADR 0051、#425):模型只用後端的旗標與總數，不自己算;接在後面不重複，失敗不清掉已顯示的資料。
/// 真實回應的解碼(旗標、總數、位移參數)在 `HouseholdTranslationTests`,這裡測模型怎麼用它們。
@MainActor
@Suite("家庭代墊的歷史分頁")
struct HouseholdHistoryPagingTests {
    private let me = InMemoryAuthRepository.Member.sample.user.id
    private let today = CalendarDay(year: 2026, month: 9, day: 28)

    private static func item(_ id: String) -> AdvanceItem {
        AdvanceItem(
            id: TransactionID(id), date: CalendarDay(year: 2026, month: 9, day: 20), category: .dining, note: id,
            amount: Money(100), accountName: "iOS 測試皮夾", accountKind: .cash
        )
    }

    /// 已結清 5 筆、報銷單 3 筆、待報銷 2 筆。
    private static let advance = HouseholdAdvance(
        memberID: InMemoryAuthRepository.Member.sample.user.id, memberName: "小明", totalAdvanced: Money(1000),
        totalReimbursed: Money(800), pendingReimbursement: Money(200),
        advanceItems: [item("p1"), item("p2")],
        reimbursementItems: (1...3).map {
            ReimbursementItem(id: TransactionID("r\($0)"), date: CalendarDay(year: 2026, month: 9, day: 25), amount: Money(100), note: "撥款", accountName: "存款")
        },
        settledItems: (1...5).map { SettledAdvanceItem(item: item("s\($0)"), settlement: .reimbursed(TransactionID("r1"))) }
    )

    private func loaded(pageSize: Int? = 2) async -> (HouseholdModel, InMemoryHouseholdRepository) {
        let repository = InMemoryHouseholdRepository.sample(advances: [Self.advance], historyPageSize: pageSize)
        let model = HouseholdModel(
            repository: repository, accounts: InMemoryAccountRepository.sample(), currentUser: me, dataVersion: DataVersion(),
            locale: Locale(identifier: "zh_Hant_TW"), today: { today }
        )
        await model.load()
        return (model, repository)
    }

    private func mine(_ model: HouseholdModel) throws -> HouseholdAdvance { try #require(model.advance(of: me)) }

    @Test("第一批:後端說還有更多的清單才有「載入更多」,兩個清單各自判斷;標題筆數是後端的總數")
    func moreOnlyWhenBackendSaysSo() async throws {
        let (model, _) = await loaded()
        let advance = try mine(model)

        #expect(advance.settledItems.count == 2)
        #expect(model.canLoadMoreHistory(.settled, of: advance))
        #expect(model.canLoadMoreHistory(.reimbursement, of: advance))
        #expect(advance.settledCount == 5)
        #expect(advance.reimbursementCount == 3)

        let (all, _) = await loaded(pageSize: nil)
        let full = try mine(all)
        #expect(!all.canLoadMoreHistory(.settled, of: full))
        #expect(!all.canLoadMoreHistory(.reimbursement, of: full))
    }

    @Test("載入更多:用已載入的筆數當位移,接在後面不重複,到底後不再顯示;另一個清單不受影響")
    func loadMoreAppends() async throws {
        let (model, repository) = await loaded()

        await model.loadMoreHistory(.settled, of: me)
        #expect(try mine(model).settledItems.map(\.id.rawValue) == ["s1", "s2", "s3", "s4"])
        #expect(try mine(model).reimbursementItems.count == 2, "報銷單沒被動到")
        await model.loadMoreHistory(.settled, of: me)

        let advance = try mine(model)
        #expect(advance.settledItems.map(\.id.rawValue) == ["s1", "s2", "s3", "s4", "s5"])
        #expect(!model.canLoadMoreHistory(.settled, of: advance))
        #expect(model.canLoadMoreHistory(.reimbursement, of: advance))
        #expect(await repository.requestedHistoryOffsets == [0, 2, 4])
        #expect(model.historyLoadState(.settled, of: me) == .idle)
    }

    @Test("待報銷維持全量,載入更多不改變待報銷與後端的統計數字")
    func pendingUntouched() async throws {
        let (model, _) = await loaded()
        let before = try mine(model)

        await model.loadMoreHistory(.reimbursement, of: me)

        let after = try mine(model)
        #expect(after.advanceItems == before.advanceItems)
        #expect(after.pendingReimbursement == before.pendingReimbursement)
        #expect(after.reimbursementItems.count == 3)
        #expect(!model.canLoadMoreHistory(.reimbursement, of: after))
    }

    @Test("載入失敗:顯示錯誤、已顯示的資料不被清掉,重試成功後接在後面")
    func failureKeepsDataAndRetries() async throws {
        let (model, repository) = await loaded()
        await repository.setFailsLaterHistoryPages(true)

        await model.loadMoreHistory(.settled, of: me)

        #expect(model.historyLoadState(.settled, of: me) == .failed("載入失敗"))
        #expect(try mine(model).settledItems.count == 2)
        #expect(model.canLoadMoreHistory(.settled, of: try mine(model)), "仍可重試")
        #expect(model.historyLoadState(.reimbursement, of: me) == .idle, "另一個清單不受影響")

        await repository.setFailsLaterHistoryPages(false)
        await model.loadMoreHistory(.settled, of: me)

        #expect(try mine(model).settledItems.count == 4)
        #expect(model.historyLoadState(.settled, of: me) == .idle)
    }

    @Test("資料異動(解除報銷)後回到第一批最新資料,載入更多的錯誤也清掉")
    func mutationReturnsToFirstPage() async throws {
        let (model, repository) = await loaded()
        await model.loadMoreHistory(.settled, of: me)
        await repository.setFailsLaterHistoryPages(true)
        await model.loadMoreHistory(.settled, of: me)
        await repository.setFailsLaterHistoryPages(false)
        #expect(try mine(model).settledItems.count == 4)

        await model.unlink(try #require(try mine(model).settledItems.first))

        let advance = try mine(model)
        #expect(advance.settledItems.count == 2, "回到第一批")
        #expect(model.historyLoadState(.settled, of: me) == .idle)
        #expect(await repository.requestedHistoryOffsets.last == 0)
    }
}
