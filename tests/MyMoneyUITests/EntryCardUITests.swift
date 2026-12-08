import XCTest

/// 明細卡第三版(#288,DESIGN.md「明細卡與輸入框」):三排——頭像｜標題｜⋯、膠囊｜金額、備註;⋯ 與金額同一個右欄、右緣對齊。
final class EntryCardUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 每一列的金額右緣是同一個位置,而且跟 ⋯ 的右緣一致(⋯ 與金額同一個右欄)。
    @MainActor
    func testAmountsAndMoreMenusShareOneRightEdge() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingLongRows", "-uiTestingRowParts"], signedIn: true)
        app.tabBars.buttons["記帳"].tap()
        let window = app.windows.firstMatch.frame
        var amountEdges: [CGFloat] = []
        var menuEdges: [CGFloat] = []
        for pass in 0..<5 {
            let amounts = app.descendants(matching: .any).matching(identifier: "row.amount").allElementsBoundByIndex
            for amount in amounts where amount.exists && amount.frame.minY > window.minY + 120 && amount.frame.maxY < window.maxY - 90 {
                amountEdges.append(amount.frame.maxX)
            }
            let menus = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "transactions.more.")).allElementsBoundByIndex
            for menu in menus where menu.exists && menu.frame.minY > window.minY + 120 && menu.frame.maxY < window.maxY - 90 {
                menuEdges.append(menu.frame.maxX)
            }
            if pass < 4 { app.swipeUp() }
        }
        XCTAssertGreaterThan(amountEdges.count, 3, "沒有量到足夠的列")
        XCTAssertGreaterThan(menuEdges.count, 1, "沒有量到 ⋯")
        let minAmount = try XCTUnwrap(amountEdges.min()), maxAmount = try XCTUnwrap(amountEdges.max())
        XCTAssertLessThanOrEqual(maxAmount - minAmount, 1, "金額右緣不一致:\(Set(amountEdges.map { Int($0) }).sorted())")
        let menuEdge = try XCTUnwrap(menuEdges.min())
        XCTAssertEqual(menuEdge, maxAmount, accuracy: 1, "⋯ 與金額要同一個右緣:⋯ \(Set(menuEdges.map { Int($0) }).sorted())、金額 \(maxAmount)")
    }

    /// 完成後餘額(#386,上游 `31fb37f`):一行小字在金額正下方、右緣跟金額一致;最長的七位數負數在任何字級都完整顯示、不被截成「…」。
    @MainActor
    func testBalanceSitsRightBelowTheAmountAtEveryTextSize() throws {
        for (size, name) in [(nil, "預設字級"), ("UICTContentSizeCategoryXXL", "XXL"), ("UICTContentSizeCategoryAccessibilityXXXL", "AX5")] as [(String?, String)] {
            let app = XCUIApplication.launchUITesting(
                flags: ["-uiTestingLongRows", "-uiTestingRowParts"], contentSize: size, signedIn: true
            )
            app.tabBars.buttons["記帳"].tap()

            // 最長的一列:七位數的負數餘額。捲到整個露出再量。
            let longest = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ AND label == %@", "row.balance", "餘額 −$1,234,567")
            ).firstMatch
            XCTAssertTrue(ScrollSupport.revealFully(longest, in: app), "\(name):找不到最長的七位數負數餘額(−$1,234,567)")
            // 視窗框在斷言當下才讀(捲動、鍵盤與字級重啟之後才穩定);附上整個畫面的截圖,給人看有餘額的列長怎樣(#392)。
            let window = app.windows.firstMatch.frame
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "餘額列-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            let amounts = app.descendants(matching: .any).matching(identifier: "row.amount").allElementsBoundByIndex
                .filter { $0.exists && $0.frame.minY <= longest.frame.minY }
            let amount = try XCTUnwrap(amounts.max(by: { $0.frame.minY < $1.frame.minY }), "\(name):沒有這一列的金額")
            XCTAssertGreaterThanOrEqual(longest.frame.minY, amount.frame.maxY - 1, "\(name):餘額應該在金額正下方:金額 \(amount.frame)、餘額 \(longest.frame)")
            XCTAssertEqual(longest.frame.maxX, amount.frame.maxX, accuracy: 1, "\(name):餘額右緣要跟金額一致:金額 \(amount.frame)、餘額 \(longest.frame)")
            XCTAssertLessThanOrEqual(longest.frame.maxX, window.maxX, "\(name):餘額超出螢幕:\(longest.frame)")
            // 朗讀用的 label 永遠是完整文字,量不出截斷;改量版面:這一行(fixedSize、單行)左右緣都在螢幕內才算完整顯示。
            XCTAssertGreaterThanOrEqual(longest.frame.minX, window.minX, "\(name):餘額被切到左邊:\(longest.frame)")
        }
    }

    /// 三排由上而下:標題、膠囊、備註,各占一排、不重疊;膠囊整排在標題下面。
    @MainActor
    func testThreeRowsGoTopToBottom() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingRowParts"], signedIn: true)
        app.tabBars.buttons["記帳"].tap()
        let title = app.descendants(matching: .any).matching(identifier: "row.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), "沒有標題")
        let all = { (id: String) in app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.filter { $0.exists } }
        let nextTitleY = all("row.title").map(\.frame.minY).filter { $0 > title.frame.minY + 1 }.min() ?? .greatestFiniteMagnitude
        let chips = try XCTUnwrap(all("row.chips").first { $0.frame.minY > title.frame.minY && $0.frame.minY < nextTitleY }, "沒有膠囊那一排")
        let note = try XCTUnwrap(all("row.note").first { $0.frame.minY > chips.frame.minY && $0.frame.minY < nextTitleY }, "沒有備註那一排")
        XCTAssertLessThanOrEqual(title.frame.maxY, chips.frame.minY + 1, "標題與膠囊不在不同排:\(title.frame) \(chips.frame)")
        XCTAssertLessThanOrEqual(chips.frame.maxY, note.frame.minY + 1, "膠囊與備註不在不同排:\(chips.frame) \(note.frame)")
    }

    /// 標題一行、備註一行(超過用「…」,不折行):長標題長備註的列,標題與備註的高度都只有一行。
    @MainActor
    func testTitleAndNoteStayOneLine() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingLongRows", "-uiTestingRowParts"], signedIn: true)
        app.tabBars.buttons["記帳"].tap()
        let window = app.windows.firstMatch.frame
        var checked = 0
        for pass in 0..<5 {
            for id in ["row.title", "row.note"] {
                for element in app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
                where element.exists && element.frame.minY > window.minY + 120 && element.frame.maxY < window.maxY - 90 {
                    XCTAssertLessThan(element.frame.height, 30, "\(id) 超過一行:\(element.frame)")
                    checked += 1
                }
            }
            if pass < 4 { app.swipeUp() }
        }
        XCTAssertGreaterThan(checked, 6, "沒有量到足夠的標題與備註")
    }
}

/// 編輯頁的建立時間(#290):灰字、唯讀,沒有輸入框。
extension EntryCardUITests {
    @MainActor
    func testEditorShowsReadOnlyCreatedAt() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)
        app.tabBars.buttons["記帳"].tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "午餐")).firstMatch
        XCTAssertTrue(ScrollSupport.revealFully(row, in: app), "記帳頁沒有「午餐」")
        row.tap()
        let createdAt = app.descendants(matching: .any)["form.createdAt"]
        for _ in 0..<4 where !createdAt.exists { app.swipeUp() }
        XCTAssertTrue(createdAt.waitForExistence(timeout: 5), "編輯頁沒有建立時間")
        XCTAssertFalse((createdAt.value as? String ?? "").isEmpty, "建立時間是空的")
        XCTAssertEqual(app.textFields.matching(identifier: "form.createdAt").count, 0, "建立時間不該是輸入框")
    }
}
