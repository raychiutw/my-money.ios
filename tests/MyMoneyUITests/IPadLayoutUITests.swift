import UIKit
import XCTest

/// iPad 的內容寬度(#173、HIG Layout):登入與五個 tab 的內容限制在可讀寬度(約 700pt)並置中,
/// 不隨視窗拉伸(以前直向 820pt 寬的登入欄位有 800pt,清單的名稱和金額隔七百多 pt)。
/// 只在 iPad 模擬器跑(`-destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)'`),iPhone 直接略過。
final class IPadLayoutUITests: XCTestCase {
    /// 內容最大寬度 700pt,加一點誤差(捲動條、陰影)。
    private let limit: CGFloat = 720

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "只在 iPad 驗證可讀寬度")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testLoginContentIsLimitedInPortraitAndLandscape() throws {
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            // App 沒有登入頁(#356):未登入只在錯誤時有內容，量「重試」。
            let app = XCUIApplication.launchUITesting(flags: ["-uiTestingSignInResults", "fail"])
            let retry = app.buttons["login.retry"]
            XCTAssertTrue(retry.waitForExistence(timeout: 10), "沒有未登入的錯誤畫面")
            assertLimited(retry, in: app, "重試鈕(\(orientation.rawValue))")
            app.terminate()
        }
    }

    @MainActor
    func testTabContentIsLimitedInPortrait() throws {
        try assertTabs(orientation: .portrait)
    }

    @MainActor
    func testTabContentIsLimitedInLandscape() throws {
        try assertTabs(orientation: .landscapeLeft)
    }

    @MainActor
    private func assertTabs(orientation: UIDeviceOrientation) throws {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication.launchUITesting(signedIn: true)

        // 失敗時看得到實際畫面與視窗大小。
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "\(orientation.rawValue) 視窗 \(app.windows.firstMatch.frame) 清單 \(app.collectionViews.allElementsBoundByIndex.map(\.frame))"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        // 總覽:功能入口兩欄合起來的寬度。
        let first = app.buttons["home.entry.recurring"], second = app.buttons["home.entry.goals"]
        XCTAssertTrue(ScrollSupport.revealFully(first, in: app), "總覽沒有功能入口")
        let span = max(first.frame.maxX, second.frame.maxX) - min(first.frame.minX, second.frame.minX)
        XCTAssertLessThanOrEqual(span, limit, "總覽的功能入口撐滿寬度(\(span)pt):\(first.frame) \(second.frame)")
        assertCentered(CGRect(x: min(first.frame.minX, second.frame.minX), y: 0, width: span, height: 1), in: app, "總覽的功能入口")

        // 記帳:一筆收支明細的列。
        select(tab: "記帳", in: app)
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "午餐")).firstMatch
        // 明細卡比較高(#280),橫向時這一列可能在畫面外、列表還沒建立:捲到看得到。
        XCTAssertTrue(ScrollSupport.revealFully(row, in: app), "記帳頁沒有收支明細")
        assertLimited(row, in: app, "記帳頁的收支明細列")

        // 帳戶:信用卡卡片。
        select(tab: "帳戶", in: app)
        let card = app.buttons["accounts.card.sample-card"]
        XCTAssertTrue(ScrollSupport.revealFully(card, in: app), "帳戶頁沒有信用卡")
        assertLimited(card, in: app, "帳戶頁的信用卡卡片")

        // 家庭:還沒加入家庭時是建立家庭的表單。
        select(tab: "家庭", in: app)
        let create = app.buttons["household.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10), "家庭頁沒有建立家庭的按鈕")
        assertLimited(create, in: app, "家庭頁的建立鈕")

        // 預算管理:每月總預算(從總覽的功能入口進去,ADR-0013)。
        select(tab: "總覽", in: app)
        app.openHomeEntry("budgets")
        let budgets = app.buttons["budgets.total"]
        XCTAssertTrue(ScrollSupport.revealFully(budgets, in: app), "預算管理沒有每月總預算")
        assertLimited(budgets, in: app, "預算管理的每月總預算")
    }

    /// 帳號(頭像)按鈕在每個 tab 都看得到、點得到——窄的 iPad(直向的 mini)不能被收進「…」;
    /// 「我的」sheet 不用捲就看得到登出、刪除帳號與版本(手機與平板功能一致)。
    @MainActor
    func testAccountButtonIsVisibleOnEveryTabAndMeSheetShowsEverythingWithoutScrolling() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication.launchUITesting(signedIn: true)
        for tab in ["總覽", "記帳", "帳戶", "家庭", "統計"] {
            select(tab: tab, in: app)
            let me = app.buttons["toolbar.me"]
            XCTAssertTrue(me.waitForExistence(timeout: 5) && me.isHittable, "\(tab):帳號按鈕不在工具列上(被收進「…」?)")
        }
        app.buttons["toolbar.me"].tap()
        let signOut = app.buttons["me.signOut"], delete = app.buttons["me.deleteAccount"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 5) && signOut.isHittable, "我的:沒有看到登出")
        XCTAssertTrue(delete.exists && delete.isHittable, "我的:不用捲動就該看到刪除帳號:\(delete.frame)")
        let version = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "版本")).firstMatch
        XCTAssertTrue(version.exists && version.isHittable, "我的:不用捲動就該看到版本")
    }

    /// iPad 的 tab 按鈕在頂端(sidebarAdaptable),按鈕的 identifier 是圖示名稱(同截圖巡覽)。
    @MainActor
    private func select(tab: String, in app: XCUIApplication) {
        let symbols = ["總覽": "house", "記帳": "list.bullet.rectangle", "帳戶": "creditcard", "家庭": "person.2", "統計": "chart.bar"]
        let candidates = [
            app.tabBars.buttons[tab], app.buttons[symbols[tab] ?? tab].firstMatch, app.buttons[tab].firstMatch, app.cells[tab].firstMatch,
        ]
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !candidates.contains(where: \.exists) { Thread.sleep(forTimeInterval: 0.25) }
        guard let button = candidates.first(where: \.exists) else { return XCTFail("找不到 tab「\(tab)」") }
        button.tap()
    }

    @MainActor
    private func assertLimited(_ element: XCUIElement, in app: XCUIApplication, _ name: String) {
        XCTAssertLessThanOrEqual(element.frame.width, limit, "\(name)撐滿寬度(\(element.frame.width)pt，上限 \(limit)pt):\(element.frame)")
        assertCentered(element.frame, in: app, name)
    }

    /// 置中在看得到的那一欄:橫向時左邊有 sidebar(窄的那個 collection view),內容要置中在 sidebar 右邊。
    @MainActor
    private func assertCentered(_ frame: CGRect, in app: XCUIApplication, _ name: String) {
        let window = app.windows.firstMatch.frame
        let first = app.collectionViews.firstMatch.frame
        let leading = (first.width < window.width / 2 && first.minX == 0) ? first.maxX : 0
        let left = frame.minX - leading
        let right = window.maxX - frame.maxX
        XCTAssertEqual(left, right, accuracy: 24, "\(name)沒有置中:左邊空 \(left)、右邊空 \(right)，內容 \(frame)，視窗 \(window)，sidebar 寬 \(leading)")
    }
}
