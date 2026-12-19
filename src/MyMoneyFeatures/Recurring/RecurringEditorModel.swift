import Foundation
import MyMoneyDomain
import Observation

/// 新增或編輯週期收支的 sheet(parity.md「週期收支」)。
@MainActor
@Observable
public final class RecurringEditorModel: Submitting, JointAccountGuarded {
    /// 關聯帳戶的選項(銀行存款帳戶與信用卡帳戶都可以)。
    public private(set) var accounts: [Account] = []
    /// 切換支出／收入時解除分類鎖定並重跑詞庫推薦;無推薦時收入預設「薪資」、支出預設「其他」(上游 `a90d2b7`)。
    public var type: TransactionType = .expense {
        didSet {
            guard type != oldValue else { return }
            isCategoryChosen = false
            if let result = CategoryRecommender.recommend(note: name, type: type) {
                category = result.category
                recommendation = result
            } else {
                category = type == .income ? .salary : .other
                recommendation = nil
            }
        }
    }
    /// 項目名稱。未手動改過分類時，依詞庫自動推薦分類(上游 `a90d2b7`,無歷史層)。
    public var name = "" {
        didSet {
            guard name != oldValue else { return }
            preselectCategory()
        }
    }
    /// 標準分類(上游 `a90d2b7`):新增預設「其他」，編輯既有項目開啟時鎖定原分類(無效分類回退「其他」)。
    public var category: TransactionCategory = .other
    /// 目前分類是依名稱自動推薦的結果(只走詞庫層);手動選分類、編輯開啟或無命中時是 `nil`。
    public private(set) var recommendation: CategoryRecommendation?
    /// 分類推薦提示文字，例如「智慧推薦為【數位訂閱】」。
    public var categoryHintText: String? { recommendation?.hintText }
    /// 使用者手動選過分類或編輯既有項目開啟時鎖定，不再被名稱推薦覆蓋。
    public private(set) var isCategoryChosen = false

    public var categories: [TransactionCategory] {
        type == .expense ? TransactionCategory.expenseCategories : TransactionCategory.incomeCategories
    }

    public var amountText = ""
    /// 切換週期時，月份超出新週期的範圍就重設為第一項(月繳、每週一律是 1);
    /// 切到每週時，超出 1～7 的日期重設為週一(跟 web 的 `handleCycleChange` 一樣)。
    public var cycle: RecurringCycle = .monthly {
        didSet {
            monthOfCycle = cycle.clampedMonth(monthOfCycle)
            dayOfCycle = cycle.clampedDay(dayOfCycle)
        }
    }
    /// 扣款日或入帳日：每月 1 到 31 號;每週是星期幾 1(週一)到 7(週日)。
    public var dayOfCycle = 1
    /// 繳費月份(`month_of_cycle`，#131):月繳沒有這個欄位(固定 1)，其他週期依 `monthOptions` 選。
    public var monthOfCycle = 1
    /// 關聯帳戶;`nil` 是「無特定帳戶」。選了帳戶就依帳戶帶入歸屬(家庭公帳的帳戶 → 家庭公帳，個人帳戶 → 個人私帳)，
    /// 選「無特定帳戶」不動歸屬;之後仍可手動改(上游 ADR 0016，跟 web 的 onChange 一致)。
    public var accountID: AccountID? {
        didSet {
            guard let accountID else { return }
            accountNotice = nil
            guard let account = accounts.first(where: { $0.id == accountID }) else { return }
            isShared = account.isJointFund
        }
    }
    /// 歸屬:家庭公帳是 `true`。新增時預設隨視角(`sharedByDefault`)，編輯時是項目目前的歸屬。
    /// 改成私帳時,已選的家庭公用帳戶會被清空(回到「無特定帳戶」)並寫提示(`JointAccountGuard`,上游 `308ad99`)。
    public var isShared: Bool {
        didSet {
            guard isShared != oldValue else { return }
            enforceJointAccountGuard()
        }
    }

    /// 目前歸屬可以選的關聯帳戶:家庭公帳是完整清單,個人私帳不列家庭公用帳戶。
    public var selectableAccounts: [Account] { JointAccountGuard.selectable(accounts, isShared: isShared) }

    /// 關聯帳戶旁邊的提示:已選的公用帳戶因為改成私帳(或歷史異常的項目)被清空時才有;重新選了帳戶或改回公帳就消失。
    public package(set) var accountNotice: String?

    // 關聯帳戶是選填(上游 ADR 0011),清空後可以直接儲存成「無特定帳戶」,所以不像記帳那樣強制改選。

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    public let title: String

    @ObservationIgnored private let editingID: RecurringItemID?
    @ObservationIgnored private let repository: any RecurringRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let dataVersion: DataVersion
    /// 新增時記住上次主動選的關聯帳戶(#273、#279);編輯與 `nil` 都不記。
    @ObservationIgnored private let accountMemory: AccountMemory?
    @ObservationIgnored private var didRecall = false

    /// 新增：預設週期支出、每月、1 號、無特定帳戶;歸屬預設隨視角:家庭公帳視角 → 家庭公帳，其他 → 個人私帳(`sharedByDefault`)。
    public init(
        adding: Void, sharedByDefault: Bool = false, repository: any RecurringRepository, accounts: any AccountRepository,
        dataVersion: DataVersion, accountMemory: AccountMemory? = nil
    ) {
        self.accountMemory = accountMemory
        title = "新增週期收支"
        editingID = nil
        isShared = sharedByDefault
        self.repository = repository
        accountRepository = accounts
        self.dataVersion = dataVersion
    }

    public init(editing item: RecurringItem, repository: any RecurringRepository, accounts: any AccountRepository, dataVersion: DataVersion) {
        accountMemory = nil
        title = "編輯週期收支"
        editingID = item.id
        type = item.type
        name = item.name
        let validCategories = item.type == .expense ? TransactionCategory.expenseCategories : TransactionCategory.incomeCategories
        category = validCategories.contains(item.category) ? item.category : .other
        isCategoryChosen = true
        amountText = "\(item.amount.amount)"
        cycle = item.cycle
        dayOfCycle = item.dayOfCycle
        monthOfCycle = item.monthOfCycle
        accountID = item.accountID
        isShared = item.isShared
        self.repository = repository
        accountRepository = accounts
        self.dataVersion = dataVersion
    }

    /// 目前週期的繳費月份選項(文字照上游 web);月繳沒有，不顯示月份欄位。
    public var monthOptions: [RecurringMonthOption] {
        switch cycle {
        case .weekly, .monthly: []
        case .bimonthly:
            [
                RecurringMonthOption(value: 1, title: "單數月（1、3、5、7、9、11月）"),
                RecurringMonthOption(value: 2, title: "雙數月（2、4、6、8、10、12月）"),
            ]
        case .quarterly, .semiannual:
            cycle.monthChoices.map { RecurringMonthOption(value: $0, title: "\(cycle.monthList(from: $0, separator: "、")) 月") }
        case .annual:
            cycle.monthChoices.map { RecurringMonthOption(value: $0, title: "每年 \($0) 月") }
        }
    }

    /// 月份欄位的標籤:年繳是「扣款月份／入帳月份」，雙月繳是「單數或雙數月」，其他是「起算月份」(同 web)。
    public var monthTitle: String {
        switch cycle {
        case .annual: type == .expense ? "扣款月份" : "入帳月份"
        case .bimonthly: "單數或雙數月"
        default: "起算月份"
        }
    }

    /// 日期欄位的標籤：每週是「扣款星期／入帳星期」,其他是「扣款日／入帳日」(同 web)。
    public var dayTitle: String {
        let action = type == .expense ? "扣款" : "入帳"
        return cycle == .weekly ? "\(action)星期" : "\(action)日"
    }

    /// 日期欄位的選項：每週是「每週一」…「每週日」,其他是「1 號」…「31 號」。
    public var dayOptions: [RecurringDayOption] {
        cycle.dayChoices.map {
            RecurringDayOption(value: $0, title: cycle == .weekly ? "每\(RecurringItem.weekdayName($0))" : "\($0) 號")
        }
    }

    /// 打開 sheet 時呼叫：載入資產帳戶。新增時關聯帳戶是「無特定帳戶」,不預選第一個
    /// (上游 ADR 0011:週期收支的關聯帳戶是選填;使用者在帳戶載入之前就選了的話，保留他的選擇)。
    public func prepare() async {
        do {
            accounts = try await accountRepository.accounts()
        } catch {
            errorMessage = error.localizedDescription
            // 載入失敗:還沒有可選的帳戶,下次重試成功時再帶入記憶(不能先標成已帶入)。
            return
        }
        // 歷史上已經存在的「私帳記在公用帳戶」:不自動改寫,打開時清空並提示(上游 CONTEXT)。
        enforceJointAccountGuard()
        // 新增時帶入上次主動選的關聯帳戶(只帶一次,使用者在這之前選了或之後改回「無特定帳戶」都不再補)。
        guard !didRecall else { return }
        didRecall = true
        if accountID == nil { accountID = accountMemory?.recall(among: selectableAccounts) }
    }

    /// 手動選擇標準分類:鎖定，之後名稱怎麼改都不再覆蓋，提示也清掉。
    public func chooseCategory(_ category: TransactionCategory) {
        self.category = category
        isCategoryChosen = true
        recommendation = nil
    }

    private func preselectCategory() {
        guard !isCategoryChosen else { return }
        guard let result = CategoryRecommender.recommend(note: name, type: type) else {
            recommendation = nil
            return
        }
        category = result.category
        recommendation = result
    }

    /// 儲存;成功時回傳 `true`(sheet 關閉)並遞增資料版本。
    public func save() async -> Bool {
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "請填寫項目名稱"
            return false
        }
        guard let amount = positiveAmount(amountText, label: "每期金額") else { return false }
        let draft = RecurringDraft(
            name: trimmedName, type: type, category: category, amount: amount, cycle: cycle,
            dayOfCycle: cycle.clampedDay(dayOfCycle), monthOfCycle: cycle.clampedMonth(monthOfCycle),
            accountID: accountID, isShared: isShared
        )
        guard await submitting(failure: "儲存失敗", {
            if let editingID {
                try await repository.update(editingID, with: draft)
            } else {
                try await repository.create(draft)
            }
        }) != nil else { return false }
        dataVersion.bump()
        // 只記主動選過的帳戶:儲存成「無特定帳戶」不覆蓋記憶。
        if let accountID { accountMemory?.remember(accountID) }
        return true
    }
}

/// 繳費月份的一個選項(#131)。
public struct RecurringMonthOption: Identifiable, Hashable, Sendable {
    public let value: Int
    public let title: String

    public var id: Int { value }
}

/// 扣款日或入帳日的一個選項。
public struct RecurringDayOption: Identifiable, Hashable, Sendable {
    public let value: Int
    public let title: String

    public var id: Int { value }
}
