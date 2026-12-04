import XCTest

/// 「統計」tab。資料來自 MyMoneyTestSupport 的 `InMemoryStatisticsRepository.sampleForToday()`(不連網路)。
final class StatisticsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 公帳代墊款與分攤建議;從 toolbar 的篩選按鈕切到個人視角時不顯示，按鈕的 VoiceOver 值跟著變(#63)。
    @MainActor
    func testHouseholdSharesAndScope() throws {
        let app = launchSignedIn()

        app.tabBars.buttons["統計"].tap()
        XCTAssertTrue(element(in: app, labelContaining: "當月家庭公帳總額 10,000 元").waitForExistence(timeout: 5), "沒有看到公帳代墊款")
        XCTAssertTrue(element(in: app, labelContaining: "小美 轉 1,000 元 給 小明").exists, "沒有分攤建議")
        // 最上面是超大的當月支出(#120):標題帶月份，數字比一般金額列大很多，位置在公帳代墊款上面。
        let hero = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@", "月支出")).firstMatch
        XCTAssertTrue(hero.exists, "沒有當月支出的大數字")
        XCTAssertGreaterThan(hero.frame.height, 50, "當月支出不是大數字")
        XCTAssertLessThan(hero.frame.minY, element(in: app, labelContaining: "當月家庭公帳總額").frame.minY, "當月支出不在公帳代墊款上面")

        let filter = app.buttons["statistics.scope"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3), "toolbar 沒有視角的篩選按鈕")
        XCTAssertEqual(filter.label, "視角", "篩選按鈕的 VoiceOver 標籤不是「視角」")
        XCTAssertEqual(filter.value as? String, "全部", "篩選按鈕的 VoiceOver 值不是目前的視角")

        choose("個人私帳", from: filter, in: app)
        XCTAssertTrue(element(in: app, labelContaining: "當月家庭公帳總額").waitForNonExistence(timeout: 5), "私帳視角還看得到公帳代墊款")
        XCTAssertEqual(filter.value as? String, "個人私帳", "切換視角後篩選按鈕的 VoiceOver 值沒有跟著變")
        XCTAssertFalse(app.buttons["budgets.row.餐飲"].exists, "預算額度搬到預算管理(#373),統計頁不再有")
    }

    /// 月份切換跟交易頁是同一個膠囊「‹ 2026年10月 ›」(#164):上一月、下一月、點中間選任意年月。
    @MainActor
    func testMonthPillSwitchesMonths() throws {
        let app = launchSignedIn()
        app.tabBars.buttons["統計"].tap()

        let title = app.buttons["statistics.month.title"]
        let previous = app.buttons["statistics.month.previous"]
        let next = app.buttons["statistics.month.next"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "統計頁沒有年月膠囊")
        let current = title.value as? String
        XCTAssertNotNil(current)
        XCTAssertGreaterThanOrEqual(previous.frame.height, 44, "上一月的觸控範圍不到 44pt")
        XCTAssertGreaterThanOrEqual(next.frame.height, 44, "下一月的觸控範圍不到 44pt")

        previous.tap()
        XCTAssertNotEqual(title.value as? String, current, "上一月沒有換月份")
        next.tap()
        XCTAssertEqual(title.value as? String, current, "下一月沒有換回來")

        // 點年月選任意年月:2025 年 3 月。
        title.tap()
        let year = app.pickerWheels.element(boundBy: 0)
        let month = app.pickerWheels.element(boundBy: 1)
        XCTAssertTrue(year.waitForExistence(timeout: 3), "沒有打開選年月")
        year.adjust(toPickerWheelValue: "2025年")
        month.adjust(toPickerWheelValue: "3月")
        app.buttons["statistics.month.done"].tap()
        XCTAssertEqual(title.value as? String, "2025年3月", "選了 2025年3月 但年月沒有跟著變")
    }

    /// 點 toolbar 的篩選按鈕打開選單，再點選項。
    @MainActor
    private func choose(_ option: String, from filter: XCUIElement, in app: XCUIApplication) {
        filter.tap()
        let item = app.buttons[option]
        XCTAssertTrue(item.waitForExistence(timeout: 3), "視角選單裡沒有「\(option)」")
        item.tap()
    }

    @MainActor
    private func element(in app: XCUIApplication, labelContaining text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func launchSignedIn() -> XCUIApplication {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        return app
    }
}
