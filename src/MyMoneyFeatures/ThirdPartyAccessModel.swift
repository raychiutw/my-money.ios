import Foundation
import MyMoneyDomain
import Observation

/// 第三方存取清單裡的一筆連線:整合 MCP OAuth(帳號登入)與個人存取權杖(PAT,存取權杖,#404)。
public enum ThirdPartyConnection: Hashable, Sendable, Identifiable {
    case oauth(LoginSession)
    case personalAccessToken(PersonalAccessToken)

    public var id: String {
        switch self {
        case let .oauth(session): "oauth:\(session.id.rawValue)"
        case let .personalAccessToken(token): "pat:\(token.id.rawValue)"
        }
    }

    public var name: String {
        switch self {
        case let .oauth(session): session.clientName ?? session.deviceName
        case let .personalAccessToken(token): token.name
        }
    }

    public var kindLabel: String {
        switch self {
        case .oauth: "帳號登入"
        case .personalAccessToken: "存取權杖"
        }
    }

    public var revokeActionTitle: String {
        switch self {
        case .oauth: "撤銷存取"
        case .personalAccessToken: "撤銷"
        }
    }

    public var scopes: [String] {
        switch self {
        case let .oauth(session): session.scopes
        case let .personalAccessToken(token): token.scopes
        }
    }

    public var isExpired: Bool {
        switch self {
        case .oauth: false
        case let .personalAccessToken(token): token.isExpired
        }
    }

    public func isExpiringSoon(relativeTo now: Date) -> Bool {
        switch self {
        case .oauth: false
        case let .personalAccessToken(token): token.isExpiringSoon(relativeTo: now)
        }
    }
}

/// 「帳號安全」→「第三方存取」子頁 model(#404):整合管理已連結的應用程式(MCP OAuth)與個人存取權杖(PAT)。
@MainActor
@Observable
public final class ThirdPartyAccessModel {
    /// 整合後的第三方連線清單;載入前是 `nil`(骨架屏)。
    public private(set) var connections: [ThirdPartyConnection]?
    /// 載入失敗的原因。
    public private(set) var errorMessage: String?
    /// 撤銷失敗時的錯誤訊息(alert)。
    public var alertMessage: String?
    public private(set) var isRevoking = false

    @ObservationIgnored private let accountSecurity: any AccountSecurityRepository
    @ObservationIgnored private let tokens: any PersonalAccessTokenRepository
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(
        accountSecurity: any AccountSecurityRepository,
        tokens: any PersonalAccessTokenRepository,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.accountSecurity = accountSecurity
        self.tokens = tokens
        self.now = now
    }

    public var isLoading: Bool { connections == nil && errorMessage == nil }

    public var currentDate: Date { now() }

    public var mcpEndpointURL: URL { tokens.mcpEndpointURL }

    public func load() async {
        do {
            async let sessionsTask = accountSecurity.loginSessions()
            async let tokensTask = tokens.tokens()
            let (sessions, patList) = try await (sessionsTask, tokensTask)
            let oauthItems = sessions
                .filter(\.isThirdParty)
                .map(ThirdPartyConnection.oauth)
            let patItems = patList.map(ThirdPartyConnection.personalAccessToken)
            connections = oauthItems + patItems
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func revoke(_ connection: ThirdPartyConnection) async -> Bool {
        guard !isRevoking else { return false }
        isRevoking = true
        defer { isRevoking = false }
        do {
            switch connection {
            case let .oauth(session):
                try await accountSecurity.signOut(session.id)
            case let .personalAccessToken(token):
                try await tokens.revoke(token.id)
            }
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
        await load()
        return true
    }

    public func revokeConfirmation(for connection: ThirdPartyConnection) -> String {
        switch connection {
        case .oauth:
            "「\(connection.name)」會立即失去存取權，無法復原。"
        case .personalAccessToken:
            "「\(connection.name)」會立即失去存取權，已經貼在工具裡的設定會失效，無法復原。"
        }
    }

    public func makeConnectModel(recreating token: PersonalAccessToken? = nil) -> ThirdPartyConnectModel {
        ThirdPartyConnectModel(
            tokens: tokens,
            recreating: token,
            onChanged: { [weak self] in
                guard let self else { return }
                await self.load()
            }
        )
    }

    /// 存取範圍顯示名稱(依 ADR 0050)。
    public static func scopeLabel(_ rawScope: String) -> String {
        switch rawScope {
        case MCPScope.read.rawValue: "讀取帳務"
        case MCPScope.transactionsWrite.rawValue: "新增／編輯收支"
        case MCPScope.transactionsDelete.rawValue: "刪除收支"
        case "full": "完整權限"
        default: rawScope
        }
    }

    /// 存取範圍補充說明。
    public static func scopeDetail(_ rawScope: String) -> String? {
        switch rawScope {
        case MCPScope.read.rawValue: "查詢帳戶、餘額、收支明細、統計、預算、週期收支與現金流預測"
        case MCPScope.transactionsWrite.rawValue: "新增與修改收支明細"
        case MCPScope.transactionsDelete.rawValue: "刪除收支明細，無法復原"
        default: nil
        }
    }

    /// 依固定順序排列的存取範圍摘要(列表副標用)。
    public static func scopeSummary(_ scopes: [String]) -> String {
        orderedScopes(scopes).map(scopeLabel).joined(separator: "、")
    }

    /// 依 `MCPScope.allCases` 排序,未收錄的範圍保留在後。
    public static func orderedScopes(_ scopes: [String]) -> [String] {
        let knownOrder = MCPScope.allCases.map(\.rawValue)
        let known = knownOrder.filter { scopes.contains($0) }
        let unknown = scopes.filter { !knownOrder.contains($0) }
        return known + unknown
    }
}
