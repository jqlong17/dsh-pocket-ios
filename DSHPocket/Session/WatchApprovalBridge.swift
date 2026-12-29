// WatchApprovalBridge

import Foundation
import WatchConnectivity
import DSHKit

/// iPhone ↔ Apple Watch 极速审批同步桥（未配对 Watch 时零开销短路）。
final class WatchApprovalBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchApprovalBridge()

    private let lock = NSLock()
    private var revision = 0
    private var lastSignature = ""
    private var latestSnapshot = WatchApprovalSnapshot(rev: 0, ts: 0, host: "", items: [])
    private var fallbackClients: [String: String] = [:] // eventId -> clientId

    /// 由 `ConnectionModel` 注入：Watch 决议成功后同步移除内存队列条目。
    var onSettledEventIds: (([String]) -> Void)?

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        }
    }

    /// 推送最新审批队列快照到 Apple Watch（未配对时直接短路，相同内容去重）。
    func sync(queue: PendingApprovalQueue, host: String, titleProvider: (String) -> String?) {
        let preferEnglish = LanguageStore.shared.isEnglish
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let items = queue.items.prefix(WatchApprovalSnapshot.maxItems).map { req in
            let sid = req.sessionId ?? ""
            let title = sid.isEmpty ? nil : titleProvider(sid)
            return WatchApprovalItem(from: req, sessionTitle: title, preferEnglish: preferEnglish, at: nowMs)
        }
        let clientMap = Dictionary(queue.items.map { ($0.eventId, $0.clientId) }, uniquingKeysWith: { _, latest in latest })
        let signature = "\(host)|" + items.map { "\($0.id):\($0.risk ? 1 : 0):\($0.tool)" }.joined(separator: ",")

        lock.lock()
        fallbackClients = clientMap
        guard signature != lastSignature else {
            lock.unlock()
            return
        }
        lastSignature = signature
        revision += 1
        let snapshot = WatchApprovalSnapshot(
            rev: revision,
            ts: nowMs,
            host: host,
            items: items,
            completed: latestSnapshot.completed
        )
        latestSnapshot = snapshot
        lock.unlock()

        push(snapshot)
    }

    private func push(_ snapshot: WatchApprovalSnapshot) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired else { return }
        guard let payload = snapshot.encodedDictionary() else { return }
        try? session.updateApplicationContext(payload)
        if session.isReachable {
            session.sendMessage(["type": "snapshot", "snapshot": payload], replyHandler: nil, errorHandler: nil)
        }
    }

    private func currentSnapshotDictionary() -> [String: Any] {
        lock.lock()
        let snap = latestSnapshot
        lock.unlock()
        return snap.encodedDictionary() ?? ["v": 1, "rev": 0, "ts": 0, "host": "", "items": []]
    }

    private func clientId(for eventId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return fallbackClients[eventId]
    }

    private func removeLocally(eventIds: [String]) -> [String: Any] {
        let removed = Set(eventIds)
        lock.lock()
        let remaining = latestSnapshot.items.filter { !removed.contains($0.id) }
        revision += 1
        let next = WatchApprovalSnapshot(
            rev: revision,
            ts: Int64(Date().timeIntervalSince1970 * 1000),
            host: latestSnapshot.host,
            items: remaining,
            completed: latestSnapshot.completed
        )
        latestSnapshot = next
        lastSignature = ""
        for id in removed { fallbackClients.removeValue(forKey: id) }
        lock.unlock()

        for id in removed {
            CompletionNotifier.shared.removeApprovalNotification(eventId: id)
        }
        DispatchQueue.main.async {
            self.onSettledEventIds?(eventIds)
        }
        push(next)
        return next.encodedDictionary() ?? [:]
    }

    private func removeCompletedLocally(sessionIds: [String]) -> [String: Any] {
        let removed = Set(sessionIds)
        lock.lock()
        let remaining = latestSnapshot.completed.filter { !removed.contains($0.sessionId) }
        revision += 1
        let next = WatchApprovalSnapshot(
            rev: revision,
            ts: Int64(Date().timeIntervalSince1970 * 1000),
            host: latestSnapshot.host,
            items: latestSnapshot.items,
            completed: remaining
        )
        latestSnapshot = next
        lock.unlock()

        for sid in removed {
            CompletionNotifier.shared.removeSessionNotification(sessionId: sid)
        }
        push(next)
        return next.encodedDictionary() ?? [:]
    }

    private static func makeContinueRequestId(eventId: String, sessionId: String) -> String {
        let base = eventId.isEmpty ? "\(sessionId)-\(Int64(Date().timeIntervalSince1970))" : eventId
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._:-"))
        let cleaned = String(base.unicodeScalars.filter { allowed.contains($0) }).prefix(58)
        return cleaned.isEmpty ? "wc-\(Int64(Date().timeIntervalSince1970))" : "wc-\(cleaned)"
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated, session.isPaired else { return }
        lock.lock()
        let snap = latestSnapshot
        lock.unlock()
        if let payload = snap.encodedDictionary() {
            try? session.updateApplicationContext(payload)
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let action = (message["action"] as? String) ?? ""
        switch action {
        case "sync":
            Task {
                if let fetched = await ApprovalFastPathClient.shared.fetchPending() {
                    self.lock.lock()
                    self.revision = max(self.revision, fetched.rev)
                    let merged = WatchApprovalSnapshot(
                        rev: self.revision,
                        ts: fetched.ts,
                        host: fetched.host,
                        items: fetched.items,
                        completed: fetched.completed
                    )
                    self.latestSnapshot = merged
                    self.lastSignature = ""
                    self.lock.unlock()
                    replyHandler(["ok": true, "snapshot": merged.encodedDictionary() ?? [:]])
                } else {
                    replyHandler(["ok": true, "snapshot": self.currentSnapshotDictionary()])
                }
            }
        case "decide":
            guard let eventId = message["eventId"] as? String,
                  let rawDecision = message["decision"] as? String,
                  let decision = ApprovalDecision(rawValue: rawDecision) else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            let cid = clientId(for: eventId)
            Task {
                let ok = await ApprovalFastPathClient.shared.decide(eventId: eventId, decision: decision, fallbackClientId: cid)
                let snap = ok ? self.removeLocally(eventIds: [eventId]) : self.currentSnapshotDictionary()
                replyHandler(["ok": ok, "snapshot": snap])
            }
        case "decideBatch":
            guard let eventIds = message["eventIds"] as? [String],
                  !eventIds.isEmpty,
                  let rawDecision = message["decision"] as? String,
                  let decision = ApprovalDecision(rawValue: rawDecision) else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            let pairs = eventIds.compactMap { id -> (String, String)? in
                guard let cid = self.clientId(for: id) else { return nil }
                return (id, cid)
            }
            Task {
                let res = await ApprovalFastPathClient.shared.decideBatch(eventIds: eventIds, decision: decision, fallbackPairs: pairs)
                let ok = res.failed == 0
                let confirmed = res.settledIds
                var snap = confirmed.isEmpty ? self.currentSnapshotDictionary() : self.removeLocally(eventIds: confirmed)
                if res.failed > 0, let refreshed = await ApprovalFastPathClient.shared.fetchPending() {
                    self.lock.lock()
                    self.revision = max(self.revision, refreshed.rev)
                    let merged = WatchApprovalSnapshot(
                        rev: self.revision,
                        ts: refreshed.ts,
                        host: refreshed.host,
                        items: refreshed.items,
                        completed: refreshed.completed
                    )
                    self.latestSnapshot = merged
                    self.lastSignature = ""
                    self.lock.unlock()
                    snap = merged.encodedDictionary() ?? snap
                    self.push(merged)
                }
                replyHandler(["ok": ok, "settled": res.settled, "failed": res.failed, "snapshot": snap])
            }
        case "continueSession":
            guard let sessionId = message["sessionId"] as? String, !sessionId.isEmpty else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            let eventId = (message["eventId"] as? String) ?? ""
            let reqId = Self.makeContinueRequestId(eventId: eventId, sessionId: sessionId)
            let text = LanguageStore.shared.isEnglish ? "Continue" : "继续"
            Task {
                let res = await ApprovalFastPathClient.shared.quickReply(sessionId: sessionId, text: text, requestId: reqId)
                let ok = (res == .sent)
                let snap = ok ? self.removeCompletedLocally(sessionIds: [sessionId]) : self.currentSnapshotDictionary()
                replyHandler(["ok": ok, "snapshot": snap])
            }
        case "continueAll":
            guard let rawItems = message["items"] as? [[String: Any]], !rawItems.isEmpty else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            let pairs = rawItems.compactMap { entry -> (sessionId: String, requestId: String)? in
                guard let sid = entry["sessionId"] as? String, !sid.isEmpty else { return nil }
                let ev = (entry["eventId"] as? String) ?? ""
                return (sid, Self.makeContinueRequestId(eventId: ev, sessionId: sid))
            }
            guard !pairs.isEmpty else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            let text = LanguageStore.shared.isEnglish ? "Continue" : "继续"
            Task {
                let res = await ApprovalFastPathClient.shared.quickReplyBatch(items: pairs, text: text)
                let ok = res.failedIds.isEmpty
                var snap = res.succeededIds.isEmpty ? self.currentSnapshotDictionary() : self.removeCompletedLocally(sessionIds: res.succeededIds)
                if !ok, let refreshed = await ApprovalFastPathClient.shared.fetchPending() {
                    self.lock.lock()
                    self.revision = max(self.revision, refreshed.rev)
                    let merged = WatchApprovalSnapshot(
                        rev: self.revision,
                        ts: refreshed.ts,
                        host: refreshed.host,
                        items: refreshed.items,
                        completed: refreshed.completed
                    )
                    self.latestSnapshot = merged
                    self.lock.unlock()
                    snap = merged.encodedDictionary() ?? snap
                    self.push(merged)
                }
                replyHandler(["ok": ok, "snapshot": snap])
            }
        case "dismissSession":
            guard let sessionId = message["sessionId"] as? String, !sessionId.isEmpty else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            Task {
                let ok = await ApprovalFastPathClient.shared.dismissCompleted(sessionIds: [sessionId])
                let snap = ok ? self.removeCompletedLocally(sessionIds: [sessionId]) : self.currentSnapshotDictionary()
                replyHandler(["ok": ok, "snapshot": snap])
            }
        case "dismissAll":
            guard let sessionIds = message["sessionIds"] as? [String], !sessionIds.isEmpty else {
                replyHandler(["ok": false, "error": "INVALID_PARAMS"])
                return
            }
            Task {
                let ok = await ApprovalFastPathClient.shared.dismissCompleted(sessionIds: sessionIds)
                let snap = ok ? self.removeCompletedLocally(sessionIds: sessionIds) : self.currentSnapshotDictionary()
                replyHandler(["ok": ok, "snapshot": snap])
            }
        default:
            replyHandler(["ok": false, "error": "UNKNOWN_ACTION"])
        }
    }
}
