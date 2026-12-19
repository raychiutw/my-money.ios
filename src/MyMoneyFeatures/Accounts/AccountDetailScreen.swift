import MyMoneyDomain
import SwiftUI

/// 現金與活存帳戶詳細頁:跟信用卡詳細頁同一個版型(資訊列、toolbar 的 ⋯)。動作都在 ⋯ 選單(轉帳、編輯、刪除)。
/// 資料版本改變(這一頁或其他畫面新增、修改、刪除成功)就重新取得;帳戶不見了就回到上一頁。
struct AccountDetailScreen: View {
    /// 用 `@State` 留住第一次傳入的那一份，送出中的狀態和打開的 sheet 才不會被換掉。
    @State private var model: AccountDetailModel
    @State private var editor: AccountEditorModel?
    @State private var transfer: TransferModel?
    @State private var isConfirmingDeletion = false
    @Environment(\.dismiss) private var dismiss

    init(model: AccountDetailModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        List {
            Section("帳戶") {
                ForEach(model.rows) { row in
                    LabeledContent(row.title, value: row.value)
                }
            }
            .monospacedDigit()
            if let preview = model.debitPreview {
                Section("待扣卡費") {
                    ForEach(preview.notes, id: \.text) { note in
                        Text(note.text)
                            .foregroundStyle(note.isWarning ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                    }
                }
                .monospacedDigit()
                .accessibilityIdentifier("accountDetail.debitPreview")
            }
            statementSections
            if model.canOpenTransactions {
                Section {
                    Button {
                        model.openTransactions()
                    } label: {
                        ActionRowLabel(title: "前往\(Terms.transactions)", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("accountDetail.statement.openTransactions")
                }
            }
        }
        .navigationTitle(model.account.name)
        .inlineNavigationTitle()
        .toolbar {
            if !model.menuItems.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        AccountMenuButtons(items: model.menuItems, perform: perform)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("\(model.account.name)的更多動作")
                    .accessibilityIdentifier("accountDetail.more")
                }
            }
        }
        .refreshable { await model.load() }
        .task(id: model.reloadKey) { await model.refreshIfStale() }
        .onChange(of: model.isGone) { _, isGone in
            if isGone { dismiss() }
        }
        .sheet(item: $editor) { AccountEditorView(model: $0) }
        .sheet(item: $transfer) { transfer in
            TransferView(model: transfer) { message in model.noticeMessage = message }
        }
        .alert("刪除資產帳戶", isPresented: $isConfirmingDeletion) {
            Button("刪除", role: .destructive) { Task { await model.delete() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.deleteConfirmation)
        }
        .errorAlert("無法完成", message: model.alertMessage) { model.alertMessage = nil }
        .alert(
            "完成",
            isPresented: Binding(get: { model.noticeMessage != nil }, set: { if !$0 { model.noticeMessage = nil } })
        ) {
            Button("好") {}
        } message: {
            Text(model.noticeMessage ?? "")
        }
    }

    @ViewBuilder
    private var statementSections: some View {
        Section("帳戶月度明細") {
            MonthPill(
                identifierPrefix: "accountDetail.statement.month",
                title: model.monthTitle,
                selected: model.selectedMonth,
                latest: model.currentMonth,
                canGoToNext: model.canGoToNextMonth,
                previous: { Task { await model.goToPreviousMonth() } },
                next: { Task { await model.goToNextMonth() } },
                select: { month in Task { await model.selectMonth(month) } }
            )
            .clearListRow()
        }
        .compactSectionSpacing()

        switch model.statementPhase {
        case .loading:
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("載入明細中…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("accountDetail.statement.loading")
            }
        case .failed(let message):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    GlassCapsuleButton(title: "重試") {
                        Task { await model.loadStatement() }
                    }
                    .accessibilityIdentifier("accountDetail.statement.retry")
                }
                .accessibilityIdentifier("accountDetail.statement.error")
            }
        case .loaded:
            Section {
                NumberTileRow {
                    NumberTile(title: "總收入", amount: .inflow(model.statementTotalIncome))
                    NumberTile(title: "總支出", amount: .outflow(model.statementTotalExpense))
                    NumberTile(
                        title: "淨變動",
                        amount: .net(model.statementNet),
                        details: ["\(model.statementCount) 筆"]
                    )
                }
                .clearListRow()
                .accessibilityIdentifier("accountDetail.statement.summary")
            }
            .compactSectionSpacing()

            let days = model.statementDays
            if days.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("\(model.monthTitle)尚無\(Terms.transactions)", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("accountDetail.statement.empty")
                }
            } else {
                ForEach(days) { day in
                    Section {
                        ForEach(day.transactions) { transaction in
                            TransactionRow(content: model.content(of: transaction), hasMenu: false)
                                .accessibilityIdentifier("accountDetail.statement.row.\(transaction.id.rawValue)")
                        }
                    } header: {
                        StatementDayHeader(day: day)
                    }
                }
            }

            if model.canLoadMoreStatement {
                Section {
                    VStack(spacing: 8) {
                        if let error = model.statementLoadMoreError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if model.isLoadingMoreStatement {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("載入中…")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            GlassCapsuleButton(title: "載入更多明細") {
                                Task { await model.loadMoreStatement() }
                            }
                            .accessibilityIdentifier("accountDetail.statement.loadMore")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func perform(_ item: AccountMenuItem) {
        switch item {
        case .transfer: transfer = model.makeTransfer()
        case .edit: editor = model.makeEditor()
        case .delete: isConfirmingDeletion = true
        case .pay, .rollover, .reconcile, .addReserve, .transferToReserve: break
        }
    }
}

/// 帳戶月度明細每日標頭：日期加當日淨額，放不下時上下堆疊、金額單行靠右。
private struct StatementDayHeader: View {
    let day: TransactionDay

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(day.title)
                Spacer(minLength: 8)
                net
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(day.title)
                net
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .monospacedDigit()
    }

    @ViewBuilder
    private var net: some View {
        if day.hasNet {
            Text(day.netText)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(day.net.tone.color ?? Color.secondary)
                .accessibilityLabel("當日淨額 \(day.net.spokenText)")
        }
    }
}
