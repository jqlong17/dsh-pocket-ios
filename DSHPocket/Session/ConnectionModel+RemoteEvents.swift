// 问答通道：$events

import Foundation
import DSHKit
import os

/// `$events` 通道：服务端把需要客户端处理的请求推过来，客户端处理完回传结果。
///
/// 为什么需要它（见 spec/2026-11-14-1500-question-answer-provider）：
/// `userQuestions/answer` 要求问题处于 `continued` 状态，而该状态只在工具超时后出现，
/// 所以手机点答案必然被拒。浏览器端走的是这条 `$events` 通道——收到请求后
/// **直接把答案作为请求结果回传**，点完立即生效。
extension ConnectionModel {
    /// 停止 `$events` 通道并清空挂起审批（断连或切换主机时调用）。
    @MainActor
    func stopRemoteEvents() {
        remoteEventsTask?.cancel()
        remoteEventsTask = nil
        approvalInbox.clearAll()
    }

    /// 切换主机 / 变更地址 / 重新连上时重启 `$events` 通道，确保永远连向当前活动服务器。
    @MainActor
    func restartRemoteEvents() {
        remoteEventsTask?.cancel()
        remoteEventsTask = nil
        approvalInbox.clearAll()
        guard connection.isConnected, !demo.isDemoMode else { return }
        remoteEventsTask = Task { [weak self] in
            guard let self else { return }
            await self.runRemoteEvents()
        }
    }

    /// 与 `session/follow` 共用同一个 `api/remote.mux`，只是多开一条 endpoint 为 `$events` 的流。
    ///
    /// 独立于 `runLiveStream`：这条流挂了不影响对话实时同步，反之亦然。
    @MainActor
    func runRemoteEvents() async {
        guard !demo.isDemoMode else { return }
        var retryDelay: Duration = .milliseconds(300)
        var relayRetryAttempt = 0
        while !Task.isCancelled {
            guard connection.isConnected,
                  let client = try? rpcClient else {
                recordDiagnostic("问答通道未启动：未连接或地址无效（\(connection.serverAddress)）")
                return
            }
            let isRelay = DSHRelayURL.isRelayAddress(connection.serverAddress)
            if isRelay && !isAppActive {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            let streamId = UUID().uuidString
            do {
                let socket = try await client.connectWebSocket()
                defer { socket.cancel() }
                let open = StreamOpen(type: "open", streamId: streamId,
                                      endpoint: RemoteEventProtocol.streamEndpoint,
                                      payload: RemoteEventProtocol.streamPayload)
                let data = try JSONEncoder().encode(open)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw ConnectionError.invalidPayload
                }
                try await socket.send(text: text)
                recordDiagnostic("问答通道：已发起连接 \(DSHURL.redactedAddress(connection.serverAddress))")
                var clientId: String?
                var framesSeen = 0
                while !Task.isCancelled {
                    let frame = try await Self.receiveRemoteEventFrame(socket: socket, isRelay: isRelay)
                    // 前几帧原样记录：协议字段名没文档，先看真实形状（只记 5 帧，避免刷屏）。
                    if framesSeen < 5 {
                        framesSeen += 1
                        let text = String(data: frame, encoding: .utf8) ?? "<\(frame.count)B>"
                        recordDiagnostic("问答通道原始帧#\(framesSeen): \(text.prefix(400))")
                    }
                    guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
                        continue
                    }
                    // `$events` 的帧包在 `{type:"item", streamId, value:{...}}` 里，
                    // 解包字段是 **value**（不是 item）。实测原始帧：
                    // {"type":"item","streamId":"...","value":{"type":"ready","clientId":"...","host":{"home":"..."}}}
                    let payload: [String: Any]
                    if object["type"] as? String == "item",
                       let item = object["value"] as? [String: Any] {
                        payload = item
                    } else {
                        payload = object
                    }
                    if let ready = RemoteEventProtocol.ready(from: payload) {
                        clientId = ready.clientId
                        relayRetryAttempt = 0
                        approvalInbox.handleReady(clientId: ready.clientId)
                        recordDiagnostic("问答通道就绪 clientId=\(ready.clientId.prefix(8))")
                        continue
                    }
                    guard let clientId else { continue }
                    switch RemoteEventProtocol.frame(from: payload) {
                    case .cancel(let eventId):
                        questionInbox.cancelProviderRequest(eventId: eventId)
                        approvalInbox.cancel(eventId: eventId)
                        recordDiagnostic("问答通道：服务端撤销了请求 \(eventId.prefix(12))")
                    case .emit:
                        break
                    case .request(let eventId, let raw):
                        let method = RemoteEventProtocol.methodName(in: raw)
                        let args = RemoteEventProtocol.arguments(in: raw) ?? [:]
                        recordDiagnostic("问答通道收到请求 method=\(method ?? "nil") eventId=\(eventId.prefix(12)) args=\(String(describing: args).prefix(160))")
                        if method == "user-questions/request" {
                            questionInbox.receiveProviderRequest(clientId: clientId,
                                                                 eventId: eventId,
                                                                 args: args)
                        } else if method == "approval/request" {
                            approvalInbox.receive(clientId: clientId, eventId: eventId, raw: raw)
                        } else {
                            // 未支持的 waterfall 请求一律回传 next 透传给其它客户端（如电脑端），
                            // 绝不回传 rejected，否则 Gateway 会直接取消整条请求。
                            _ = await sendRemoteEventNext(clientId: clientId, eventId: eventId)
                        }
                    case .unknown(let type):
                        recordDiagnostic("问答通道收到未知帧 type=\(type ?? "nil")")
                    }
                }
                retryDelay = .milliseconds(300)
                relayRetryAttempt = 0
            } catch {
                guard !Task.isCancelled else { break }
                if isRelay && !isAppActive {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let sleepDuration: Duration
                if isRelay {
                    sleepDuration = .seconds(DSHRelayRetryPolicy.nextReconnectDelay(attempt: relayRetryAttempt))
                    relayRetryAttempt += 1
                } else {
                    sleepDuration = retryDelay
                    retryDelay = LiveStreamPolicy.nextReconnectDelay(after: retryDelay)
                }
                recordDiagnostic("问答通道断开，\(Int(sleepDuration.components.seconds)) 秒后重连：\(error.localizedDescription)")
                try? await Task.sleep(for: sleepDuration)
            }
        }
    }

    /// 收一帧，带超时——否则连接假死时会永久卡在这里（对话流踩过同样的坑）。
    /// 中继通道已由 `DSHRelaySession` 维持 `$0` 明文 ping/pong 保活，跳过 180 秒应用层超时避免无谓重连。
    private static func receiveRemoteEventFrame(socket: DSHWebSocketConnection, isRelay: Bool) async throws -> Data {
        if isRelay {
            return try await socket.receive()
        }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await socket.receive()
                } onCancel: {
                    socket.cancel()
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(180))
                throw ConnectionError.remote("问答通道 180 秒无数据，主动重连")
            }
            guard let first = try await group.next() else {
                throw ConnectionError.remote("问答通道无数据")
            }
            group.cancelAll()
            return first
        }
    }

    /// 装配跨端审批收件箱依赖（幂等，RootView onAppear 调用）。
    @MainActor
    func installApprovalProviders() {
        guard approvalInbox.providers == nil else { return }
        approvalInbox.providers = ApprovalInbox.Providers(
            record: { @MainActor [weak self] message in self?.recordDiagnostic(message) },
            reportError: { @MainActor [weak self] message in self?.conversationError = message },
            clearError: { @MainActor [weak self] in
                if self?.conversationError == L10n.t("审批提交失败，请重试") {
                    self?.conversationError = nil
                }
            },
            sendRemoteResult: { @MainActor [weak self] clientId, eventId, value in
                guard let self else { return false }
                return await self.sendRemoteEventResultChecked(clientId: clientId, eventId: eventId, value: value)
            },
            sendRemoteNext: { @MainActor [weak self] clientId, eventId in
                guard let self else { return false }
                return await self.sendRemoteEventNext(clientId: clientId, eventId: eventId)
            },
            isAppActive: { @MainActor [weak self] in self?.isAppActive ?? true },
            sessionTitle: { @MainActor [weak self] sessionId in
                self?.sessionTitle(forSessionId: sessionId)
            },
            notifyApproval: { @MainActor [weak self] eventId, clientId, sessionId, title, toolName, reason, highRisk in
                guard let self, self.completionAlertsEnabled else { return }
                CompletionNotifier.shared.notifyApproval(
                    eventId: eventId,
                    clientId: clientId,
                    sessionId: sessionId,
                    title: title,
                    toolName: toolName,
                    reason: reason,
                    highRisk: highRisk
                )
            },
            removeApprovalNotification: { eventId in
                CompletionNotifier.shared.removeApprovalNotification(eventId: eventId)
            },
            syncWatch: { @MainActor [weak self] queue in
                guard let self else { return }
                let host = (try? Self.serverURL(from: self.connection.serverAddress))?.host ?? "DSH"
                WatchApprovalBridge.shared.sync(queue: queue, host: host) { sid in
                    self.sessionTitle(forSessionId: sid)
                }
            }
        )
        CompletionNotifier.shared.onApprovalSettled = { @MainActor [weak self] eventId in
            self?.approvalInbox.markExternallySettled(eventIds: [eventId])
        }
        WatchApprovalBridge.shared.onSettledEventIds = { @MainActor [weak self] ids in
            self?.approvalInbox.markExternallySettled(eventIds: ids)
        }
        WatchApprovalBridge.shared.activate()
    }

    @MainActor
    func answerApproval(_ request: PendingApprovalRequest, decision: ApprovalDecision) {
        approvalInbox.decide(request, decision: decision)
    }

    @MainActor
    func deferApproval(_ request: PendingApprovalRequest) {
        approvalInbox.deferToOtherClients(request)
    }

    @MainActor
    func sessionTitle(forSessionId sessionId: String?) -> String? {
        guard let sessionId, !sessionId.isEmpty else { return nil }
        return sessionStore.sessions.first(where: { $0.sessionId == sessionId })?.displayTitle
    }

    /// 尝试跳转到审批对应的会话；若会话尚未在本地列表或未携带 sessionId，返回 false 供调用方就地弹窗审批。
    @MainActor
    func openApprovalSession(_ request: PendingApprovalRequest) -> Bool {
        guard let sessionId = request.sessionId,
              sessionStore.sessions.contains(where: { $0.sessionId == sessionId }) else {
            return false
        }
        openSession(sessionId)
        return true
    }

    /// 回传处理结果。失败只记录——卡片状态由 QuestionInbox 自己维护。
    @MainActor
    func sendRemoteEventResult(clientId: String, eventId: String, value: Any?) async {
        _ = await sendRemoteEventResultChecked(clientId: clientId, eventId: eventId, value: value)
    }

    @MainActor
    func sendRemoteEventResultChecked(clientId: String, eventId: String, value: Any?) async -> Bool {
        let body = RemoteEventProtocol.resultBody(clientId: clientId, eventId: eventId, value: value)
        return await sendRemoteEventBody(body, eventId: eventId, label: "结果")
    }

    @MainActor
    func sendRemoteEventNext(clientId: String, eventId: String) async -> Bool {
        let body = RemoteEventProtocol.nextBody(clientId: clientId, eventId: eventId)
        return await sendRemoteEventBody(body, eventId: eventId, label: "透传(next)")
    }

    @MainActor
    func sendRemoteEventRejection(clientId: String, eventId: String, message: String) async {
        let body = RemoteEventProtocol.rejectionBody(clientId: clientId, eventId: eventId, message: message)
        _ = await sendRemoteEventBody(body, eventId: eventId, label: "拒绝")
    }

    @MainActor
    private func sendRemoteEventBody(_ body: [String: Any], eventId: String, label: String) async -> Bool {
        do {
            let client = try rpcClient
            try await client.remoteEventResult(body)
            recordDiagnostic("问答通道已回传\(label)：eventId=\(eventId.prefix(12))")
            return true
        } catch {
            recordDiagnostic("问答通道回传\(label)失败：eventId=\(eventId.prefix(12)) err=\(error.localizedDescription)")
            return false
        }
    }
}
