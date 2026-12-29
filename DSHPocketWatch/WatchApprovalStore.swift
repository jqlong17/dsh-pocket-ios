import Foundation
import Observation
import WatchConnectivity
import WatchKit
import DSHKit

/// 极简 watchOS 审批状态仓（只维护 5 个动作：同意/拒绝/下一个/同意全部/拒绝全部）。
@Observable
final class WatchApprovalStore: NSObject, WCSessionDelegate, @unchecked Sendable {
    var deck = WatchApprovalDeck()
    var isSyncing = false
    var isDemoMode = false
    var demoCompletionPending = false
    var demoSentContinue = false
    var statusMessage: String?

    private var realDeckBackup: WatchApprovalDeck?
    private var demoReloadTask: Task<Void, Never>?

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

    // MARK: - 5 个极简动作

    func approveCurrent() {
        guard let item = deck.current else { return }
        decideSingle(item, decision: .allowOnce)
    }

    func rejectCurrent() {
        guard let item = deck.current else { return }
        decideSingle(item, decision: .reject)
    }

    func nextItem() {
        guard deck.count > 1 else { return }
        deck.next()
        WKInterfaceDevice.current().play(.click)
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

    func refresh() {
        if isDemoMode {
            demoReloadTask?.cancel()
            demoReloadTask = nil
            demoCompletionPending = false
            demoSentContinue = false
            deck = Self.makeDemoDeck()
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
        demoReloadTask?.cancel()
        demoReloadTask = nil
        demoCompletionPending = false
        demoSentContinue = false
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

    func sendDemoContinue() {
        guard isDemoMode, demoCompletionPending, !demoSentContinue else { return }
        demoSentContinue = true
        WKInterfaceDevice.current().play(.success)
        demoReloadTask?.cancel()
        demoReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, self.isDemoMode else { return }
            self.demoCompletionPending = false
            self.demoSentContinue = false
            self.deck = Self.makeDemoDeck()
        }
    }

    // MARK: - 内部乐观结算 + 回滚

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
        guard !isDemoMode else {
            if deck.isEmpty {
                demoCompletionPending = true
                demoSentContinue = false
            }
            return
        }

        WCSession.default.sendMessage([
            "action": "decide",
            "eventId": item.id,
            "decision": decision.rawValue,
        ]) { [weak self] reply in
            DispatchQueue.main.async {
                guard let self else { return }
                let ok = (reply["ok"] as? Bool) ?? false
                if !ok {
                    self.deck = rollback
                    WKInterfaceDevice.current().play(.failure)
                    self.statusMessage = Self.t("提交失败，已恢复", "Failed — restored")
                } else if let raw = reply["snapshot"] as? [String: Any],
                          let snap = WatchApprovalSnapshot.decode(from: raw) {
                    self.deck.reconcile(with: snap)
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
        guard !isDemoMode else {
            if deck.isEmpty {
                demoCompletionPending = true
                demoSentContinue = false
            }
            return
        }

        WCSession.default.sendMessage([
            "action": "decideBatch",
            "eventIds": ids,
            "decision": decision.rawValue,
        ]) { [weak self] reply in
            DispatchQueue.main.async {
                guard let self else { return }
                let ok = (reply["ok"] as? Bool) ?? false
                if let raw = reply["snapshot"] as? [String: Any],
                   let snap = WatchApprovalSnapshot.decode(from: raw) {
                    if !ok {
                        self.deck.reconcile(with: snap, force: true)
                        WKInterfaceDevice.current().play(.failure)
                        self.statusMessage = Self.t("部分提交失败，已同步", "Some failed — synced")
                    } else {
                        self.deck.reconcile(with: snap)
                    }
                } else if !ok {
                    self.deck = rollback
                    WKInterfaceDevice.current().play(.failure)
                    self.statusMessage = Self.t("批量提交失败，已恢复", "Batch failed — restored")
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

    private static func makeDemoDeck() -> WatchApprovalDeck {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return WatchApprovalDeck(
            items: [
                WatchApprovalItem(
                    id: "demo-1",
                    tool: "write_file",
                    reason: t("更新 README.md", "Update README.md"),
                    title: t("文档整理", "Docs cleanup"),
                    risk: false,
                    at: now
                ),
                WatchApprovalItem(
                    id: "demo-2",
                    tool: "bash",
                    reason: t(
                        "运行单元测试与架构门禁：\nswift test --filter WatchApprovalTests && ./scripts/check-architecture.sh",
                        "Run unit tests and architecture check:\nswift test --filter WatchApprovalTests && ./scripts/check-architecture.sh"
                    ),
                    title: t("单元测试", "Unit tests"),
                    risk: false,
                    at: now + 1000
                ),
                WatchApprovalItem(
                    id: "demo-3",
                    tool: "bash",
                    reason: "rm -rf ./build/DerivedData ./tmp/export-cache && git clean -fdx dist/ && git push --force-with-lease origin release/v1.5",
                    title: t("高危清理与强推", "Clean & force push"),
                    risk: true,
                    at: now + 2000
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
