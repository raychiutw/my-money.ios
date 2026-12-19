import XCTest

/// 「我的」 → 帳號安全(#338)。資料來自 MyMoneyTestSupport 的 `InMemoryAccountSecurityRepository.sample()`(不連網路):
/// 這支 iPhone 與一台「Chrome · macOS」。
final class AccountSecurityUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 清單標出這台裝置;登出其他裝置先確認,之後只剩這台;修改密碼成功後提示其他裝置已登出。
    @MainActor
    func testSignOutOtherDevicesAndChangePassword() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        app.openMe()
        app.buttons["me.accountSecurity"].tap()
        XCTAssertTrue(element(in: app, labelContaining: "Chrome · macOS").waitForExistence(timeout: 5), "沒有看到其他登入裝置")
        XCTAssertTrue(element(in: app, labelContaining: "這台裝置").exists, "沒有標出這台裝置")

        app.buttons["security.signOutOthers"].tap()
        let confirm = app.buttons["登出"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "登出其他所有裝置沒有先確認")
        confirm.tap()
        XCTAssertTrue(
            element(in: app, labelContaining: "Chrome · macOS").waitForNonExistence(timeout: 5), "登出其他裝置後清單還有那台"
        )
        XCTAssertFalse(app.buttons["security.signOutOthers"].isEnabled, "只剩這台時「登出其他所有裝置」應該停用")

        let current = app.secureTextFields["security.currentPassword"]
        XCTAssertTrue(ScrollSupport.revealFully(current, in: app, inSheet: true), "找不到目前密碼欄位")
        current.tap()
        current.typeText("old-secret")
        let new = app.secureTextFields["security.newPassword"]
        new.tap()
        new.typeText("12345")
        XCTAssertFalse(app.buttons["security.changePassword"].isEnabled, "新密碼不到 6 個字元不能送出")
        new.typeText("6")
        app.buttons["security.changePassword"].tap()
        // 提示在清單最底的 footer,收起鍵盤後可能在畫面外、還沒建立,先捲出來。
        let changed = app.staticTexts["security.passwordChanged"]
        XCTAssertTrue(ScrollSupport.revealFully(changed, in: app, inSheet: true), "修改密碼後沒有出現提示")
        XCTAssertTrue(changed.label.contains("其他裝置已登出"), "提示沒說其他裝置已登出:\(changed.label)")
    }

    /// 第三方存取(#404):整合列出帳號登入(MCP OAuth)與存取權杖(PAT);新增 PAT 後未按複製即離開會攔截確認。
    @MainActor
    func testThirdPartyAccessAndPATUncopiedLeaveGuard() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        app.openMe()
        app.buttons["me.accountSecurity"].tap()
        XCTAssertTrue(element(in: app, labelContaining: "Chrome · macOS").waitForExistence(timeout: 5), "沒有看到第一方登入裝置")
        XCTAssertFalse(element(in: app, labelContaining: "Claude").exists, "第三方應用程式不應出現在登入裝置")

        let thirdPartyRow = app.buttons["security.thirdPartyAccess"]
        XCTAssertTrue(ScrollSupport.revealFully(thirdPartyRow, in: app, inSheet: true), "找不到第三方存取入口")
        thirdPartyRow.tap()

        XCTAssertTrue(element(in: app, labelContaining: "Claude").waitForExistence(timeout: 5), "第三方存取清單沒有顯示 MCP OAuth")
        XCTAssertTrue(element(in: app, labelContaining: "MuseBot 家庭群組").exists, "第三方存取清單沒有顯示 PAT")
        XCTAssertTrue(element(in: app, labelContaining: "即將到期").exists, "7 天內到期的 PAT 沒有標示即將到期")

        app.buttons["thirdParty.connectNew"].tap()
        let patMethod = app.buttons["thirdParty.method.pat"]
        XCTAssertTrue(patMethod.waitForExistence(timeout: 5), "新增連線沒有個人存取權杖選項")
        patMethod.tap()

        let nameField = app.textFields["thirdParty.pat.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "找不到權杖名稱欄位")
        nameField.tap()
        nameField.typeText("UI 測試權杖")

        app.buttons["thirdParty.pat.submit"].tap()
        XCTAssertTrue(app.staticTexts["thirdParty.pat.secret"].waitForExistence(timeout: 5), "完成頁沒有顯示明文權杖")

        // 未按複製就按完成:應跳出攔截確認。
        app.buttons["thirdParty.pat.done"].tap()
        XCTAssertTrue(app.alerts["還沒複製存取權杖"].waitForExistence(timeout: 3), "未複製離開沒有跳出攔截確認")
        app.alerts["還沒複製存取權杖"].buttons["返回複製"].tap()

        // 按下複製後再按完成:直接關閉並回到列表看到新建的權杖。
        app.buttons["thirdParty.pat.copySecret"].tap()
        app.buttons["thirdParty.pat.done"].tap()
        XCTAssertTrue(element(in: app, labelContaining: "UI 測試權杖").waitForExistence(timeout: 5), "建立後列表沒有顯示新權杖")
    }

    @MainActor
    private func element(in app: XCUIApplication, labelContaining text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
