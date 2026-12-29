// ApprovalFastPathClient

import Foundation
import UIKit
import DSHKit

/// 禁止 3xx 重定向（防止 `x-dsh-pocket-device` 随跨源跳转泄漏）。
final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirectSessionDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// 脱离重型 `ConnectionModel.connect()` 的无状态审批快路径客户端。
final class ApprovalFastPathClient: @unchecked Sendable {
    static let shared = ApprovalFastPathClient()

    struct BatchResult: Sendable {
        let settled: Int
        let failed: Int
        let settledIds: [String]
        let failedIds: [String]
    }

    enum QuickReplyResult: Sendable {
        case sent
        case unsupported
        case failed
    }

    private let lock = NSLock()
    private var legacyFallbackUntil: [String: Date] = [:]
    private var activeBackgroundRelayRequests: [String: Int] = [:]
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config, delegate: NoRedirectSessionDelegate.shared, delegateQueue: nil)
    }

    private struct ActiveEndpoint {
        let address: String
        let baseURL: URL
        let deviceToken: String?
        let isRelay: Bool
    }

    private func resolveActiveEndpoint() -> ActiveEndpoint? {
        let raw = DSHURL.normalizedStoredAddress(UserDefaults.standard.string(forKey: HostConnectionStore.savedServerAddressKey))
            ?? DSHURL.normalizedStoredAddress(ConnectionVault.loadAddress())
        guard let address = raw, let url = URL(string: address) else { return nil }
        let token = ConnectionVault.loadDeviceToken(for: address)
        return ActiveEndpoint(
            address: address,
            baseURL: url,
            deviceToken: token,
            isRelay: DSHRelayURL.isRelayAddress(address)
        )
    }

    private func isLegacyCached(for address: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = legacyFallbackUntil[address] else { return false }
        if Date() < until { return true }
        legacyFallbackUntil.removeValue(forKey: address)
        return false
    }

    private func markLegacy(for address: String) {
        lock.lock()
        legacyFallbackUntil[address] = Date().addingTimeInterval(600)
        lock.unlock()
    }

    private func retainRelay(address: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let count = activeBackgroundRelayRequests[address, default: 0]
        activeBackgroundRelayRequests[address] = count + 1
        return count == 0
    }

    private func releaseRelay(address: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let next = max(0, activeBackgroundRelayRequests[address, default: 0] - 1)
        if next == 0 {
            activeBackgroundRelayRequests.removeValue(forKey: address)
            return true
        }
        activeBackgroundRelayRequests[address] = next
        return false
    }

    private final class TaskTokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var id: UIBackgroundTaskIdentifier = .invalid
        private var ended = false

        func set(_ newID: UIBackgroundTaskIdentifier) {
            lock.lock()
            id = newID
            lock.unlock()
        }

        func endIfNeeded() {
            lock.lock()
            guard !ended, id != .invalid else {
                lock.unlock()
                return
            }
            ended = true
            let current = id
            id = .invalid
            lock.unlock()
            DispatchQueue.main.async {
                UIApplication.shared.endBackgroundTask(current)
            }
        }
    }

    /// 申请后台执行窗口，带一次性锁保护的 `expirationHandler` 防双重 endBackgroundTask。
    private func withBackgroundTask<T>(_ name: String, operation: () async -> T) async -> T {
        let box = TaskTokenBox()
        let taskID = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: name) {
                box.endIfNeeded()
            }
        }
        box.set(taskID)
        defer { box.endIfNeeded() }
        return await operation()
    }

    private func send(request: URLRequest, via endpoint: ActiveEndpoint) async throws -> (Data, HTTPURLResponse) {
        if endpoint.isRelay {
            guard let relay = RelayConnectionManager.shared.session(for: endpoint.address) else {
                throw DSHError.invalidAddress
            }
            let wasInactive = await MainActor.run { UIApplication.shared.applicationState != .active }
            var acquired = false
            if wasInactive {
                acquired = true
                if retainRelay(address: endpoint.address) {
                    await relay.resume()
                }
            }
            defer {
                if acquired, releaseRelay(address: endpoint.address) {
                    Task { await relay.pause() }
                }
            }
            try await relay.waitUntilConnected(timeout: .seconds(6))
            return try await DSHRelayHTTPTransport(session: relay).data(for: request)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DSHError.invalidPayload }
        return (data, http)
    }

    private func makeRequest(path: String, method: String, body: [String: Any]?, endpoint: ActiveEndpoint) -> URLRequest? {
        let base = endpoint.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8
        if let token = endpoint.deviceToken, !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "x-dsh-pocket-device")
        }
        if let body, let data = try? JSONSerialization.data(withJSONObject: body) {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
        }
        return req
    }

    func fetchPending() async -> WatchApprovalSnapshot? {
        guard let endpoint = resolveActiveEndpoint(), !isLegacyCached(for: endpoint.address) else { return nil }
        return await withBackgroundTask("dsh.approval.pending") {
            guard let req = makeRequest(path: "/dsh-pocket-ios/approvals/pending", method: "GET", body: nil, endpoint: endpoint) else {
                return nil
            }
            do {
                let (data, http) = try await send(request: req, via: endpoint)
                if http.statusCode == 404 {
                    markLegacy(for: endpoint.address)
                    return nil
                }
                guard (200..<300).contains(http.statusCode),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return nil
                }
                let rev = (obj["revision"] as? NSNumber)?.intValue ?? 0
                let rawItems = (obj["items"] as? [[String: Any]]) ?? []
                let items = rawItems.compactMap { entry -> WatchApprovalItem? in
                    guard let id = entry["eventId"] as? String, !id.isEmpty else { return nil }
                    let tool = (entry["toolName"] as? String) ?? ""
                    let reason = (entry["reason"] as? String) ?? ""
                    let title = (entry["sessionTitle"] as? String) ?? ""
                    // 永远做本地高危 OR，防止旧插件降级或漏判。
                    let risk = ((entry["highRisk"] as? Bool) ?? false) || ApprovalRiskClassifier.isHighRisk(toolName: tool, reason: reason)
                    let at = (entry["createdAtMs"] as? NSNumber)?.int64Value ?? 0
                    return WatchApprovalItem(id: id, tool: tool, reason: reason, title: title, risk: risk, at: at)
                }
                let rawCompleted = (obj["completed"] as? [[String: Any]]) ?? []
                let completed = rawCompleted.compactMap { entry -> WatchCompletedItem? in
                    guard let sid = entry["sessionId"] as? String, !sid.isEmpty else { return nil }
                    let ev = (entry["eventId"] as? String) ?? ""
                    let title = (entry["sessionTitle"] as? String) ?? ""
                    let summary = (entry["summary"] as? String) ?? ""
                    let at = (entry["completedAtMs"] as? NSNumber)?.int64Value ?? 0
                    return WatchCompletedItem(sessionId: sid, eventId: ev, title: title, summary: summary, at: at)
                }
                return WatchApprovalSnapshot(
                    rev: rev,
                    ts: Int64(Date().timeIntervalSince1970 * 1000),
                    host: endpoint.baseURL.host ?? "DSH",
                    items: items,
                    completed: completed
                )
            } catch {
                return nil
            }
        }
    }

    func decide(eventId: String, decision: ApprovalDecision, fallbackClientId: String? = nil) async -> Bool {
        guard !eventId.isEmpty, let endpoint = resolveActiveEndpoint() else { return false }
        return await withBackgroundTask("dsh.approval.decide") {
            if !isLegacyCached(for: endpoint.address),
               let req = makeRequest(
                   path: "/dsh-pocket-ios/approvals/decide",
                   method: "POST",
                   body: ["eventId": eventId, "decision": decision.rawValue],
                   endpoint: endpoint
               ) {
                if let (_, http) = try? await send(request: req, via: endpoint) {
                    if http.statusCode == 404 {
                        markLegacy(for: endpoint.address)
                    } else {
                        return (200..<300).contains(http.statusCode)
                    }
                }
            }
            guard let clientId = fallbackClientId, !clientId.isEmpty else { return false }
            return await legacySettle(clientId: clientId, eventId: eventId, decision: decision, endpoint: endpoint)
        }
    }

    func decideBatch(
        eventIds: [String],
        decision: ApprovalDecision,
        fallbackPairs: [(eventId: String, clientId: String)] = []
    ) async -> BatchResult {
        guard !eventIds.isEmpty, let endpoint = resolveActiveEndpoint() else {
            return BatchResult(settled: 0, failed: eventIds.count, settledIds: [], failedIds: eventIds)
        }
        return await withBackgroundTask("dsh.approval.decideBatch") {
            if !isLegacyCached(for: endpoint.address),
               let req = makeRequest(
                   path: "/dsh-pocket-ios/approvals/decide-batch",
                   method: "POST",
                   body: ["eventIds": Array(eventIds.prefix(50)), "decision": decision.rawValue],
                   endpoint: endpoint
               ) {
                if let (data, http) = try? await send(request: req, via: endpoint) {
                    if http.statusCode == 404 {
                        markLegacy(for: endpoint.address)
                    } else if (200..<300).contains(http.statusCode),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let settled = (obj["settled"] as? NSNumber)?.intValue ?? 0
                        let already = (obj["alreadySettled"] as? NSNumber)?.intValue ?? 0
                        let failed = (obj["failed"] as? NSNumber)?.intValue ?? 0
                        let settledIds = (obj["settledIds"] as? [String]) ?? (failed == 0 ? eventIds : [])
                        let failedIds = (obj["failedIds"] as? [String]) ?? []
                        return BatchResult(settled: settled + already, failed: failed, settledIds: settledIds, failedIds: failedIds)
                    } else {
                        return BatchResult(settled: 0, failed: eventIds.count, settledIds: [], failedIds: eventIds)
                    }
                }
            }
            guard !fallbackPairs.isEmpty else {
                return BatchResult(settled: 0, failed: eventIds.count, settledIds: [], failedIds: eventIds)
            }
            return await withTaskGroup(of: (String, Bool).self) { group in
                for pair in fallbackPairs {
                    group.addTask {
                        let ok = await self.legacySettle(clientId: pair.clientId, eventId: pair.eventId, decision: decision, endpoint: endpoint)
                        return (pair.eventId, ok)
                    }
                }
                var settledIds: [String] = []
                var failedIds: [String] = []
                for await (id, ok) in group {
                    if ok { settledIds.append(id) } else { failedIds.append(id) }
                }
                return BatchResult(settled: settledIds.count, failed: failedIds.count, settledIds: settledIds, failedIds: failedIds)
            }
        }
    }

    func quickReply(sessionId: String, text: String, requestId: String) async -> QuickReplyResult {
        guard !sessionId.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let endpoint = resolveActiveEndpoint() else {
            return .failed
        }
        return await withBackgroundTask("dsh.session.quickReply") {
            guard let req = makeRequest(
                path: "/dsh-pocket-ios/sessions/quick-reply",
                method: "POST",
                body: [
                    "sessionId": sessionId,
                    "text": text,
                    "requestId": requestId,
                    "timeZone": TimeZone.current.identifier,
                ],
                endpoint: endpoint
            ) else {
                return .failed
            }
            do {
                let (_, http) = try await send(request: req, via: endpoint)
                if http.statusCode == 404 {
                    return .unsupported
                }
                return (200..<300).contains(http.statusCode) ? .sent : .failed
            } catch {
                return .failed
            }
        }
    }

    struct QuickReplyBatchResult: Sendable {
        let succeededIds: [String]
        let failedIds: [String]
    }

    func quickReplyBatch(items: [(sessionId: String, requestId: String)], text: String) async -> QuickReplyBatchResult {
        let clean = Array(items.prefix(20))
        guard !clean.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let endpoint = resolveActiveEndpoint() else {
            return QuickReplyBatchResult(succeededIds: [], failedIds: items.map(\.sessionId))
        }
        return await withBackgroundTask("dsh.session.quickReplyBatch") {
            let payloadItems = clean.map { ["sessionId": $0.sessionId, "requestId": $0.requestId] }
            if let req = makeRequest(
                path: "/dsh-pocket-ios/sessions/quick-reply-batch",
                method: "POST",
                body: [
                    "items": payloadItems,
                    "text": text,
                    "timeZone": TimeZone.current.identifier,
                ],
                endpoint: endpoint
            ) {
                if let (data, http) = try? await send(request: req, via: endpoint) {
                    if http.statusCode == 404 {
                        // 老插件平滑降级：并发 TaskGroup 逐条 quickReply
                        return await withTaskGroup(of: (String, Bool).self) { group in
                            for item in clean {
                                group.addTask {
                                    let res = await self.quickReply(sessionId: item.sessionId, text: text, requestId: item.requestId)
                                    return (item.sessionId, res == .sent)
                                }
                            }
                            var ok: [String] = []
                            var bad: [String] = []
                            for await (sid, success) in group {
                                if success { ok.append(sid) } else { bad.append(sid) }
                            }
                            return QuickReplyBatchResult(succeededIds: ok, failedIds: bad)
                        }
                    }
                    if (200..<300).contains(http.statusCode),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let sent = (obj["sent"] as? [String]) ?? []
                        let already = (obj["alreadySent"] as? [String]) ?? []
                        let failed = (obj["failed"] as? [String]) ?? []
                        return QuickReplyBatchResult(succeededIds: sent + already, failedIds: failed)
                    }
                }
            }
            return QuickReplyBatchResult(succeededIds: [], failedIds: clean.map(\.sessionId))
        }
    }

    func dismissCompleted(sessionIds: [String]) async -> Bool {
        let clean = Array(sessionIds.prefix(50))
        guard !clean.isEmpty, let endpoint = resolveActiveEndpoint() else { return false }
        return await withBackgroundTask("dsh.session.dismissCompleted") {
            guard let req = makeRequest(
                path: "/dsh-pocket-ios/sessions/dismiss-completed",
                method: "POST",
                body: ["sessionIds": clean],
                endpoint: endpoint
            ) else {
                return false
            }
            guard let (_, http) = try? await send(request: req, via: endpoint) else { return false }
            return (200..<300).contains(http.statusCode)
        }
    }

    private func legacySettle(clientId: String, eventId: String, decision: ApprovalDecision, endpoint: ActiveEndpoint) async -> Bool {
        let body = RemoteEventProtocol.resultBody(clientId: clientId, eventId: eventId, value: decision.rawValue)
        guard let encoded = try? RPCRequest(method: RemoteEventProtocol.resultEndpoint, args: body).encoded(),
              var req = makeRequest(path: "/api/\(RemoteEventProtocol.resultEndpoint)", method: "POST", body: nil, endpoint: endpoint) else {
            return false
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = encoded
        guard let (data, http) = try? await send(request: req, via: endpoint),
              (200..<300).contains(http.statusCode) else { return false }
        return (try? RPCRequest.ok(from: data)) != nil
    }
}
