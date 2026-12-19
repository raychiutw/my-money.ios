import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("個人存取權杖的翻譯(/auth/tokens、/mcp,#404)")
struct PersonalAccessTokenTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")

    private var repository: LivePersonalAccessTokenRepository {
        LivePersonalAccessTokenRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    @Test("公開 MCP 端點網址為 API baseURL 下的 /mcp")
    func mcpEndpointURL() {
        #expect(repository.mcpEndpointURL == stub.baseURL.appending(path: "mcp"))
    }

    @Test("個人存取權杖清單為空時回傳空陣列")
    func emptyTokens() async throws {
        try stub.reply(status: 200, fixture: "auth-tokens-empty.json")

        let tokens = try await repository.tokens()

        #expect(stub.requests.first?.httpMethod == "GET")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "auth/tokens"))
        #expect(tokens.isEmpty)
    }

    @Test("個人存取權杖清單:名稱、末四碼、scopes、Unix 秒時間、expired")
    func listTokens() async throws {
        try stub.reply(status: 200, fixture: "auth-tokens-list.json")

        let tokens = try await repository.tokens()

        #expect(tokens == [
            PersonalAccessToken(
                id: PersonalAccessTokenID("b4dce462-a0e4-4d5c-ad10-63379857c00c"),
                name: "iOS 測試權杖",
                last4: "9bcd",
                scopes: ["read", "transactions:write"],
                expiresAt: Date(timeIntervalSince1970: 1_800_234_204),
                lastUsedAt: nil,
                createdAt: Date(timeIntervalSince1970: 1_797_642_204),
                isExpired: false
            ),
        ])
    }

    @Test("建立個人存取權杖:POST /auth/tokens {name, scopes, expires_in_days},解碼明文與末四碼")
    func createToken() async throws {
        try stub.reply(status: 201, fixture: "auth-tokens-create.json")

        let created = try await repository.create(name: "iOS 測試權杖", scopes: [.read, .transactionsWrite], expiresInDays: 30)

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == stub.baseURL.appending(path: "auth/tokens"))
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["name"] as? String == "iOS 測試權杖")
        #expect(json["scopes"] as? [String] == ["read", "transactions:write"])
        #expect(json["expires_in_days"] as? Int == 30)
        #expect(created == CreatedPersonalAccessToken(
            id: PersonalAccessTokenID("b4dce462-a0e4-4d5c-ad10-63379857c00c"),
            name: "iOS 測試權杖",
            token: "mymoney_pat_FAKEFIXTURE000000000000000000000000000000009bcd",
            last4: "9bcd",
            scopes: ["read", "transactions:write"],
            expiresAt: Date(timeIntervalSince1970: 1_800_234_204),
            createdAt: Date(timeIntervalSince1970: 1_797_642_204)
        ))
    }

    @Test("建立個人存取權杖驗證失敗:原樣傳遞後端訊息")
    func createTokenValidationErrors() async throws {
        try stub.reply(status: 400, fixture: "auth-tokens-create-invalid-name.json")
        await #expect(throws: RepositoryError.rejected("請填寫權杖名稱（1–64 字元）")) {
            _ = try await repository.create(name: " ", scopes: [.read], expiresInDays: 30)
        }

        try stub.reply(status: 400, fixture: "auth-tokens-create-invalid-days.json")
        await #expect(throws: RepositoryError.rejected("效期必須介於 1 至 90 天")) {
            _ = try await repository.create(name: "iOS 測試", scopes: [.read], expiresInDays: 91)
        }
    }

    @Test("撤銷個人存取權杖:DELETE /auth/tokens/:id")
    func revokeToken() async throws {
        try stub.reply(status: 200, fixture: "auth-tokens-delete.json")

        try await repository.revoke(PersonalAccessTokenID("b4dce462-a0e4-4d5c-ad10-63379857c00c"))

        #expect(stub.requests.first?.httpMethod == "DELETE")
        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "auth/tokens/b4dce462-a0e4-4d5c-ad10-63379857c00c"))
    }

    @Test("撤銷不存在的權杖:「找不到此個人存取權杖」原樣傳遞")
    func revokeMissingToken() async throws {
        try stub.reply(status: 404, fixture: "auth-tokens-delete-not-found.json")

        await #expect(throws: RepositoryError.rejected("找不到此個人存取權杖")) {
            try await repository.revoke(PersonalAccessTokenID("b4dce462-a0e4-4d5c-ad10-63379857c00c"))
        }
    }
}
