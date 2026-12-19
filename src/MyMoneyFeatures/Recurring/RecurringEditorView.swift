import MyMoneyDomain
import SwiftUI

/// 新增或編輯週期收支的 sheet(DESIGN.md「元件對照」:Form + 取消 / 儲存)。
struct RecurringEditorView: View {
    @Bindable var model: RecurringEditorModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    private enum Field {
        case name
        case amount
    }

    @ViewBuilder
    private var monthPicker: some View {
        if model.monthOptions.count <= 3 {
            InlineChoiceRows(model.monthOptions.map { ($0.value, $0.title) }, selection: $model.monthOfCycle)
        } else {
            Picker(model.monthTitle, selection: $model.monthOfCycle) {
                ForEach(model.monthOptions) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .navigationLinkStyle()
            .accessibilityIdentifier("recurringEditor.month")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // 欄位要有看得見的標籤，placeholder 只放範例(DESIGN.md「列與欄位」第 8 條，#78)。
                    LabeledContent("名稱") {
                        TextField(
                            "名稱",
                            text: $model.name,
                            prompt: Text(model.type == .expense ? "例如：房租、電信費、健身房月費" : "例如：每月薪資、租金收益")
                        )
                        .focused($focusedField, equals: .name)
                        .accessibilityIdentifier("recurringEditor.name")
                    }
                    .tapToFocus($focusedField, equals: .name)
                    AmountField(
                        "每期金額", text: $model.amountText,
                        focus: $focusedField, equals: .amount, identifier: "recurringEditor.amount"
                    )
                    .tapToFocus($focusedField, equals: .amount)
                } footer: {
                    if let hint = model.categoryHintText {
                        Label(hint, systemImage: "sparkles")
                            .accessibilityIdentifier("recurringEditor.categoryHint")
                    }
                }

                // 標準分類(上游 `a90d2b7`,#398):全部攤開成格，點一下就選(ADR-0004、#89)。
                Section("分類") {
                    CategoryGrid(
                        categories: model.categories,
                        selection: Binding(get: { model.category }, set: { model.chooseCategory($0) })
                    )
                }

                // 週期只有 6 個選項:內嵌選擇列，點一下就選(ADR-0004、#91)。
                Section("週期") {
                    InlineChoiceRows(RecurringCycle.allCases.map { ($0, $0.pickerLabel) }, selection: $model.cycle)
                }

                // 繳費月份(#131):月繳沒有;雙月繳 2 個、季繳 3 個用內嵌選擇列，半年繳 6 個、年繳 12 個推入清單頁。
                if !model.monthOptions.isEmpty {
                    Section(model.monthTitle) {
                        monthPicker
                    }
                }

                Section {
                    // 1～31 號有 31 個選項、每週有 7 個:推入清單頁，選了自動返回。
                    Picker(model.dayTitle, selection: $model.dayOfCycle) {
                        ForEach(model.dayOptions) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .navigationLinkStyle()
                    AccountPicker(
                        title: "關聯帳戶", selection: $model.accountID, options: model.selectableAccounts.map(AccountPicker.Option.init),
                        noneTitle: "無特定帳戶"
                    )
                    // 家庭公用帳戶不能記私帳:已選的公用帳戶因為改成私帳被清空時,說明為什麼(上游 `308ad99`)。
                    if let notice = model.accountNotice {
                        JointAccountNoticeRow(notice: notice, identifier: "recurringEditor.accountNotice")
                    }
                }

                // 歸屬(上游 ADR 0016):2 個選項用內嵌選擇列，點一下就選(ADR-0004、#90);選了資產帳戶會依帳戶帶入，仍可手動改。
                Section("歸屬") {
                    InlineChoiceRows(
                        [(true, OwnershipName.household), (false, OwnershipName.personal)], selection: $model.isShared
                    )
                }

                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .id(FormError.id)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("recurringEditor.error")
                    }
                }
            }
            .navigationTitle(model.title)
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                // 週期支出／週期收入放在導覽列中間(#65,跟記一筆一樣),不另外佔表單一列。
                ToolbarItem(placement: .principal) {
                    SegmentedPicker(
                        "類型", options: [(TransactionType.expense, "週期支出"), (.income, "週期收入")], selection: $model.type
                    )
                }
                SheetConfirmButton("儲存", isDisabled: model.isSaving, identifier: "recurringEditor.save") {
                    Task {
                        if await model.save() { dismiss() }
                    }
                }
            }
            .keyboardDismissal(clearing: $focusedField)
            .task { await model.prepare() }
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
