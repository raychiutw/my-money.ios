import MyMoneyDomain
import SwiftUI

/// 雙向報銷沖帳的 sheet(DESIGN.md「元件對照」:Form + 取消 / 確認)。成功時把後端的訊息交給 `onDone`。
struct ReimbursementView: View {
    @Bindable var model: ReimbursementModel
    let onDone: (String) -> Void
    @State private var isConfirmingMarkSettled = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    private enum Field {
        case amount
        case note
    }

    /// 一個墊付帳戶的標題列:帳戶名稱、筆數與小計;有多個墊付帳戶時右邊的「⋯」選單可整組勾選、取消或只選這個帳戶。
    private func groupHeader(_ group: AdvanceGroup) -> some View {
        HStack {
            Text("\(group.title)・\(group.items.count) 筆・\(group.subtotal.formatted())")
            Spacer()
            if model.hasMultipleGroups {
                Menu {
                    Button(group.isFullySelected ? "取消這個帳戶" : "全選這個帳戶") {
                        model.setGroup(group.id, selected: !group.isFullySelected)
                    }
                    Button("僅選此帳戶") { model.selectOnly(group.id) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel("\(group.title)的選項")
                }
                .accessibilityIdentifier("reimbursement.group.\(group.title)")
            }
        }
    }

    /// 一筆待報銷的代墊明細:開關在右邊;VoiceOver 念「備註，日期，金額」加開關狀態。
    private func itemRow(_ item: AdvanceItem) -> some View {
        Toggle(isOn: Binding(get: { model.isSelected(item.id) }, set: { _ in model.toggle(item.id) })) {
            // 共用的明細卡(#289，DESIGN.md「明細卡與輸入框」第三版):日期與出帳狀態是膠囊。
            // 公帳退款是負項(綠色),抵扣待報銷總額(上游 ADR 0027)。
            EntryCard(
                title: item.displayTitle, chips: [model.itemDateText(item), item.billingText].compactMap { $0 }.map { CardChip($0) },
                amount: item.kind == .refund ? .inflow(item.amount) : .outflow(item.amount), reservesMenuSpace: false
            )
        }
        // 開關打開是 CI 填色(ADR-0009:CI 色一律以明確色票套用，不靠全域強調色——深色模式是白色，看不出開關狀態，#246)。
        .tint(Color.ciFill)
        .accessibilityIdentifier("reimbursement.item.\(item.id.rawValue)")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let blocked = model.returnBlockedNote {
                    Section {
                        Text(blocked)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("reimbursement.returnBlocked")
                    }
                }

                Section {
                    if model.isReturnMode {
                        AccountPicker(
                            title: "繳回扣款帳戶(\(model.advance.memberName)的個人帳戶)", selection: $model.toAccountID,
                            options: model.receivingAccounts.map(AccountPicker.Option.init),
                            placeholder: "請選擇扣款個人帳戶"
                        )
                        .disabled(model.receivingAccounts.isEmpty)
                        if let balance = model.availableBalance {
                            AmountRow(title: "可用餘額", amount: .plain(balance))
                        }
                        AccountPicker(
                            title: "收款公帳(家庭共同基金)", selection: $model.fromAccountID,
                            options: model.fundAccounts.map(AccountPicker.Option.init),
                            placeholder: "請選擇家庭共同基金帳戶"
                        )
                    } else {
                        AccountPicker(
                            title: "撥款公帳(家庭共同基金)", selection: $model.fromAccountID,
                            options: model.fundAccounts.map(AccountPicker.Option.init),
                            placeholder: "請選擇家庭共同基金帳戶"
                        )
                        if let balance = model.availableBalance {
                            AmountRow(title: "可用餘額", amount: .plain(balance))
                        }
                        // 可收款帳戶只有名稱和類型，不顯示其他成員個人私帳的餘額。
                        AccountPicker(
                            title: "收款帳戶(\(model.advance.memberName)的個人帳戶)", selection: $model.toAccountID,
                            options: model.receivingAccounts.map(AccountPicker.Option.init),
                            placeholder: "請選擇收款個人帳戶"
                        )
                        .disabled(model.receivingAccounts.isEmpty)
                    }
                } footer: {
                    // 只留無法送出的原因(DESIGN.md「說明文字」第 3 類)。
                    if let note = model.receivingAccountsNote {
                        Text(note)
                    }
                }

                // 有待報銷明細:依墊付帳戶分組逐筆勾選，預設全選(上游 `d0424df`、`42149e7`，#242)。
                if model.usesItemSelection {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.items) { item in
                                itemRow(item)
                            }
                        } header: {
                            groupHeader(group)
                        }
                    }
                }

                Section {
                    if model.usesItemSelection {
                        // 金額由勾選連動，不手動輸入。
                        AmountRow(title: model.amountLabel, amount: .plain(model.effectiveAmount))
                            .accessibilityIdentifier("reimbursement.amount")
                    } else {
                        AmountField(
                            model.amountLabel, text: $model.amountText,
                            focus: $focusedField, equals: .amount, identifier: "reimbursement.amount"
                        )
                        .tapToFocus($focusedField, equals: .amount)
                    }
                    DayPickerRow(title: model.dateLabel, day: $model.date)
                    NoteField(text: $model.note, focus: $focusedField, value: .note, identifier: "reimbursement.note")
                        .tapToFocus($focusedField, equals: .note)
                } footer: {
                    // 只留無法送出的原因(DESIGN.md「說明文字」第 3 類)。
                    if model.usesItemSelection, model.selectedIDs.isEmpty {
                        Text("請至少勾選一筆要報銷的代墊明細")
                    } else if model.isZeroNet {
                        Text("勾選項目正負剛好相抵，可直接點「標記已額外處理」移出清單。")
                    }
                }

                if model.usesItemSelection {
                    Section {
                        Button {
                            isConfirmingMarkSettled = true
                        } label: {
                            ActionRowLabel(title: "標記已額外處理（僅移出清單）", systemImage: "checkmark.circle")
                        }
                        .disabled(!model.canMarkSettled)
                        .accessibilityIdentifier("reimbursement.markSettled")
                        .confirmationDialog("標記已額外處理", isPresented: $isConfirmingMarkSettled, titleVisibility: .visible) {
                            Button("標記 \(model.selectedIDs.count) 筆") {
                                Task {
                                    if let message = await model.markSettled() {
                                        dismiss()
                                        onDone(message)
                                    }
                                }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("這些代墊會移出待報銷、記為已額外處理，不會動共同基金。之後可以在已結清明細解除。")
                        }
                    }
                }

                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .id(FormError.id)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("reimbursement.error")
                    }
                }
            }
            .navigationTitle(model.title)
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                SheetConfirmButton("確認", isDisabled: !model.canSubmit, identifier: "reimbursement.submit") {
                    Task {
                        if let message = await model.submit() {
                            dismiss()
                            onDone(message)
                        }
                    }
                }
            }
            .keyboardDismissal(clearing: $focusedField)
            .task { await model.load() }
            .revealsError(model.errorMessage, clearing: $focusedField)
            .onChange(of: model.errorMessage) { _, message in
                if let message {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }
}
