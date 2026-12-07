import MyMoneyDomain
import SwiftUI

/// 家庭公用帳戶禁止記錄個人私帳(上游 `308ad99`、#260、#261):共同基金、預留金子帳戶、公用現金錢包與家庭信用卡
/// 的餘額與待繳由全體成員共擔,記成私帳會讓其他成員看不到、卻實質扣掉公款。
///
/// 這是畫面層的篩選,讓使用者走不到後端會回 400 的那一步;最終的判斷在後端,iOS 不複製它的判斷,
/// 後端仍然拒絕時照顯示後端的訊息。記帳、快速記帳、編輯收支明細與週期收支表單共用。
enum JointAccountGuard {
    /// 已選的公用帳戶因為改成私帳被清空時,帳戶欄位旁邊的提示。
    static let notice = "家庭公用帳戶不能記個人私帳，請改選個人帳戶或改記家庭公帳"

    /// 私帳而名下沒有任何個人帳戶:送出時的說明。
    static let noPersonalAccount = "沒有個人帳戶可以記個人私帳，請改記家庭公帳，或先建立個人帳戶"

    /// 歸屬為家庭公帳時完整列出(公用帳戶加本人私人帳戶,保留個人代墊公帳);個人私帳不列公用帳戶。
    static func selectable(_ accounts: [Account], isShared: Bool) -> [Account] {
        isShared ? accounts : accounts.filter { !$0.isJointFund }
    }

    /// 這個帳戶記成私帳會被後端擋下。
    static func isBlockedForPersonal(_ id: AccountID?, among accounts: [Account]) -> Bool {
        guard let id else { return false }
        return accounts.first { $0.id == id }?.isJointFund == true
    }
}

/// 有「歸屬」與「帳戶」兩個欄位的表單 model(記一筆、編輯收支明細、週期收支)。
/// 歸屬改成私帳(或打開歷史異常的紀錄)時,已選的公用帳戶清空並寫提示,只在這裡實作一份。
@MainActor
protocol JointAccountGuarded: AnyObject {
    var isShared: Bool { get }
    var accountID: AccountID? { get set }
    var accounts: [Account] { get }
    /// 帳戶欄位旁邊的提示:被清空時才有;重新選了帳戶或改回公帳就消失。
    var accountNotice: String? { get set }
    /// 不受防線影響的紀錄(成對系統紀錄鎖定帳戶,後端的成對編輯在防線之前就處理完了)。
    var isExemptFromJointAccountGuard: Bool { get }
}

extension JointAccountGuarded {
    var isExemptFromJointAccountGuard: Bool { false }

    /// 私帳記在公用帳戶:帳戶清空、寫提示(不替使用者選別的帳戶)。改回公帳時提示消失。
    func enforceJointAccountGuard() {
        guard !isExemptFromJointAccountGuard else { return }
        if isShared {
            accountNotice = nil
        } else if JointAccountGuard.isBlockedForPersonal(accountID, among: accounts) {
            accountID = nil
            accountNotice = JointAccountGuard.notice
        }
    }
}

/// 帳戶欄位旁邊的提示列:已選的公用帳戶因為改成私帳被清空時才出現,出現的當下用 VoiceOver 念出來。
/// 記帳、編輯收支明細與週期收支表單共用。
struct JointAccountNoticeRow: View {
    let notice: String
    let identifier: String

    var body: some View {
        Text(notice)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(identifier)
            .onAppear { AccessibilityNotification.Announcement(notice).post() }
    }
}
