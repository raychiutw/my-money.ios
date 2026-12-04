import MyMoneyDomain
import SwiftUI

/// 設定預算額度的 sheet(DESIGN.md「元件對照」:Form + 取消 / 儲存;上游 ADR 0046):
/// 常駐預算(每個月沿用);全部視角可以選歸屬;這一層有預算時可以清除(確認後送出)。
struct BudgetEditorView: View {
    @Bindable var model: BudgetEditorModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    @State private var isClearConfirming = false

    private enum Field {
        case amount
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(
                        model.isMonthlyTotal ? "每月總預算" : "預算", text: $model.amountText,
                        focus: $focusedField, equals: .amount, identifier: "budgetEditor.amount"
                    )
                    .tapToFocus($focusedField, equals: .amount)
                } footer: {
                    Text("每個月沿用，直到修改或清除。")
                }

                if model.canChooseOwnership {
                    Section("歸屬") {
                        InlineChoiceRows([(false, OwnershipName.personal), (true, OwnershipName.household)], selection: $model.isShared)
                    }
                }

                // 分類格放在金額下面:16 個分類的格子很高,sheet 預設只有半高，金額欄放在格子上面才看得到、填得到。
                if !model.isMonthlyTotal {
                    Section("分類") {
                        CategoryGrid(categories: BudgetEditorModel.categories, selection: $model.category)
                    }
                }

                if model.canClear {
                    Section {
                        Button("清除預算", role: .destructive) {
                            isClearConfirming = true
                        }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("budgetEditor.clear")
                        .confirmationDialog(model.clearConfirmation, isPresented: $isClearConfirming, titleVisibility: .visible) {
                            Button("清除", role: .destructive) {
                                Task {
                                    if await model.clear() { dismiss() }
                                }
                            }
                        }
                    }
                }

                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .id(FormError.id)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("budgetEditor.error")
                    }
                }
            }
            .navigationTitle(model.title)
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                SheetConfirmButton("儲存", isDisabled: model.isSaving, identifier: "budgetEditor.save") {
                    Task {
                        if await model.save() { dismiss() }
                    }
                }
            }
            .keyboardDismissal(clearing: $focusedField)
            .revealsError(model.errorMessage, clearing: $focusedField)
            .onChange(of: model.errorMessage) { _, message in
                if let message {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 給 `.sheet(item:)` 用;class 的 `id` 預設是 `ObjectIdentifier`。
extension BudgetEditorModel: Identifiable {}
