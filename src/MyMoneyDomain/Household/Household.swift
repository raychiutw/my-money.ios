import Foundation

/// 家庭裡的角色。raw value 是後端的 `role`。
public enum HouseholdRole: String, Hashable, Sendable {
    /// 家庭管理員：建立家庭的人，可以邀請、移除一般成員，也可以替任何成員從共同基金撥款報銷(上游 ADR 0013)。
    case admin
    case member
}

/// 家庭成員名冊的一個人。
public struct HouseholdMember: Hashable, Sendable, Identifiable {
    public let userID: UserID
    public let name: String
    public let email: String
    public let role: HouseholdRole
    public let joinedAt: Date

    public init(userID: UserID, name: String, email: String, role: HouseholdRole, joinedAt: Date) {
        self.userID = userID
        self.name = name
        self.email = email
        self.role = role
        self.joinedAt = joinedAt
    }

    public var id: UserID { userID }
}

/// 家庭(Household):每個人同時最多屬於一個。
public struct Household: Hashable, Sendable {
    public let name: String
    public let myRole: HouseholdRole
    /// 家庭管理員在前，同角色依加入時間排序(後端的順序)。
    public let members: [HouseholdMember]

    public init(name: String, myRole: HouseholdRole, members: [HouseholdMember]) {
        self.name = name
        self.myRole = myRole
        self.members = members
    }
}

/// 邀請碼，格式是 `FAM-XXXX`,7 天內有效。
public struct HouseholdInvitation: Hashable, Sendable, Identifiable {
    public let code: String
    public let expiresAt: Date

    public init(code: String, expiresAt: Date) {
        self.code = code
        self.expiresAt = expiresAt
    }

    public var id: String { code }
}

/// 家庭(`/households`)。
public protocol HouseholdRepository: Sendable {
    /// 我目前的家庭;還沒加入時是 `nil`。
    func current() async throws -> Household?

    /// 建立家庭，我是家庭管理員。
    func create(name: String) async throws

    func join(code: String) async throws

    /// 每次呼叫都產生一組新的邀請碼;只有家庭管理員可以，一般成員回 403。
    func invite() async throws -> HouseholdInvitation

    /// 離開;最後一位成員離開時，後端會刪掉整個家庭。
    func leave() async throws

    /// 只有家庭管理員可以移除一般成員。
    func removeMember(_ userID: UserID) async throws

    /// 每位成員的家庭公帳代墊統計與明細;還沒加入家庭時是空的。
    /// 已結清與報銷單依上游 ADR 0051 分頁:`historyOffset` 與 `historyLimit` 兩個清單共用(`nil` 是後端預設的一批);待報銷維持全量。
    func advances(historyOffset: Int, historyLimit: Int?) async throws -> [HouseholdAdvance]

    /// 從家庭共同基金撥款報銷代墊款。回傳後端的訊息;一般成員替其他成員撥款時回 403。
    func reimburse(_ reimbursement: Reimbursement) async throws -> String

    /// 解除報銷(上游 ADR 0027):把已結清的代墊明細退回待報銷。只有該筆的記錄者或家庭管理員可以(其他人回 403)。回傳後端的訊息。
    func unlinkAdvance(_ id: TransactionID) async throws -> String

    /// 標記已額外處理(上游 `fe90634`):把這位成員的幾筆公帳代墊直接移出待報銷，不動共同基金、不產生撥款流水。
    /// 家庭管理員可以替任何成員做，一般成員只能做自己的(其他人回 403)。回傳後端的訊息。
    func markAdvancesSettled(for memberID: UserID, ids: [TransactionID]) async throws -> String

    /// 修改撥款或繳回沖帳紀錄(上游 ADR 0031、`2fdc890`、`0a696ff`):只改金額、日期、備註,個人帳戶與收支方向不變;後端同步更新共同基金那一端與雙邊餘額。
    /// 金額低於已結清代墊明細合計時後端回 400。家庭管理員或該成員本人才行(其他人回 403)。
    func updateReimbursement(
        _ id: TransactionID, accountID: AccountID, amount: Money, date: CalendarDay, note: String, direction: ReimbursementDirection
    ) async throws

    /// 刪除撥款沖帳紀錄:成對刪除兩端、回滾餘額,被它結清的代墊退回待報銷。
    func deleteReimbursement(_ id: TransactionID) async throws
}

extension HouseholdRepository {
    /// 第一批(後端預設的一批已結清與報銷單)。
    public func advances() async throws -> [HouseholdAdvance] {
        try await advances(historyOffset: 0, historyLimit: nil)
    }
}
