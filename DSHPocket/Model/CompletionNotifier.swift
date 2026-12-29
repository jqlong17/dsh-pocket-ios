// CompletionNotifier

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications


/// 会话完成提醒：本地通知（前台也会弹 banner + 声音），支持在通知/Apple Watch 上直接文字回复。
final class CompletionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CompletionNotifier()

    static let replyCategoryID = "DSH_REPLY"
    static let continueActionID = "DSH_CONTINUE_ACTION"
    static let replyActionID = "DSH_REPLY_ACTION"
    static let approvalCategoryID = "DSH_APPROVAL"
    static let approvalHighRiskCategoryID = "DSH_APPROVAL_HIGH_RISK"
    static let approveOnceActionID = "APPROVE_ONCE"
    static let rejectActionID = "REJECT"
    static let sessionIdKey = "sessionId"
    static let eventIdKey = "eventId"
    static let highRiskKey = "highRisk"
    static let clientIdKey = "clientId"

    /// 由 ConnectionModel 注入：收到通知回复时把文本发回对应会话。
    var onReply: ((String, String) async -> Void)?
    /// 由 ConnectionModel 注入：点击通知打开对应会话。
    var onOpenSession: ((String) -> Void)?
    /// 由 ConnectionModel 注入：通知条静默审批完成后同步移除内存队列条目。
    var onApprovalSettled: ((String) -> Void)?

    private var configured = false
    private var languageObserver: NSObjectProtocol?
    /// 授权请求只发一次。`requestAuthorization` 弹的是系统框，
    /// 不能在启动时静默弹（用户还没做任何操作就被打断），所以改成「首次真要发通知时才问」。
    private var didRequestPermission = false

    func configure() {
        guard !configured else { return }
        configured = true
        UNUserNotificationCenter.current().delegate = self
        registerCategories()
        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.registerCategories()
        }
    }

    private func registerCategories() {
        let center = UNUserNotificationCenter.current()
        // 完成提醒：把「继续」排在第一位（戴表解锁态一键秒点，锁屏 iPhone 需 Face ID），紧随文字「回复」。
        let continueAction = UNNotificationAction(
            identifier: Self.continueActionID,
            title: L10n.t("继续"),
            options: [.authenticationRequired]
        )
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyActionID,
            title: L10n.t("回复"),
            options: [.authenticationRequired],
            textInputButtonTitle: L10n.t("发送"),
            textInputPlaceholder: L10n.t("回复 DSH…")
        )
        let replyCategory = UNNotificationCategory(
            identifier: Self.replyCategoryID,
            actions: [continueAction, reply],
            intentIdentifiers: [],
            options: []
        )
        // 全部审批「同意」统一要求设备认证（已戴在手腕解锁的 Watch 仍一键秒点，锁屏 iPhone 需 Face ID 防盲批）；「拒绝」随时一键秒拒。
        let approveAction = UNNotificationAction(
            identifier: Self.approveOnceActionID,
            title: L10n.t("同意"),
            options: [.authenticationRequired]
        )
        let rejectAction = UNNotificationAction(
            identifier: Self.rejectActionID,
            title: L10n.t("拒绝"),
            options: [.destructive]
        )
        let approvalCategory = UNNotificationCategory(
            identifier: Self.approvalCategoryID,
            actions: [approveAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        let approvalHighRiskCategory = UNNotificationCategory(
            identifier: Self.approvalHighRiskCategoryID,
            actions: [approveAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([replyCategory, approvalCategory, approvalHighRiskCategory])
    }

    /// 请求通知授权（幂等）。
    ///
    /// **不要**在 App 启动时调用：`ConnectionModel.init` 里原本无条件调它，
    /// 结果每次冷启动都会加载 UserNotifications 并弹系统授权框——用户还没做任何操作。
    /// 现在改成由「首次真正需要发通知」触发（见 `notify`）或用户主动开启开关时触发。
    func requestPermission() {
        guard !didRequestPermission else { return }
        didRequestPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted {
                PushRegistrationManager.shared.registerForRemoteNotificationsIfAuthorized()
            }
        }
    }

    /// - Parameters:
    ///   - title: 会话标题
    ///   - preview: AI 回复的开头几句（空则只显示标题）
    func notify(sessionId: String, title: String, preview: String = "") {
        // 首次要发通知时才问授权：这时候用户已经用起来了，弹框有上下文。
        requestPermission()
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? L10n.t("对话已完成") : title
        // 正文优先显示「AI 说了什么」——用户真正想知道的是内容，而不是「完成了」这件事。
        let trimmedPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPreview.isEmpty {
            content.body = trimmedPreview
        } else {
            content.body = title.isEmpty ? L10n.t("等待你的回复") : L10n.tf("「%@」等待你的回复", title)
        }
        content.sound = .default
        content.categoryIdentifier = Self.replyCategoryID
        content.threadIdentifier = sessionId
        let localEventId = "local-\(UUID().uuidString.prefix(12))"
        content.userInfo = [
            Self.sessionIdKey: sessionId,
            Self.eventIdKey: localEventId,
            "title": title,
        ]
        // **用 sessionId 当 identifier**：同一会话的新通知会替换旧的。
        // 之前用 UUID，同一会话每完成一次就多一条，实测一小时内堆了 5 条一模一样的。
        let request = UNNotificationRequest(identifier: sessionId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// 后台收到跨端授权审批请求时发出可交互本地通知，支持锁屏/Apple Watch 抬腕直接同意或拒绝。
    func notifyApproval(
        eventId: String = "",
        clientId: String = "",
        sessionId: String,
        title: String,
        toolName: String,
        reason: String?,
        highRisk: Bool? = nil
    ) {
        requestPermission()
        let content = UNMutableNotificationContent()
        let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isRisk = highRisk ?? ApprovalRiskClassifier.isHighRisk(toolName: toolName, reason: trimmed)
        let header = isRisk ? L10n.t("高危授权") : L10n.t("需要授权")
        content.title = title.isEmpty ? header : "\(header) · \(title)"
        content.body = trimmed.isEmpty ? L10n.tf("工具 %@ 请求确认执行", toolName) : trimmed
        content.sound = .default
        content.categoryIdentifier = isRisk ? Self.approvalHighRiskCategoryID : Self.approvalCategoryID
        if !sessionId.isEmpty {
            content.threadIdentifier = sessionId
        }
        var info: [AnyHashable: Any] = [
            Self.sessionIdKey: sessionId,
            "title": title,
            Self.highRiskKey: isRisk,
        ]
        if !eventId.isEmpty { info[Self.eventIdKey] = eventId }
        if !clientId.isEmpty { info[Self.clientIdKey] = clientId }
        content.userInfo = info
        let identifier: String
        if !eventId.isEmpty {
            identifier = "approval-\(eventId)"
        } else {
            identifier = sessionId.isEmpty ? "approval-\(toolName)" : "approval-\(sessionId)"
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// 审批被取消或任一端已决议后，自动撤回 iPhone/Apple Watch 上对应的过期通知。
    func removeApprovalNotification(eventId: String) {
        guard !eventId.isEmpty else { return }
        let id = "approval-\(eventId)"
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    /// 会话被「继续」或「忽略」后自动撤回 iPhone/Watch 上对应的完成提醒通知。
    func removeSessionNotification(sessionId: String) {
        guard !sessionId.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [sessionId])
        center.removePendingNotificationRequests(withIdentifiers: [sessionId])
    }

    /// 把 Markdown 正文压成「适合通知栏的一行字」。
    ///
    /// 通知栏不渲染 Markdown，保留 `**`/`#`/`|` 这些记号只会显得脏；
    /// 代码块整段丢弃（读者在锁屏上也不需要看代码）。
    static func previewText(_ raw: String, limit: Int) -> String {
        var lines = raw.components(separatedBy: "\n")
        var inCode = false
        var kept: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            if trimmed.isEmpty { continue }
            kept.append(trimmed)
        }
        var text = kept.joined(separator: " ")
        for token in ["**", "__", "`", "##", "# ", "> "] {
            text = text.replacingOccurrences(of: token, with: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > limit {
            text = String(text.prefix(limit)) + "…"
        }
        return text
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // 前台一律不弹：用户正在用 App，横幅和提示音都是打扰。
        // 插件侧还有 push.visible 抑制作为第二道闸，两边任一命中都不该打扰。
        []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.approveOnceActionID || response.actionIdentifier == Self.rejectActionID {
            let decision: ApprovalDecision = (response.actionIdentifier == Self.approveOnceActionID) ? .allowOnce : .reject
            let eventId = (userInfo[Self.eventIdKey] as? String) ?? ""
            let clientId = userInfo[Self.clientIdKey] as? String
            guard !eventId.isEmpty else {
                completionHandler()
                return
            }
            Task {
                let ok = await ApprovalFastPathClient.shared.decide(
                    eventId: eventId,
                    decision: decision,
                    fallbackClientId: clientId
                )
                if ok {
                    self.removeApprovalNotification(eventId: eventId)
                    await MainActor.run {
                        self.onApprovalSettled?(eventId)
                    }
                }
                completionHandler()
            }
            return
        }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let sessionId = userInfo[Self.sessionIdKey] as? String,
           !sessionId.isEmpty {
            onOpenSession?(sessionId)
            completionHandler()
            return
        }
        if response.actionIdentifier == Self.continueActionID,
           let sessionId = userInfo[Self.sessionIdKey] as? String,
           !sessionId.isEmpty {
            let text = LanguageStore.shared.isEnglish ? "Continue" : "继续"
            let eventId = (userInfo[Self.eventIdKey] as? String) ?? ""
            let reqId = Self.makeQuickReplyRequestId(eventId: eventId, sessionId: sessionId, date: response.notification.date)
            let notifId = response.notification.request.identifier
            Task {
                let result = await ApprovalFastPathClient.shared.quickReply(sessionId: sessionId, text: text, requestId: reqId)
                if result == .unsupported {
                    await self.onReply?(sessionId, text)
                } else if result == .sent {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notifId])
                }
                completionHandler()
            }
            return
        }
        guard response.actionIdentifier == Self.replyActionID,
              let textResponse = response as? UNTextInputNotificationResponse else {
            completionHandler()
            return
        }
        let text = textResponse.userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let sessionId = userInfo[Self.sessionIdKey] as? String,
              !sessionId.isEmpty else {
            completionHandler()
            return
        }
        let eventId = (userInfo[Self.eventIdKey] as? String) ?? ""
        let reqId = Self.makeQuickReplyRequestId(eventId: eventId, sessionId: sessionId, date: response.notification.date)
        let notifId = response.notification.request.identifier
        Task {
            let result = await ApprovalFastPathClient.shared.quickReply(sessionId: sessionId, text: text, requestId: reqId)
            if result == .unsupported {
                await self.onReply?(sessionId, text)
            } else if result == .sent {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notifId])
            }
            completionHandler()
        }
    }

    private static func makeQuickReplyRequestId(eventId: String, sessionId: String, date: Date) -> String {
        let base = eventId.isEmpty ? "\(sessionId)-\(Int64(date.timeIntervalSince1970))" : eventId
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._:-"))
        let cleaned = String(base.unicodeScalars.filter { allowed.contains($0) }).prefix(58)
        return cleaned.isEmpty ? "qr-\(Int64(date.timeIntervalSince1970))" : "qr-\(cleaned)"
    }
}
