import MyMoneyDomain
import SwiftUI

/// 一位成員的代墊詳細頁(#246):成員列點進來。依 Apple 的慣例(Lists and tables:列只放標題、細節放詳細頁，可點的列用 disclosure indicator),
/// 沿用信用卡詳細頁的版型:每個欄位一列，Section「代墊統計」「待報銷代墊明細」「共同基金撥款沖帳紀錄」;
/// 動作(明細、沖銷、標記處理)在家庭頁成員列右側的 ⋯(#274);這一頁只看明細，toolbar 只有勾選模式裡的「取消」與「標記」。
///
/// 資料來自 `HouseholdModel`(報銷之後重新載入就會更新);報銷成功時在這一頁顯示後端的訊息，按「好」之後回到家庭頁。
struct MemberAdvanceScreen: View {
    @Bindable var model: HouseholdModel
    let memberID: UserID
    /// 從家庭頁 ⋯ 的「標記處理」進來:一開始就在勾選模式。
    var startsSelecting = false
    /// 待報銷／已結清兩個分頁(上游 ADR 0027)。
    @State private var tab: AdvanceTab = .pending
    /// 標記已額外處理的勾選模式。
    @State private var isSelecting = false
    @State private var selectedIDs: Set<TransactionID> = []
    @State private var isConfirmingMarkSettled = false
    @State private var settledToUnlink: SettledAdvanceItem?
    /// 撥款沖帳紀錄的編輯與刪除(上游 ADR 0031,#314)。
    @State private var reimbursementEditor: ReimbursementEditModel?
    @State private var reimbursementToDelete: ReimbursementItem?
    /// 解除報銷、標記已額外處理成功時留在這一頁(報銷成功才回到家庭頁)。
    @State private var staysAfterNotice = false
    @Environment(\.dismiss) private var dismiss

    private enum AdvanceTab: Hashable {
        case pending
        case settled
    }

    var body: some View {
        Group {
            if let advance = model.advance(of: memberID) {
                details(advance)
            } else {
                ContentUnavailableView("沒有代墊紀錄", systemImage: "tray")
            }
        }
        .navigationTitle(model.advance(of: memberID)?.memberName ?? "")
        .inlineNavigationTitle()
        .toolbar {
            // 動作(沖銷、標記處理)在家庭頁成員列的 ⋯(#274);這裡只剩勾選模式裡的「取消」與「標記」。
            // 標記已額外處理(上游 `fe90634`):已經在家庭外處理掉的代墊，直接移出待報銷。
            if let advance = model.advance(of: memberID), model.canMarkSettled(advance) {
                if isSelecting {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { isSelecting = false; selectedIDs = [] }
                            .accessibilityIdentifier("advance.selectCancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("標記") { isConfirmingMarkSettled = true }
                            .disabled(selectedIDs.isEmpty)
                            .accessibilityIdentifier("advance.markSettled")
                    }
                }
            }
        }
        .onAppear {
            if startsSelecting, let advance = model.advance(of: memberID), model.canMarkSettled(advance) { isSelecting = true }
        }
        // 後端的訊息(報銷成功):訊息掛在這一頁，sheet 關掉之後才不會被頁面轉場吃掉;按「好」回到家庭頁。
        .alert(
            "完成",
            isPresented: Binding(
                get: { model.noticeMessage != nil },
                set: {
                    if !$0 {
                        model.noticeMessage = nil
                        // 旗標由每個動作開始時設定(報銷 false、解除與標記 true);setter 可能被呼叫不只一次，所以這裡不重設。
                        if !staysAfterNotice { dismiss() }
                    }
                }
            )
        ) {
            Button("好") {}
        } message: {
            Text(model.noticeMessage ?? "")
        }
    }

    private func details(_ advance: HouseholdAdvance) -> some View {
        List {
            Section("代墊統計") {
                AmountRow(title: "累計代墊", amount: .plain(advance.totalAdvanced))
                AmountRow(title: "已報銷", amount: .plain(advance.totalReimbursed))
                if let status = model.pendingStatusText(of: advance) {
                    // 退款比待報銷的支出多:留待之後的代墊自動沖抵,不能撥款報銷(上游 ADR 0029)。
                    LabeledContent("待報銷") {
                        Text("\(status) \((Money.zero - advance.pendingReimbursement).formatted())")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("待報銷")
                    .accessibilityValue("\(status) \((Money.zero - advance.pendingReimbursement).spokenText)")
                    .accessibilityIdentifier("advance.offsetPending")
                } else {
                    AmountRow(
                        title: "待報銷",
                        amount: advance.pendingReimbursement > .zero ? .outflow(advance.pendingReimbursement) : .plain(advance.pendingReimbursement)
                    )
                }
                // 累計撥款比對應到明細的多:獨立揭示的溢撥預收款，不會吞掉之後新增的代墊(上游 ADR 0027)。
                if advance.unlinkedReimbursed > .zero {
                    AmountRow(title: "家庭基金溢撥／預收款", amount: .plain(advance.unlinkedReimbursed))
                        .accessibilityIdentifier("advance.surplus")
                }
            }

            Section {
                Picker("明細", selection: $tab) {
                    Text("待報銷明細").tag(AdvanceTab.pending)
                    Text("已結清明細").tag(AdvanceTab.settled)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("advance.tab")
                .onChange(of: tab) { _, _ in isSelecting = false; selectedIDs = [] }
            }
            .listRowBackground(Color.clear)

            if tab == .pending {
                pendingSection(advance)
            } else {
                settledSection(advance)
            }

            Section("共同基金撥款沖帳紀錄(\(advance.reimbursementCount) 筆)") {
                if advance.reimbursementItems.isEmpty {
                    Text("尚未有自共同基金撥款報銷之歷史沖帳紀錄。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(advance.reimbursementItems) { item in
                    reimbursementRow(item, in: advance)
                }
                loadMoreRow(.reimbursement, of: advance)
            }
        }
        .confirmationDialog("標記已額外處理", isPresented: $isConfirmingMarkSettled, titleVisibility: .visible) {
            Button("標記 \(selectedIDs.count) 筆") {
                let ids = Array(selectedIDs)
                staysAfterNotice = true
                isSelecting = false
                selectedIDs = []
                Task { await model.markSettled(ids, for: advance) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("這些代墊會移出待報銷、記為已額外處理，不會動共同基金。之後可以在已結清明細解除。")
        }
        .confirmationDialog(
            "解除報銷", isPresented: Binding(get: { settledToUnlink != nil }, set: { if !$0 { settledToUnlink = nil } }),
            titleVisibility: .visible, presenting: settledToUnlink
        ) { settled in
            Button("解除報銷") {
                staysAfterNotice = true
                Task { await model.unlink(settled) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("這筆明細會退回待報銷。")
        }
        .confirmationDialog(
            "刪除報銷紀錄", isPresented: Binding(get: { reimbursementToDelete != nil }, set: { if !$0 { reimbursementToDelete = nil } }),
            titleVisibility: .visible, presenting: reimbursementToDelete
        ) { item in
            Button("刪除", role: .destructive) {
                Task { await model.deleteReimbursement(item, in: advance) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("會同時刪除共同基金與收款帳戶兩邊的流水、退回帳戶餘額，被它結清的代墊明細會退回待報銷。")
        }
        .sheet(item: $reimbursementEditor) { editor in
            ReimbursementEditView(model: editor)
        }
    }

    /// 一筆撥款或繳回沖帳紀錄:有權限(家庭管理員或該成員本人)才有 ⋯ 的「編輯／刪除」與左滑刪除。
    /// 反向繳回紀錄以支出色(負號)與「繳回共同基金」標記呈現(上游 `0a696ff`)。
    private func reimbursementRow(_ item: ReimbursementItem, in advance: HouseholdAdvance) -> some View {
        let canModify = model.canModifyReimbursement(in: advance)
        let isReturn = item.direction == .return
        let title = item.note.isEmpty ? (isReturn ? "繳回公帳款項至家庭基金" : "撥款報銷代墊款") : item.note
        return detailRow(
            date: item.date, time: item.recordedAt, title: title, account: item.accountName,
            extra: isReturn ? "繳回共同基金" : nil, amount: item.amount,
            isIncome: !isReturn, hasMenu: canModify
        )
        .accessibilityIdentifier("advance.reimbursement.\(item.id.rawValue)")
        .overlayMoreMenu(
            label: "\(title)的更多動作", identifier: "advance.reimbursement.more.\(item.id.rawValue)",
            alignment: .topTrailing, isShown: canModify, glyphAtTrailingEdge: true
        ) {
            if item.accountID != nil {
                Button("編輯", systemImage: "pencil") { reimbursementEditor = model.makeReimbursementEditor(for: item, in: advance) }
            }
            Button("刪除", systemImage: "trash", role: .destructive) { reimbursementToDelete = item }
        }
        .swipeActions {
            if canModify {
                DestructiveSwipeButton("刪除", systemImage: "trash") { reimbursementToDelete = item }
            }
        }
    }

    private func pendingSection(_ advance: HouseholdAdvance) -> some View {
        Section("待報銷代墊明細(\(advance.advanceItems.count) 筆)") {
            if advance.advanceItems.isEmpty {
                Text("尚未有任何個人代墊公帳消費紀錄。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(advance.advanceItems) { item in
                if isSelecting {
                    Toggle(isOn: Binding(
                        get: { selectedIDs.contains(item.id) },
                        set: { if $0 { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) } }
                    )) {
                        detailRow(
                            date: item.date, time: item.recordedAt, title: item.displayTitle, account: item.accountName,
                            extra: item.billingText, amount: item.amount, isIncome: item.kind == .refund
                        )
                    }
                    .tint(Color.ciFill)
                    .accessibilityIdentifier("advance.select.\(item.id.rawValue)")
                } else {
                    detailRow(
                        date: item.date, time: item.recordedAt, title: item.displayTitle, account: item.accountName,
                        extra: item.billingText, amount: item.amount, isIncome: item.kind == .refund
                    )
                    .accessibilityIdentifier("advance.pending.\(item.id.rawValue)")
                }
            }
        }
    }

    private func settledSection(_ advance: HouseholdAdvance) -> some View {
        Section("已結清代墊明細(\(advance.settledCount) 筆)") {
            if advance.settledItems.isEmpty {
                Text("還沒有已結清的代墊明細。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(advance.settledItems) { settled in
                detailRow(
                    date: settled.item.date, time: settled.item.recordedAt, title: settled.item.displayTitle,
                    account: settled.item.accountName, extra: model.settlementText(of: settled, in: advance),
                    amount: settled.item.amount, isIncome: settled.item.kind == .refund, hasMenu: model.canUnlink(settled, in: advance)
                )
                .accessibilityIdentifier("advance.settled.\(settled.id.rawValue)")
                .overlayMoreMenu(
                    label: "\(settled.item.displayTitle)的更多動作", identifier: "advance.more.\(settled.id.rawValue)",
                    alignment: .topTrailing, isShown: model.canUnlink(settled, in: advance), glyphAtTrailingEdge: true
                ) {
                    Button("解除報銷", systemImage: "link.badge.minus", role: .destructive) { settledToUnlink = settled }
                }
                .swipeActions {
                    if model.canUnlink(settled, in: advance) {
                        DestructiveSwipeButton("解除報銷", systemImage: "link.badge.minus") { settledToUnlink = settled }
                    }
                }
                .accessibilityAction(named: "解除報銷") {
                    if model.canUnlink(settled, in: advance) { settledToUnlink = settled }
                }
            }
            loadMoreRow(.settled, of: advance)
        }
    }

    /// 清單底部的「載入更多」(上游 ADR 0051):後端說還有更多才出現;失敗時顯示原因與「重試」,已顯示的資料不動。
    /// 文字允許換行(AX5 不截斷),列高隨字級長高。
    @ViewBuilder
    private func loadMoreRow(_ list: AdvanceHistoryList, of advance: HouseholdAdvance) -> some View {
        if model.canLoadMoreHistory(list, of: advance) {
            let state = model.historyLoadState(list, of: advance.memberID)
            let name = list == .settled ? "settled" : "reimbursement"
            VStack(alignment: .leading, spacing: 8) {
                if case .failed(let message) = state {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("advance.\(name).loadMoreError")
                }
                Button {
                    Task { await model.loadMoreHistory(list, of: advance.memberID) }
                } label: {
                    HStack(spacing: 8) {
                        if state == .loading { ProgressView() }
                        Text(state == .loading ? "載入中…" : (state == .idle ? "載入更多" : "重試"))
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .disabled(state == .loading)
                .accessibilityIdentifier("advance.\(name).loadMore")
            }
        }
    }

    /// 代墊消費是支出、撥款報銷是收入;VoiceOver 念出收支方向(DESIGN.md「無障礙」)。
    private func detailRow(
        date: CalendarDay, time: Date?, title: String, account: String, extra: String?, amount: Money, isIncome: Bool,
        hasMenu: Bool = false
    ) -> some View {
        // 共用的明細卡(#289，DESIGN.md「明細卡與輸入框」第三版):標題、膠囊(日期、結清或出帳狀態、扣款帳戶)、金額;不放頭像。
        EntryCard(
            title: title, chips: [model.dateText(date), extra, account].compactMap { $0 }.filter { !$0.isEmpty }.map { CardChip($0) },
            amount: isIncome ? .inflow(amount) : .outflow(amount), reservesMenuSpace: hasMenu
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isIncome ? "收入" : "支出") \(amount.spokenText),\(title),\(model.dateTimeText(date, nil))\(RecordedTime.spokenText(of: time).map { " \($0)" } ?? ""),\(account)\(extra.map { ",\($0)" } ?? "")")
    }
}

extension ReimbursementModel: Identifiable {}
