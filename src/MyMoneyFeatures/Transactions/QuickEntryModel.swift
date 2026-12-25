import Foundation
import MyMoneyDomain
import Observation

/// 以預設草稿開啟「記一筆」新增模式的資料（供總覽常用選項與複製收支共用，不被 `AccountMemory` 覆蓋）。
public struct QuickEntryPrefill: Hashable, Sendable {
    public var type: TransactionType
    public var category: TransactionCategory
    public var isShared: Bool
    public var amountText: String
    public var note: String
    public var date: CalendarDay?
    public var accountID: AccountID?
    public var activeQuickPresetID: QuickEntryPresetID?
    public var shouldFocusAmount: Bool

    public init(
        type: TransactionType,
        category: TransactionCategory,
        isShared: Bool,
        amountText: String,
        note: String,
        date: CalendarDay? = nil,
        accountID: AccountID? = nil,
        activeQuickPresetID: QuickEntryPresetID? = nil,
        shouldFocusAmount: Bool = false
    ) {
        self.type = type
        self.category = category
        self.isShared = isShared
        self.amountText = amountText
        self.note = note
        self.date = date
        self.accountID = accountID
        self.activeQuickPresetID = activeQuickPresetID
        self.shouldFocusAmount = shouldFocusAmount
    }
}

/// 「記一筆」sheet(parity.md「總覽」的記一筆)。每個 session 一份，讓下一筆沿用上一筆的選擇。
@MainActor
@Observable
public final class QuickEntryModel: Submitting, JointAccountGuarded {
    public private(set) var accounts: [Account] = []
    private var recurringItems: [RecurringItem] = []

    /// 全部常用記帳選項（上游 `b3c0a9e`、ADR-0049）。
    public private(set) var quickPresets: [QuickEntryPreset] = []
    /// 目前套用中的常用記帳選項 ID（供膠囊外框標示）。
    public private(set) var activeQuickPresetID: QuickEntryPresetID?
    /// 送出成功後同時存為常用記帳選項（預設關閉，僅新增模式顯示）。
    public var saveAsQuickPreset = false
    /// 每次套用未設金額的常用選項時遞增，讓表單將焦點移至金額欄。
    public private(set) var amountFocusToken = 0
    /// 新增模式顯示常用記帳選項區塊與「同時存為常用記帳選項」開關。
    public var supportsQuickPresets: Bool { quickPresetsRepository != nil }

    public let title = "記一筆"

    /// 家庭公帳(預設)或個人私帳。改成私帳時,已選的家庭公用帳戶會被清空並寫提示(`JointAccountGuard`)。
    public var isShared = true {
        didSet {
            guard isShared != oldValue else { return }
            enforceJointAccountGuard()
        }
    }

    /// 目前歸屬可以選的帳戶:家庭公帳是完整清單,個人私帳不列家庭公用帳戶。
    public var selectableAccounts: [Account] { JointAccountGuard.selectable(accounts, isShared: isShared) }

    /// 帳戶欄位旁邊的提示:已選的公用帳戶因為改成私帳被清空時才有;重新選了帳戶或改回公帳就消失。
    public package(set) var accountNotice: String?


    /// 切到支出時分類重設為「餐飲」,切到收入時重設為「薪資」(跟 web 一樣);依備註推薦的提示跟著清掉。
    public var type: TransactionType = .expense {
        didSet {
            guard type != oldValue else { return }
            category = type == .expense ? .dining : .salary
            recommendation = nil
            selectedPresetID = nil
        }
    }

    public var category: TransactionCategory = .dining
    public var amountText = ""

    /// 備註。還沒手動選過分類時，每次改動都依備註推薦分類(`preselectCategory`)。
    public var note = "" {
        didSet {
            guard note != oldValue else { return }
            preselectCategory()
        }
    }

    /// 目前分類是依備註自動預選的結果;使用者手動選分類、切換類型或沒有命中時是 `nil`。
    public private(set) var recommendation: CategoryRecommendation?

    /// 記一筆還沒有建立時間(建立之後才有)。
    public var createdAtText: String? { nil }
    public var updatedAtText: String? { nil }

    /// 分類旁邊的提示文字:歷史命中是「依歷史習慣推薦【分類】」,詞庫命中是「智慧推薦為【分類】」。
    public var categoryHintText: String? { recommendation?.hintText }

    /// 記一筆沒有鎖定的欄位(只有編輯成對系統紀錄才鎖)。
    public var isStructureLocked: Bool { false }
    public var lockedNotice: String? { nil }
    public var lockedAccountName: String? { nil }
    /// 新增模式本身已在建立新收支，表單底部不顯示「複製為新收支」。
    public var canDuplicate: Bool { false }

    /// 使用者這次打開之後手動選過分類:鎖定，之後不論備註怎麼改，都不再覆蓋他的選擇。
    public private(set) var isCategoryChosen = false
    public var date: CalendarDay
    public var accountID: AccountID? {
        didSet {
            // 切到非信用卡的帳戶:「列入下期帳單」收起並重設(上游 ADR 0020)。
            if !isCreditCardSelected { defersToNextStatement = false }
            if accountID != nil { accountNotice = nil }
        }
    }

    /// 列入下期帳單(商家延遲請款、跨結帳日刷卡或跨期退款);只有選了信用卡才有，預設不勾。
    public var defersToNextStatement = false

    public var isCreditCardSelected: Bool {
        accounts.first { $0.id == accountID }?.kind == .creditCard
    }

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    public var categories: [TransactionCategory] {
        let fixed = type == .expense ? TransactionCategory.expenseCategories : TransactionCategory.incomeCategories
        // 複製舊資料或機器人記帳的清單外分類時，保留該分類可選。
        return fixed.contains(category) ? fixed : fixed + [category]
    }

    @ObservationIgnored private let transactions: any TransactionRepository
    @ObservationIgnored private let accountRepository: any AccountRepository
    @ObservationIgnored private let recurringRepository: any RecurringRepository
    @ObservationIgnored private let quickPresetsRepository: (any QuickEntryPresetRepository)?
    @ObservationIgnored private let dataVersion: DataVersion
    @ObservationIgnored private let today: () -> CalendarDay
    /// 記住上次選的帳戶(#273);`nil` 是不記(帳戶永遠從空白開始)。
    @ObservationIgnored private let accountMemory: AccountMemory?
    /// 近 3 個月的備註歷史，給智慧推薦的第一層用;還沒載入或載入失敗時是空的。
    @ObservationIgnored private var noteHistory = NoteHistory.empty
    /// 這一次打開是否已經帶入過記憶(`prepare` 會因為從帳戶清單頁返回而再跑，不能把使用者清掉的選擇又補回來)。
    @ObservationIgnored private var hasRecalled = false
    /// 是否已透過 `preparePrefill` 預填草稿：下一次 `startNewEntry()` 消費此標記而不重設欄位。
    @ObservationIgnored private var hasStagedPrefill = false

    public init(
        transactions: any TransactionRepository,
        accounts: any AccountRepository,
        recurring: any RecurringRepository,
        quickPresets: (any QuickEntryPresetRepository)? = nil,
        dataVersion: DataVersion,
        accountMemory: AccountMemory? = nil,
        today: @escaping () -> CalendarDay = { CalendarDay.today() }
    ) {
        self.transactions = transactions
        accountRepository = accounts
        recurringRepository = recurring
        quickPresetsRepository = quickPresets
        self.dataVersion = dataVersion
        self.accountMemory = accountMemory
        self.today = today
        date = today()
    }

    /// 開始新的一筆(sheet 打開的那一次):帳戶是空的,不擅自預選(上游 ADR 0011「顯式帳戶選取」，#109);
    /// 唯一的例外是使用者自己上次送出時選的帳戶(#273,刻意偏離,見 `AccountMemory`)，仍可改選;也從沒鎖定分類、沒有推薦提示開始。
    /// 若已呼叫 `preparePrefill(_:)` / `preparePreset(_:)` 預填草稿，則保留預填內容不被 `AccountMemory` 覆蓋。
    ///
    /// 跟 `prepare` 分開:表單的 `.task` 在從帳戶清單頁返回時會再跑一次 `prepare`,不能因此清掉剛選的帳戶與分類的鎖定。
    public func startNewEntry() {
        if hasStagedPrefill {
            hasStagedPrefill = false
            return
        }
        selectedPresetID = nil
        activeQuickPresetID = nil
        saveAsQuickPreset = false
        isCategoryChosen = false
        recommendation = nil
        accountID = accountMemory?.recall(among: selectableAccounts)
        hasRecalled = !accounts.isEmpty
    }

    /// 以預設草稿開啟新增模式（不被 `AccountMemory` 覆蓋），供總覽常用選項與複製收支複用。
    public func preparePrefill(_ prefill: QuickEntryPrefill) {
        errorMessage = nil
        accountNotice = nil
        selectedPresetID = nil
        saveAsQuickPreset = false
        defersToNextStatement = false
        type = prefill.type
        category = prefill.category
        isCategoryChosen = true
        recommendation = nil
        isShared = prefill.isShared
        note = prefill.note
        amountText = prefill.amountText
        date = prefill.date ?? today()
        if accounts.isEmpty {
            accountID = prefill.accountID
        } else if let candidate = prefill.accountID, selectableAccounts.contains(where: { $0.id == candidate }) {
            accountID = candidate
        } else {
            accountID = nil
        }
        accountNotice = nil
        activeQuickPresetID = prefill.activeQuickPresetID
        if prefill.shouldFocusAmount {
            amountFocusToken += 1
        }
        hasRecalled = true
        hasStagedPrefill = true
    }

    /// 以指定的常用記帳選項預填並啟動新增模式。
    public func preparePreset(_ preset: QuickEntryPreset) {
        let trimmedNote = preset.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let validAmount = preset.amount.flatMap { $0.amount > 0 ? $0 : nil }
        preparePrefill(QuickEntryPrefill(
            type: preset.type,
            category: preset.category,
            isShared: preset.isShared,
            amountText: validAmount.map { "\($0.amount)" } ?? "",
            note: trimmedNote.isEmpty ? preset.name : preset.note,
            date: today(),
            accountID: preset.accountID,
            activeQuickPresetID: preset.id,
            shouldFocusAmount: validAmount == nil
        ))
    }

    /// 以既有的收支明細複製為新收支草稿並啟動新增模式（上游 `20285f4`）。
    /// 排除 4 種系統分類；不可複製時回傳 `false` 且不改動表單。
    @discardableResult
    public func prepareDuplicate(_ transaction: Transaction) -> Bool {
        guard transaction.canDuplicate else { return false }
        preparePrefill(QuickEntryPrefill(
            type: transaction.type,
            category: transaction.category,
            isShared: transaction.isShared,
            amountText: "\(transaction.amount.amount)",
            note: transaction.note,
            date: today(),
            accountID: transaction.accountID,
            activeQuickPresetID: nil,
            shouldFocusAmount: false
        ))
        return true
    }

    /// 載入資產帳戶(表單出現時呼叫，可以重複呼叫);已選的帳戶不在可選清單裡了才清掉。不預選任何帳戶。
    public func prepare() async {
        errorMessage = nil
        var loaded = true
        do {
            accounts = try await accountRepository.accounts()
        } catch {
            errorMessage = error.localizedDescription
            loaded = false
        }
        if let accountID, !selectableAccounts.contains(where: { $0.id == accountID }) {
            self.accountID = nil
        }
        // 開 sheet 時帳戶清單可能還沒載好:載好之後補帶入上次的帳戶(使用者還沒選時才補)。
        if accountID == nil, !hasRecalled { accountID = accountMemory?.recall(among: selectableAccounts) }
        // 載入失敗時還不算帶入過:重試成功再帶入。
        if loaded { hasRecalled = true }
    }

    /// 載入全部常用記帳選項。失敗時靜默回空，不影響記帳。
    public func loadQuickPresets() async {
        guard let quickPresetsRepository else {
            quickPresets = []
            return
        }
        quickPresets = (try? await quickPresetsRepository.presets()) ?? []
    }

    /// 在表單內套用常用記帳選項（ADR-0049）：
    /// - 帶入 type、category（鎖定分類、清除推薦）、isShared、note（空時取 name）、amountText（未設時清空並對焦金額欄）
    /// - accountID 經 `JointAccountGuard.selectable` 驗證有效才帶入，未綁定或無效時清空強制手動選（不沿用 AccountMemory）
    /// - 重置週期項目選取 `selectedPresetID = nil`
    public func applyQuickPreset(_ preset: QuickEntryPreset) {
        errorMessage = nil
        selectedPresetID = nil
        type = preset.type
        category = preset.category
        isCategoryChosen = true
        recommendation = nil
        isShared = preset.isShared
        let trimmedNote = preset.note.trimmingCharacters(in: .whitespacesAndNewlines)
        note = trimmedNote.isEmpty ? preset.name : preset.note
        if let amount = preset.amount, amount.amount > 0 {
            amountText = "\(amount.amount)"
        } else {
            amountText = ""
            amountFocusToken += 1
        }
        if let candidate = preset.accountID, selectableAccounts.contains(where: { $0.id == candidate }) {
            accountID = candidate
        } else {
            accountID = nil
        }
        accountNotice = nil
        activeQuickPresetID = preset.id
        hasRecalled = true
    }

    /// 「帶入」選「不套用(手動輸入)」:清掉週期項目與常用選項的標記,已填的金額、備註、分類不動。
    public func clearBringIn() {
        selectedPresetID = nil
        activeQuickPresetID = nil
    }

    /// 管理畫面更新常用選項後同步回記帳表單。
    public func syncQuickPresets(_ updated: [QuickEntryPreset]) {
        quickPresets = updated
        if let activeID = activeQuickPresetID, !updated.contains(where: { $0.id == activeID }) {
            activeQuickPresetID = nil
        }
    }

    /// 「我的」→「常用記帳選項」一列右側的筆數(#414)。
    public var quickPresetsCountText: String { "\(quickPresets.count) 筆" }
    public var quickPresetsRowSpokenText: String { "常用記帳選項,\(quickPresets.count) 筆" }

    /// 開啟常用記帳選項管理 sheet（回傳 `nil` 表示未注入 repository）。
    public func makeQuickPresetsManager() -> QuickPresetsManagerModel? {
        guard let quickPresetsRepository else { return nil }
        return QuickPresetsManagerModel(
            repository: quickPresetsRepository,
            accounts: accountRepository,
            initialPresets: quickPresets,
            initialAccounts: accounts
        ) { [weak self] updated in
            self?.syncQuickPresets(updated)
            self?.dataVersion.bump()
        }
    }

    /// 「帶入週期項目」的候選(上游 2631757):目前類型的週期項目，私帳與看得到的公帳都有;沒有時畫面不顯示選單。
    public var presetCandidates: [RecurringItem] { recurringItems.filter { $0.type == type } }

    /// 選了的週期項目;`nil` 是「不套用(手動輸入)」。選了帶入金額、備註與該項目設定的有效標準分類(上游 `a90d2b7`,若尚未手動改過分類;
    /// 無有效標準分類時回退依備註推薦)，不動帳戶、歸屬、日期(上游 CONTEXT 的顯式帳戶原則);選回 `nil` 保留已填的內容。只是範本，送出的收支不帶關聯。
    public var selectedPresetID: RecurringItemID? {
        didSet {
            guard selectedPresetID != oldValue,
                  let item = presetCandidates.first(where: { $0.id == selectedPresetID }) else { return }
            // 常用記帳選項與週期項目互斥(#413):選了週期項目,「帶入」那一列只顯示它。
            activeQuickPresetID = nil
            amountText = "\(item.amount.amount)"
            note = item.name
            guard !isCategoryChosen else { return }
            if categories.contains(item.category) {
                category = item.category
                recommendation = nil
            } else {
                // 備註原本就是項目名稱時 `note` 的 didSet 不會推薦;web 每次選取都重算。
                preselectCategory()
            }
        }
    }

    public var presetTitle: String { "帶入週期\(type == .expense ? "支出" : "收入")項目(選填)" }

    /// 載入週期項目(scope 全部)。失敗當作沒有候選:只是少了選單，記一筆照常可用。
    public func loadRecurringPresets() async {
        recurringItems = (try? await recurringRepository.items(scope: .all)) ?? []
    }

    /// 使用者手動選分類:鎖定，之後備註怎麼改都不再覆蓋，提示也清掉。
    public func chooseCategory(_ category: TransactionCategory) {
        self.category = category
        isCategoryChosen = true
        recommendation = nil
    }

    /// 載入近 3 個月內最近 200 筆(後端一頁的上限,一次請求)的備註當歷史(智慧推薦的第一層,#318)。失敗或很慢都不擋記帳:沒有歷史就只走詞庫。
    /// 載完時如果已經有備註、而且還沒手動選過分類，照新的歷史重新推薦一次。
    public func loadNoteHistory() async {
        let end = today()
        do {
            let recent = try await transactions.transactions(from: end.addingMonths(-3), to: end, scope: .all, limit: 200, offset: 0)
            noteHistory = NoteHistory(transactions: recent)
        } catch {
            noteHistory = .empty
        }
        preselectCategory()
    }

    /// 備註變更時依備註推薦分類(還沒手動選過才做):有結果就改分類並記下來源;沒結果就清掉提示，分類不動。
    private func preselectCategory() {
        guard !isCategoryChosen else { return }
        guard let result = CategoryRecommender.recommend(note: note, type: type, history: noteHistory) else {
            recommendation = nil
            return
        }
        category = result.category
        recommendation = result
    }

    /// 送出;成功時回傳 `true`(sheet 關閉)。清空金額、備註、日期和帳戶，類型、分類、歸屬保留給下一筆。
    public func save() async -> Bool {
        errorMessage = nil
        guard !accounts.isEmpty else {
            errorMessage = "請先至「帳戶」建立至少一個帳戶"
            return false
        }
        guard !selectableAccounts.isEmpty else {
            errorMessage = JointAccountGuard.noPersonalAccount
            return false
        }
        guard let accountID else {
            errorMessage = "請選擇扣款或存入帳戶"
            return false
        }
        guard let amount = positiveAmount(amountText, label: "金額") else { return false }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldSaveAsPreset = saveAsQuickPreset
        let presetDraft = QuickEntryPresetDraft(
            name: trimmedNote.isEmpty ? category.name : trimmedNote,
            type: type,
            category: category,
            amount: amount,
            note: trimmedNote,
            isShared: isShared,
            accountID: accountID
        )
        guard await submitting(failure: "記帳失敗", {
            try await transactions.create(TransactionDraft(
                accountID: accountID,
                type: type,
                category: category,
                amount: amount,
                note: trimmedNote,
                date: date,
                isShared: isShared,
                defersToNextStatement: isCreditCardSelected && defersToNextStatement
            ))
        }) != nil else { return false }
        if shouldSaveAsPreset, let quickPresetsRepository {
            if let created = try? await quickPresetsRepository.create(presetDraft) {
                quickPresets.append(created)
            }
        }
        dataVersion.bump()
        accountMemory?.remember(accountID)
        amountText = ""
        note = ""
        selectedPresetID = nil
        activeQuickPresetID = nil
        saveAsQuickPreset = false
        date = today()
        // 帳戶不直接沿用在表單上:下一次打開由 `startNewEntry` 依記憶帶入;延期勾選不沿用。
        self.accountID = nil
        hasRecalled = false
        defersToNextStatement = false
        return true
    }
}

extension RecurringItem {
    /// 帶入選單的選項文字:「[公帳] 房租 ($12,000)」(跟 web 的 `formatRecurringOptionLabel` 一樣)。
    public var presetLabel: String { "[\(isShared ? "公帳" : "私帳")] \(name) (\(amount.formatted()))" }
}

extension CategoryRecommendation {
    /// 「依歷史習慣推薦【餐飲】」「智慧推薦為【汽機車輛】」(上游 97f4789 的提示文字,前面的圖示由畫面放 SF Symbol)。
    public var hintText: String {
        switch source {
        case .history: "依歷史習慣推薦【\(category.name)】"
        case .lexicon: "智慧推薦為【\(category.name)】"
        }
    }
}
