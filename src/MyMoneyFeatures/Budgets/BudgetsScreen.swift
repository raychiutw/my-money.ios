import MyMoneyDomain
import SwiftUI

/// 預算管理(上游 ADR 0046、web 的 `/budgets`;從統計頁搬到總覽的功能入口,ADR-0013、#373):
/// 月份膠囊、主數字(本月剩餘可花或超支)、每月總預算的進度，以及全部 16 個支出分類的預算，可以篩選。
/// toolbar 有視角的篩選按鈕;點分類或每月總預算打開設定 sheet。
struct BudgetsScreen: View {
    @Bindable var model: BudgetsModel
    @State private var editor: BudgetEditorModel?

    var body: some View {
        List {
            Section {
                MonthPill(
                    identifierPrefix: "budgets.month", title: model.monthTitle,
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
        .navigationTitle("預算管理")
        .toolbar {
            ScopeFilter("視角", scope: $model.scope, identifier: "budgets.scope")
        }
        .refreshable { await model.load() }
        .task(id: model.reloadKey) {
            await model.refreshIfStale()
        }
        .sheet(item: $editor) { editor in
            BudgetEditorView(model: editor)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            Section {
                BigNumber(title: "本月剩餘可花", amount: .plain(Skeleton.amount))
                    .padding(.horizontal, 8)
                    .skeletonAnnouncement()
                    .clearListRow()
            }
            SkeletonSection(title: "每月總預算", count: 1) { SkeletonItemRow() }
            SkeletonSection(title: "分類預算", count: 5) { SkeletonItemRow() }
        case .failed(let message):
            Section {
                ContentUnavailableView {
                    Label("無法載入預算", systemImage: "exclamationmark.triangle")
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
                hero
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .clearListRow()
            }
            totalSection
            categorySection
        }
    }

    @ViewBuilder
    private var hero: some View {
        switch model.hero {
        case .unset:
            VStack(alignment: .leading, spacing: 2) {
                Text("本月剩餘可花")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("尚未設定")
                    .font(.title.bold())
            }
            .accessibilityElement(children: .combine)
        case .remaining(let amount):
            BigNumber(title: "本月剩餘可花", amount: .plain(amount))
        case .over(let amount):
            BigNumber(title: "本月已超支", amount: .overspend(amount))
        }
    }

    /// 每月總預算：有效總預算的依據、已花與百分比、進度(三段顏色);點了設定每月總預算。
    private var totalSection: some View {
        Section("每月總預算") {
            Button {
                editor = model.makeEditor(for: .monthlyTotal)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if model.summary.effectiveTotal > .zero {
                        Text(model.usageText)
                            .font(.subheadline)
                            .monospacedDigit()
                        ProgressView(value: model.usageFraction)
                            .tint(model.totalStatus.tint)
                            .accessibilityHidden(true)
                        Text(model.basisText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("尚未設定，點這裡設定每月總預算")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .tint(.primary)
            .accessibilityIdentifier("budgets.total")
        }
    }

    private var categorySection: some View {
        Section {
            Picker("篩選", selection: $model.filter) {
                ForEach(BudgetFilter.allCases, id: \.self) { filter in
                    Text(model.title(for: filter)).tag(filter)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("budgets.filter")
            if model.filteredRows.isEmpty {
                Text(model.emptyFilterMessage)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.filteredRows) { row in
                Button {
                    editor = model.makeEditor(for: .category(row.category))
                } label: {
                    BudgetRowView(row: row)
                }
                .tint(.primary)
                .accessibilityLabel(row.spokenText)
                .accessibilityIdentifier("budgets.row.\(row.category.name)")
            }
        } header: {
            Text("分類預算")
        }
    }
}

/// 預算額度的一列(#76、#120,DESIGN.md「列與欄位」):分類名稱與「已花 / 預算」一行，沒有預算時是「已花 / 未設定」;
/// 有預算時下面是進度條，超支紅色、接近上限橙色，並有警示圖示加文字，不只靠顏色。
/// 整列是按鈕，VoiceOver 念 `spokenText`。大字級放不下時名稱與數字改成上下堆疊，數字一律單行。
private struct BudgetRowView: View {
    let row: BudgetRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Label(row.category.name, systemImage: row.category.symbolName)
                    Spacer(minLength: 8)
                    figures
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(row.category.name, systemImage: row.category.symbolName)
                    // 堆疊時金額在最下面一行、靠右(#149)。
                    figures
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if let budget = row.budget {
                // 超支時進度卡在 100%,VoiceOver 改念 `spokenText` 裡的超支金額。
                ProgressView(value: budget.amount > .zero ? min(row.spent.chartValue / budget.amount.chartValue, 1) : 1)
                    .tint(tint)
                    .accessibilityHidden(true)
            }
            if let statusText = row.statusText(spoken: false) {
                Label(statusText, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(tint)
            }
        }
        .padding(.vertical, 2)
    }

    /// 「已花 / 預算」:已花是主要數字，預算(或「未設定」)是次要色。金額一律單行(DESIGN.md「列與欄位」)。
    private var figures: some View {
        HStack(spacing: 4) {
            AmountText(.outflow(row.spent))
            Text("/")
                .foregroundStyle(.secondary)
            Text(row.budget.map { $0.amount.formatted() } ?? "未設定")
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    private var tint: Color { row.status.tint }
}

extension BudgetRow.Status {
    /// 超支紅色、接近上限橙色，其餘是主要填色。
    fileprivate var tint: Color {
        switch self {
        case .over: .red
        case .nearLimit: .orange
        case .unset, .normal: Color.ciFill
        }
    }
}

extension BudgetRow {
    /// 例如「餐飲，預算 100 元，已花 120 元，超支 20 元」「交通，預算未設定，已花 250 元」。
    fileprivate var spokenText: String {
        var parts = [
            category.name,
            budget.map { "預算 \($0.amount.spokenText)" } ?? "預算未設定",
            "已花 \(spent.spokenText)",
        ]
        if let status = statusText(spoken: true) { parts.append(status) }
        return parts.joined(separator: "，")
    }

    fileprivate func statusText(spoken: Bool) -> String? {
        switch status {
        case .over(let amount): "超支 \(spoken ? amount.spokenText : amount.formatted(flow: .outflow))"
        case .nearLimit: "接近上限"
        case .unset, .normal: nil
        }
    }
}
