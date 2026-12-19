import Foundation
import MyMoneyDomain

/// 個人存取權杖(`/auth/tokens`)與公開 `/mcp` 端點的 URLSession 實作(上游 `c77f231`、ADR 0050,#404)。
public struct LivePersonalAccessTokenRepository: PersonalAccessTokenRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public var mcpEndpointURL: URL {
        client.url(for: "/mcp")
    }

    public func tokens() async throws -> [PersonalAccessToken] {
        let dtos: [PersonalAccessTokenDTO] = try await client.get("/auth/tokens")
        return dtos.map { dto in
            PersonalAccessToken(
                id: PersonalAccessTokenID(dto.id),
                name: dto.name,
                last4: dto.last4,
                scopes: dto.scopes,
                expiresAt: Date(timeIntervalSince1970: dto.expiresAt),
                lastUsedAt: dto.lastUsedAt.map { Date(timeIntervalSince1970: $0) },
                createdAt: Date(timeIntervalSince1970: dto.createdAt),
                isExpired: dto.expired
            )
        }
    }

    public func create(name: String, scopes: [MCPScope], expiresInDays: Int) async throws -> CreatedPersonalAccessToken {
        let dto: CreatedPersonalAccessTokenDTO = try await client.send(
            "POST",
            "/auth/tokens",
            body: CreatePersonalAccessTokenRequest(
                name: name,
                scopes: scopes.map(\.rawValue),
                expiresInDays: expiresInDays
            )
        )
        return CreatedPersonalAccessToken(
            id: PersonalAccessTokenID(dto.id),
            name: dto.name,
            token: dto.token,
            last4: dto.last4,
            scopes: dto.scopes,
            expiresAt: Date(timeIntervalSince1970: dto.expiresAt),
            createdAt: Date(timeIntervalSince1970: dto.createdAt)
        )
    }

    public func revoke(_ id: PersonalAccessTokenID) async throws {
        try await client.send("DELETE", "/auth/tokens/\(id.rawValue)")
    }
}

private struct CreatePersonalAccessTokenRequest: Encodable {
    let name: String
    let scopes: [String]
    let expiresInDays: Int

    enum CodingKeys: String, CodingKey {
        case name, scopes
        case expiresInDays = "expires_in_days"
    }
}

private struct PersonalAccessTokenDTO: Decodable {
    let id: String
    let name: String
    let last4: String
    let scopes: [String]
    let expiresAt: TimeInterval
    let lastUsedAt: TimeInterval?
    let createdAt: TimeInterval
    let expired: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, last4, scopes, expired
        case expiresAt = "expires_at"
        case lastUsedAt = "last_used_at"
        case createdAt = "created_at"
    }
}

private struct CreatedPersonalAccessTokenDTO: Decodable {
    let id: String
    let name: String
    let token: String
    let last4: String
    let scopes: [String]
    let expiresAt: TimeInterval
    let createdAt: TimeInterval

    enum CodingKeys: String, CodingKey {
        case id, name, token, last4, scopes
        case expiresAt = "expires_at"
        case createdAt = "created_at"
    }
}
