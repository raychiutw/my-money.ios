import MyMoneyDomain
import SwiftUI

/// 常用記帳選項管理主頁（兩層式管理 sheet：清單支援原生拖曳排序、點列編輯、左滑二次確認刪除，右上 `+` 開啟新增表單）。
public struct QuickPresetsManagerView: View {
    @Bindable var model: QuickPresetsManagerModel
    @Environment(\.dismiss) private var dismiss
    @State private var editorModel: QuickPresetEditorModel?

    public init(model: QuickPresetsManagerModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            List {
                if model.presets.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("尚無常用記帳選項", systemImage: "bolt")
                        } actions: {
                            GlassCapsuleButton(title: "新增常用選項", systemImage: "plus") {
                                editorModel = model.makeCreateEditor()
                            }
                            .accessibilityIdentifier("quickPresetsManager.emptyAdd")
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(model.presets) { preset in
                            Button {
                                editorModel = model.makeEditEditor(for: preset)
                            } label: {
                                QuickPresetManagerRow(preset: preset)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("quickPresetsManager.row.\(preset.id.rawValue)")
                            .trailingMoreMenu(
                                label: "\(preset.name)的更多動作",
                                identifier: "quickPresetsManager.more.\(preset.id.rawValue)"
                            ) {
                                Button("編輯", systemImage: "pencil") {
                                    editorModel = model.makeEditEditor(for: preset)
                                }
                                Button("刪除", systemImage: "trash", role: .destructive) {
                                    model.requestDelete(preset)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                DestructiveSwipeButton {
                                    model.requestDelete(preset)
                                }
                            }
                        }
                        .onMove { source, destination in
                            Task { await model.move(from: source, to: destination) }
                        }
                    } footer: {
                        Text("僅本人可見，長按拖曳可調整排序。")
                    }
                }
            }
            .navigationTitle("管理常用記帳選項")
            .inlineNavigationTitle()
            .toolbar {
                SheetCloseButton { dismiss() }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editorModel = model.makeCreateEditor()
                    } label: {
                        Label("新增常用選項", systemImage: "plus")
                    }
                    .accessibilityIdentifier("quickPresetsManager.add")
                }
            }
            .task { await model.load() }
            .sheet(item: $editorModel) { editor in
                QuickPresetEditorView(model: editor)
            }
            .errorAlert("無法完成", message: model.errorMessage) {
                model.errorMessage = nil
            }
            .alert(
                "刪除常用記帳選項",
                isPresented: Binding(
                    get: { model.pendingDelete != nil },
                    set: { if !$0 { model.pendingDelete = nil } }
                ),
                presenting: model.pendingDelete
            ) { _ in
                Button("取消", role: .cancel) {
                    model.pendingDelete = nil
                }
                Button("刪除", role: .destructive) {
                    Task { await model.confirmDelete() }
                }
            } message: { preset in
                Text("確定要刪除「\(preset.name)」嗎？已建立的\(Terms.transactions)不受影響。")
            }
        }
    }
}

private struct QuickPresetManagerRow: View {
    let preset: QuickEntryPreset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var subtitle: String {
        var parts = [preset.category.name, OwnershipName.title(isShared: preset.isShared)]
        if let accountName = preset.accountName {
            parts.append(accountName)
        }
        return parts.joined(separator: "・")
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    header
                    amountView
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    header
                    Spacer(minLength: 8)
                    amountView
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: preset.category.symbolName)
                .font(.title3)
                .foregroundStyle(preset.type == .income ? .green : .red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private var amountView: some View {
        if let amount = preset.amount {
            let presentation: AmountPresentation = preset.type == .income ? .inflow(amount) : .outflow(amount)
            AmountText(presentation)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(presentation.spokenText)
        } else {
            Text("手動輸入")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
