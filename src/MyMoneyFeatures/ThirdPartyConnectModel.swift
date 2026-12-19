import Foundation
import MyMoneyDomain
import Observation

/// 「新增連線」與「重新建立個人存取權杖」引導流程的 model(#404)。
@MainActor
@Observable
public final class ThirdPartyConnectModel {
    /// 效期預設選項(天);30 天為建議值。
    public static let expiryPresets = [7, 30, 60, 90]

    public let mcpEndpointURL: URL
    /// 若為重新建立流程,記錄原本的個人存取權杖(完成離開時詢問撤銷舊權杖或先保留)。
    public let recreatingToken: PersonalAccessToken?

    public var name: String
    public var allowsWrite: Bool
    public var allowsDelete: Bool
    public private(set) var expiresInDays: Int
    public private(set) var customExpiryDay: CalendarDay?

    public private(set) var isSubmitting = false
    public private(set) var errorMessage: String?
    public private(set) var createdToken: CreatedPersonalAccessToken?
    public private(set) var hasCopiedToken = false
    public private(set) var isFinishing = false
    public private(set) var finishErrorMessage: String?

    @ObservationIgnored private let tokens: any PersonalAccessTokenRepository
    @ObservationIgnored private let today: @Sendable () -> CalendarDay
    @ObservationIgnored private let onChanged: (@MainActor () async -> Void)?

    public init(
        tokens: any PersonalAccessTokenRepository,
        recreating original: PersonalAccessToken? = nil,
        today: @escaping @Sendable () -> CalendarDay = { CalendarDay.today() },
        onChanged: (@MainActor () async -> Void)? = nil
    ) {
        self.tokens = tokens
        self.mcpEndpointURL = tokens.mcpEndpointURL
        self.recreatingToken = original
        self.today = today
        self.onChanged = onChanged

        if let original {
            name = original.name
            allowsWrite = original.scopes.contains(MCPScope.transactionsWrite.rawValue)
            allowsDelete = original.scopes.contains(MCPScope.transactionsDelete.rawValue)
            let rawDays = Int((original.expiresAt.timeIntervalSince(original.createdAt) / (24 * 60 * 60)).rounded())
            let clamped = min(max(rawDays, PersonalAccessToken.minExpiryDays), PersonalAccessToken.maxExpiryDays)
            expiresInDays = clamped
            customExpiryDay = Self.expiryPresets.contains(clamped) ? nil : today().addingDays(clamped)
        } else {
            name = ""
            allowsWrite = false
            allowsDelete = false
            expiresInDays = PersonalAccessToken.defaultExpiryDays
            customExpiryDay = nil
        }
    }

    /// 讀取帳務永遠必選鎖定,再加上使用者勾選的寫入與刪除範圍。
    public var selectedScopes: [MCPScope] {
        var result: [MCPScope] = [.read]
        if allowsWrite { result.append(.transactionsWrite) }
        if allowsDelete { result.append(.transactionsDelete) }
        return result
    }

    public var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var canSubmit: Bool {
        !isSubmitting
            && !trimmedName.isEmpty
            && trimmedName.count <= PersonalAccessToken.maxNameLength
            && (PersonalAccessToken.minExpiryDays...PersonalAccessToken.maxExpiryDays).contains(expiresInDays)
    }

    /// 自訂效期可選的最早日期(明天,台灣時間)。
    public var minimumCustomExpiryDay: CalendarDay {
        today().addingDays(PersonalAccessToken.minExpiryDays)
    }

    /// 自訂效期可選的最晚日期(90 天後,台灣時間)。
    public var maximumCustomExpiryDay: CalendarDay {
        today().addingDays(PersonalAccessToken.maxExpiryDays)
    }

    public var shouldConfirmUncopiedLeave: Bool {
        createdToken != nil && !hasCopiedToken
    }

    public var shouldAskRevokeOriginal: Bool {
        createdToken != nil && recreatingToken != nil
    }

    /// 用帳號登入(MCP OAuth)連線時給 AI 的設定說明(不含明文權杖)。
    public var oauthInstructions: String {
        """
        請幫我把「我的記帳本」加成 MCP 連線（Streamable HTTP）。

        網址：\(mcpEndpointURL.absoluteString)
        連線時會要求登入我的記帳本，由我在跳出的頁面登入並同意權限。
        請告訴我在你的設定裡，這個網址要加在哪裡。
        """
    }

    /// 用個人存取權杖(PAT)連線時給 AI 的設定說明(絕不含明文權杖)。
    public var patInstructions: String {
        """
        請幫我把「我的記帳本」加成 MCP 連線（Streamable HTTP）。

        網址：\(mcpEndpointURL.absoluteString)
        驗證方式：每個請求帶 HTTP header「Authorization: Bearer <在設定畫面填入你的存取權杖>」

        存取權杖請貼進工具的連線設定欄位，不要直接貼進對話或提示詞。我不會在對話裡給你存取權杖。
        請告訴我在你的設定裡，網址和存取權杖分別要填在哪個欄位；如果你不支援帶 header 的連線，也請直接告訴我。
        """
    }

    public func chooseExpiryPreset(_ days: Int) {
        expiresInDays = min(max(days, PersonalAccessToken.minExpiryDays), PersonalAccessToken.maxExpiryDays)
        customExpiryDay = nil
    }

    public func chooseCustomExpiry(_ day: CalendarDay) {
        let base = today()
        let diff = Int((day.startOfDay.timeIntervalSince(base.startOfDay) / (24 * 60 * 60)).rounded())
        let clamped = min(max(diff, PersonalAccessToken.minExpiryDays), PersonalAccessToken.maxExpiryDays)
        expiresInDays = clamped
        customExpiryDay = base.addingDays(clamped)
    }

    public func markTokenCopied() {
        hasCopiedToken = true
    }

    @discardableResult
    public func submit() async -> Bool {
        guard canSubmit else { return false }
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil
        do {
            createdToken = try await tokens.create(
                name: trimmedName,
                scopes: selectedScopes,
                expiresInDays: expiresInDays
            )
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        await onChanged?()
        return true
    }

    @discardableResult
    public func revokeOriginalToken() async -> Bool {
        guard let original = recreatingToken, !isFinishing else { return true }
        isFinishing = true
        defer { isFinishing = false }
        finishErrorMessage = nil
        do {
            try await tokens.revoke(original.id)
        } catch {
            finishErrorMessage = "撤銷舊的存取權杖失敗，請重試；也可以之後到「第三方存取」撤銷。"
            return false
        }
        await onChanged?()
        return true
    }
}
