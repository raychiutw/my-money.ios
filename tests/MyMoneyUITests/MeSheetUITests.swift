import XCTest

/// 「我的」:姓名與 email、設定、版本(ADR-0004、#84、#178)。
///
/// 外觀的三列打勾在 `AppearanceUITests`,規劃的三個畫面各自的功能在 `RecurringUITests`、
/// `SavingsGoalsUITests`、`ForecastUITests`(它們都從總覽的功能入口進去)。
final class MeSheetUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 「我的」只剩設定:機器人記帳、外觀、登出、版本,沒有「設定｜規劃」分頁選擇器;週期收支、儲蓄目標、現金流預測在總覽的功能入口(#178)。
    @MainActor
    func testMeHasOnlySettingsAndNoPlanningPage() throws {
        let app = launchAndSignIn()
        XCTAssertFalse(app.tabBars.buttons["規劃"].exists, "規劃不該還是 tab")

        app.openMe()
        XCTAssertTrue(app.meSignOut.waitForExistence(timeout: 5), "「我的」沒有顯示設定")
        XCTAssertTrue(app.buttons["me.bot"].exists, "設定沒有機器人記帳")
        XCTAssertFalse(app.buttons["me.household"].exists, "家庭已經升為 tab,設定不該還有它的入口")
        XCTAssertFalse(app.segmentedControls["me.page"].exists || app.buttons["me.page"].exists, "「我的」不該還有分頁選擇器")
        for item in ["週期收支", "儲蓄目標", "現金流預測"] {
            XCTAssertFalse(app.buttons[item].exists, "「我的」不該還有規劃的項目「\(item)」")
        }

        app.buttons["me.close"].tap()
        XCTAssertTrue(app.buttons["me.signOut"].waitForNonExistence(timeout: 5), "「我的」沒有關閉")
        for id in ["recurring", "goals", "forecast"] {
            XCTAssertTrue(
                ScrollSupport.revealFully(app.buttons["home.entry.\(id)"], in: app), "總覽的功能入口缺少「\(id)」(規劃搬到這裡)"
            )
        }
    }

    /// 「我的」→「常用記帳選項」(#414):一列顯示筆數,點了 push 進管理頁(有返回鈕、沒有第二層 sheet 的 ✕),刪一筆後返回,筆數跟著變。
    @MainActor
    func testQuickPresetsRowPushesManagerAndCountFollows() throws {
        let app = launchAndSignIn()
        app.openMe()
        let row = app.buttons["me.quickPresets"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "「我的」沒有「常用記帳選項」一列")
        XCTAssertTrue(row.label.hasPrefix("常用記帳選項,"), "VoiceOver 念法不對:\(row.label)")
        let before = row.label
        row.tap()

        XCTAssertTrue(app.buttons["quickPresetsManager.row.preset-coffee"].waitForExistence(timeout: 5), "管理頁沒有列出範例選項")
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].exists || app.navigationBars.buttons.firstMatch.exists, "push 進來的管理頁沒有返回鈕")
        XCTAssertFalse(app.buttons["關閉"].exists && app.buttons["quickPresetsManager.row.preset-coffee"].exists && app.buttons["me.close"].exists == false, "管理頁不該是疊上去的第二層 sheet")

        let coffee = app.buttons["quickPresetsManager.row.preset-coffee"]
        coffee.swipeLeft()
        app.buttons["刪除"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["確定要刪除「早餐咖啡」嗎？已建立的收支明細不受影響。"].waitForExistence(timeout: 3), "沒有先確認就刪除")
        app.alerts.buttons["刪除"].tap()
        XCTAssertTrue(coffee.waitForNonExistence(timeout: 5), "刪除之後那一列還在")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertNotEqual(row.label, before, "刪除之後筆數沒有更新")
    }

    /// 設定底部顯示「版本 版號（build）」。
    @MainActor
    func testSettingsShowsTheVersion() throws {
        let app = launchAndSignIn()

        app.openMe()
        XCTAssertTrue(app.meSignOut.waitForExistence(timeout: 5))
        let version = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "版本 ")).firstMatch
        // 設定多了 App 鎖一列(#299),版本在更下面(惰性清單):捲到它。
        for _ in 0..<5 where !version.exists { app.swipeUp() }
        XCTAssertTrue(version.waitForExistence(timeout: 3), "設定底部沒有版本文字")
        XCTAssertTrue(version.label.contains("（") && version.label.hasSuffix("）"), "版本文字沒有 build 號:\(version.label)")
    }

    @MainActor
    private func launchAndSignIn() -> XCUIApplication {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        return app
    }
}
