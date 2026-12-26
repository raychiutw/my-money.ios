import XCTest

/// 信用卡「本期明細」(#422):信用卡詳細頁 → 本期明細 → 前往記帳。資料來自 MyMoneyTestSupport(不連網路)。
final class CreditCardCycleUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 詳細頁的「本期明細」進到結帳週期檢視(週期範圍、摘要),「前往記帳」切到記帳頁並顯示可關閉的「含上期延入」標籤。
    @MainActor
    func testCycleStatementOpensLedgerWithPriorDeferredTag() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        app.tabBars.buttons["帳戶"].tap()
        let row = app.buttons["accounts.card.sample-card"]
        XCTAssertTrue(ScrollSupport.revealFully(row, in: app), "帳戶頁沒有信用卡")
        row.tap()
        XCTAssertTrue(app.navigationBars["iOS 測試信用卡"].waitForExistence(timeout: 3), "沒有進入詳細頁")

        let entry = app.buttons["cardDetail.cycleStatement"]
        XCTAssertTrue(ScrollSupport.revealFully(entry, in: app), "詳細頁沒有「本期明細」")
        entry.tap()

        XCTAssertTrue(app.otherElements["cardCycle.title"].waitForExistence(timeout: 5) || app.staticTexts["cardCycle.title"].waitForExistence(timeout: 1), "沒有週期範圍")
        XCTAssertTrue(app.buttons["cardCycle.previous"].exists, "沒有上一期")
        XCTAssertFalse(app.buttons["cardCycle.next"].isEnabled, "進行中的週期不能再往後")
        XCTAssertTrue(app.otherElements["cardCycle.summary"].waitForExistence(timeout: 5) || app.staticTexts["週期淨消費"].exists, "沒有摘要")

        let open = app.buttons["cardCycle.openLedger"]
        XCTAssertTrue(ScrollSupport.revealFully(open, in: app), "沒有前往記帳")
        open.tap()

        XCTAssertTrue(app.buttons["transactions.priorDeferredTag"].waitForExistence(timeout: 5), "記帳頁沒有「含上期延入」標籤")
    }
}
