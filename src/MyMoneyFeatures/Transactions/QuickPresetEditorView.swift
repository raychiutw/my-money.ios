import MyMoneyDomain
import SwiftUI

/// 新增或編輯單一常用記帳選項的獨立表單（上游 `b3c0a9e`、ADR-0049；含 `JointAccountGuard` 防線）。
struct QuickPresetEditorView: View {
    @Bindable var model: QuickPresetEditorModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    private enum Field {
        case name
        case amount
        case note
    }

    var body: some View {
        NavigationStack {
            Form {
                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .id(FormError.id)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("quickPresetEditor.error")
                    }
                }

                Section {
                    LabeledContent("名稱") {
                        TextField(
                            "名稱",
                            text: $model.name,
                            prompt: Text("例如：早餐咖啡、超市採買、加油")
                        )
                        .focused($focusedField, equals: .name)
                        .accessibilityIdentifier("quickPresetEditor.name")
                    }
                    .tapToFocus($focusedField, equals: .name)

                    AmountField(
                        "預設金額", text: $model.amountText,
                        focus: $focusedField, equals: .amount, identifier: "quickPresetEditor.amount"
                    )
                    .tapToFocus($focusedField, equals: .amount)
                } footer: {
                    Text("預設金額為選填，留空時套用後將自動對焦金額欄。")
                }

                Section {
                    AccountPicker(
                        title: "常用帳戶",
                        selection: $model.accountID,
                        options: model.selectableAccounts.map(AccountPicker.Option.init),
                        noneTitle: "不綁定帳戶"
                    )
                    if let notice = model.accountNotice {
                        JointAccountNoticeRow(notice: notice, identifier: "quickPresetEditor.accountNotice")
                    }
                }

                Section("歸屬") {
                    InlineChoiceRows(
                        [(true, OwnershipName.household), (false, OwnershipName.personal)],
                        selection: $model.isShared
                    )
                }

                Section {
                    NoteField(
                        text: $model.note,
                        focus: $focusedField,
                        value: .note,
                        identifier: "quickPresetEditor.note"
                    )
                    .tapToFocus($focusedField, equals: .note)
                } footer: {
                    Text("預設備註為選填，留空時套用選項名稱。")
                }

                Section("分類") {
                    CategoryGrid(
                        categories: model.categories,
                        selection: Binding(get: { model.category }, set: { model.chooseCategory($0) })
                    )
                }
            }
            .navigationTitle(model.title)
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                ToolbarItem(placement: .principal) {
                    SegmentedPicker(
                        "類型",
                        options: [(TransactionType.expense, "支出"), (.income, "收入")],
                        selection: $model.type
                    )
                }
                SheetConfirmButton("儲存", isDisabled: model.isSaving, identifier: "quickPresetEditor.save") {
                    Task {
                        if await model.save() { dismiss() }
                    }
                }
            }
            .keyboardDismissal(clearing: $focusedField)
            .task { await model.prepare() }
            .revealsError(model.errorMessage, clearing: $focusedField)
            .onChange(of: model.errorMessage) { _, message in
                if let message {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }
}
