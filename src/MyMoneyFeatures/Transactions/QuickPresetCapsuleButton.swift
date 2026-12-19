import MyMoneyDomain
import SwiftUI

/// 常用記帳選項的橫向膠囊按鈕（ADR-0008 / ADR-0009 選中採 CI 品牌色外框，供記一筆表單與總覽快捷列共用）。
package struct QuickPresetCapsuleButton: View {
    let preset: QuickEntryPreset
    let isSelected: Bool
    let action: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var dotSize: CGFloat = 8

    package init(preset: QuickEntryPreset, isSelected: Bool = false, action: @escaping () -> Void) {
        self.preset = preset
        self.isSelected = isSelected
        self.action = action
    }

    private var flow: AmountFlow {
        preset.type == .income ? .inflow : .outflow
    }

    private var accessibilityText: String {
        var parts = [
            preset.type == .income ? "收入" : "支出",
            preset.name,
            preset.category.name,
            OwnershipName.title(isShared: preset.isShared),
        ]
        if let amount = preset.amount {
            parts.append(amount.spokenText)
        }
        return parts.joined(separator: "，")
    }

    package var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(preset.type == .income ? Color.green : Color.red)
                    .frame(width: dotSize, height: dotSize)
                    .accessibilityHidden(true)
                Text(preset.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let amount = preset.amount {
                    Text(amount.formatted(flow: flow))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(amount.tone(of: flow).color ?? .primary)
                        .lineLimit(1)
                }
                Text(OwnershipName.title(isShared: preset.isShared))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(isSelected ? Color.ciFill.opacity(0.14) : Color.clear, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.ciFill : Color.secondary.opacity(0.35), lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("quickPreset.chip.\(preset.id.rawValue)")
    }
}
