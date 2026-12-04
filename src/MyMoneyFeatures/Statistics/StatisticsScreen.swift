import Charts
import Foundation
import MyMoneyDomain
import SwiftUI

/// 「統計」tab:數字優先(#120):精簡的月份列、超大的當月支出、公帳代墊款與分攤建議、支出分類環圈、
/// 12 個月收支趨勢(parity.md「統計與預算」;預算額度搬到總覽的預算管理,ADR-0013)。
/// 視角在 toolbar 的篩選按鈕，目前的選擇由按鈕的圖示狀態表達。
struct StatisticsScreen: View {
    @Bindable var model: StatisticsModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // 月份切換跟交易頁是同一個膠囊(#164);統計頁可以往後看，所以下一月不停用。
                    MonthPill(
                        identifierPrefix: "statistics.month", title: model.monthTitle,
                        selected: model.month, latest: max(model.currentMonth, model.month),
                        previous: { model.month = model.month.previous },
                        next: { model.month = model.month.next },
                        select: { model.month = $0 }
                    )
                    .clearListRow()
                }
                .compactSectionSpacing()
                content
            }
            .skeletonTransition(value: model.phase)
            .tabRootNavigation("統計")
            .toolbar {
                ScopeFilter("視角", scope: $model.scope, identifier: "statistics.scope")
                AccountToolbarItem()
            }
            .refreshable { await model.load() }
            // 月份、視角或資料版本任一改變就重抓。
            .task(id: model.reloadKey) {
                await model.load()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    BigNumber(title: "支出", amount: .plain(Skeleton.amount))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .skeletonAnnouncement()
                .clearListRow()
            }
            // 跟著實際內容(#204 核對):圓餅圖加每個分類一列、年份開頭的收支趨勢。
            let counts = model.skeletonCounts
            Section {
                SkeletonChart().skeletonRow()
                ForEach(0..<counts.categories, id: \.self) { _ in SkeletonItemRow().skeletonRow() }
            } header: {
                SkeletonHeader("支出分類")
            }
            SkeletonSection(title: "\(model.yearTitle)收支趨勢", count: 1) { SkeletonChart(height: 180) }
        case .failed(let message):
            Section {
                ContentUnavailableView {
                    Label("無法載入統計", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    GlassCapsuleButton(title: "重試") {
                        Task { await model.load() }
                    }
                }
            }
        case .loaded:
            Section {
                BigNumber(title: model.expenseTitle, amount: .outflow(model.totalCategoryExpense))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .clearListRow()
            }
            if model.showsHouseholdShares {
                householdSection
            }
            categorySection
            trendSection
        }
    }

    private var householdSection: some View {
        Section("公帳代墊款") {
            LabeledContent("當月家庭公帳總額", value: model.householdTotal.formatted())
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("當月家庭公帳總額 \(model.householdTotal.spokenText)")
            ForEach(model.householdShares, id: \.userID) { share in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(share.userName)
                        Spacer()
                        Text(share.total.formatted())
                            .monospacedDigit()
                    }
                    ProgressView(value: fraction(share.total, of: model.householdTotal))
                    Text("佔 \(model.ratioText(share))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(share.userName),公帳代墊款 \(share.total.spokenText),佔 \(model.ratioText(share))")
            }
            if let settlement = model.settlement {
                settlementView(settlement)
            }
        }
    }

    /// 分攤建議以數字為主(#120):轉帳金額是大數字，「誰轉給誰」在上面，平分後每人負擔在下面;
    /// 兩人的公帳代墊款一樣多時只有一句「不用轉帳」。VoiceOver 念完整的一句(跟以前一樣)。
    private func settlementView(_ settlement: Settlement) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("分攤建議", systemImage: "lightbulb")
                .font(.subheadline.bold())
            if let transfer = settlement.transfer {
                Text("\(transfer.from) 轉給 \(transfer.to)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(transfer.amount.formatted())
                    .font(.title.bold())
                    .monospacedDigit()
                    .lineLimit(1)
                Text("平分後每人負擔 \(settlement.perPerson.formatted())")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text("兩人的公帳代墊款一樣多，不用轉帳")
                    .font(.subheadline)
                Text("平分後每人負擔 \(settlement.perPerson.formatted())")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("分攤建議,\(settlement.text(spoken: true))")
    }

    /// 圓餅圖最多 8 塊:金額最大的幾種用各自固定的顏色，其餘(含沒有專屬色的分類)併成 1 塊灰色(`ExpenseChart`,#100)。
    /// 下方清單列出全部分類，每列前緣的圓點顏色跟圖一致(合併進灰色的，圓點也是灰色)，當圖例用;
    /// 分類名稱照舊顯示，不只靠顏色(研究 §10,#76)。
    private var categorySection: some View {
        let chart = model.expenseChart
        return Section("支出分類") {
            if model.categoryExpenses.isEmpty {
                Text("此視角本月尚無支出")
                    .foregroundStyle(.secondary)
            } else {
                Chart(chart.slices) { slice in
                    SectorMark(angle: .value("金額", slice.total.chartValue), innerRadius: .ratio(0.6), angularInset: 1)
                        .foregroundStyle(by: .value("分類", slice.name))
                        .accessibilityLabel(slice.spokenName)
                        .accessibilityValue(slice.total.spokenText)
                }
                .chartForegroundStyleScale(
                    domain: chart.slices.map(\.name),
                    range: chart.slices.map(\.color.color)
                )
                .chartLegend(.hidden)
                .frame(height: 200)
                .padding(.vertical, 8)
                ForEach(model.categoryExpenses, id: \.category) { expense in
                    LabeledContent {
                        AmountText(.outflow(expense.total))
                            .monospacedDigit()
                    } label: {
                        Label {
                            Text(expense.category.name)
                        } icon: {
                            Image(systemName: "circle.fill")
                                .imageScale(.small)
                                .foregroundStyle(chart.color(for: expense.category).color)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(expense.category.name) \(expense.total.spokenText)")
                }
            }
        }
    }

    private var trendSection: some View {
        Section("\(model.yearTitle)收支趨勢") {
            if model.monthlySummaries.isEmpty {
                Text("\(model.yearTitle)尚無收支紀錄")
                    .foregroundStyle(.secondary)
            } else {
                Chart(model.monthlySummaries, id: \.month) { summary in
                    BarMark(x: .value("月份", "\(summary.month.month)月"), y: .value("金額", summary.income.chartValue))
                        .foregroundStyle(by: .value("類型", "收入"))
                        .position(by: .value("類型", "收入"))
                        .accessibilityLabel("\(summary.month.month) 月收入")
                        .accessibilityValue(summary.income.spokenText)
                    BarMark(x: .value("月份", "\(summary.month.month)月"), y: .value("金額", summary.expense.chartValue))
                        .foregroundStyle(by: .value("類型", "支出"))
                        .position(by: .value("類型", "支出"))
                        .accessibilityLabel("\(summary.month.month) 月支出")
                        .accessibilityValue(summary.expense.spokenText)
                }
                .chartForegroundStyleScale(["收入": Color.green, "支出": Color.red])
                .frame(height: 180)
                .padding(.vertical, 8)
            }
        }
    }

    private func fraction(_ part: Money, of whole: Money) -> Double {
        whole > .zero ? min(part.chartValue / whole.chartValue, 1) : 0
    }
}

extension CategoryChartColor {
    /// 系統色，深色和增強對比由系統調整(DESIGN.md「顏色」)。
    fileprivate var color: Color {
        switch self {
        case .orange: .orange
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .green: .green
        case .cyan: .cyan
        case .yellow: .yellow
        case .indigo: .indigo
        case .teal: .teal
        case .mint: .mint
        case .brown: .brown
        case .gray: .gray
        }
    }
}

