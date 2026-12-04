import MyMoneyDomain
import SwiftUI

/// 校準未出帳預覽 sheet(上游 `8ff5179`,DESIGN.md「元件對照」:Form + 取消 / 確認)。比照出帳作業預覽的摘要與明細卡，
/// 但純檢視、沒有延期開關;按「確認校準」才送出，成功時把後端的訊息交給 `onDone`。
struct ReconcilePreviewView: View {
    let model: ReconcilePreviewModel
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let preview = model.preview {
                    periodSection
                    summarySection(preview)
                    if model.priorTitle != nil {
                        priorSection
                    }
                    itemsSection
                } else if model.errorMessage == nil {
                    Section {
                        ProgressView("載入中…")
                            .frame(maxWidth: .infinity)
                    }
                }

                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("reconcilePreview.error")
                        if model.preview == nil {
                            Button("重試") { Task { await model.load() } }
                                .accessibilityIdentifier("reconcilePreview.retry")
                        }
                    }
                }
            }
            .navigationTitle("校準未出帳")
            .interactiveDismissDisabled(model.isSaving)
            .inlineNavigationTitle()
            .toolbar {
                // 送出中不能關閉:關掉之後看不到結果，也看不到失敗的訊息。
                SheetCloseButton { if !model.isSaving { dismiss() } }
                SheetConfirmButton("確認", isDisabled: !model.canConfirm, identifier: "reconcilePreview.submit") {
                    Task {
                        if let message = await model.submit() {
                            dismiss()
                            onDone(message)
                        }
                    }
                }
            }
            .task { await model.load() }
            .onChange(of: model.errorMessage) { _, message in
                if let message {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }

    private var periodSection: some View {
        Section {
            LabeledContent("信用卡") { Text(model.card.name) }
            if let period = model.periodText {
                LabeledContent("參考結算區間") { Text(period) }
                    .accessibilityIdentifier("reconcilePreview.period")
            }
        } footer: {
            Text("預覽只是試算，按「確認」才寫入")
        }
    }

    /// 摘要:校準後未出帳淨額、差異(校準前後與差額)、刷卡與刷退、公私拆解。數字全部是後端的值。
    private func summarySection(_ preview: ReconcilePreview) -> some View {
        Group {
            Section {
                AmountRow(title: model.netTitle, amount: .plain(model.netAmount))
                    .accessibilityIdentifier("reconcilePreview.net")
                Label(model.statusText, systemImage: preview.hasChanges ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("reconcilePreview.status")
                ForEach(model.changeRows) { row in
                    changeRow(row)
                }
            } header: {
                Text("校準結果")
            }
            Section {
                AmountRow(title: model.expenseTitle, amount: .plain(preview.expense))
                AmountRow(title: model.refundTitle, amount: .inflow(preview.refund))
                AmountRow(title: "家庭代墊公帳", amount: .plain(preview.sharedUnbilled))
                AmountRow(title: "個人私帳消費", amount: .plain(preview.personalUnbilled))
            } header: {
                Text("未出帳組成")
            } footer: {
                let notes = [model.deferredNote, model.reimbursedNote].compactMap { $0 }
                if !notes.isEmpty {
                    Text(notes.joined(separator: "，"))
                }
            }
        }
    }

    /// 一個帳面值的校準前後:「$4,200 → $2,200」,底下是差額。
    private func changeRow(_ row: ReconcileChangeRow) -> some View {
        LabeledContent(row.title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(row.current.formatted()) → \(row.projected.formatted())")
                Text("差額 \(row.difference.signedFormatted())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(row.title)，原帳面 \(row.current.spokenText)，校準後 \(row.projected.spokenText)，差額 \(row.difference.spokenText)"
        )
        .accessibilityIdentifier("reconcilePreview.change.\(row.title)")
    }

    /// 歷史待歸入(上游 ADR 0043):確認校準後自動轉為已出帳的明細。
    private var priorSection: some View {
        Section {
            ForEach(model.priorItems) { item in
                itemRow(item)
            }
        } header: {
            Text(model.priorTitle ?? "")
        } footer: {
            if let note = model.priorNote {
                Text(note)
            }
        }
        .accessibilityIdentifier("reconcilePreview.prior")
    }

    private var itemsSection: some View {
        Section {
            if model.items.isEmpty {
                Text("目前沒有未出帳的收支明細")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("reconcilePreview.empty")
            }
            ForEach(model.items) { item in
                itemRow(item)
            }
        } header: {
            Text("校準後仍未出帳(\(model.items.count) 筆)")
        } footer: {
            Text("這裡只能檢視;要改延至下期，請到出帳作業或收支明細")
        }
    }

    /// 一筆明細:共用的明細卡(DESIGN.md「明細卡與輸入框」第三版),日期與狀態是膠囊。
    private func itemRow(_ item: StatementItem) -> some View {
        EntryCard(
            title: item.category.name,
            chips: [model.itemDayText(item), model.itemBadgeText(item)].map { CardChip($0) },
            amount: item.kind == .expense ? .outflow(item.amount) : .inflow(item.amount),
            note: item.note.isEmpty ? nil : item.note, reservesMenuSpace: false
        )
        .accessibilityIdentifier("reconcilePreview.item.\(item.id.rawValue)")
    }
}
