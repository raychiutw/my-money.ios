import Foundation
import MyMoneyAPI
import Synchronization
import Testing

/// 讀取回應的 `Server-Timing`(#423):只記路徑與耗時,沒有標頭照常運作。
@Suite("Server-Timing 記錄")
struct ServerTimingTests {
    private let stub = HTTPStub()

    private func client(_ sink: ServerTimingSink?) -> APIClient {
        APIClient(baseURL: stub.baseURL, urlSession: stub.urlSession, session: FakeSessionProvider(token: "secret-access-token"), serverTimingSink: sink)
    }

    private final class Recorder: Sendable {
        let records = Mutex<[ServerTimingRecord]>([])
        var sink: ServerTimingSink { { record in self.records.withLock { $0.append(record) } } }
    }

    @Test("有 Server-Timing:記下路徑(不含 query)與各項耗時")
    func recordsPathWithoutQueryAndDurations() async throws {
        try stub.reply(status: 200, fixture: "bot-bindings-delete.json", headers: ["Server-Timing": "app;dur=12.5, db;dur=3, cache;desc=\"hit\""])
        let recorder = Recorder()

        try await client(recorder.sink).send("DELETE", "/bot/bindings/abc")
        let _: [String: String]? = try? await client(recorder.sink).get("/bot/bindings/abc", query: [URLQueryItem(name: "email", value: "a@b.c")])

        let records = recorder.records.withLock { $0 }
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.path == "/bot/bindings/abc" })
        #expect(records[0].metrics == [
            .init(name: "app", durationMs: 12.5), .init(name: "db", durationMs: 3), .init(name: "cache", durationMs: nil),
        ])
    }

    @Test("沒有 Server-Timing:不記錄、請求照常成功")
    func noHeaderDoesNothing() async throws {
        try stub.reply(status: 200, fixture: "bot-bindings-delete.json")
        let recorder = Recorder()

        try await client(recorder.sink).send("DELETE", "/bot/bindings/abc")

        #expect(recorder.records.withLock { $0 }.isEmpty)
    }

    @Test("沒有 sink:有標頭也照常運作")
    func noSinkStillWorks() async throws {
        try stub.reply(status: 200, fixture: "bot-bindings-delete.json", headers: ["Server-Timing": "app;dur=1"])

        try await client(nil).send("DELETE", "/bot/bindings/abc")
    }

    @Test("格式錯誤的標頭:不記錄、不影響請求")
    func malformedHeaderIsIgnored() async throws {
        try stub.reply(status: 200, fixture: "bot-bindings-delete.json", headers: ["Server-Timing": ";;, ,dur=x"])
        let recorder = Recorder()

        try await client(recorder.sink).send("DELETE", "/bot/bindings/abc")

        #expect(recorder.records.withLock { $0 }.isEmpty)
    }

    @Test("/oauth/token 的回應也記錄,且記錄不含權杖或請求內容")
    func oauthTokenIsRecordedWithoutSecrets() async throws {
        try stub.route("/oauth/token", [(200, "oauth-token-refresh.json")])
        stub.setHeaders(["Server-Timing": "app;dur=7"], forFirstReplyOf: "/oauth/token")
        let recorder = Recorder()

        _ = try await client(recorder.sink).postForm("/oauth/token", ["grant_type": "refresh_token", "refresh_token": "secret-refresh"])

        let records = recorder.records.withLock { $0 }
        #expect(records == [.init(path: "/oauth/token", metrics: [.init(name: "app", durationMs: 7)])])
        #expect(!"\(records)".contains("secret"))
    }
}
