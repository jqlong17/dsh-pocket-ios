// DiagnosticsRecorder：诊断报告、遥测上报、采样与耗时记录器（从 ConnectionModel+Diagnostics 完整独立）

import Foundation
import DSHKit

typealias DiagnosticsRecorder = Diagnostics

extension Diagnostics {
    func noteNetworkEdge(for liveConnection: LiveConnectionState) {
        switch liveConnection {
        case .disconnected, .reconnecting:
            if networkDownSince == nil { networkDownSince = Date() }
        default:
            networkDownSince = nil
        }
    }

    func networkLabel(for liveConnection: LiveConnectionState, now: Date = Date()) -> String {
        let isDown: Bool
        switch liveConnection {
        case .reconnecting, .disconnected: isDown = true
        default: isDown = false
        }
        return DiagnosticsMetricsPolicy.networkLabel(
            reportLabel: liveConnection.reportLabel,
            isDownState: isDown,
            downSince: networkDownSince,
            now: now
        )
    }

    func frameStats() -> (ratio: Double, intervalMs: Double) {
        onMainSync {
            (
                DiagnosticsMetricsPolicy.roundThreeDecimals(frameMonitor.slowFrameRatio),
                DiagnosticsMetricsPolicy.roundOneDecimal(frameMonitor.averageIntervalMs)
            )
        }
    }

    @MainActor
    func installProviders(for model: ConnectionModel) {
        guard providers == nil else { return }
        providers = Providers(
            memoryBreakdown: { Self.memoryBreakdown() },
            retainedStats: { @MainActor [weak model] in
                model?.retainedConversationStats() ?? (0, 0, 0, 0)
            },
            sendCounts: { @MainActor [weak model] in
                guard let model else { return (0, 0, 0) }
                return Self.sendCounts(in: model)
            },
            networkLabel: { @MainActor [weak model] in
                guard let model else { return "unknown" }
                return model.diagnostics.networkLabel(for: model.liveConnection)
            },
            conversationStats: { @MainActor [weak model] in
                guard let model else {
                    return ConversationSizeSnapshot(
                        title: "", messages: 0, userMessages: 0, assistantMessages: 0,
                        pendingMessages: 0, steps: 0, unfinishedSteps: 0, errorSteps: 0,
                        stepGroups: 0, failures: 0, timelineRows: 0, messageBytes: 0,
                        stepBytes: 0, images: 0, cachedImages: 0, cachedImageBytes: 0,
                        liveViews: 0, hasMore: false, loadMs: nil, loadSource: nil, memoryMB: "—"
                    )
                }
                return Self.conversationSizeSnapshot(for: model)
            },
            logPath: { [weak model] in model?.sessionLogPath },
            sessionAddress: { [weak model] in model?.sessionAddress ?? "" }
        )
    }

    @MainActor
    func buildReport(for model: ConnectionModel) -> String {
        captureSample(for: model)
        let s = Self.conversationSizeSnapshot(for: model)
        let hasSession = !model.currentConversationTitle.isEmpty
        let counts = Self.sendCounts(in: model)
        let breakdown = Self.memoryBreakdown()
        let images = ImageMemory.shared.stats()
        let kept = providers?.retainedStats() ?? (0, 0, 0, 0)

        var sections: [DiagnosticsReport.Section] = []
        sections.append(.init("Connection", [
            ("State", model.connection.isConnected ? "connected" : "disconnected"),
            ("Server", URL(string: model.connection.serverAddress)?.host?.isEmpty == false
                ? DSHURL.redactedAddress(model.connection.serverAddress)
                : DiagnosticsReport.missing),
            ("Live", model.liveConnection.reportLabel),
            ("Demo mode", model.demo.isDemoMode ? "yes" : "no")
        ]))
        sections.append(.init("Session", hasSession ? [
            ("Title", s.title),
            ("Messages", "\(s.messages)  (user \(s.userMessages) / assistant \(s.assistantMessages) / pending \(s.pendingMessages))"),
            ("Steps", "\(s.steps)  (unfinished \(s.unfinishedSteps) / error \(s.errorSteps) / groups \(s.stepGroups))"),
            ("Timeline", "\(s.timelineRows) rows · failed turns \(s.failures)"),
            ("Has more", s.hasMore ? "yes" : "no"),
            ("Load", s.loadMs.map { "\($0) ms via \(s.loadSource ?? "unknown")" } ?? DiagnosticsReport.missing)
        ] : [("Title", DiagnosticsReport.missing)]))

        if var trace = model.activeConversation?.openTrace {
            trace.observeMemory(mb: breakdown.footprintMB)
            model.activeConversation?.openTrace = trace
            sections.append(.init("Transition", trace.reportRows()))
        }

        let traces = HTTPTrace.shared.snapshot().suffix(10)
        sections.append(.init("HTTP", traces.isEmpty ? [("Recent", DiagnosticsReport.missing)] :
            traces.map { record in
                (HTTPTrace.clock.string(from: record.at), HTTPTrace.line(record))
            }))

        let deviceToken = ConnectionVault.loadDeviceToken(for: model.connection.serverAddress)
        let cookieCount = URL(string: model.connection.serverAddress)
            .flatMap { HTTPCookieStorage.shared.cookies(for: $0) }?.count ?? 0
        sections.append(.init("Credentials", [
            ("Device token", deviceToken == nil ? "none" : "present(\(deviceToken!.count))"),
            ("Auth cookies", "\(cookieCount)"),
            ("Vault key", ConnectionVault.debugVaultKey(for: model.connection.serverAddress))
        ]))

        sections.append(.init("Storage", [
            ("Message text", DiagnosticsReport.bytes(s.messageBytes)),
            ("Step results", DiagnosticsReport.bytes(s.stepBytes)),
            ("Images", "\(s.images) refs · cache \(s.cachedImages) / \(DiagnosticsReport.bytes(s.cachedImageBytes))"),
            ("Live views", "\(s.liveViews)")
        ]))
        sections.append(.init("Memory", [
            ("Footprint", "\(breakdown.footprintMB) MB"),
            ("Compressed", "\(breakdown.compressedMB) MB"),
            ("Images held", "\(images.count) / \(DiagnosticsReport.bytes(images.bytes))"),
            ("Retained", "\(kept.0) sessions · \(kept.1) msgs · text \(DiagnosticsReport.bytes(kept.2))")
        ]))
        sections.append(.init("Outbox", [
            ("Counts", "pending \(counts.pending) · queued \(counts.queued) · failed \(counts.failed)"),
            ("Flushing", model.outbox.flushInFlight ? "yes" : "no")
        ]))

        if let conversation = model.activeConversation {
            let summary = DiagnosticsMetricsPolicy.summarizeLiveSignal(
                frameTimes: conversation.recentFrameTimes,
                lastFrameAt: conversation.lastLiveFrameAt,
                now: Date()
            )
            sections.append(.init("Live Signal", DiagnosticsMetricsPolicy.liveSignalRows(from: summary)))
        }

        let events = samples.map { sample in
            DiagnosticsReport.eventLine(
                at: sample.at,
                text: "mem \(sample.memoryMB)MB · pending \(sample.pending) · queued \(sample.queued) · failed \(sample.failed) · net \(sample.network)"
            )
        }
        let notes = [
            "Footprint is phys_footprint for the whole process, not the conversation's text size.",
            "Step count is not row count — the UI draws one row per step group.",
            "Live views should return to 0 after leaving a conversation."
        ]
        return DiagnosticsReport.render(.init(
            header: .init(
                generated: Date(),
                appVersion: AppInfo.version,
                build: AppInfo.build,
                device: AppInfo.deviceModel,
                system: AppInfo.systemVersion,
                locale: AppInfo.localeIdentifier
            ),
            sections: sections,
            events: events,
            notes: notes
        ))
    }

    func beginVisit(reusedMessages: Int, model: ConnectionModel) {
        beginVisit(reusedMessages: reusedMessages, memoryMB: Int(Self.memoryFootprintMB().rounded()))
        captureSample(for: model)
    }

    func finishVisit(leaveMs: Int, model: ConnectionModel) {
        guard let visitIndex = finishVisit(leaveMs: leaveMs, memoryMB: Int(Self.memoryFootprintMB().rounded())) else { return }
        captureSample(for: model)
        Task { @MainActor [weak self, weak model] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, let model, model.visibleSessionId == nil else { return }
            self.setViewsAfterLeave(visitIndex: visitIndex, views: ConversationViewLifetime.liveCount)
        }
    }

    func startSampler(for model: ConnectionModel) {
        startSampler { [weak self, weak model] in
            guard let self, let model else { return }
            self.captureSample(for: model)
        }
    }

    func captureSample(for model: ConnectionModel, enterMs: Int? = nil) {
        capture(enterMs: enterMs)
        model.hostStore.syncProbeMirror()
        reportTelemetry(for: model)
    }

    func noteLoadFinished(source: String, conversation: ConversationState, model: ConnectionModel) {
        guard conversation.loadTimingPending, let started = conversation.loadStartedAt else { return }
        conversation.loadTimingPending = false
        let now = Date()
        let ms = Int(now.timeIntervalSince(started) * 1000)
        conversation.lastLoadMs = ms
        conversation.lastLoadSource = source
        conversation.openTrace?.markSettled(source: source, at: now)
        conversation.openTrace?.observeMemory(mb: Int(Self.memoryFootprintMB().rounded()))
        record("会话加载 \(ms) ms source=\(source) 消息=\(conversation.messages.count) 过程=\(conversation.steps.count)")
        captureSample(for: model, enterMs: ms)
        setEnterMsForOpenVisit(ms)
    }

    func reportTelemetry(for model: ConnectionModel) {
        let base = model.connection.serverAddress.isEmpty ? nil : URL(string: model.connection.serverAddress)
        let entries = model.outboxEntries
        let stats = frameStats()
        let payload: [String: Any] = [
            "phase": "sample",
            "liveState": networkLabel(for: model.liveConnection),
            "connected": model.connection.isConnected,
            "pending": entries.count,
            "queued": entries.filter(\.heldOffline).count,
            "failed": entries.filter(\.sendFailed).count,
            "memoryMB": Self.memoryFootprintMB(),
            "hasVisibleSession": model.visibleSessionId != nil,
            "probes": Self.probeSnapshot(for: model),
            "probeNetwork": Self.probeNetworkLabel(for: model),
            "testMode": onMainSync { model.hostStore.probeRunner.testMode },
            "visibleSessionId": model.visibleSessionId ?? "",
            "appActive": model.isAppActive,
            "alertsEnabled": model.completionAlertsEnabled,
            "renderMs": DiagnosticsMetricsPolicy.roundOneDecimal(lastRenderMs),
            "renderMsgCount": lastRenderMessageCount,
            "rawMsgCount": lastRawMessageCount,
            "mergedMsgCount": lastMergedMessageCount,
            "hasMoreOlder": model.hasMoreOlder,
            "olderLoadAttempts": model.activeConversation?.olderLoadAttempts ?? 0,
            "olderLoadResult": model.activeConversation?.olderLoadLastResult ?? "",
            "msgCount": model.messages.count,
            "renderStepGroups": lastRenderStepGroupCount,
            "renderMode": DiagnosticsMetricsPolicy.renderModeLabel(showToolProcess: model.showToolProcess),
            "slowFrameRatio": stats.ratio,
            "frameIntervalMs": stats.intervalMs
        ]
        TelemetryReporter.report(payload, to: base)
    }

    // MARK: - 辅助统计

    static func sendCounts(in model: ConnectionModel) -> (pending: Int, queued: Int, failed: Int) {
        var pending = 0
        var queued = 0
        var failed = 0
        for message in model.messages where message.isPending {
            switch model.pendingSendState(for: message) {
            case .failed: failed += 1
            case .queued: queued += 1
            case .sending, .none: pending += 1
            case .acked: break
            }
        }
        return (pending, queued, failed)
    }

    static func conversationSizeSnapshot(for model: ConnectionModel) -> ConversationSizeSnapshot {
        let user = model.messages.filter(\.isUser).count
        return ConversationSizeSnapshot(
            title: model.currentConversationTitle,
            messages: model.messages.count,
            userMessages: user,
            assistantMessages: model.messages.count - user,
            pendingMessages: model.messages.filter(\.isPending).count,
            steps: model.steps.count,
            unfinishedSteps: model.steps.filter { !$0.finished }.count,
            errorSteps: model.steps.filter(\.isError).count,
            stepGroups: model.stepGroups.count,
            failures: model.turnFailures.count,
            timelineRows: model.messages.count + model.stepGroups.count + model.turnFailures.count,
            messageBytes: model.messages.reduce(0) { $0 + $1.text.utf8.count },
            stepBytes: model.steps.reduce(0) { $0 + $1.resultText.utf8.count + $1.detail.utf8.count },
            images: model.messages.reduce(0) { $0 + $1.images.count + $1.localImages.count }
                + model.steps.reduce(0) { $0 + $1.images.count },
            cachedImages: ImageMemory.shared.stats().count,
            cachedImageBytes: ImageMemory.shared.stats().bytes,
            liveViews: ConversationViewLifetime.liveCount,
            hasMore: model.hasMoreOlder,
            loadMs: model.activeConversation?.lastLoadMs,
            loadSource: model.activeConversation?.lastLoadSource,
            memoryMB: String(format: "%.1f", Self.memoryFootprintMB())
        )
    }

    private static func probeNetworkLabel(for model: ConnectionModel) -> String {
        onMainSync {
            switch model.hostStore.probeRunner.networkClass {
            case .wifi: return "wifi"
            case .cellular: return "cellular"
            case .other: return "other"
            }
        }
    }

    private static func probeSnapshot(for model: ConnectionModel) -> [[String: Any]] {
        onMainSync {
            let runner = model.hostStore.probeRunner
            return model.hostStore.savedEndpoints.map { endpoint in
                var row: [String: Any] = [
                    "address": endpoint.address,
                    "isCurrent": endpoint.address == model.connection.serverAddress
                ]
                switch runner.results[endpoint.address] {
                case .reachable(let rtt):
                    row["ok"] = true
                    if let rtt { row["rttMs"] = rtt }
                case .unreachable:
                    row["ok"] = false
                case .none:
                    row["ok"] = false
                    row["pending"] = true
                }
                if let err = runner.lastErrors[endpoint.address] { row["error"] = err }
                return row
            }
        }
    }
}
