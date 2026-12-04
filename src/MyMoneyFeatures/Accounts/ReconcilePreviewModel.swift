import Foundation
import MyMoneyDomain
import Observation

/// 校準前後的一個帳面值(未出帳款、已出帳待繳款):原帳面、校準後與差額，全部是後端的值。
public struct ReconcileChangeRow: Hashable, Sendable, Identifiable {
    public let title: String
    public let current: Money
    public let projected: Money
    public let difference: Money

    public var id: String { title }

    public init(title: String, current: Money, projected: Money, difference: Money) {
        self.title = title
        self.current = current
        self.projected = projected
        self.difference = difference
    }
}

/// 校準未出帳預覽 sheet(上游 `8ff5179`,web 的「未出帳校準預覽」Modal)。
///
/// 打開時載入後端的唯讀試算，比照出帳作業預覽的 sheet 與摘要，但純檢視、沒有延期開關(延期要到出帳作業或收支明細改)。
/// 關閉不寫入;按「確認校準」才呼叫校準，成功後資料版本遞增。摘要的數字全部是後端算好的，這裡只排版。
@MainActor
@Observable
public final class ReconcilePreviewModel: Submitting, Identifiable {
    public let card: CreditCard

    /// 還沒載入完(或載入失敗)時是 `nil`。
    public private(set) var preview: ReconcilePreview?

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false
    public private(set) var isLoading = false

    @ObservationIgnored private let repository: any AccountRepository
    @ObservationIgnored private let dataVersion: DataVersion
    @ObservationIgnored private let today: () -> CalendarDay
    @ObservationIgnored private let locale: Locale

    init(
        card: CreditCard,
        repository: any AccountRepository,
        dataVersion: DataVersion,
        locale: Locale = .autoupdatingCurrent,
        today: @escaping () -> CalendarDay
    ) {
        self.card = card
        self.repository = repository
        self.dataVersion = dataVersion
        self.locale = locale
        self.today = today
    }

    /// 載入預覽;已經載入過就不再載入(從別的頁返回時 `.task` 會再跑)。
    public func load() async {
        guard preview == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            preview = try await repository.reconcilePreview(card.id)
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// 校準後仍未出帳的明細，由新到舊。
    public var items: [StatementItem] { preview?.items ?? [] }

    /// 歷史待歸入:確認校準後自動轉為已出帳的明細。
    public var priorItems: [StatementItem] { preview?.priorItems ?? [] }

    /// 參考結算區間;沒設結帳日的卡沒有。
    public var periodText: String? {
        guard let period = preview?.period else { return nil }
        return "\(dayText(period.start)) ～ \(dayText(period.end))"
    }

    public var netTitle: String { "校準後未出帳淨額(\(items.count) 筆)" }

    public var netAmount: Money { preview?.unbilled.projected ?? .zero }

    /// 有差異寫「偵測到可校準差異」;沒有時寫「帳目一致，無差額」,仍可確認(web 一樣)。
    public var statusText: String {
        preview?.hasChanges == true ? "偵測到可校準差異" : "帳目一致，無差額"
    }

    /// 有差異時列出未出帳款與已出帳待繳款的校準前後與差額。
    public var changeRows: [ReconcileChangeRow] {
        guard let preview, preview.hasChanges else { return [] }
        return [
            ReconcileChangeRow(
                title: "未出帳款", current: preview.unbilled.current, projected: preview.unbilled.projected,
                difference: preview.unbilled.difference
            ),
            ReconcileChangeRow(
                title: "已出帳待繳款", current: preview.billed.current, projected: preview.billed.projected,
                difference: preview.billed.difference
            ),
        ]
    }

    public var expenseTitle: String { "刷卡金額(\(preview?.expenseCount ?? 0) 筆)" }

    public var refundTitle: String { "刷退折抵(\(preview?.refundCount ?? 0) 筆)" }

    /// 明細裡勾了延至下期的筆數(仍算在未出帳)。
    public var deferredNote: String? {
        guard let count = preview?.deferredCount, count > 0 else { return nil }
        return "含 \(count) 筆延至下期"
    }

    /// 公帳已由家庭報銷結清、轉列持卡人私帳的筆數。
    public var reimbursedNote: String? {
        guard let count = preview?.reimbursedSharedCount, count > 0 else { return nil }
        return "含 \(count) 筆公帳已由家庭報銷結清"
    }

    /// 歷史待歸入那一區的標題;沒有這種明細就沒有那一區。
    public var priorTitle: String? {
        guard let preview, !preview.priorItems.isEmpty else { return nil }
        return "確認校準後將自動歸入已出帳(\(preview.priorItems.count) 筆，淨額 \(preview.priorSettleNet.formatted()))"
    }

    /// 歷史待歸入的說明(上游 ADR 0043):分界是上期結帳日。
    public var priorNote: String? {
        guard priorTitle != nil, let previous = preview?.period?.previousStatement else { return nil }
        return "日期在上期結帳日 \(dayText(previous))(含)之前、沒勾「\(Terms.deferredToNextStatement)」的款項，確認校準後自動轉為已出帳"
    }

    public var canConfirm: Bool { preview != nil && !isSaving }

    /// 明細卡的日期那一行。
    public func itemDayText(_ item: StatementItem) -> String { dayText(item.date) }

    /// 明細卡的狀態膠囊:延至下期、歸屬(公帳再寫報銷狀態)。
    public func itemBadgeText(_ item: StatementItem) -> String {
        [item.isInitiallyDeferred ? Terms.deferredToNextStatement : nil, householdText(of: item)]
            .compactMap { $0 }.joined(separator: "・")
    }

    /// 家庭共同帳戶的信用卡直接扣款，公帳不寫報銷狀態(同出帳預覽)。
    private func householdText(of item: StatementItem) -> String {
        OwnershipName.title(isShared: item.isShared, payment: card.isJointFund ? .jointFund : item.householdPayment)
    }

    private func dayText(_ day: CalendarDay) -> String { day.text(today: today(), locale: locale) }

    /// 確認校準;成功回傳後端的訊息(畫面關閉 sheet 並顯示),並遞增資料版本讓其他畫面重抓。
    public func submit() async -> String? {
        errorMessage = nil
        guard let message = await submitting(failure: "校準失敗", {
            try await repository.reconcileUnbilled(card.id)
        }) else { return nil }
        dataVersion.bump()
        return message
    }
}
