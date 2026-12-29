// ApprovalInbox

import Foundation
import Observation
import DSHKit

/// `approval/request` 跨端授权审批的状态机：
/// 接收 `$events` 推来的审批请求、按会话路由、防重复提交、处理 `cancel` 与断线重连清旧代。
///
/// 边界（与 `QuestionInbox` 同构）：
/// - 纯逻辑队列下沉在 `DSHKit.PendingApprovalQueue`（已单测）；
/// - 网络回传与诊断/通知通过闭包注入，不反向依赖 `ConnectionModel`。
@Observable
final class ApprovalInbox {
    struct Providers {
        /// 写诊断日志。
        var record: (String) -> Void
        /// 提交失败时把错误展示给用户。
        var reportError: (String) -> Void
        /// 发起新提交或提交成功时清理旧的审批报错提示。
        var clearError: () -> Void
        /// 走 `$events/result` 回传审批决议（返回是否投递成功）。
        var sendRemoteResult: (String, String, Any?) async -> Bool
        /// 走 `$events/result` 回传 `next`，把请求让给电脑端等其它客户端。
        var sendRemoteNext: (String, String) async -> Bool
        /// App 是否在前台。
        var isAppActive: () -> Bool
        /// 根据 sessionId 查找会话标题（用于横幅与本地通知）。
        var sessionTitle: (String) -> String?
        /// App 在后台收到审批时发本地通知。
        var notifyApproval: (String, String, String, String, String, String?, Bool) -> Void
        /// 审批撤销或决议完成时撤回通知。
        var removeApprovalNotification: (String) -> Void
        /// 队列变化时同步精简快照到 Apple Watch。
        var syncWatch: (PendingApprovalQueue) -> Void
    }

    private(set) var queue = PendingApprovalQueue()
    /// 正在回传结果中的 eventId，防止连点重复提交。
    private(set) var submittingEventIds: Set<String> = []
    /// 撞上亮屏/断线换代时暂存一次待自动补发的决议（仅在 3 秒内收到同 eventId 新 clientId 时触发）。
    private var pendingReconnectRetry: [String: (decision: ApprovalDecision, expiresAt: Date)] = [:]

    var providers: Providers?

    /// 当前打开的会话应展示的审批请求。
    func current(forSessionId sessionId: String?) -> PendingApprovalRequest? {
        queue.current(forSessionId: sessionId)
    }

    /// 其它会话（或在会话列表页时任意会话）待处理的审批请求。
    func otherSessionPending(excluding visibleSessionId: String?) -> PendingApprovalRequest? {
        queue.otherSessionPending(excluding: visibleSessionId)
    }

    /// 某会话是否有待处理审批。
    func hasPending(forSessionId sessionId: String) -> Bool {
        queue.hasPending(forSessionId: sessionId)
    }

    /// 某条审批是否正在提交决议。
    func isSubmitting(_ eventId: String) -> Bool {
        submittingEventIds.contains(eventId)
    }

    /// `$events` 收到新 `ready(clientId:)` 时清空上一代失效连接的残留条目；
    /// 仍挂起的审批会由 Gateway 在新连接上自动重放。
    @MainActor
    func handleReady(clientId: String) {
        let before = queue.items.count
        queue.resetForClientGeneration(clientId)
        submittingEventIds.removeAll()
        if queue.items.count != before {
            providers?.record("审批通道：重连清理旧代残留 \(before - queue.items.count) 条")
            providers?.syncWatch(queue)
        }
    }

    /// 断开或切换主机时清空全部待审批条目。
    @MainActor
    func clearAll() {
        queue.clear()
        submittingEventIds.removeAll()
        pendingReconnectRetry.removeAll()
        providers?.syncWatch(queue)
    }

    /// 收到 `$events` 的 `approval/request` 帧。
    @MainActor
    func receive(clientId: String, eventId: String, raw: [String: Any]) {
        guard let request = PendingApprovalRequest.decode(clientId: clientId, eventId: eventId, raw: raw) else {
            providers?.record("审批通道：忽略格式不完整的 approval/request eventId=\(eventId.prefix(12))")
            Task { @MainActor [weak self] in
                _ = await self?.providers?.sendRemoteNext(clientId, eventId)
            }
            return
        }
        queue.enqueue(request)
        providers?.syncWatch(queue)
        providers?.record("审批通道：收到请求 tool=\(request.toolName) session=\((request.sessionId ?? "nil").prefix(12)) eventId=\(eventId.prefix(12))")

        // 若用户刚在断线重连窗口点过同意/拒绝，新连接重放同 eventId 后自动补发一次，无需再点。
        if let retry = pendingReconnectRetry.removeValue(forKey: eventId),
           Date() <= retry.expiresAt {
            providers?.record("审批通道：重连换代后自动补发 \(retry.decision.rawValue) eventId=\(eventId.prefix(12))")
            decide(request, decision: retry.decision, allowReconnectRetry: false)
            return
        }

        if let providers, !providers.isAppActive() {
            let sid = request.sessionId ?? ""
            let title = sid.isEmpty ? "" : (providers.sessionTitle(sid) ?? "")
            let reason = request.resolvedReason(preferEnglish: LanguageStore.shared.isEnglish)
            let isRisk = ApprovalRiskClassifier.isHighRisk(toolName: request.toolName, reason: "\(reason ?? "")\n\(request.reason ?? "")")
            providers.notifyApproval(request.eventId, request.clientId, sid, title, request.toolName, reason, isRisk)
        }
    }

    /// 服务端撤销请求（例如电脑端已经先点了同意/拒绝）。
    @MainActor
    func cancel(eventId: String) {
        submittingEventIds.remove(eventId)
        pendingReconnectRetry.removeValue(forKey: eventId)
        providers?.removeApprovalNotification(eventId)
        if let removed = queue.remove(eventId: eventId) {
            providers?.record("审批通道：服务端已撤销 \(removed.toolName) eventId=\(eventId.prefix(12))")
            providers?.syncWatch(queue)
        }
    }

    /// 由锁屏通知动作或 Apple Watch 静默结算后同步移除内存条目。
    @MainActor
    func markExternallySettled(eventIds: [String]) {
        var changed = false
        for id in eventIds {
            submittingEventIds.remove(id)
            pendingReconnectRetry.removeValue(forKey: id)
            providers?.removeApprovalNotification(id)
            if queue.remove(eventId: id) != nil {
                changed = true
            }
        }
        if changed {
            providers?.syncWatch(queue)
        }
    }

    /// 用户点击「允许一次」或「拒绝」。
    @MainActor
    func decide(_ request: PendingApprovalRequest,
                decision: ApprovalDecision,
                allowReconnectRetry: Bool = true) {
        guard let providers, !submittingEventIds.contains(request.eventId) else { return }
        providers.clearError()
        submittingEventIds.insert(request.eventId)
        Task { @MainActor [weak self] in
            guard let self else { return }
            providers.record("审批通道：回传 \(decision.rawValue) tool=\(request.toolName) eventId=\(request.eventId.prefix(12))")
            let ok = await providers.sendRemoteResult(request.clientId, request.eventId, decision.rawValue)
            self.submittingEventIds.remove(request.eventId)
            if ok {
                self.pendingReconnectRetry.removeValue(forKey: request.eventId)
                self.queue.remove(eventId: request.eventId)
                providers.removeApprovalNotification(request.eventId)
                providers.syncWatch(self.queue)
                providers.clearError()
                return
            }
            if allowReconnectRetry {
                // 亮屏瞬间可能刚完成重连并换了新 clientId：若新条目已在队中，立刻用新 clientId 补发一次。
                if let latest = self.queue.item(forEventId: request.eventId),
                   latest.clientId != request.clientId {
                    providers.record("审批通道：检测到新 clientId，自动重试 \(decision.rawValue) eventId=\(request.eventId.prefix(12))")
                    self.decide(latest, decision: decision, allowReconnectRetry: false)
                    return
                }
                // 否则短暂等待（2.5 秒）看重连是否立刻重放同 eventId；超时仍未成功再提示错误。
                self.pendingReconnectRetry[request.eventId] = (decision, Date().addingTimeInterval(2.5))
                let targetId = request.eventId
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(2500))
                    guard let self, self.pendingReconnectRetry.removeValue(forKey: targetId) != nil else { return }
                    if self.queue.item(forEventId: targetId) != nil {
                        providers.reportError(L10n.t("审批提交失败，请重试"))
                    }
                }
                return
            }
            providers.reportError(L10n.t("审批提交失败，请重试"))
        }
    }

    /// 用户点击右上角关闭：回传 `next` 留给电脑端处理，不中止整条审批。
    @MainActor
    func deferToOtherClients(_ request: PendingApprovalRequest) {
        guard let providers, !submittingEventIds.contains(request.eventId) else { return }
        submittingEventIds.insert(request.eventId)
        Task { @MainActor [weak self] in
            guard let self else { return }
            providers.record("审批通道：转交其它客户端（next）tool=\(request.toolName) eventId=\(request.eventId.prefix(12))")
            _ = await providers.sendRemoteNext(request.clientId, request.eventId)
            self.submittingEventIds.remove(request.eventId)
            self.queue.remove(eventId: request.eventId)
            providers.removeApprovalNotification(request.eventId)
            providers.syncWatch(self.queue)
        }
    }
}
