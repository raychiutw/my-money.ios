import Foundation

/// 登入工作階段的 ID,由後端產生。
public struct LoginSessionID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 「帳號安全」裡的一個登入工作階段(登入裝置或透過 MCP OAuth 授權的第三方應用程式,GLOSSARY.md「登入工作階段」「已連結的應用程式」)。
/// 裝置名稱由後端依 User-Agent 產生。
public struct LoginSession: Hashable, Sendable, Identifiable {
    public let id: LoginSessionID
    /// 後端的 `client_id`,例如 `ios`、`web` 或 MCP OAuth client URL。
    public let client: String
    /// 第三方應用程式名稱(`client_name`,如 Claude、ChatGPT);第一方或後端未提供時為 `nil`。
    public let clientName: String?
    /// 授權範圍(第一方為 `["full"]`,第三方為 `["read", "transactions:write"]` 等)。
    public let scopes: [String]
    /// 是否為透過 MCP OAuth 授權的第三方應用程式(`is_third_party`)。
    public let isThirdParty: Bool
    public let deviceName: String
    public let createdAt: Date
    public let lastUsedAt: Date
    /// 是不是目前這台裝置。
    public let isCurrent: Bool

    public init(
        id: LoginSessionID,
        client: String,
        clientName: String? = nil,
        scopes: [String] = ["full"],
        isThirdParty: Bool = false,
        deviceName: String,
        createdAt: Date,
        lastUsedAt: Date,
        isCurrent: Bool
    ) {
        self.id = id
        self.client = client
        self.clientName = clientName
        self.scopes = scopes
        self.isThirdParty = isThirdParty
        self.deviceName = deviceName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isCurrent = isCurrent
    }
}

/// 帳號安全(與 web 的設定頁對等,#338、#404):登入裝置、第三方連線與修改密碼。passkey(#339)與個人存取權杖(#404)各有自己的 repository。
public protocol AccountSecurityRepository: Sendable {
    /// 還有效的登入工作階段,最近使用的在前(`GET /auth/sessions`),含第一方裝置與第三方 MCP OAuth 應用程式。
    func loginSessions() async throws -> [LoginSession]

    /// 登出某一台裝置或撤銷某個第三方應用程式(`DELETE /auth/sessions/:id`)。
    func signOut(_ id: LoginSessionID) async throws

    /// 登出這台以外的所有裝置與已連結的第三方應用程式(`DELETE /auth/sessions?scope=others`)。
    func signOutOtherSessions() async throws

    /// 修改密碼(`POST /auth/password`);後端同時登出其他裝置,這台保持登入;`revokeAccessTokens` 為 `true` 時連帶撤銷所有個人存取權杖。
    /// 目前密碼錯誤丟 `RepositoryError.invalidCredentials`(沒有 `WWW-Authenticate` 的 401)。
    func changePassword(current: String, new: String, revokeAccessTokens: Bool) async throws -> String
}

public extension AccountSecurityRepository {
    func changePassword(current: String, new: String) async throws -> String {
        try await changePassword(current: current, new: new, revokeAccessTokens: false)
    }
}
