import XCTest

/// 把元素捲到整個都看得到(不被導覽列或浮在內容上的 tab bar 蓋住),截圖分析才準。
/// 一次只輕輕拖一小段，不會像 `swipeUp` 一次捲過頭來回震盪。
enum ScrollSupport {
    /// 回傳是不是已經整個露出。找不到或捲不到時回傳 false。
    @MainActor
    static func revealFully(_ element: XCUIElement, in app: XCUIApplication, inSheet: Bool = false) -> Bool {
        // sheet 蓋住 tab bar:底下只有畫面的下緣。
        let tabBar = inSheet ? app.tabBars.element(boundBy: 99) : app.tabBars.firstMatch
        let window = app.windows.firstMatch
        // 記一筆一打開金額欄就對焦(#412 金額在最上面):鍵盤開著時表單拖不動,先按「完成」收起鍵盤。
        if inSheet, app.keyboards.firstMatch.exists, app.buttons["完成"].firstMatch.exists {
            app.buttons["完成"].firstMatch.tap()
        }
        let top = window.frame.minY + 130
        for attempt in 0..<40 {
            let bottom = (tabBar.exists ? tabBar.frame.minY : window.frame.maxY) - 8
            guard element.exists else {
                // 還沒出現(清單只建立畫面附近的列):一次捲大半個畫面找它。AX5 的總覽有七、八個畫面長，260pt 一步 40 次找不到。
                // 往下找了 16 次還沒有，可能已經捲過頭(連續進出子頁面之後清單停在下面)，改往上找。
                nudge(app, by: attempt < 16 ? 520 : -520)
                continue
            }
            if element.frame.minY < top {
                nudge(app, by: element.frame.minY - top - 16)
            } else if element.frame.maxY > bottom {
                nudge(app, by: min(element.frame.maxY - bottom + 16, element.frame.minY - top))
            } else {
                return true
            }
        }
        return false
    }

    /// 內容往上(正)或往下(負)捲 `distance` 點。
    @MainActor
    static func nudge(_ app: XCUIApplication, by requested: CGFloat) {
        // 太短的拖動(不到觸控的移動門檻)清單不會捲;至少拖 50pt,外層的迴圈會再校正。
        let distance = abs(requested) < 50 ? (requested < 0 ? -50 : 50) : requested
        let window = app.windows.firstMatch
        let height = window.frame.height
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6 - distance / height))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
}
