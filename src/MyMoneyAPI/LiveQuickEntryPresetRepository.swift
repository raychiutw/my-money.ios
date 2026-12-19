import Foundation
import MyMoneyDomain

/// `/quick-presets` 的 URLSession 實作（上游 `b3c0a9e`、ADR-0049）。
public struct LiveQuickEntryPresetRepository: QuickEntryPresetRepository {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public func presets() async throws -> [QuickEntryPreset] {
        let dtos: [QuickEntryPresetDTO] = try await client.get("/quick-presets")
        return dtos.compactMap { $0.preset() }
    }

    public func create(_ draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset {
        let dto: QuickEntryPresetDTO = try await client.send("POST", "/quick-presets", body: QuickEntryPresetBody(draft))
        guard let preset = dto.preset() else {
            throw RepositoryError.unreadableResponse
        }
        return preset
    }

    /// 更新時 `amount` 與 `account_id` 為 `nil` 須明確送 `null`，後端才會清空既有值。
    public func update(_ id: QuickEntryPresetID, with draft: QuickEntryPresetDraft) async throws -> QuickEntryPreset {
        let dto: QuickEntryPresetDTO = try await client.send(
            "PUT", "/quick-presets/\(id.rawValue)", body: QuickEntryPresetBody(draft)
        )
        guard let preset = dto.preset() else {
            throw RepositoryError.unreadableResponse
        }
        return preset
    }

    public func delete(_ id: QuickEntryPresetID) async throws {
        try await client.send("DELETE", "/quick-presets/\(id.rawValue)")
    }

    public func reorder(_ ids: [QuickEntryPresetID]) async throws {
        try await client.send("PUT", "/quick-presets/reorder", body: ReorderBody(ids: ids.map(\.rawValue)))
    }
}

private struct QuickEntryPresetDTO: Decodable {
    let id: String
    let name: String
    let type: String
    let category: String
    let amount: Decimal?
    let note: String?
    let isShared: Int
    let accountID: String?
    let accountName: String?
    let sortOrder: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, type, category, amount, note
        case isShared = "is_shared"
        case accountID = "account_id"
        case accountName = "account_name"
        case sortOrder = "sort_order"
    }

    func preset() -> QuickEntryPreset? {
        guard let parsedType = TransactionType(rawValue: type) else { return nil }
        return QuickEntryPreset(
            id: QuickEntryPresetID(id),
            name: name,
            type: parsedType,
            category: TransactionCategory(category),
            amount: amount.map(Money.init),
            note: note ?? "",
            isShared: isShared != 0,
            accountID: accountID.flatMap { $0.isEmpty ? nil : AccountID($0) },
            accountName: accountName.flatMap { $0.isEmpty ? nil : $0 },
            sortOrder: sortOrder ?? 0
        )
    }
}

/// `POST /quick-presets` 與 `PUT /quick-presets/:id` 的請求 body。
/// `amount` 與 `account_id` 為 `nil` 時明確編碼為 JSON `null`（不可省略，否則後端 PUT 會沿用舊值）。
private struct QuickEntryPresetBody: Encodable {
    let name: String
    let type: String
    let category: String
    let amount: Decimal?
    let note: String
    let isShared: Int
    let accountID: String?

    enum CodingKeys: String, CodingKey {
        case name, type, category, amount, note
        case isShared = "is_shared"
        case accountID = "account_id"
    }

    init(_ draft: QuickEntryPresetDraft) {
        name = draft.name
        type = draft.type.rawValue
        category = draft.category.name
        amount = draft.amount?.amount
        note = draft.note
        isShared = draft.isShared ? 1 : 0
        accountID = draft.accountID?.rawValue
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(type, forKey: .type)
        try container.encode(category, forKey: .category)
        if let amount {
            try container.encode(amount, forKey: .amount)
        } else {
            try container.encodeNil(forKey: .amount)
        }
        try container.encode(note, forKey: .note)
        try container.encode(isShared, forKey: .isShared)
        if let accountID {
            try container.encode(accountID, forKey: .accountID)
        } else {
            try container.encodeNil(forKey: .accountID)
        }
    }
}

private struct ReorderBody: Encodable {
    let ids: [String]
}
