import Foundation
import Observation
import WatchConnectivity
import WatchKit
import DSHKit

/// Apple Watch 原生通知卡片流状态仓：管理待审批卡片与已完成会话卡片。
@Observable
final class WatchApprovalStore: NSObject, WCSessionDelegate, @unchecked Sendable {
    var deck = WatchApprovalDeck()
    var isSyncing = false
    var isDemoMode = false
    var statusMessage: String?

    private var realDeckBackup: WatchApprovalDeck?

    static var isEnglish: Bool {
        let lang = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return !lang.hasPrefix("zh")
    }

    static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if let snap = WatchApprovalSnapshot.decode(from: session.receivedApplicationContext) {
            deck.reconcile(with: snap, force: true)
        }
        session.activate()
    }

    // MARK: - 审批动作

    func approve(_ item: WatchApprovalItem) {
        decideSingle(item, decision: .allowOnce)
    }

    func reject(_ item: WatchApprovalItem) {
        decideSingle(item, decision: .reject)
    }

    func approveAll() {
        let ids = deck.items.map(\.id)
        guard !ids.isEmpty else { return }
        decideBatch(ids: ids, decision: .allowOnce)
    }

    func rejectAll() {
        let ids = deck.items.map(\.id)
        guard !ids.isEmpty else { return }
        decideBatch(ids: ids, decision: .reject)
    }

    func allContainHighRisk() -> Bool {
        deck.containsHighRisk(ids: deck.items.map(\.id))
    }

    // MARK: - 已完成会话动作

    func continueSession(_ item: WatchCompletedItem) {
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticContinue(sessionId: item.sessionId)
        WKInterfaceDevice.current().play(.success)
        guard !isDemoMode else { return }
        sendSimpleMessage(
            ["action": "continueSession", "sessionId": item.sessionId, "eventId": item.eventId],
            rollback: rollback,
            failureText: Self.t("发送失败，已恢复", "Failed — restored")
        )
    }

    func continueAll() {
        let targets = deck.completed
        guard !targets.isEmpty else { return }
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticContinueAll(sessionIds: targets.map(\.sessionId))
        WKInterfaceDevice.current().play(.success)
        guard !isDemoMode else { return }
        let itemsPayload = targets.map { ["sessionId": $0.sessionId, "eventId": $0.eventId] }
        sendSimpleMessage(
            ["action": "continueAll", "items": itemsPayload],
            rollback: rollback,
            failureText: Self.t("部分发送失败，已同步", "Some failed — synced")
        )
    }

    func dismissSession(_ item: WatchCompletedItem) {
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticDismiss(sessionId: item.sessionId)
        WKInterfaceDevice.current().play(.click)
        guard !isDemoMode else { return }
        sendSimpleMessage(
            ["action": "dismissSession", "sessionId": item.sessionId],
            rollback: rollback,
            failureText: Self.t("操作失败，已恢复", "Failed — restored")
        )
    }

    func dismissAll() {
        let ids = deck.completed.map(\.sessionId)
        guard !ids.isEmpty else { return }
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticDismissAll(sessionIds: ids)
        WKInterfaceDevice.current().play(.directionDown)
        guard !isDemoMode else { return }
        sendSimpleMessage(
            ["action": "dismissAll", "sessionIds": ids],
            rollback: rollback,
            failureText: Self.t("操作失败，已恢复", "Failed — restored")
        )
    }

    // MARK: - 同步与演示模式

    func refresh() {
        if isDemoMode {
            deck = Self.makeDemoDeck()
            statusMessage = nil
            WKInterfaceDevice.current().play(.click)
            return
        }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        guard WCSession.default.isReachable else {
            if let snap = WatchApprovalSnapshot.decode(from: WCSession.default.receivedApplicationContext) {
                deck.reconcile(with: snap, force: true)
            }
            return
        }
        isSyncing = true
        statusMessage = nil
        WCSession.default.sendMessage(["action": "sync"]) { [weak self] reply in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSyncing = false
                if let raw = reply["snapshot"] as? [String: Any],
                   let snap = WatchApprovalSnapshot.decode(from: raw) {
                    self.deck.reconcile(with: snap, force: true)
                }
            }
        } errorHandler: { [weak self] _ in
            DispatchQueue.main.async {
                self?.isSyncing = false
                self?.statusMessage = Self.t("暂无法连接 iPhone", "Keep iPhone nearby")
            }
        }
    }

    func toggleDemoMode() {
        if isDemoMode {
            isDemoMode = false
            deck = realDeckBackup ?? WatchApprovalDeck()
            realDeckBackup = nil
            statusMessage = nil
            WKInterfaceDevice.current().play(.click)
            refresh()
        } else {
            realDeckBackup = deck
            isDemoMode = true
            deck = Self.makeDemoDeck()
            statusMessage = nil
            WKInterfaceDevice.current().play(.click)
        }
    }

    // MARK: - 内部乐观结算 + 回滚

    private func sendSimpleMessage(_ payload: [String: Any], rollback: WatchApprovalDeck, failureText: String) {
        WCSession.default.sendMessage(payload) { [weak self] reply in
            DispatchQueue.main.async {
                guard let self else { return }
                let ok = (reply["ok"] as? Bool) ?? false
                if let raw = reply["snapshot"] as? [String: Any],
                   let snap = WatchApprovalSnapshot.decode(from: raw) {
                    if !ok {
                        self.deck.reconcile(with: snap, force: true)
                        WKInterfaceDevice.current().play(.failure)
                        self.statusMessage = failureText
                    } else {
                        self.deck.reconcile(with: snap)
                    }
                } else if !ok {
                    self.deck = rollback
                    WKInterfaceDevice.current().play(.failure)
                    self.statusMessage = failureText
                }
            }
        } errorHandler: { [weak self] _ in
            DispatchQueue.main.async {
                self?.deck = rollback
                WKInterfaceDevice.current().play(.failure)
                self?.statusMessage = Self.t("连接断开，已恢复", "Disconnected — restored")
            }
        }
    }

    private func decideSingle(_ item: WatchApprovalItem, decision: ApprovalDecision) {
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticSingle(id: item.id)
        WKInterfaceDevice.current().play(decision == .allowOnce ? .success : .directionDown)
        guard !isDemoMode else { return }
        sendSimpleMessage(
            ["action": "decide", "eventId": item.id, "decision": decision.rawValue],
            rollback: rollback,
            failureText: Self.t("提交失败，已恢复", "Failed — restored")
        )
    }

    private func decideBatch(ids: [String], decision: ApprovalDecision) {
        statusMessage = nil
        if !isDemoMode {
            guard WCSession.isSupported(), WCSession.default.isReachable else {
                WKInterfaceDevice.current().play(.failure)
                statusMessage = Self.t("请保持 iPhone 在附近", "Keep iPhone nearby")
                return
            }
        }
        let rollback = deck.applyOptimisticBatch(ids: ids)
        WKInterfaceDevice.current().play(decision == .allowOnce ? .success : .directionDown)
        guard !isDemoMode else { return }
        sendSimpleMessage(
            ["action": "decideBatch", "eventIds": ids, "decision": decision.rawValue],
            rollback: rollback,
            failureText: Self.t("部分提交失败，已同步", "Some failed — synced")
        )
    }

    private static func makeDemoDeck() -> WatchApprovalDeck {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return WatchApprovalDeck(
            items: [
                WatchApprovalItem(
                    id: "demo-a1",
                    tool: "bash",
                    reason: t("运行单元测试：npm test", "Run unit tests: npm test"),
                    title: t("单元测试", "Unit tests"),
                    risk: false,
                    at: now
                ),
                WatchApprovalItem(
                    id: "demo-a2",
                    tool: "bash",
                    reason: "rm -rf ./build/DerivedData ./tmp/export-cache && git clean -fdx dist/ && git push --force-with-lease origin release/v1.5",
                    title: t("高危清理与强推", "Clean & force push"),
                    risk: true,
                    at: now - 30_000
                ),
            ],
            completed: [
                WatchCompletedItem(
                    sessionId: "demo-c1",
                    eventId: "done-demo1",
                    title: t("重构登录页鉴权", "Refactor Login Auth"),
                    summary: t("已完成 JWT 校验与异常分支重构，338 项单测全部通过。", "Finished JWT validation refactor; all 338 unit tests pass."),
                    at: now - 15_000
                ),
                WatchCompletedItem(
                    sessionId: "demo-c2",
                    eventId: "done-demo2",
                    title: t("修复暗色模式对比度", "Fix Dark Mode Contrast"),
                    summary: t("按钮与高危标签对比度已提升至 WCAG AA 4.8:1 以上。", "Button and risk badge contrast lifted above 4.8:1 WCAG AA."),
                    at: now - 120_000
                ),
                WatchCompletedItem(
                    sessionId: "demo-c3",
                    eventId: "done-demo3",
                    title: t("补充接口限流文档", "Add Rate Limit Docs"),
                    summary: t("已更新 README 中英文参数说明与常见错误码表。", "Updated bilingual README parameter docs and error code table."),
                    at: now - 300_000
                ),
            ],
            lastRevision: 1,
            host: "Demo Mac"
        )
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        DispatchQueue.main.async {
            if !self.isDemoMode,
               let snap = WatchApprovalSnapshot.decode(from: session.receivedApplicationContext) {
                self.deck.reconcile(with: snap, force: true)
            }
            self.refresh()
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard !isDemoMode, let snap = WatchApprovalSnapshot.decode(from: applicationContext) else { return }
        DispatchQueue.main.async {
            self.deck.reconcile(with: snap, force: true)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard !isDemoMode,
              let raw = message["snapshot"] as? [String: Any],
              let snap = WatchApprovalSnapshot.decode(from: raw) else { return }
        DispatchQueue.main.async {
            self.deck.reconcile(with: snap)
        }
    }
}
