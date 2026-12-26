import Foundation
import MyMoneyDomain
import SwiftUI

/// 「交易」tab:搜尋、數字優先的主視覺(淨收支、比例條、每日支出長條圖)、依日期分組的交易記錄(parity.md「交易」,#118)。
///
/// 視角、起迄日、類型、分類收在 toolbar 篩選按鈕打開的「篩選」sheet(#74),目前的範圍是篩選按鈕的 VoiceOver 值;
/// toolbar 只有篩選、記一筆和頭像三顆,匯出 CSV 是列表最底下的一列(ADR-0004);
/// 打開畫面最上面就是主視覺和交易記錄。
struct TransactionsScreen: View {
    @Bindable var model: TransactionsModel
    let quickEntry: QuickEntryModel
    @State private var isEntryPresented = false
    @State private var editor: EditorSheet?
    @State private var pendingDuplicate: MyMoneyDomain.Transaction?
    @State private var pendingDeletion: MyMoneyDomain.Transaction?
    /// 點了點不開的列:跳出簡短說明(#146)。
    @State private var explained: MyMoneyDomain.Transaction?

    /// 工具列「＋」:輕點記一筆;長按列出常用記帳選項(跟總覽一致,#415),點選預填後開記一筆。
    /// 記帳頁的視角是篩選,不是新增的歸屬,所以列出全部常用選項。VoiceOver 以自訂動作提供。
    @ViewBuilder
    private var addButton: some View {
        let presets = quickEntry.supportsQuickPresets ? quickEntry.quickPresets : []
        if presets.isEmpty {
            Button {
                isEntryPresented = true
            } label: {
                Label("記一筆", systemImage: "plus")
            }
            .accessibilityIdentifier("transactions.add")
        } else {
            Menu {
                Section("常用記帳選項") {
                    ForEach(presets) { preset in
                        Button(preset.name, systemImage: "bolt") {
                            quickEntry.preparePreset(preset)
                            isEntryPresented = true
                        }
                    }
                }
            } label: {
                Label("記一筆", systemImage: "plus")
            } primaryAction: {
                isEntryPresented = true
            }
            .accessibilityIdentifier("transactions.add")
            .accessibilityActions {
                ForEach(presets) { preset in
                    Button("常用:\(preset.name)") {
                        quickEntry.preparePreset(preset)
                        isEntryPresented = true
                    }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            content
                .skeletonTransition(value: model.phase)
                .tabRootNavigation(Terms.ledger)
                // 搜尋欄在大標題下方、隨內容捲走(#411)。iOS 26 起在 TabView 裡用預設位置時，CI 的 UI 階層裡找不到搜尋欄,
                // 所以明確指定 navigationBarDrawer。
                #if os(iOS)
                .searchable(text: $model.keyword, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜尋備註、分類、帳戶或記帳人")
                #else
                .searchable(text: $model.keyword, prompt: "搜尋備註、分類、帳戶或記帳人")
                #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        // 跟其他頁的篩選按鈕(`ScopeFilter`)同一個 symbol。label 用 `Label` 時,toolbar 上的
                        // `accessibilityValue` 會被丟掉，所以只放 symbol,標籤另外用 `accessibilityLabel` 補上。
                        Button {
                            model.editFilter()
                        } label: {
                            FilterIconImage(isActive: model.isFilterActive)
                        }
                        .accessibilityLabel("篩選")
                        .accessibilityValue(model.filterSummary)
                        .accessibilityIdentifier("transactions.filter")
                    }
                    ToolbarItem(placement: .primaryAction) { addButton }
                    AccountToolbarItem()
                }
                // 資料版本改變就重抓。篩選改了由 sheet 的「完成」查詢(只查詢一次),這裡不跟著篩選重抓。
                .task(id: model.reloadKey) {
                    await model.load(keepingLoaded: true)
                }
                // 工具列「＋」長按要列出常用記帳選項(#415):記一筆沒開過也要先載入。
                .task(id: model.reloadKey) { await quickEntry.loadQuickPresets() }
                // 關鍵字停手 0.4 秒才送給後端查詢(後端篩選,#317);一路打字會取消前一次的等待。
                .task(id: model.keyword) {
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    await model.search()
                }
                .sheet(isPresented: $model.isEditingFilter) {
                    TransactionFilterView(model: model)
                }
                .sheet(isPresented: $isEntryPresented) {
                    TransactionFormView(model: quickEntry)
                }
                .sheet(item: $editor, onDismiss: {
                    if let transaction = pendingDuplicate {
                        pendingDuplicate = nil
                        duplicate(transaction)
                    }
                }) { sheet in
                    TransactionFormView(model: sheet.model) {
                        pendingDuplicate = sheet.transaction
                    }
                }
                .alert(
                    "刪除\(Terms.transactions)",
                    isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                    presenting: pendingDeletion
                ) { transaction in
                    Button("刪除", role: .destructive) {
                        Task { await model.delete(transaction) }
                    }
                    Button("取消", role: .cancel) {}
                } message: { _ in
                    Text(model.deleteConfirmation)
                }
                .alert(
                    model.lockAlertTitle,
                    isPresented: Binding(get: { explained != nil }, set: { if !$0 { explained = nil } }),
                    presenting: explained
                ) { _ in
                    Button("好") {}
                } message: { transaction in
                    Text("\(model.lockReason(for: transaction) ?? "")。")
                }
                .errorAlert("無法刪除", message: model.alertMessage) { model.alertMessage = nil }
        }
    }

    /// 「載入更多」重新觸發的條件:已載入筆數或重載次數變了就再跑。
    private struct LoadMoreTrigger: Hashable {
        let count: Int
        let generation: Int
    }

    /// 編輯 sheet 需要 `Identifiable`。
    private struct EditorSheet: Identifiable {
        let id = UUID()
        let transaction: MyMoneyDomain.Transaction
        let model: TransactionEditorModel
    }

    @ViewBuilder
    private var content: some View {
        List {
            // 年月快速切換:不論載入狀態都在最上面(載入失敗時也能換個月再試)。
            Section {
                MonthPill(
                    identifierPrefix: "transactions.month", title: model.monthTitle,
                    selected: model.selectedMonth ?? CalendarMonth(model.filter.to), latest: model.currentMonth,
                    canGoToNext: model.canGoToNextMonth,
                    previous: { Task { await model.goToPreviousMonth() } },
                    next: { Task { await model.goToNextMonth() } },
                    select: { month in Task { await model.selectMonth(month) } }
                )
                .clearListRow()
                if model.includesPriorDeferred {
                    PriorDeferredTag(model: model)
                        .clearListRow()
                }
            }
            .compactSectionSpacing()
            switch model.phase {
            case .loading:
                Section {
                    TransactionsHeroSkeleton()
                        .clearListRow()
                }
                // 跟著實際內容(#204 核對):每天幾筆用上次載入完成時前三天的筆數。
                ForEach(Array(model.skeletonDayRows.enumerated()), id: \.offset) { _, rows in
                    SkeletonSection(count: max(rows, 1)) { TransactionRow(content: TransactionRowContent(Skeleton.transaction, viewer: nil)) }
                }
            case .failed(let message):
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            case .loaded:
                Section {
                    TransactionsHero(model: model)
                        .clearListRow()
                }
                let days = model.days
                if days.isEmpty {
                    ContentUnavailableView {
                        Label("沒有符合條件的\(Terms.transactions)", systemImage: "magnifyingglass")
                    } actions: {
                        Button("記一筆") { isEntryPresented = true }
                    }
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.transactions) { transaction in
                            row(transaction)
                        }
                    } header: {
                        // 筆數寫在交易記錄的標題，放在第一天的標頭上面(#74);用粗一級的字，跟日期分得開。
                        if day.id == days.first?.id {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("\(Terms.transactions)(\(model.count))")
                                    .font(.headline)
                                DayHeader(day: day)
                            }
                        } else {
                            DayHeader(day: day)
                        }
                    }
                }
                // 每頁 20 筆:這一列出現在畫面上就載入下一頁;載完還在畫面上(頁太短)就接著載(`.task(id:)` 隨已載入筆數與重載次數重跑,#317)。
                // 載入失敗就改顯示「重試」,不再自動重載。
                if model.canLoadMore {
                    Section {
                        if model.loadMoreFailed {
                            Button("載入失敗，點一下重試", systemImage: "arrow.clockwise") {
                                Task { await model.loadMore() }
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("transactions.loadMoreRetry")
                        } else {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("載入更多")
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .task(id: LoadMoreTrigger(count: model.loadedCount, generation: model.loadGeneration)) { await model.loadMore() }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("載入更多")
                            .accessibilityIdentifier("transactions.loadMore")
                        }
                    }
                }
                exportSection
            }
        }
        .refreshable { await model.load() }
    }

    /// 匯出 CSV:列表最底下的一列(ADR-0004、#86),匯出目前篩選範圍的交易記錄。
    /// 沒有交易記錄時也照樣顯示，跟以前工具列上的匯出按鈕一樣。
    private var exportSection: some View {
        Section {
            ShareLink(
                item: model.csvExport(),
                preview: SharePreview("\(Terms.transactions) CSV", image: Image(systemName: "tablecells"))
            ) {
                Label("匯出 CSV", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("transactions.export")
        }
    }

    /// 點一下編輯;往左滑刪除(刪除前一律確認);右側 ⋯ 是編輯、複製為新收支與刪除。系統紀錄與沒有權限的他人交易(#133)點不開。
    private func openEditor(_ transaction: MyMoneyDomain.Transaction) {
        if let editorModel = model.makeEditor(for: transaction) {
            editor = EditorSheet(transaction: transaction, model: editorModel)
        }
    }

    /// 複製既有收支為新收支（上游 `20285f4`）：預填草稿並開啟記一筆 sheet。
    private func duplicate(_ transaction: MyMoneyDomain.Transaction) {
        guard quickEntry.prepareDuplicate(transaction) else { return }
        isEntryPresented = true
    }

    @ViewBuilder
    private func row(_ transaction: MyMoneyDomain.Transaction) -> some View {
        let canModify = model.canModify(transaction)
        let hasMenu = model.hasRowMenu(for: transaction)
        if canModify {
            Button {
                openEditor(transaction)
            } label: {
                TransactionRow(content: model.content(of: transaction), hasMenu: hasMenu)
            }
            .tint(.primary)
            // ⋯ 蓋在第一排右邊,跟金額同一個右欄、右緣對齊(#288)。
            .overlayMoreMenu(
                label: "\(model.content(of: transaction).title)的更多動作", identifier: "transactions.more.\(transaction.id.rawValue)",
                alignment: .topTrailing, glyphAtTrailingEdge: true
            ) {
                Button("編輯", systemImage: "pencil") { openEditor(transaction) }
                if transaction.canDuplicate {
                    Button("複製為新收支", systemImage: "doc.on.doc") { duplicate(transaction) }
                }
                Button("刪除", systemImage: "trash", role: .destructive) { pendingDeletion = transaction }
            }
            .swipeActions {
                DestructiveSwipeButton { pendingDeletion = transaction }
            }
        } else if hasMenu {
            // 不可編輯但可複製（例如他人記的家庭公帳）：整列點擊維持顯示無法編輯說明，右上角 ⋯ 僅提供「複製為新收支」。
            Button {
                explained = transaction
            } label: {
                TransactionRow(
                    content: model.content(of: transaction), lockHint: model.lockHint(for: transaction), hasMenu: true
                )
            }
            .tint(.primary)
            .overlayMoreMenu(
                label: "\(model.content(of: transaction).title)的更多動作", identifier: "transactions.more.\(transaction.id.rawValue)",
                alignment: .topTrailing, glyphAtTrailingEdge: true
            ) {
                Button("複製為新收支", systemImage: "doc.on.doc") { duplicate(transaction) }
            }
        } else {
            // 列上沒有鎖定標記(#145);點一下跳出簡短說明(#146)。沒有左滑刪除與 ⋯ 選單。點不開，所以標題不截斷。
            Button {
                explained = transaction
            } label: {
                TransactionRow(
                    content: model.content(of: transaction), lockHint: model.lockHint(for: transaction), hasMenu: false
                )
            }
            .tint(.primary)
        }
    }
}

/// 篩選列的「含上期延入」標籤(#426):整個標籤是關閉按鈕,點了回到一般日期篩選。
/// 文字不限行數、不截斷(AX5 會換行);VoiceOver 念「關閉含上期延入」加提示,✕ 只是裝飾。
private struct PriorDeferredTag: View {
    let model: TransactionsModel

    var body: some View {
        Button {
            Task { await model.dismissPriorDeferred() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.priorDeferredTagTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "xmark.circle.fill")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.tint.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.priorDeferredDismissLabel)
        .accessibilityHint(model.priorDeferredDismissHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("transactions.priorDeferredTag")
    }
}

/// 每天的標頭：日期(「9月29日週二」,DESIGN.md「日期」)，以及當日淨額(帶正負號;只有系統分類的那天沒有，#118)。
/// 放不下時(大字級)改成上下堆疊，金額一律單行(DESIGN.md「列與欄位」)。
private struct DayHeader: View {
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
                // 堆疊時淨額在最下面一行、靠右(#149)。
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

/// 主視覺的骨架屏:跟載入後一樣的大數字與灰色圖表區塊。
private struct TransactionsHeroSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BigNumber(title: "淨收支", amount: .plain(Skeleton.amount))
            SkeletonChart(height: 110)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .skeletonAnnouncement()
    }
}
