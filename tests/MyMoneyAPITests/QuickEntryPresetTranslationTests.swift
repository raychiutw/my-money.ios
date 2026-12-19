import Foundation
import MyMoneyAPI
import MyMoneyDomain
import Testing

@Suite("常用記帳選項的翻譯(/quick-presets)")
struct QuickEntryPresetTranslationTests {
    private let stub = HTTPStub()
    private let session = FakeSessionProvider(token: "fixture-token")

    private var repository: LiveQuickEntryPresetRepository {
        LiveQuickEntryPresetRepository(client: APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: session))
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        let json = try JSONSerialization.jsonObject(with: data)
        return try #require(json as? [String: Any])
    }

    @Test("空清單解碼為空陣列")
    func listEmpty() async throws {
        try stub.reply(status: 200, fixture: "quick-presets-list-empty.json")

        let presets = try await repository.presets()

        #expect(stub.requests.first?.url == stub.baseURL.appending(path: "quick-presets"))
        #expect(presets.isEmpty)
    }

    @Test("解讀常用記帳選項清單:含金額與綁定帳戶、以及未設金額與帳戶的項目")
    func listDecodesPresets() async throws {
        try stub.reply(status: 200, fixture: "quick-presets-list.json")

        let presets = try await repository.presets()

        try #require(presets.count == 2)
        #expect(presets[0] == QuickEntryPreset(
            id: QuickEntryPresetID("dc2df7c5-3f20-4635-b80f-53ed0233571f"),
            name: "早餐咖啡",
            type: .expense,
            category: .dining,
            amount: Money(65),
            note: "7-11 美式",
            isShared: true,
            accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37"),
            accountName: "iOS 測試存款",
            sortOrder: 0
        ))
        #expect(presets[1] == QuickEntryPreset(
            id: QuickEntryPresetID("c8d8c87e-7d30-4fa7-9a2f-ea43b4412300"),
            name: "臨時收入",
            type: .income,
            category: TransactionCategory("兼職"),
            amount: nil,
            note: "",
            isShared: false,
            accountID: nil,
            accountName: nil,
            sortOrder: 1
        ))
    }

    @Test("建立常用記帳選項:送出所有欄位並回傳新建項目")
    func createFullPreset() async throws {
        try stub.reply(status: 201, fixture: "quick-presets-create-full.json")

        let created = try await repository.create(QuickEntryPresetDraft(
            name: "早餐咖啡",
            type: .expense,
            category: .dining,
            amount: Money(65),
            note: "7-11 美式",
            isShared: true,
            accountID: AccountID("f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
        ))

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == stub.baseURL.appending(path: "quick-presets"))
        let sent = try body(request)
        #expect(sent["name"] as? String == "早餐咖啡")
        #expect(sent["type"] as? String == "expense")
        #expect(sent["category"] as? String == "餐飲")
        #expect(sent["amount"] as? Double == 65)
        #expect(sent["note"] as? String == "7-11 美式")
        #expect(sent["is_shared"] as? Int == 1)
        #expect(sent["account_id"] as? String == "f4d3074a-4df6-4c98-bd90-bc6f2af91a37")
        #expect(created.id == QuickEntryPresetID("dc2df7c5-3f20-4635-b80f-53ed0233571f"))
        #expect(created.accountName == "iOS 測試存款")
    }

    @Test("建立失敗(400)時原樣傳遞後端錯誤訊息")
    func createValidationError() async throws {
        try stub.reply(status: 400, fixture: "quick-presets-create-missing-name.json")

        await #expect(throws: RepositoryError.rejected("請填寫常用選項名稱")) {
            _ = try await repository.create(QuickEntryPresetDraft(
                name: "", type: .expense, category: .dining, amount: nil, note: "", isShared: true, accountID: nil
            ))
        }
    }

    @Test("更新時清空金額或帳戶必須明確編碼為 null,不可省略欄位")
    func updateClearsOptionalFieldsWithExplicitNull() async throws {
        try stub.reply(status: 200, fixture: "quick-presets-update-clear.json")

        let updated = try await repository.update(
            QuickEntryPresetID("dc2df7c5-3f20-4635-b80f-53ed0233571f"),
            with: QuickEntryPresetDraft(
                name: "早餐咖啡",
                type: .expense,
                category: .dining,
                amount: nil,
                note: "",
                isShared: true,
                accountID: nil
            )
        )

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url == stub.baseURL.appending(path: "quick-presets/dc2df7c5-3f20-4635-b80f-53ed0233571f"))
        let sent = try body(request)
        #expect(sent.keys.contains("amount"))
        #expect(sent["amount"] is NSNull)
        #expect(sent.keys.contains("account_id"))
        #expect(sent["account_id"] is NSNull)
        #expect(updated.amount == nil)
        #expect(updated.accountID == nil)
        #expect(updated.accountName == nil)
    }

    @Test("批次排序送 PUT /quick-presets/reorder 與 ids 陣列")
    func reorderSendsIDs() async throws {
        try stub.reply(status: 200, fixture: "quick-presets-reorder.json")
        let ids = [
            QuickEntryPresetID("c8d8c87e-7d30-4fa7-9a2f-ea43b4412300"),
            QuickEntryPresetID("dc2df7c5-3f20-4635-b80f-53ed0233571f"),
        ]

        try await repository.reorder(ids)

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url == stub.baseURL.appending(path: "quick-presets/reorder"))
        let sent = try body(request)
        #expect(sent["ids"] as? [String] == ids.map(\.rawValue))
    }

    @Test("刪除常用記帳選項與 404 錯誤傳遞")
    func deleteAndNotFound() async throws {
        try stub.reply(status: 200, fixture: "quick-presets-delete.json")
        let id = QuickEntryPresetID("dc2df7c5-3f20-4635-b80f-53ed0233571f")

        try await repository.delete(id)

        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(request.url == stub.baseURL.appending(path: "quick-presets/dc2df7c5-3f20-4635-b80f-53ed0233571f"))

        try stub.reply(status: 404, fixture: "quick-presets-delete-not-found.json")
        await #expect(throws: RepositoryError.rejected("找不到該常用記帳選項")) {
            try await repository.delete(id)
        }
    }
}
