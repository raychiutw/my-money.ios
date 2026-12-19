import Foundation
import MyMoneyDomain

/// 不連網路的個人存取權杖 repository(#404):記錄建立與撤銷操作,供畫面 model 測試與 UI 測試使用。
public actor InMemoryPersonalAccessTokenRepository: PersonalAccessTokenRepository {
    public nonisolated let mcpEndpointURL: URL

    private var stored: [PersonalAccessToken]
    private var failure: RepositoryError?
    private let gate: Gate?
    private var nextIndex = 1

    public private(set) var createdRequests: [(name: String, scopes: [MCPScope], expiresInDays: Int)] = []
    public private(set) var revokedIDs: [PersonalAccessTokenID] = []

    public init(
        tokens: [PersonalAccessToken] = [],
        mcpEndpointURL: URL = URL(string: "https://my-money-api.onion523.workers.dev/mcp")!,
        failure: RepositoryError? = nil,
        gate: Gate? = nil
    ) {
        stored = tokens
        self.mcpEndpointURL = mcpEndpointURL
        self.failure = failure
        self.gate = gate
    }

    public func fail(with error: RepositoryError) {
        failure = error
    }

    public func clearFailure() {
        failure = nil
    }

    public func revokeAll() {
        stored.removeAll()
    }

    /// 範例 PAT:30 天效期(正常)與 3 天後到期(即將到期)。
    public static func sample(now: Date = Date(), gate: Gate? = nil) -> InMemoryPersonalAccessTokenRepository {
        let day: TimeInterval = 24 * 60 * 60
        let normal = PersonalAccessToken(
            id: PersonalAccessTokenID("sample-pat-musebot"),
            name: "MuseBot 家庭群組",
            last4: "9f2a",
            scopes: ["read"],
            expiresAt: now.addingTimeInterval(25 * day),
            lastUsedAt: now.addingTimeInterval(-3600),
            createdAt: now.addingTimeInterval(-5 * day),
            isExpired: false
        )
        let expiringSoon = PersonalAccessToken(
            id: PersonalAccessTokenID("sample-pat-expiring"),
            name: "記帳自動化腳本",
            last4: "3e8c",
            scopes: ["read", "transactions:write"],
            expiresAt: now.addingTimeInterval(3 * day),
            lastUsedAt: nil,
            createdAt: now.addingTimeInterval(-27 * day),
            isExpired: false
        )
        return InMemoryPersonalAccessTokenRepository(tokens: [normal, expiringSoon], gate: gate)
    }

    public func tokens() async throws -> [PersonalAccessToken] {
        if let failure { throw failure }
        return stored
    }

    public func create(name: String, scopes: [MCPScope], expiresInDays: Int) async throws -> CreatedPersonalAccessToken {
        await gate?.pass()
        if let failure { throw failure }
        createdRequests.append((name: name, scopes: scopes, expiresInDays: expiresInDays))
        let now = Date()
        let expiresAt = now.addingTimeInterval(TimeInterval(expiresInDays) * 24 * 60 * 60)
        let suffix = String(format: "%04x", nextIndex)
        let id = PersonalAccessTokenID("created-pat-\(nextIndex)")
        nextIndex += 1
        let rawToken = "mymoney_pat_SAMPLETOKEN00000000000000000000000000000000\(suffix)"
        let scopeStrings = scopes.map(\.rawValue)
        let token = PersonalAccessToken(
            id: id,
            name: name,
            last4: suffix,
            scopes: scopeStrings,
            expiresAt: expiresAt,
            lastUsedAt: nil,
            createdAt: now,
            isExpired: false
        )
        stored.insert(token, at: 0)
        return CreatedPersonalAccessToken(
            id: id,
            name: name,
            token: rawToken,
            last4: suffix,
            scopes: scopeStrings,
            expiresAt: expiresAt,
            createdAt: now
        )
    }

    public func revoke(_ id: PersonalAccessTokenID) async throws {
        await gate?.pass()
        if let failure { throw failure }
        revokedIDs.append(id)
        stored.removeAll { $0.id == id }
    }
}
