import XCTest

/// 每個 tab 主頁面右上角的頭像按鈕(ADR-0004、#83)。規劃在 #84 移出 tab,家庭在 #85 升為 tab。
///
/// 範例帳號的姓名是「小明」(MyMoneyTestSupport 的 `InMemoryAuthRepository.Member.sample`)。
final class MeButtonUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 依序切到每個 tab:主頁面右上角都有頭像按鈕，點了打開同一個「我的」，關閉後回到原本的 tab。
    @MainActor
    func testEveryTabRootOpensAndClosesTheSameSheet() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        for tab in ["總覽", "記帳", "帳戶", "家庭", "統計"] {
            app.tabBars.buttons[tab].tap()
            let me = app.buttons["toolbar.me"]
            XCTAssertTrue(me.waitForExistence(timeout: 5), "「\(tab)」主頁面右上角沒有頭像按鈕")

            me.tap()
            XCTAssertTrue(app.meSignOut.waitForExistence(timeout: 5), "在「\(tab)」點頭像沒有打開「我的」")

            app.buttons["me.close"].tap()
            XCTAssertTrue(app.buttons["me.signOut"].waitForNonExistence(timeout: 5), "在「\(tab)」關閉之後「我的」還在")
            XCTAssertTrue(app.tabBars.buttons[tab].isSelected, "關閉「我的」之後沒有回到「\(tab)」")
        }
    }

    /// 刪除帳號(#250):「我的」最下面的紅字列，先確認(說明無法復原)，確認後回到未登入。取消則留在原地。
    /// 第二次登入讓它失敗，才停在未登入畫面(「重試」)看得到(#356)。
    @MainActor
    func testDeleteAccountAsksForConfirmationThenReturnsToLogin() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingSignInResults", "ok,fail"], signedIn: true)
        app.openMe()
        let delete = app.buttons["me.deleteAccount"]
        XCTAssertTrue(ScrollSupport.revealFully(delete, in: app, inSheet: true), "「我的」沒有「刪除帳號」")
        delete.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "無法復原")).firstMatch.waitForExistence(timeout: 5), "沒有先確認就刪除")
        app.buttons["刪除"].firstMatch.tap()
        XCTAssertTrue(app.buttons["login.retry"].waitForExistence(timeout: 10), "刪除後沒有回到未登入")
    }

    /// 五個 tab 的首頁有大標題、沒有副標題(#410 取代 #108 / ADR-0006 的「不顯示標題」):標題文字就是 tab 名稱。
    @MainActor
    func testTabRootsShowOnlyTheTabNameAsTitle() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        for tab in ["總覽", "記帳", "帳戶", "家庭", "統計"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.buttons["toolbar.me"].waitForExistence(timeout: 5), "「\(tab)」主頁面沒有出現")

            let titles = app.navigationBars.staticTexts
            XCTAssertEqual(
                titles.allElementsBoundByIndex.map(\.label), [tab],
                "「\(tab)」主頁面的導覽列應該只有大標題,沒有副標題或其他文字"
            )
        }
    }

    /// VoiceOver 念「我的，姓名」。頭像上的字是姓名的第一個字，這個規則由 `AvatarInitialTests` 驗證
    /// (工具列按鈕會把裡面的字併進按鈕的 label,UI 測試查不到單獨的文字)。
    @MainActor
    func testAvatarIsLabelledForVoiceOver() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        let me = app.buttons["toolbar.me"]
        XCTAssertTrue(me.waitForExistence(timeout: 5), "總覽沒有頭像按鈕")
        XCTAssertEqual(me.label, "我的，小明", "頭像按鈕的 VoiceOver 標籤不對")
    }

}
