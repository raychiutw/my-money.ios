import Foundation
import MyMoneyDomain
import Testing

@Suite("個人存取權杖與第三方登入工作階段的領域規則(#404)")
struct PersonalAccessTokenTests {
    private let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("MCPScope 的三個存取範圍與順序對齊後端 ADR-0050")
    func mcpScopes() {
        #expect(MCPScope.allCases == [.read, .transactionsWrite, .transactionsDelete])
        #expect(MCPScope.allCases.map(\.rawValue) == ["read", "transactions:write", "transactions:delete"])
    }

    @Test("7 天內到期且尚未過期視為「即將到期」")
    func expiringSoonWithinSevenDays() {
        let sevenDays: TimeInterval = 7 * 24 * 60 * 60
        let exactlySevenDays = makeToken(expiresAt: baseTime.addingTimeInterval(sevenDays), isExpired: false)
        let oneSecondLeft = makeToken(expiresAt: baseTime.addingTimeInterval(1), isExpired: false)
        let overSevenDays = makeToken(expiresAt: baseTime.addingTimeInterval(sevenDays + 1), isExpired: false)

        #expect(exactlySevenDays.isExpiringSoon(relativeTo: baseTime))
        #expect(oneSecondLeft.isExpiringSoon(relativeTo: baseTime))
        #expect(!overSevenDays.isExpiringSoon(relativeTo: baseTime))
    }

    @Test("已到期或後端標記已失效的權杖不算「即將到期」")
    func expiredTokenIsNotExpiringSoon() {
        let pastExpiry = makeToken(expiresAt: baseTime.addingTimeInterval(-1), isExpired: false)
        let atExactExpiry = makeToken(expiresAt: baseTime, isExpired: false)
        let markedExpired = makeToken(expiresAt: baseTime.addingTimeInterval(3600), isExpired: true)

        #expect(!pastExpiry.isExpiringSoon(relativeTo: baseTime))
        #expect(!atExactExpiry.isExpiringSoon(relativeTo: baseTime))
        #expect(!markedExpired.isExpiringSoon(relativeTo: baseTime))
    }

    @Test("LoginSession 支援第三方欄位,第一方預設非第三方且範圍為 full")
    func loginSessionThirdPartyFields() {
        let firstParty = LoginSession(
            id: LoginSessionID("s-1"), client: "ios", deviceName: "iPhone · My Money App",
            createdAt: baseTime, lastUsedAt: baseTime, isCurrent: true
        )
        #expect(firstParty.clientName == nil)
        #expect(firstParty.scopes == ["full"])
        #expect(!firstParty.isThirdParty)

        let thirdParty = LoginSession(
            id: LoginSessionID("s-2"), client: "https://claude.ai/oauth/client.json",
            clientName: "Claude", scopes: ["read", "transactions:write"], isThirdParty: true,
            deviceName: "Claude", createdAt: baseTime, lastUsedAt: baseTime, isCurrent: false
        )
        #expect(thirdParty.clientName == "Claude")
        #expect(thirdParty.scopes == ["read", "transactions:write"])
        #expect(thirdParty.isThirdParty)
    }

    private func makeToken(expiresAt: Date, isExpired: Bool) -> PersonalAccessToken {
        PersonalAccessToken(
            id: PersonalAccessTokenID("pat-1"), name: "MuseBot", last4: "9f2a",
            scopes: ["read"], expiresAt: expiresAt, lastUsedAt: nil, createdAt: baseTime, isExpired: isExpired
        )
    }
}
