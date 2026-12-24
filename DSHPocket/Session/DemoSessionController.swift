// 独立演示会话控制器（拥有演示态状态与本地模拟发送流程）

import Foundation
import Observation
import DSHKit

@Observable
final class DemoSessionController {
    var isDemoMode: Bool = false

    @MainActor
    func start(in model: ConnectionModel) {
        isDemoMode = true
#if DEBUG
        if DebugLaunch.demoHosts {
            let now = Date().timeIntervalSince1970
            let builtHosts: [DSHHost] = DemoModePolicy.demoHosts.enumerated().map { hostIdx, spec in
                let endpoints = spec.addresses.enumerated().map { idx, item in
                    SavedEndpoint(
                        address: item.address,
                        kind: item.isLan ? .lan : .publicNetwork,
                        lastUsedAt: now - Double(idx)
                    )
                }
                return DSHHost(
                    id: spec.id,
                    name: spec.name,
                    endpoints: endpoints,
                    lastUsedAt: now - Double(hostIdx * 5),
                    machine: spec.machine
                )
            }
            model.hostStore.hosts = builtHosts
            model.hostStore.currentHostId = builtHosts.first?.id
            model.connection.serverAddress = builtHosts.first?.endpoints.first?.address ?? "http://192.168.1.10:3093"
        }
#endif
        model.connection.isConnected = true
        model.connection.isConnecting = false
        model.connection.errorMessage = nil
#if DEBUG
        let list = DebugLaunch.storeShots ? DemoFixtures.storeShotSessions : DemoFixtures.demoSessionList
#else
        let list = DemoFixtures.demoSessionList
#endif
        model.sessionStore.sessions = list
        model.sessionStore.archivedSessionIds = []
        model.sessionStore.selected = nil
        model.sessionStore.navigationPath = []
        model.messages = []
        model.steps = []
        model.liveConnection = .demo
        model.agentPresets.seedDemo()
#if DEBUG
        if let id = DebugLaunch.sessionId, let session = list.first(where: { $0.sessionId == id }) {
            model.sessionStore.navigationPath = [session]
        }
#endif
    }

    @MainActor
    func exit(in model: ConnectionModel) {
        isDemoMode = false
        model.connection.isConnected = false
        model.sessionStore.selected = nil
        model.sessionStore.navigationPath = []
        model.sessionStore.conversations.removeAll()
        model.activeConversation = nil
        model.sessionStore.sessions = []
        model.draftImages = []
        model.outbox.pendingQuote = nil
        model.liveConnection = .idle
        model.invalidateAgentPresets()
    }

    @MainActor
    func open(_ session: PocketSession, in model: ConnectionModel) {
        model.liveTask?.cancel()
        let conversation = ConversationState(sessionId: session.sessionId)
        model.sessionStore.conversations[session.sessionId] = conversation
        model.activeConversation = conversation
        model.sessionStore.selected = session
        model.messages = DemoFixtures.demoMessages(for: session.sessionId)
#if DEBUG
        if DebugLaunch.demoMarkdownAudit {
            model.messages = DebugLaunch.markdownAuditMessages
        }
#endif
        model.steps = DemoFixtures.demoSteps(for: session.sessionId)
#if DEBUG
        if DebugLaunch.demoFailedMessage {
            let rpcId = "demo-failed-message"
            model.messages.append(PocketMessage(
                pendingText: "这是一条发送失败的消息。",
                rpcId: rpcId,
                sortSequence: model.messages.map(\.sequence).max()
            ))
            conversation.failedRpcIds.insert(rpcId)
        }
#endif
        model.trimToInSessionLimit()
        model.isTurnRunning = session.running
        model.turnStartedAt = session.running ? Date().addingTimeInterval(-37) : nil
        model.isLoadingConversation = false
        model.conversationError = nil
        model.hasMoreOlder = false
        model.draftImages = []
        model.outbox.pendingQuote = nil
        model.liveConnection = .demo
    }

    @MainActor
    func send(in model: ConnectionModel) async {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = model.draftImages
        guard DemoModePolicy.canSend(
            trimmedText: text,
            imageCount: images.count,
            hasSelectedSession: model.sessionStore.selected != nil,
            isSending: model.outbox.isSending
        ) else { return }

        var outgoingText = text
        if let quote = model.outbox.pendingQuote {
            outgoingText = model.quotedPrefix(for: quote) + text
            model.outbox.pendingQuote = nil
        }

        let pending = PocketMessage(pendingText: outgoingText, localImages: images.map(\.uiImage))
        model.messages.append(pending)
        model.outbox.beginSending(pendingId: pending.id, rpcId: nil, draft: outgoingText, images: images)
        model.draft = ""
        model.draftImages = []
        defer { model.outbox.finishSending(clearRpcId: true) }
        model.recordDiagnostic("演示模式：本地模拟发送")
        try? await Task.sleep(for: .seconds(1))
        if Task.isCancelled { return }
        model.messages.removeAll { $0.isPending }
        var nextSequence = (model.messages.map(\.sequence).max() ?? 0) + 1
        model.messages.append(PocketMessage(demoText: outgoingText, isUser: true, sequence: nextSequence))
        nextSequence += 1
        model.messages.append(PocketMessage(
            demoText: L10n.t(DemoModePolicy.simulatedReplyText),
            isUser: false,
            sequence: nextSequence
        ))
        model.messages.sort { $0.sequence < $1.sequence }
    }
}
