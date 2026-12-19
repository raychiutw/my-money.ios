import Foundation

/// 公開 `/mcp` 端點的存取範圍(上游 `c77f231`、ADR 0050)。
public enum MCPScope: String, CaseIterable, Hashable, Sendable, Identifiable {
    case read = "read"
    case transactionsWrite = "transactions:write"
    case transactionsDelete = "transactions:delete"

    public var id: String { rawValue }
}

/// 個人存取權杖的 ID,由後端產生。
public struct PersonalAccessTokenID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 個人存取權杖(PAT,GLOSSARY.md「個人存取權杖」,上游 `c77f231`、ADR 0050)。
public struct PersonalAccessToken: Hashable, Sendable, Identifiable {
    public let id: PersonalAccessTokenID
    public let name: String
    /// 權杖末四碼,用來在清單與詳情辨識(不含明文)。
    public let last4: String
    /// 後端記錄的存取範圍字串(保留原始字串以容忍未來新增的範圍)。
    public let scopes: [String]
    public let expiresAt: Date
    public let lastUsedAt: Date?
    public let createdAt: Date
    /// 後端依到期時間與 90 天閒置規則判定是否已失效。
    public let isExpired: Bool

    /// 7 天內到期且尚未失效視為「即將到期」。
    public static let expiringSoonWindow: TimeInterval = 7 * 24 * 60 * 60
    public static let minExpiryDays = 1
    public static let maxExpiryDays = 90
    public static let defaultExpiryDays = 30
    public static let maxActiveCount = 10
    public static let maxNameLength = 64

    public init(
        id: PersonalAccessTokenID,
        name: String,
        last4: String,
        scopes: [String],
        expiresAt: Date,
        lastUsedAt: Date?,
        createdAt: Date,
        isExpired: Bool
    ) {
        self.id = id
        self.name = name
        self.last4 = last4
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.isExpired = isExpired
    }

    /// 距離到期時間在 7 天(含)以內且尚未過期或失效。
    public func isExpiringSoon(relativeTo now: Date) -> Bool {
        guard !isExpired else { return false }
        let remaining = expiresAt.timeIntervalSince(now)
        return remaining > 0 && remaining <= Self.expiringSoonWindow
    }
}

/// 建立個人存取權杖的回應:含僅於建立當下顯示一次的明文 `token`。
public struct CreatedPersonalAccessToken: Hashable, Sendable, Identifiable {
    public let id: PersonalAccessTokenID
    public let name: String
    /// 明文權杖,僅顯示這一次。
    public let token: String
    public let last4: String
    public let scopes: [String]
    public let expiresAt: Date
    public let createdAt: Date

    public init(
        id: PersonalAccessTokenID,
        name: String,
        token: String,
        last4: String,
        scopes: [String],
        expiresAt: Date,
        createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.token = token
        self.last4 = last4
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.createdAt = createdAt
    }
}

/// 個人存取權杖(`/auth/tokens`)與公開 `/mcp` 端點網址(上游 `c77f231`、ADR 0050,#404)。
public protocol PersonalAccessTokenRepository: Sendable {
    /// 公開 `/mcp` 端點網址(給第三方 MCP 工具填寫)。
    var mcpEndpointURL: URL { get }

    /// 列出本人尚未撤銷之個人存取權杖(`GET /auth/tokens`)。
    func tokens() async throws -> [PersonalAccessToken]

    /// 建立個人存取權杖(`POST /auth/tokens`),明文僅回傳一次。
    func create(name: String, scopes: [MCPScope], expiresInDays: Int) async throws -> CreatedPersonalAccessToken

    /// 撤銷單張個人存取權杖(`DELETE /auth/tokens/:id`)。
    func revoke(_ id: PersonalAccessTokenID) async throws
}
