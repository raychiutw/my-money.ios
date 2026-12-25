import XCTest

/// 導覽外殼(#410):五個 tab 首頁都有大標題,往上捲時收成導覽列的小標題;工具列只有篩選、記一筆(同一組玻璃)與頭像。
/// 取代 #205 的「頂端遮罩」驗收(`TopMaskUITests`):遮罩與關掉捲動邊緣效果已移除,交給系統的捲動邊緣效果。
final class NavigationShellUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private let tabs = ["總覽", "記帳", "統計", "帳戶", "家庭"]

    /// 五個 tab 首頁:導覽列裡有跟 tab 同名的標題文字,工具列的頭像仍在。
    @MainActor
    func testEveryTabRootShowsItsLargeTitle() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        for tab in tabs {
            app.tabBars.buttons[tab].tap()
            let title = app.navigationBars[tab].staticTexts[tab]
            XCTAssertTrue(title.waitForExistence(timeout: 5), "「\(tab)」首頁沒有顯示標題")
            XCTAssertTrue(app.buttons["toolbar.me"].exists, "「\(tab)」首頁的工具列沒有頭像")
        }
    }

    /// 往上捲之後工具列按鈕還在、點得到(沒有被遮罩或標題蓋住)。
    @MainActor
    func testToolbarStaysReachableAfterScrolling() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        for tab in ["記帳", "統計"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.navigationBars[tab].staticTexts[tab].waitForExistence(timeout: 5))
            for _ in 0..<4 { ScrollSupport.nudge(app, by: 120) }
            XCTAssertTrue(app.buttons["toolbar.me"].isHittable, "「\(tab)」捲動後頭像點不到")
        }
    }

    /// 記帳頁的搜尋欄在大標題下方、隨內容捲走(#411):預設收起,往下拉才出現;往上捲就收回去。
    @MainActor
    func testLedgerSearchFieldScrollsAwayWithContent() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        app.tabBars.buttons["記帳"].tap()
        XCTAssertTrue(app.navigationBars["記帳"].staticTexts["記帳"].waitForExistence(timeout: 5))
        let search = app.searchFields.firstMatch
        for _ in 0..<5 where !(search.exists && search.isHittable) { app.swipeDown() }
        XCTAssertTrue(search.isHittable, "往下拉之後看不到搜尋欄")
        for _ in 0..<4 { ScrollSupport.nudge(app, by: 160) }
        XCTAssertFalse(search.exists && search.isHittable, "往上捲之後搜尋欄還釘在畫面上")
    }
}
