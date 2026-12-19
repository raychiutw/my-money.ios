import MyMoneyDomain
import SwiftUI

/// 「記一筆」與「編輯交易記錄」共用的表單。兩者的欄位相同，只有標題、驗證訊息與儲存後的行為不同。
@MainActor
public protocol TransactionForm: AnyObject, Observable {
    var title: String { get }
    /// 建立時間(唯讀,#290):編輯才有,台灣時間的完整日期時間;記一筆與沒有資料的舊交易是 `nil`(不顯示這一列)。
    var createdAtText: String? { get }
    /// 修改時間(唯讀,#326):編輯且後端有記錄才有;其他是 `nil`(不顯示這一列)。
    var updatedAtText: String? { get }
    var accounts: [Account] { get }
    /// 目前歸屬可以選的帳戶(家庭公用帳戶禁止記私帳,上游 `308ad99`):個人私帳不列公用帳戶。
    var selectableAccounts: [Account] { get }
    /// 已選的公用帳戶因為改成私帳被清空時的提示;其他時候是 `nil`。
    var accountNotice: String? { get }
    var isShared: Bool { get set }
    var type: TransactionType { get set }
    var category: TransactionCategory { get set }
    var amountText: String { get set }
    var note: String { get set }
    var date: CalendarDay { get set }
    var accountID: AccountID? { get set }
    /// 選了信用卡才有「列入下期帳單」(上游 ADR 0020)。
    var isCreditCardSelected: Bool { get }
    var defersToNextStatement: Bool { get set }
    var categories: [TransactionCategory] { get }
    var errorMessage: String? { get }
    var isSaving: Bool { get }
    /// 分類是依備註自動預選時的提示文字(記一筆才有);編輯既有交易一律沒有。
    var categoryHintText: String? { get }
    /// 編輯成對系統紀錄(上游 ADR 0031):帳戶、分類、收支方向鎖定,只有金額、日期、備註能改。
    var isStructureLocked: Bool { get }
    var lockedNotice: String? { get }
    var lockedAccountName: String? { get }
    /// 編輯模式且原交易可複製時為 `true`，於表單底部顯示「複製為新收支」（上游 `20285f4`）。
    var canDuplicate: Bool { get }
    func prepare() async
    /// 開始新的一筆:記一筆清空帳戶、重設分類鎖定;編輯什麼都不做。只在 sheet 打開時呼叫一次。
    func startNewEntry()
    /// 使用者手動選分類:記一筆會鎖定，之後不再依備註覆蓋。
    func chooseCategory(_ category: TransactionCategory)
    /// 載入備註歷史(智慧推薦的第一層);失敗時不擋記帳。
    func loadNoteHistory() async
    /// 「帶入週期項目」選單(記一筆才有，上游 2631757):目前類型的候選;沒有候選(含編輯)就不顯示。
    var presetCandidates: [RecurringItem] { get }
    var presetTitle: String { get }
    var selectedPresetID: RecurringItemID? { get set }
    /// 載入週期項目;失敗時不擋記帳。
    func loadRecurringPresets() async
    /// 常用記帳選項（僅新增模式支援，上游 `b3c0a9e`、ADR-0049）。
    var supportsQuickPresets: Bool { get }
    var quickPresets: [QuickEntryPreset] { get }
    var activeQuickPresetID: QuickEntryPresetID? { get }
    var saveAsQuickPreset: Bool { get set }
    var amountFocusToken: Int { get }
    func loadQuickPresets() async
    func applyQuickPreset(_ preset: QuickEntryPreset)
    func makeQuickPresetsManager() -> QuickPresetsManagerModel?
    func save() async -> Bool
}

extension QuickEntryModel: TransactionForm {}
extension TransactionEditorModel: TransactionForm {}

/// 交易記錄的表單 sheet。「記一筆」的 model 每個 session 一份，下一筆會沿用上一筆的類型、分類、帳戶和公私帳。
struct TransactionFormView<Model: TransactionForm>: View {
    @Bindable var model: Model
    /// 編輯模式點擊「複製為新收支」時呼叫：由外層關閉編輯 sheet 後改以預填草稿開啟新增表單。
    var onDuplicate: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    /// 這次打開有沒有開始過新的一筆:`.task` 在從帳戶清單頁返回時會再跑，重設只能做一次。
    @State private var didStartEntry = false
    @State private var presetsManager: QuickPresetsManagerModel?

    private enum Field {
        case amount
        case note
    }

    var body: some View {
        NavigationStack {
            Form {
                // 錯誤訊息放在表單最上面:16 格分類很高，放在最底下的話，儲存失敗時使用者根本看不到(#109)。
                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .id(FormError.id)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("quickEntry.error")
                    }
                }

                // 常用記帳選項（僅新增模式，上游 `b3c0a9e`、ADR-0049）：頂部橫向 CI 外框膠囊與管理入口。
                if model.supportsQuickPresets {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Label("常用記帳選項", systemImage: "bolt.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 8)
                                Button {
                                    presetsManager = model.makeQuickPresetsManager()
                                } label: {
                                    Label(
                                        model.quickPresets.isEmpty ? "設定常用" : "管理常用",
                                        systemImage: model.quickPresets.isEmpty ? "plus" : "slider.horizontal.3"
                                    )
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.ciText)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("quickEntry.managePresets")
                            }

                            if !model.quickPresets.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(model.quickPresets) { preset in
                                            QuickPresetCapsuleButton(
                                                preset: preset,
                                                isSelected: model.activeQuickPresetID == preset.id
                                            ) {
                                                model.applyQuickPreset(preset)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // 帶入週期項目:跟 web 一樣在類型之後、金額之前(iOS 的類型在導覽列，所以是表單第一區);選了帶入金額與備註。
                if !model.presetCandidates.isEmpty {
                    Section {
                        Picker(model.presetTitle, selection: $model.selectedPresetID) {
                            Text("不套用(手動輸入)").tag(RecurringItemID?.none)
                            ForEach(model.presetCandidates) { item in
                                Text(item.presetLabel).tag(Optional(item.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("quickEntry.recurringPreset")
                    }
                }

                // 帳戶與日期放在前面(#129):以前在最底下，每次都要捲到底才能選。帳戶每次打開都是空的、必須自己選
                // (上游 ADR 0011);金額欄仍然一打開就對焦。
                Section {
                    if model.isStructureLocked {
                        // 成對系統紀錄(ADR 0031):帳戶不能換,唯讀顯示。
                        LabeledContent("帳戶") {
                            Text(model.lockedAccountName ?? model.accounts.first { $0.id == model.accountID }?.name ?? "")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("form.lockedAccount")
                    } else {
                        AccountPicker(
                            title: "帳戶", selection: $model.accountID, options: model.selectableAccounts.map(AccountPicker.Option.init),
                            placeholder: "請選擇扣款／存入帳戶"
                        )
                        // 家庭公用帳戶不能記私帳:已選的公用帳戶因為改成私帳被清空時,說明為什麼(上游 `308ad99`)。
                        if let notice = model.accountNotice {
                            JointAccountNoticeRow(notice: notice, identifier: "form.accountNotice")
                        }
                    }
                    DayPickerRow(title: "日期", day: $model.date)
                    // 建立時間:唯讀的灰字,不能改(#290)。
                    if let createdAt = model.createdAtText {
                        LabeledContent("建立時間") {
                            Text(createdAt)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("建立時間")
                        .accessibilityValue(createdAt)
                        .accessibilityIdentifier("form.createdAt")
                    }
                    // 修改時間:同樣唯讀灰字;沒改過就沒有這一列(#326)。
                    if let updatedAt = model.updatedAtText {
                        LabeledContent("修改時間") {
                            Text(updatedAt)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("修改時間")
                        .accessibilityValue(updatedAt)
                        .accessibilityIdentifier("form.updatedAt")
                    }
                    // 信用卡專屬(上游 ADR 0020):商家延遲請款、跨結帳日刷卡或跨期退款，列入下期帳單;選了別的帳戶就收起。
                    if model.isCreditCardSelected, !model.isStructureLocked {
                        Toggle("列入下期帳單", isOn: $model.defersToNextStatement)
                            .tint(Color.ciFill)
                            .accessibilityIdentifier("quickEntry.deferToNext")
                    }
                }

                // 歸屬:2 個選項用內嵌選擇列，點一下就選，body 字級不縮小(ADR-0004、#90)。
                if !model.isStructureLocked {
                    Section("歸屬") {
                        InlineChoiceRows([(true, OwnershipName.household), (false, OwnershipName.personal)], selection: $model.isShared)
                    }
                }

                Section {
                    AmountField(
                        "金額", text: $model.amountText,
                        focus: $focusedField, equals: .amount, identifier: "quickEntry.amount"
                    )
                    .tapToFocus($focusedField, equals: .amount)
                }

                // 備註放在金額正下方、分類格上面:金額欄一打開就對焦，數字鍵盤蓋住下半部，16 格分類很高，
                // 備註放在格子下面就看不到也捲不到;放這裡，打完金額就是備註，推薦提示緊貼在備註下面，
                // 分類格就在下面跟著變(#99)。
                Section {
                    // 輸入框方案 B:提示文字當標籤，打了字上方浮出小字標籤(DESIGN.md「明細卡與輸入框」)。
                    NoteField(text: $model.note, focus: $focusedField, value: .note, identifier: "quickEntry.note")
                        .tapToFocus($focusedField, equals: .note)
                } footer: {
                    // 依備註自動預選分類時的提示，放在備註欄正下方:打字時看得到，不必捲回分類格。
                    if let hint = model.categoryHintText {
                        Label(hint, systemImage: "sparkles")
                            .accessibilityIdentifier("quickEntry.categoryHint")
                    }
                }

                // 分類攤開成格，點一下就選(ADR-0004、#89)。
                if model.isStructureLocked {
                    Section {
                        LabeledContent("分類") {
                            Text(model.category.name)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("form.lockedCategory")
                    } footer: {
                        if let notice = model.lockedNotice {
                            Text(notice)
                                .accessibilityIdentifier("form.lockedNotice")
                        }
                    }
                } else {
                    Section("分類") {
                        CategoryGrid(
                            categories: model.categories,
                            selection: Binding(get: { model.category }, set: { model.chooseCategory($0) })
                        )
                    }
                }

                // 同時存為常用記帳選項（預設關閉，僅新增模式顯示，ADR-0049）。
                if model.supportsQuickPresets {
                    Section {
                        Toggle("同時存為常用記帳選項", isOn: $model.saveAsQuickPreset)
                            .tint(Color.ciFill)
                            .accessibilityIdentifier("quickEntry.saveAsQuickPreset")
                    }
                }

                // 複製為新收支（僅編輯模式且原交易非系統分類時顯示，上游 `20285f4`）。
                if model.canDuplicate, let onDuplicate {
                    Section {
                        Button {
                            onDuplicate()
                            dismiss()
                        } label: {
                            Label("複製為新收支", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("transactionForm.duplicate")
                    }
                }
            }
            .navigationTitle(model.title)
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                // 支出／收入放在導覽列中間(#65,HIG 分段控制一節舉的行事曆「新增事件」),不另外佔表單一列。
                ToolbarItem(placement: .principal) {
                    if model.isStructureLocked {
                        Text(model.type == .expense ? "支出" : "收入")
                            .font(.headline)
                    } else {
                        SegmentedPicker("類型", options: [(TransactionType.expense, "支出"), (.income, "收入")], selection: $model.type)
                    }
                }
                SheetConfirmButton("儲存", isDisabled: model.isSaving, identifier: "quickEntry.save") {
                    Task {
                        if await model.save() { dismiss() }
                    }
                }
            }
            .keyboardDismissal(clearing: $focusedField)
            .task {
                // 只有打開的那一次開始新的一筆、對焦金額欄;從帳戶清單頁返回時 `.task` 會再跑，只重新載入帳戶。
                let isFirstRun = !didStartEntry
                if isFirstRun {
                    didStartEntry = true
                    model.startNewEntry()
                }
                await model.prepare()
                if isFirstRun { focusedField = .amount }
            }
            // 歷史另外載入:很慢或失敗都不影響記帳，只是少了歷史推薦。
            .task { await model.loadNoteHistory() }
            .task { await model.loadRecurringPresets() }
            .task { await model.loadQuickPresets() }
            .onChange(of: model.amountFocusToken) { _, _ in
                focusedField = .amount
            }
            .sheet(item: $presetsManager) { manager in
                QuickPresetsManagerView(model: manager)
            }
            .onChange(of: model.categoryHintText) { _, hint in
                if let hint {
                    AccessibilityNotification.Announcement(hint).post()
                }
            }
            .revealsError(model.errorMessage, clearing: $focusedField)
            .onChange(of: model.errorMessage) { _, message in
                if let message {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }
}
