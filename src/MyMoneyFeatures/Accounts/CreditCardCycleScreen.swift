import MyMoneyDomain
import SwiftUI

/// 信用卡「本期明細」(#422,DESIGN.md「信用卡詳細頁」):以結帳週期切分的純檢視明細,沿用帳戶月度明細(#402)的列與載入版型。
/// 週期切換列、摘要、上期延入、本期收支、前往記帳;沒設結帳日退回自然月並提示與設定入口,脫敏的他人私卡只列公帳代墊。
struct CreditCardCycleScreen: View {
    @State private var model: CreditCardCycleModel
    /// 詳細頁目前的卡:結帳日在設定入口改了,週期要跟著重算。
    let card: CreditCard
    let canEdit: Bool
    let makeEditor: () -> AccountEditorModel
    @State private var editor: AccountEditorModel?

    init(model: CreditCardCycleModel, card: CreditCard, canEdit: Bool, makeEditor: @escaping () -> AccountEditorModel) {
        _model = State(initialValue: model)
        self.card = card
        self.canEdit = canEdit
        self.makeEditor = makeEditor
    }

    var body: some View {
        List {
            noticeSection
            Section {
                CycleSwitcher(model: model)
                    .clearListRow()
            }
            .compactSectionSpacing()
            content
            Section {
                Button {
                    model.openLedger()
                } label: {
                    ActionRowLabel(title: "前往\(Terms.transactions)", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("cardCycle.openLedger")
            }
        }
        .navigationTitle("\(model.card.name)・本期明細")
        .inlineNavigationTitle()
        .refreshable { await model.load() }
        .task { await model.load() }
        .onChange(of: card) { _, card in Task { await model.update(card: card) } }
        .sheet(item: $editor) { AccountEditorView(model: $0) }
    }

    @ViewBuilder
    private var noticeSection: some View {
        if model.naturalMonthNotice != nil || model.maskedNotice != nil {
            Section {
                if let notice = model.maskedNotice {
                    Label(notice, systemImage: "lock")
                        .accessibilityIdentifier("cardCycle.maskedNotice")
                }
                if let notice = model.naturalMonthNotice {
                    Label(notice, systemImage: "info.circle")
                        .accessibilityIdentifier("cardCycle.naturalMonthNotice")
                    if canEdit {
                        Button("前往設定結帳日") { editor = makeEditor() }
                            .accessibilityIdentifier("cardCycle.setStatementDay")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("載入明細中…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("cardCycle.loading")
            }
        case .failed(let message):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    GlassCapsuleButton(title: "重試") { Task { await model.load() } }
                        .accessibilityIdentifier("cardCycle.retry")
                }
                .accessibilityIdentifier("cardCycle.error")
            }
        case .loaded:
            summarySection
            priorDeferredSection
            cycleSections
        }
    }

    @ViewBuilder
    private var summarySection: some View {
        if let summary = model.summary {
            Section("摘要") {
                LabeledContent("刷卡金額（\(summary.purchaseCount) 筆）", value: summary.purchaseTotal.formatted())
                LabeledContent("刷退折抵（\(summary.refundCount) 筆）", value: summary.refundTotal.formatted())
                LabeledContent("週期淨消費") {
                    Text(summary.netSpending.formatted()).fontWeight(.semibold)
                }
                .accessibilityIdentifier("cardCycle.net")
                LabeledContent("本期還款（\(summary.repaymentCount) 筆）", value: summary.repaymentTotal.formatted())
                if summary.deferredCount > 0 {
                    Text("另有 \(summary.deferredCount) 筆延至下期，不計入淨消費")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .accessibilityIdentifier("cardCycle.summary")
        }
    }

    @ViewBuilder
    private var priorDeferredSection: some View {
        if !model.priorDeferred.isEmpty {
            Section("上期延入（\(model.priorDeferred.count) 筆）") {
                ForEach(model.priorDeferred) { transaction in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上期延入・消費日 \(model.originalDateText(of: transaction))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TransactionRow(content: model.content(of: transaction), hasMenu: false)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("cardCycle.prior.\(transaction.id.rawValue)")
                }
            }
            .accessibilityIdentifier("cardCycle.priorDeferred")
        }
    }

    @ViewBuilder
    private var cycleSections: some View {
        if model.days.isEmpty {
            if model.priorDeferred.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("這一期尚無\(Terms.transactions)", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("cardCycle.empty")
                }
            }
        } else {
            ForEach(Array(model.days.enumerated()), id: \.element.id) { index, day in
                Section {
                    ForEach(day.transactions) { transaction in
                        VStack(alignment: .leading, spacing: 2) {
                            TransactionRow(content: model.content(of: transaction), hasMenu: false)
                            if model.isDeferredInCycle(transaction) {
                                Text("延至下期・不計入本期淨消費")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("cardCycle.row.\(transaction.id.rawValue)")
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        if index == 0 {
                            Text("本期收支（\(model.currentCount) 筆）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("cardCycle.cycleHeader")
                        }
                        Text(day.title)
                    }
                }
            }
        }
    }
}

/// 週期切換列「‹ 2026年12月16日 ～ 2027年1月15日(本期) ›」:放不下(無障礙字級)就範圍文字在上、按鈕在下,文字換行不截斷。
private struct CycleSwitcher: View {
    let model: CreditCardCycleModel

    var body: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    previousButton
                    title
                    nextButton
                }
                VStack(spacing: 0) {
                    title
                    HStack(spacing: 0) {
                        previousButton
                        nextButton
                    }
                }
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            .frame(maxWidth: .infinity)
            if !model.isCurrent {
                GlassCapsuleButton(title: "回到本期") { Task { await model.goToCurrent() } }
                    .accessibilityIdentifier("cardCycle.backToCurrent")
            }
        }
    }

    private var title: some View {
        VStack(spacing: 2) {
            Text(model.rangeTitle)
                .font(.headline)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let badge = model.periodBadge {
                Text(badge)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spokenRange)
        .accessibilityIdentifier("cardCycle.title")
    }

    private var previousButton: some View {
        Button { Task { await model.goToPrevious() } } label: {
            Image(systemName: "chevron.left")
                .fontWeight(.semibold)
                .frame(width: 48, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("上一期")
        .accessibilityIdentifier("cardCycle.previous")
    }

    private var nextButton: some View {
        Button { Task { await model.goToNext() } } label: {
            Image(systemName: "chevron.right")
                .fontWeight(.semibold)
                .frame(width: 48, height: 44)
                .contentShape(.rect)
        }
        .disabled(!model.canGoToNext)
        .accessibilityLabel("下一期")
        .accessibilityIdentifier("cardCycle.next")
    }
}
