import XCTest

/// 預算管理(上游 ADR 0046;從統計頁搬到總覽的功能入口,ADR-0013、#373、#374)。
/// 資料來自 MyMoneyTestSupport 的 `InMemoryStatisticsRepository.sampleForToday()`(不連網路):
/// 預算額度餐飲 100(已花 120)、購物 1000(已花 880),本月支出 1,250。
final class BudgetsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 功能入口寫超支金額;進去後主數字是超支，16 個分類都列出，超支的念出分類、預算、已花和超支。
    @MainActor
    func testEntryShowsOverspentAndRowsReadAloud() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        _ = app.descendants(matching: .any)["overview.composition"].waitForExistence(timeout: 10)
        let entry = app.buttons["home.entry.budgets"]
        XCTAssertTrue(ScrollSupport.revealFully(entry, in: app), "總覽沒有預算管理入口")
        XCTAssertEqual(entry.label, "預算管理，本月超支 150 元", "入口沒有念出本月超支")

        entry.tap()
        XCTAssertTrue(element(in: app, labelContaining: "本月已超支").waitForExistence(timeout: 5), "主數字不是超支")
        let dining = app.buttons["budgets.row.餐飲"]
        XCTAssertTrue(ScrollSupport.revealFully(dining, in: app), "沒有餐飲這一列")
        XCTAssertEqual(dining.label, "餐飲，預算 100 元，已花 120 元，超支 20 元", "餐飲沒有念出分類、預算、已花和超支")
        let entertainment = app.buttons["budgets.row.娛樂"]
        XCTAssertTrue(ScrollSupport.revealFully(entertainment, in: app), "沒有預算也沒有已花的分類也要列出")
        XCTAssertEqual(entertainment.label, "娛樂，預算未設定，已花 0 元")
    }

    /// 點沒有預算的分類打開設定 sheet:全部視角可以選歸屬，預設 5,000;儲存後那一列有預算，
    /// 再打開可以清除(確認後)，回到未設定。
    @MainActor
    func testSetAndClearCategoryBudget() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        app.openHomeEntry("budgets")

        let transport = app.buttons["budgets.row.交通"]
        XCTAssertTrue(ScrollSupport.revealFully(transport, in: app), "沒有交通這一列")
        XCTAssertEqual(transport.label, "交通，預算未設定，已花 250 元")
        transport.tap()
        let amount = app.textFields["budgetEditor.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 3), "點整列沒有打開設定 sheet")
        XCTAssertEqual(amount.value as? String, "5,000", "沒有預算時預設 5,000")
        XCTAssertTrue(app.buttons["家庭公帳"].exists, "全部視角沒有歸屬可以選")
        XCTAssertFalse(app.buttons["budgetEditor.clear"].exists, "還沒有預算就有清除")
        app.buttons["budgetEditor.save"].tap()

        let updated = element(in: app, labelContaining: "交通，預算 5,000 元，已花 250 元")
        XCTAssertTrue(updated.waitForExistence(timeout: 5), "設定後沒有顯示預算")

        app.buttons["budgets.row.交通"].tap()
        let clear = app.buttons["budgetEditor.clear"]
        // 清除在 16 格分類格子下面，半高的 sheet 要捲下去才有。
        XCTAssertTrue(app.textFields["budgetEditor.amount"].waitForExistence(timeout: 3), "沒有打開設定 sheet")
        XCTAssertTrue(ScrollSupport.revealFully(clear, in: app, inSheet: true), "有預算時沒有清除")
        clear.tap()
        let confirm = app.buttons["清除"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "清除沒有先確認")
        confirm.tap()
        XCTAssertTrue(element(in: app, labelContaining: "交通，預算未設定").waitForExistence(timeout: 5), "清除後沒有回到未設定")
    }

    /// 超支提示點了 push 預算管理(原本切到統計 tab)。
    @MainActor
    func testOverBudgetChipOpensBudgets() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        let chip = app.buttons["overview.overBudget"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "沒有超支提示")
        chip.tap()
        XCTAssertTrue(app.buttons["budgets.scope"].waitForExistence(timeout: 3), "超支提示沒有打開預算管理")
    }

    @MainActor
    private func element(in app: XCUIApplication, labelContaining text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
