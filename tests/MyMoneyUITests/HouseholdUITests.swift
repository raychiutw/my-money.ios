import XCTest

/// 家庭 tab。資料來自 MyMoneyTestSupport 的 `InMemoryHouseholdRepository`(一開始沒有家庭，不連網路)。
final class HouseholdUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 建立家庭 → 我是家庭管理員 → 數字優先的主視覺(#121):超大的分攤建議並標明誰轉給誰、各成員代墊長條圖、
    /// 我的累計代墊／已報銷／待報銷 → 邀請(複製後顯示「已複製」)→ 離開(先確認)→ 回到建立的畫面。
    @MainActor
    func testCreateInviteAndLeave() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        app.tabBars.buttons["家庭"].tap()
        let name = app.textFields["household.createName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "沒有看到建立家庭")
        XCTAssertTrue(app.staticTexts["名稱"].exists, "家庭名稱欄沒有看得見的標籤")
        XCTAssertTrue(app.staticTexts["邀請碼"].exists, "邀請碼欄沒有看得見的標籤")
        XCTAssertFalse(app.buttons["household.create"].isEnabled, "名稱還沒填就能建立")
        name.tap()
        name.typeText("我們家")
        app.buttons["household.create"].tap()

        XCTAssertTrue(element(in: app, labelContaining: "我的角色：家庭管理員").waitForExistence(timeout: 5), "建立後沒有顯示家庭")

        // 範例本月的公帳代墊:小明 6,000、小美 4,000，平均 5,000，小美該轉 1,000 給小明。
        let settlement = element(in: app, labelContaining: "分攤建議,平分後每人應負擔 5,000 元,小美 轉 1,000 元 給 小明")
        XCTAssertTrue(settlement.exists, "沒有分攤建議")
        XCTAssertGreaterThan(settlement.frame.height, 50, "分攤建議不是大數字")
        XCTAssertTrue(element(in: app, labelContaining: "本月各成員公帳代墊，平均 5,000 元").exists, "沒有各成員代墊的長條圖")
        // 我的數字磚:登入的範例帳號小明墊付 250，還沒報銷。
        for (label, value) in [("我的累計公帳墊付", "250 元"), ("我的已獲撥款報銷", "0 元"), ("我的待報銷", "250 元")] {
            let tile = row(label, value: value, in: app)
            XCTAssertTrue(tile.exists, "沒有「\(label) \(value)」這一磚")
            XCTAssertGreaterThan(tile.frame.minY, settlement.frame.maxY - 1, "「\(label)」不在分攤建議下面")
        }

        // 邀請是家庭頁 toolbar 的按鈕(#248:Apple 家人共享的新增成員也在主畫面的按鈕)，不再降到最下面。
        let invite = app.navigationBars.buttons["household.invite"]
        XCTAssertTrue(invite.waitForExistence(timeout: 5), "家庭管理員的 toolbar 沒有邀請按鈕")
        invite.tap()
        XCTAssertTrue(app.staticTexts["household.invitationCode"].waitForExistence(timeout: 3), "沒有顯示邀請碼")
        app.buttons["household.copy"].tap()
        XCTAssertTrue(app.buttons["已複製"].waitForExistence(timeout: 2), "複製後沒有顯示「已複製」")
        app.buttons["完成"].tap()

        // 「離開家庭」在家庭頁 toolbar 的右上方(#250):不在最底下、不在成員詳細頁。
        let leave = app.navigationBars.buttons["household.leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5), "家庭頁 toolbar 沒有「離開家庭」")
        XCTAssertLessThan(leave.frame.midY, 120, "「離開家庭」不在畫面上方的 toolbar:\(leave.frame)")
        leave.tap()
        XCTAssertTrue(
            app.staticTexts["確定要退出「我們家」嗎？退出後將無法查看這個家庭的家庭公帳。你是最後一位成員，退出後這個家庭會被刪除。"].waitForExistence(timeout: 3),
            "沒有先確認就離開"
        )
        app.buttons["離開"].firstMatch.tap()
        XCTAssertTrue(app.textFields["household.createName"].waitForExistence(timeout: 5), "離開後沒有回到建立的畫面")
    }

    /// 代墊的各種狀態(上游 ADR 0027、0029):待報銷明細有公帳退款(負項)與信用卡出帳標示、溢撥預收款；已結清分頁列出怎麼結清的，
    /// 解除報銷把明細退回待報銷;標記已額外處理把勾選的明細移到已結清。
    @MainActor
    func testAdvanceStatesSettledTabUnlinkAndMarkSettled() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()
        app.openMemberDetail("in-memory-member-1")
        XCTAssertTrue(app.navigationBars["小明"].waitForExistence(timeout: 5), "沒有推入代墊詳細頁")

        // 統計:溢撥預收款獨立一列。
        XCTAssertTrue(row("家庭基金溢撥／預收款", value: "200 元", in: app).waitForExistence(timeout: 5), "沒有顯示溢撥預收款")

        // 待報銷明細:公帳退款是收入(負項),信用卡扣款的明細標示出帳狀態。
        let refund = app.descendants(matching: .any)["advance.pending.sample-refund"]
        XCTAssertTrue(refund.waitForExistence(timeout: 3), "待報銷明細沒有公帳退款")
        XCTAssertTrue(refund.label.contains("收入 100 元") && refund.label.contains("退款"), "退款不是負項:\(refund.label)")
        XCTAssertTrue(app.descendants(matching: .any)["advance.pending.sample-card-billed"].label.contains("已出帳"), "沒有標示已出帳")
        XCTAssertTrue(app.descendants(matching: .any)["advance.pending.sample-card-deferred"].label.contains("延至下期"), "沒有標示延至下期")

        // 已結清分頁:怎麼結清的。
        app.segmentedControls["advance.tab"].buttons["已結清明細"].tap()
        let reimbursed = app.descendants(matching: .any)["advance.settled.sample-settled-reimbursed"]
        XCTAssertTrue(reimbursed.waitForExistence(timeout: 3), "已結清分頁沒有明細")
        XCTAssertTrue(reimbursed.label.contains("9月25日撥款 $600 結清"), "沒有說明哪一次撥款結清:\(reimbursed.label)")
        XCTAssertTrue(app.descendants(matching: .any)["advance.settled.sample-settled-external"].label.contains("已額外處理"))

        // 解除報銷:往左滑，確認。
        reimbursed.swipeLeft()
        app.buttons["解除報銷"].firstMatch.tap()
        let confirmUnlink = app.buttons.matching(NSPredicate(format: "label == %@", "解除報銷")).allElementsBoundByIndex.last!
        confirmUnlink.tap()
        XCTAssertTrue(element(in: app, labelContaining: "已成功解除報銷").waitForExistence(timeout: 5), "沒有顯示後端的訊息")
        app.buttons["好"].tap()
        XCTAssertTrue(app.navigationBars["小明"].exists, "解除報銷後應該留在這一頁")
        app.segmentedControls["advance.tab"].buttons["待報銷明細"].tap()
        // 明細卡比較高(#282),待報銷清單是惰性的:捲到看得到。
        let restored = app.descendants(matching: .any)["advance.pending.sample-settled-reimbursed"]
        for _ in 0..<6 where !restored.exists { app.swipeUp() }
        XCTAssertTrue(restored.waitForExistence(timeout: 3), "解除報銷後明細沒有回到待報銷")
    }

    /// 已結清「載入更多」(上游 ADR 0051、#425):每批 1 筆,第一批只有一筆、底部有「載入更多」;點了第二筆接在後面,按鈕消失。
    @MainActor
    func testSettledHistoryLoadMore() throws {
        let app = XCUIApplication.launchUITesting(
            flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates", "-uiTestingAdvanceHistoryPaging"], signedIn: true
        )
        app.tabBars.buttons["家庭"].tap()
        app.openMemberDetail("in-memory-member-1")
        XCTAssertTrue(app.navigationBars["小明"].waitForExistence(timeout: 5), "沒有推入代墊詳細頁")
        app.segmentedControls["advance.tab"].buttons["已結清明細"].tap()

        let first = app.descendants(matching: .any)["advance.settled.sample-settled-reimbursed"]
        let second = app.descendants(matching: .any)["advance.settled.sample-settled-external"]
        XCTAssertTrue(first.waitForExistence(timeout: 3), "第一批沒有第一筆")
        XCTAssertFalse(second.exists, "第一批不該有第二筆")
        let more = app.buttons["advance.settled.loadMore"]
        XCTAssertTrue(ScrollSupport.revealFully(more, in: app), "沒有「載入更多」")
        XCTAssertEqual(more.label, "載入更多", "VoiceOver 要讀得出「載入更多」")
        more.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5), "載入更多後沒有第二筆")
        XCTAssertTrue(more.waitForNonExistence(timeout: 3), "到底後「載入更多」應該消失")
    }

    /// 撥款沖帳紀錄的編輯與刪除(上游 ADR 0031、#314):⋯ 選單的「編輯」改金額,「刪除」要先確認。
    @MainActor
    func testEditAndDeleteReimbursementRecord() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()
        app.openMemberDetail("in-memory-member-1")
        XCTAssertTrue(app.navigationBars["小明"].waitForExistence(timeout: 5), "沒有進到成員詳細頁")
        let row = app.descendants(matching: .any)["advance.reimbursement.sample-reimb-1"]
        let more = app.buttons["advance.reimbursement.more.sample-reimb-1"]
        XCTAssertTrue(ScrollSupport.revealFully(more, in: app), "撥款沖帳紀錄沒有 ⋯")
        more.tap()
        app.buttons["編輯"].tap()
        let amount = app.textFields["reimbursementEdit.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5), "沒有打開編輯報銷紀錄")
        amount.tap()
        amount.typeText("700")
        app.buttons["reimbursementEdit.save"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5), "儲存後表單沒有關閉")
        XCTAssertTrue(ScrollSupport.revealFully(row, in: app))
        XCTAssertTrue(row.label.contains("700"), "編輯後金額沒有更新:\(row.label)")

        XCTAssertTrue(ScrollSupport.revealFully(more, in: app))
        more.tap()
        app.buttons["刪除"].tap()
        XCTAssertTrue(app.staticTexts["刪除報銷紀錄"].waitForExistence(timeout: 3), "刪除沒有先確認")
        app.buttons["刪除"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "刪除後紀錄還在")
    }

    /// 成員列的 ⋯ 靠到列的右緣(#306),而且不壓到待報銷金額。
    @MainActor
    func testMemberMoreMenuSitsAtTheRowTrailingEdge() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()
        let row = app.buttons["household.member.in-memory-member-1"]
        let more = app.buttons["household.more.in-memory-member-1"]
        XCTAssertTrue(ScrollSupport.revealFully(more, in: app), "找不到成員的 ⋯")
        XCTAssertEqual(more.frame.maxX, row.frame.maxX, accuracy: 2, "⋯ 沒有靠到成員列右緣:⋯ \(more.frame)、列 \(row.frame)")
        let amounts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "待報銷", "-")).allElementsBoundByIndex
        for amount in amounts where amount.exists && amount.frame.intersects(more.frame) && amount.frame.minY > row.frame.minY && amount.frame.maxY < row.frame.maxY {
            XCTFail("⋯ 壓到金額:\(amount.frame)")
        }
    }

    /// 標記已額外處理(上游 `fe90634`):家庭頁成員列 ⋯ 的「標記處理」進詳細頁的勾選模式，勾一筆、標記，它移到已結清並標示「已額外處理」(#274)。
    @MainActor
    func testMarkAdvanceAsHandledSeparately() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()
        XCTAssertTrue(app.chooseMemberMenuItem("標記處理", memberID: "in-memory-member-1"), "成員列 ⋯ 沒有「標記處理」")
        XCTAssertTrue(app.navigationBars["小明"].waitForExistence(timeout: 5), "沒有推入代墊詳細頁")

        let pick = app.switches["advance.select.sample-card-billed"]
        XCTAssertTrue(pick.waitForExistence(timeout: 3), "沒有進入勾選模式")
        pick.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.buttons["advance.markSettled"].tap()
        app.buttons["標記 1 筆"].tap()

        XCTAssertTrue(
            element(in: app, labelContaining: "已將 1 筆公帳代墊項目移出待報銷清單").waitForExistence(timeout: 5), "沒有顯示後端的訊息"
        )
        app.buttons["好"].tap()
        XCTAssertTrue(app.navigationBars["小明"].exists, "標記之後應該留在這一頁")
        app.segmentedControls["advance.tab"].buttons["已結清明細"].tap()
        let settled = app.descendants(matching: .any)["advance.settled.sample-card-billed"]
        XCTAssertTrue(settled.waitForExistence(timeout: 3), "標記的明細沒有移到已結清")
        XCTAssertTrue(settled.label.contains("已額外處理"), "沒有標示已額外處理:\(settled.label)")
    }

    /// 公帳退款比待報銷的支出多:待報銷是負的,「公帳待抵扣」,沒有報銷沖帳入口(上游 ADR 0029)。
    @MainActor
    func testOffsetPendingDisablesReimbursement() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingAdvanceStates"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()
        XCTAssertTrue(app.memberMenuContains("繳回共同基金", memberID: "sample-mei"), "公帳待抵扣時應顯示繳回共同基金入口")
        app.openMemberDetail("sample-mei")
        XCTAssertTrue(app.navigationBars["小美"].waitForExistence(timeout: 5), "沒有推入小美的詳細頁")

        let offset = app.descendants(matching: .any)["advance.offsetPending"]
        XCTAssertTrue(offset.waitForExistence(timeout: 3), "沒有顯示「公帳待抵扣」")
        XCTAssertTrue((offset.value as? String ?? "").contains("公帳待抵扣"), "待報銷沒有標示公帳待抵扣:\(offset.value ?? "")")
    }

    /// 一般成員視角(上游 ADR 0013，#132):範例帳號是一般成員、小美是家庭管理員。沒有邀請入口;
    /// 撥款報銷只有自己的代墊款，小美的代墊卡片沒有入口(後端會回 403)。
    @MainActor
    func testMemberHasNoInviteAndOnlyOwnReimbursement() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold", "-uiTestingMemberRole"], signedIn: true)

        app.tabBars.buttons["家庭"].tap()
        XCTAssertTrue(element(in: app, labelContaining: "我的角色：一般成員").waitForExistence(timeout: 5), "沒有顯示一般成員的角色")

        // 邀請不在(只有家庭管理員);小美的區塊(家庭管理員)看得到，但沒有報銷入口。
        XCTAssertFalse(app.buttons["household.invite"].exists, "一般成員不該看到邀請入口")
        XCTAssertTrue(app.navigationBars.buttons["household.leave"].exists, "一般成員也能離開家庭:toolbar 要有「離開家庭」(#250)")
        XCTAssertTrue(element(in: app, labelContaining: "小美,有待請款代墊").exists, "沒有看到小美的代墊卡片")
        XCTAssertTrue(element(in: app, labelContaining: "家庭管理員").exists, "小美的身分不是家庭管理員")
        // 成員列右側 ⋯(#274):小美的選單沒有「報銷沖帳」，自己的有。
        XCTAssertFalse(app.memberMenuContains("報銷沖帳", memberID: "sample-mei"), "一般成員不該能替小美的代墊款撥款")
        XCTAssertTrue(app.memberMenuContains("報銷沖帳", memberID: "in-memory-member-1"), "自己的代墊款沒有報銷入口")
        app.openMemberDetail("sample-mei")
        XCTAssertTrue(app.navigationBars["小美"].waitForExistence(timeout: 5), "沒有推入小美的代墊詳細頁")
    }

    /// 替其他家庭成員撥款報銷(#47):範例帳號建立家庭後，小明和小美都有待報銷
    /// (InMemoryHouseholdRepository.myPendingAdvance、meiPendingAdvance),從共同基金撥給小美的可收款帳戶。
    @MainActor
    func testReimburseAnotherMembersAdvance() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        // 先建立家庭共同基金(撥款帳戶)。
        app.tabBars.buttons["帳戶"].tap()
        app.buttons["accounts.add"].tap()
        app.buttons["新增活存帳戶"].tap()
        let fundName = app.textFields["accountEditor.name"]
        XCTAssertTrue(fundName.waitForExistence(timeout: 3))
        fundName.tap()
        fundName.typeText("家庭共同基金")
        let fundAmount = app.textFields["accountEditor.amount"]
        fundAmount.tap()
        fundAmount.typeText("5000")
        // 歸屬選「公帳」(所有類型都一樣，跟 web 一樣;上游 ADR 0014 起叫公帳)。歸屬是內嵌選擇列，只在編輯表單裡找這一列。
        // 輸入框變大(方案 B)後名稱欄捲出畫面、惰性列表不再建立它:不靠名稱欄找表單,收鍵盤後直接找這一列。
        if app.buttons["完成"].exists { app.buttons["完成"].tap() }
        let jointFund = app.buttons["家庭公帳"].firstMatch
        for _ in 0..<6 where !(jointFund.exists && jointFund.isHittable) { app.swipeUp() }
        XCTAssertTrue(jointFund.waitForExistence(timeout: 3), "歸屬沒有「公帳」這個選項")
        jointFund.tap()
        app.buttons["accountEditor.save"].tap()

        app.tabBars.buttons["總覽"].tap()
        app.tabBars.buttons["家庭"].tap()
        let name = app.textFields["household.createName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("我們家")
        app.buttons["household.create"].tap()

        // 成員在大數字、長條圖與數字磚下面，List 還沒捲到的列不在 UI 階層裡，先捲下去。
        let mine = element(in: app, labelContaining: "小明,有待請款代墊")
        for _ in 0..<8 where !mine.exists { app.swipeUp() }
        XCTAssertTrue(mine.exists, "沒有顯示我的代墊款")
        XCTAssertTrue(app.chooseMemberMenuItem("報銷沖帳", memberID: "sample-mei"), "小美的代墊詳細頁沒有報銷入口")
        let submit = app.buttons["reimbursement.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 3), "沒有打開撥款報銷")
        // 帳戶選擇列只顯示名稱，值在 value 或子元素裡(推入清單頁的選擇列，ADR-0004、#88)。
        let receiving = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "收款帳戶")).firstMatch
        let funding = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "撥款公帳")).firstMatch
        XCTAssertTrue(receiving.exists, "撥款報銷沒有「收款帳戶」列")
        // 撥款帳戶與收款帳戶都是空的(上游 ADR 0011、#113):顯示佔位文字;選了撥款帳戶之後才顯示可用餘額。
        XCTAssertTrue(funding.displayedText.contains("請選擇家庭共同基金帳戶"), "撥款帳戶沒有顯示佔位文字:\(funding.displayedText)")
        XCTAssertTrue(receiving.displayedText.contains("請選擇收款個人帳戶"), "收款帳戶沒有顯示佔位文字:\(receiving.displayedText)")
        XCTAssertFalse(row("可用餘額", value: "5,000 元", in: app).exists, "還沒選撥款帳戶就顯示了可用餘額")
        // 沒選就送出:提示缺哪一個，不送出。
        submit.tap()
        XCTAssertTrue(element(in: app, labelContaining: "請選擇家庭共同基金帳戶").waitForExistence(timeout: 3), "沒選撥款帳戶就送出，沒有提示")
        XCTAssertTrue(submit.exists, "沒選撥款帳戶就送出，撥款報銷被關掉了")

        funding.tap()
        let fund = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "家庭共同基金")).firstMatch
        XCTAssertTrue(fund.waitForExistence(timeout: 3), "沒有推入撥款帳戶清單頁")
        fund.tap()
        receiving.tap()
        let meiBank = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "小美薪轉")).firstMatch
        XCTAssertTrue(meiBank.waitForExistence(timeout: 3), "沒有推入收款帳戶清單頁")
        meiBank.tap()
        XCTAssertTrue(receiving.displayedText.contains("小美薪轉"), "收款帳戶不是小美的可收款帳戶:\(receiving.displayedText)")
        XCTAssertFalse(element(in: app, labelContaining: "(活存帳戶)").exists, "帳戶選擇列的值還帶著類型")
        XCTAssertTrue(row("可用餘額", value: "5,000 元", in: app).waitForExistence(timeout: 3), "撥款報銷沒有另起一列顯示撥款帳戶的可用餘額")
        submit.tap()

        XCTAssertTrue(element(in: app, labelContaining: "成功從共同基金撥款報銷 NT$ 600 給 小美").waitForExistence(timeout: 5), "沒有顯示撥款報銷的結果")
        app.buttons["好"].tap()
        let settled = element(in: app, labelContaining: "小美,已全數結清")
        for _ in 0..<5 where !settled.exists { app.swipeUp() }
        XCTAssertTrue(settled.exists, "報銷後沒有結清")
    }

    /// 撥款報銷：焦點在備註欄時，按鍵盤上的「完成」會收起鍵盤(#61)。
    /// 範例帳號建立家庭後，自己就有待報銷(InMemoryHouseholdRepository.myPendingAdvance)。
    @MainActor
    func testDoneOnReimbursementNoteDismissesKeyboard() throws {
        let app = XCUIApplication.launchUITesting(signedIn: true)

        app.tabBars.buttons["家庭"].tap()
        let name = app.textFields["household.createName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("我們家")
        app.buttons["household.create"].tap()

        // 成員列在大數字、長條圖與數字磚下面;點進自己的代墊詳細頁，「報銷沖帳」在「操作」裡(#246)。
        XCTAssertTrue(app.chooseMemberMenuItem("報銷沖帳", memberID: "in-memory-member-1"), "自己的代墊詳細頁沒有報銷入口")
        let note = app.textFields["reimbursement.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 3), "沒有打開撥款報銷")
        note.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "點備註欄後沒有出現鍵盤")
        app.buttons["完成"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "備註欄按「完成」後，鍵盤沒有收起")
    }

    /// 報銷沖帳逐筆勾選(上游 d0424df、#242):有待報銷明細時列出明細、預設全選、報銷金額跟著勾選連動;
    /// 全部取消時不能送出。多個墊付帳戶的分組、「僅選此帳戶」與送出由 `ReimbursementSelectionTests` 驗證。
    @MainActor
    func testReimbursementItemSelection() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold"], signedIn: true)

        app.tabBars.buttons["家庭"].tap()
        XCTAssertTrue(app.chooseMemberMenuItem("報銷沖帳", memberID: "in-memory-member-1"), "自己的代墊詳細頁沒有報銷入口")

        let item = app.switches["reimbursement.item.sample-advance"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "沒有列出待報銷的代墊明細")
        XCTAssertEqual(item.value as? String, "1", "代墊明細預設沒有全選")
        XCTAssertTrue(row("報銷金額", value: "250 元", in: app).exists, "報銷金額不是勾選明細的加總")
        XCTAssertFalse(app.textFields["reimbursement.amount"].exists, "有明細時報銷金額還能手動輸入")

        flip(item)
        XCTAssertTrue(waitForValue("0", of: item), "取消勾選後開關沒有關掉:\(String(describing: item.value))")
        XCTAssertTrue(row("報銷金額", value: "0 元", in: app).waitForExistence(timeout: 3), "取消勾選後報銷金額沒有跟著變")
        XCTAssertTrue(element(in: app, labelContaining: "請至少勾選一筆要報銷的代墊明細").exists, "全部取消沒有說明為什麼不能送出")
        XCTAssertFalse(app.buttons["reimbursement.submit"].isEnabled, "全部取消勾選還能送出")

        flip(item)
        XCTAssertTrue(waitForValue("1", of: item), "重新勾選後開關沒有打開:\(String(describing: item.value))")
        XCTAssertTrue(row("報銷金額", value: "250 元", in: app).waitForExistence(timeout: 3))

        // 帳戶選擇與送出(帶被勾選明細的 ID)由 testReimburseAnotherMembersAdvance 與 ReimbursementSelectionTests 驗證。
    }

    /// 開關在列的最右邊:點整列的中央會落在標籤上，改點開關本身所在的右側。
    @MainActor
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    @MainActor
    private func waitForValue(_ expected: String, of element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// 「沖銷」「標記處理」在家庭頁成員列右側的 ⋯(#274),成員詳細頁的 toolbar 不再放動作。
    @MainActor
    func testMemberActionsAreInTheFamilyRowMenuNotTheDetailToolbar() throws {
        let app = XCUIApplication.launchUITesting(flags: ["-uiTestingJoinedHousehold"], signedIn: true)
        app.tabBars.buttons["家庭"].tap()

        for item in ["明細", "報銷沖帳", "標記處理"] {
            XCTAssertTrue(app.memberMenuContains(item, memberID: "in-memory-member-1"), "成員列 ⋯ 沒有「\(item)」")
        }
        app.openMemberDetail("in-memory-member-1")
        XCTAssertTrue(app.navigationBars["小明"].waitForExistence(timeout: 5), "沒有推入自己的代墊詳細頁")
        XCTAssertFalse(app.navigationBars["小明"].buttons["household.reimburse.in-memory-member-1"].exists, "詳細頁 toolbar 不該再有報銷沖帳")
        XCTAssertFalse(app.staticTexts["操作"].exists, "詳細頁不該再有 Section「操作」")
    }

    /// 一般列(`AmountRow`):VoiceOver 念標籤，值是金額。
    @MainActor
    private func row(_ label: String, value: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND value == %@", label, value)).firstMatch
    }

    @MainActor
    private func element(in app: XCUIApplication, labelContaining text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

}
