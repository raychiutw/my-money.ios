import Foundation
import MyMoneyDomain
import MyMoneyFeatures
import MyMoneyTestSupport
import Testing

@MainActor
@Suite("第三方存取:清單、詳情撤銷、新增連線與重新建立(#404)")
struct ThirdPartyAccessTests {
    private let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("載入後整合列出 MCP OAuth(帳號登入)與 PAT(存取權杖),排除第一方裝置")
    func loadCombinesOAuthAndPATs() async {
        let security = InMemoryAccountSecurityRepository.sample(includeThirdParty: true)
        let tokens = InMemoryPersonalAccessTokenRepository.sample(now: baseTime)
        let model = ThirdPartyAccessModel(accountSecurity: security, tokens: tokens, now: { [baseTime] in baseTime })
        #expect(model.isLoading)

        await model.load()

        #expect(!model.isLoading)
        #expect(model.errorMessage == nil)
        let connections = model.connections ?? []
        #expect(connections.count == 3)
        #expect(connections[0].kindLabel == "帳號登入")
        #expect(connections[0].name == "Claude")
        #expect(connections[1].kindLabel == "存取權杖")
        #expect(connections[1].name == "MuseBot 家庭群組")
        #expect(!connections[1].isExpiringSoon(relativeTo: baseTime))
        #expect(connections[2].kindLabel == "存取權杖")
        #expect(connections[2].name == "記帳自動化腳本")
        #expect(connections[2].isExpiringSoon(relativeTo: baseTime))
    }

    @Test("載入失敗時顯示錯誤訊息並離開骨架")
    func loadFailure() async {
        let security = InMemoryAccountSecurityRepository(sessions: [], failure: .rejected("伺服器忙碌"))
        let tokens = InMemoryPersonalAccessTokenRepository()
        let model = ThirdPartyAccessModel(accountSecurity: security, tokens: tokens)

        await model.load()

        #expect(!model.isLoading)
        #expect(model.errorMessage == "伺服器忙碌")
    }

    @Test("撤銷 MCP OAuth 呼叫 AccountSecurityRepository.signOut,撤銷 PAT 呼叫 PersonalAccessTokenRepository.revoke")
    func revokeOAuthAndPAT() async {
        let security = InMemoryAccountSecurityRepository.sample(includeThirdParty: true)
        let tokens = InMemoryPersonalAccessTokenRepository.sample(now: baseTime)
        let model = ThirdPartyAccessModel(accountSecurity: security, tokens: tokens, now: { [baseTime] in baseTime })
        await model.load()

        let oauth = try! #require(model.connections?.first)
        #expect(await model.revoke(oauth))
        #expect(await security.signedOutIDs == [InMemoryAccountSecurityRepository.claudeDesktop.id])
        #expect(model.connections?.count == 2)

        let pat = try! #require(model.connections?.first)
        #expect(await model.revoke(pat))
        #expect(await tokens.revokedIDs == [PersonalAccessTokenID("sample-pat-musebot")])
        #expect(model.connections?.count == 1)
    }

    @Test("建立 PAT:讀取帳務必選、名稱必填、效期支援預設選項與自訂日期")
    func createPersonalAccessTokenFlow() async {
        let tokens = InMemoryPersonalAccessTokenRepository()
        let today = CalendarDay(year: 2026, month: 12, day: 19)
        var didReload = false
        let connect = ThirdPartyConnectModel(
            tokens: tokens,
            today: { today },
            onChanged: { didReload = true }
        )

        #expect(connect.selectedScopes == [.read])
        #expect(connect.expiresInDays == 30)
        #expect(!connect.canSubmit)

        connect.name = "  MuseBot  "
        connect.allowsWrite = true
        connect.chooseExpiryPreset(60)
        #expect(connect.selectedScopes == [.read, .transactionsWrite])
        #expect(connect.expiresInDays == 60)
        #expect(connect.customExpiryDay == nil)
        #expect(connect.canSubmit)

        connect.chooseCustomExpiry(today.addingDays(45))
        #expect(connect.expiresInDays == 45)
        #expect(connect.customExpiryDay == today.addingDays(45))

        let created = await connect.submit()
        #expect(created)
        #expect(didReload)
        let requests = await tokens.createdRequests
        #expect(requests.count == 1)
        #expect(requests[0].name == "MuseBot")
        #expect(requests[0].scopes == [.read, .transactionsWrite])
        #expect(requests[0].expiresInDays == 45)
        #expect(connect.createdToken != nil)
    }

    @Test("完成頁未按複製即離開需要確認攔截,按下複製後放行;AI 設定說明絕不含明文權杖")
    func uncopiedLeaveGuardAndNoPlaintextInInstructions() async {
        let tokens = InMemoryPersonalAccessTokenRepository()
        let connect = ThirdPartyConnectModel(tokens: tokens)
        connect.name = "MuseBot"

        _ = await connect.submit()
        let secret = try! #require(connect.createdToken?.token)

        #expect(connect.shouldConfirmUncopiedLeave)
        #expect(!connect.patInstructions.contains(secret))
        #expect(connect.patInstructions.contains(tokens.mcpEndpointURL.absoluteString))
        #expect(!connect.oauthInstructions.contains(secret))
        #expect(connect.oauthInstructions.contains(tokens.mcpEndpointURL.absoluteString))

        connect.markTokenCopied()
        #expect(!connect.shouldConfirmUncopiedLeave)
    }

    @Test("重新建立 PAT:預填原設定,完成後可選擇撤銷舊權杖")
    func recreatePersonalAccessToken() async {
        let day: TimeInterval = 24 * 60 * 60
        let original = PersonalAccessToken(
            id: PersonalAccessTokenID("old-pat"),
            name: "舊的自動化",
            last4: "1234",
            scopes: ["read", "transactions:write", "transactions:delete"],
            expiresAt: baseTime.addingTimeInterval(60 * day),
            lastUsedAt: nil,
            createdAt: baseTime,
            isExpired: false
        )
        let tokens = InMemoryPersonalAccessTokenRepository(tokens: [original])
        let connect = ThirdPartyConnectModel(tokens: tokens, recreating: original)

        #expect(connect.name == "舊的自動化")
        #expect(connect.allowsWrite)
        #expect(connect.allowsDelete)
        #expect(connect.expiresInDays == 60)
        #expect(connect.canSubmit)

        #expect(await connect.submit())
        #expect(connect.shouldAskRevokeOriginal)

        #expect(await connect.revokeOriginalToken())
        #expect(await tokens.revokedIDs == [original.id])
    }

    @Test("建立 PAT 送出期間鎖定提交,避免重複送出", .timeLimit(.minutes(1)))
    func submittingDisablesSubmit() async {
        let gate = Gate()
        let tokens = InMemoryPersonalAccessTokenRepository(gate: gate)
        let connect = ThirdPartyConnectModel(tokens: tokens)
        connect.name = "MuseBot"

        let task = Task { await connect.submit() }
        await gate.waitUntilReached()
        #expect(connect.isSubmitting)
        #expect(!connect.canSubmit)

        await gate.open()
        _ = await task.value
        #expect(!connect.isSubmitting)
    }
}
