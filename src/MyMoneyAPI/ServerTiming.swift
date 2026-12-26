import Foundation
import os

/// 一次回應的 `Server-Timing` 標頭(W3C Server Timing):只含路徑(不含 query)與各項後端耗時,
/// 不含金額、個資、權杖。給 #427 量測後端耗時用。
public struct ServerTimingRecord: Sendable, Equatable {
    public struct Metric: Sendable, Equatable {
        public let name: String
        /// `dur` 的毫秒數;標頭沒給 `dur` 時是 `nil`。
        public let durationMs: Double?

        public init(name: String, durationMs: Double?) {
            self.name = name
            self.durationMs = durationMs
        }
    }

    public let path: String
    public let metrics: [Metric]

    public init(path: String, metrics: [Metric]) {
        self.path = path
        self.metrics = metrics
    }
}

/// 收到 `Server-Timing` 時呼叫的記錄 sink。
public typealias ServerTimingSink = @Sendable (ServerTimingRecord) -> Void

extension APIClient {
    /// 預設 sink:DEBUG 組態才有(寫進 os `Logger`,subsystem `MyMoney`、category `ServerTiming`),release 是 `nil`、完全不輸出。
    /// 讀取:`log stream --predicate 'subsystem == "MyMoney" AND category == "ServerTiming"'`,或在 Xcode console 看。
    public static var defaultServerTimingSink: ServerTimingSink? {
        #if DEBUG
        let logger = Logger(subsystem: "MyMoney", category: "ServerTiming")
        return { record in
            logger.debug("\(record.path, privacy: .public) \(record.summary, privacy: .public)")
        }
        #else
        nil
        #endif
    }

    /// 讀回應的 `Server-Timing` 交給 sink;沒有標頭、沒有 sink 或解析不出項目時什麼都不做。
    func noteServerTiming(_ response: URLResponse, path: String) {
        guard
            let serverTimingSink,
            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Server-Timing")
        else { return }
        let metrics = ServerTimingRecord.parse(header)
        guard !metrics.isEmpty else { return }
        serverTimingSink(ServerTimingRecord(path: path, metrics: metrics))
    }
}

extension ServerTimingRecord {
    /// 例如 `app=12.5ms db=3.0ms cache`。
    var summary: String {
        metrics.map { metric in
            metric.durationMs.map { "\(metric.name)=\($0)ms" } ?? metric.name
        }.joined(separator: " ")
    }

    /// 解析 `name;dur=12.5;desc="x", name2;dur=3`:名稱不合法(空、含空白或 `=`)的項目略過,`dur` 解析不出數字時當作沒有。
    static func parse(_ header: String) -> [Metric] {
        header.split(separator: ",").compactMap { member in
            let parts = member.split(separator: ";", omittingEmptySubsequences: false)
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(where: { $0 == "=" || $0 == "\"" || $0.isWhitespace }) else { return nil }
            let duration = parts.dropFirst().lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("dur=") }
                .flatMap { Double($0.dropFirst(4)) }
            return Metric(name: name, durationMs: duration)
        }
    }
}
