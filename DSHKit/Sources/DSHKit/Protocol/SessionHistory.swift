import Foundation

public extension DSHClient {
    /// 取整段会话的可读消息。
    ///
    /// 为什么要翻页：服务端的 `session/page` 一次只给一个 turn window（实测只回 2 轮），
    /// 单次 `maxMessages: 2000` 也拿不到全部历史。这里按 `beforeSeq` 向前翻，
    /// 直到某一页没有新消息（或序号不再前进）。
    func allMessages(sessionId: String, pageSize: Int = 200, maxPages: Int = 200) async throws -> [DSHMessage] {
        var all: [DSHMessage] = []
        var seen = Set<String>()
        var before: Int?
        for _ in 0..<maxPages {
            let page = try await page(sessionId: sessionId, maxMessages: pageSize, beforeSeq: before)
            let messages = page.records.compactMap { record -> DSHMessage? in
                if case .message(let message) = record { return message }
                return nil
            }
            let key: (DSHMessage) -> String = { $0.id.isEmpty ? "seq:\($0.sequence)" : $0.id }
            let fresh = messages.filter { !seen.contains(key($0)) }
            guard !fresh.isEmpty else { break }
            for message in fresh { seen.insert(key(message)) }
            // 页是从新到旧取的，插到前面才能保持时间顺序。
            all.insert(contentsOf: fresh, at: 0)
            guard let first = Self.minSequence(page.records) else { break }
            if let before, first >= before { break }
            before = first
        }
        return all
    }

    private static func minSequence(_ records: [DSHRecord]) -> Int? {
        records.compactMap { record in
            switch record {
            case .message(let message): return message.sequence
            case .step(let step): return step.sequence
            case .title(let seq, _): return seq
            case .unknown: return nil
            }
        }.min()
    }
}
