// OutboxCoordinator

import Foundation
import DSHKit
import Observation

/// 发件箱的唯一真相：未确认正文、断网标记、补发进度。
///
/// 边界（spec/12）：
/// - 只持有「还没被服务端确认的发送」和它们的磁盘副本；
/// - 不发网络、不改会话气泡。补发、重试、把标记灌进会话，仍由 ConnectionModel 编排，
///   通过本类型读写条目。这样「改发送不会碰到连接」才成立。
/// - 图片本体在 `OutboxImageStore`，这里只记附件元数据；确认或取消时一并回收磁盘。
@Observable
final class OutboxCoordinator {
    static let defaultsKey = "dsh-pocket.send-outbox"

    /// 未确认条目。服务端历史确认前不得删除（见 `OutboxRetentionPolicy`）。
    ///
    /// `didSet` 里清 `flushNote`：补发提示是**上一次补发的快照**，
    /// 条目一旦被确认/撤回，那句「剩余 N 条仍在手机上」就已经过期了。
    /// 不清的话会出现「诊断页 pending=0，但输入框上写着剩余 1 条」的自相矛盾。
    private(set) var entries: [OutboxEntry] = [] {
        didSet {
            if entries.count != oldValue.count { flushNote = nil }
        }
    }
    private(set) var loaded = false
    /// 补发进行中。防止列表刷新和实时流恢复同时补发同一批。
    var flushInFlight = false
    /// 输入栏上方的进度文案；全部补完由调用方清空。
    var flushNote: String?

    /// 发送中态、当前在途任务与撤销恢复缓存（原散落在 ConnectionModel 上）。
    var isSending = false
    @ObservationIgnored var sendTask: Task<Void, Never>?
    var pendingSendID: String?
    var pendingSendRpcId: String?
    var cancelledDraft = ""
    var cancelledImages: [PocketDraftImage] = []
    /// 引用一条消息后递增，用于让输入框自动聚焦。
    var focusComposerTick = 0
    /// 输入框上方显示的"正在引用"状态；发送时转成 DSH 原生 Markdown 引用块。
    var pendingQuote: PendingQuote?

    func beginSending(pendingId: String, rpcId: String?, draft: String, images: [PocketDraftImage]) {
        pendingSendID = pendingId
        pendingSendRpcId = rpcId
        cancelledDraft = draft
        cancelledImages = images
        isSending = true
    }

    func finishSending(clearRpcId: Bool = true) {
        isSending = false
        pendingSendID = nil
        if clearRpcId { pendingSendRpcId = nil }
        cancelledDraft = ""
        cancelledImages = []
    }

    func clearTracking(messageId: String, rpcId: String) {
        if pendingSendID == messageId { pendingSendID = nil }
        if pendingSendRpcId?.lowercased() == rpcId.lowercased() { pendingSendRpcId = nil }
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([OutboxEntry].self, from: data) else { return }
        // 不按时间删除。断网暂存和未确认正文一直留到服务端历史确认。
        // 附件元数据必须带上：重启后补发还要读磁盘上的图（曾经漏掉，重启即丢图）。
        entries = decoded.map {
            OutboxEntry(id: $0.id.lowercased(), sessionId: $0.sessionId,
                        text: $0.text, createdAt: $0.createdAt,
                        heldOffline: $0.heldOffline, sendFailed: $0.sendFailed,
                        accepted: $0.accepted, attachments: $0.attachments,
                        autoRetried: $0.autoRetried)
        }
        persist()
    }

    func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    func append(_ entry: OutboxEntry) {
        loadIfNeeded()
        entries.append(entry)
        persist()
    }

    @discardableResult
    func update(rpcId: String, _ change: (inout OutboxEntry) -> OutboxEntry?) -> Bool {
        loadIfNeeded()
        let id = rpcId.lowercased()
        guard let index = entries.firstIndex(where: { $0.id.lowercased() == id }) else { return false }
        var entry = entries[index]
        guard let updated = change(&entry) else { return false }
        entries[index] = updated
        persist()
        return true
    }

    /// 删条目并回收图片目录。返回实际删掉的条数。
    @discardableResult
    func remove(rpcIds: Set<String>, deleteImages: Bool = true) -> Int {
        guard !rpcIds.isEmpty else { return 0 }
        loadIfNeeded()
        let ids = Set(rpcIds.map { $0.lowercased() })
        let before = entries.count
        entries.removeAll { ids.contains($0.id.lowercased()) }
        let removed = before - entries.count
        if removed > 0 {
            persist()
            if deleteImages { ids.forEach(OutboxImageStore.delete(rpcId:)) }
        }
        return removed
    }

    /// 连接恢复后要补发的条目：断网暂存 + 首次失败的。
    func resendCandidates() -> [OutboxEntry] {
        loadIfNeeded()
        return entries.filter {
            SendRetryPolicy.shouldAutoResend(heldOffline: $0.heldOffline,
                                             sendFailed: $0.sendFailed,
                                             accepted: $0.accepted,
                                             autoRetried: $0.autoRetried)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    /// 标记「已经自动重试过」，避免永久失败的消息每轮连接都重试。
    func markAutoRetried(rpcId: String) {
        update(rpcId: rpcId) { entry in
            guard !entry.autoRetried else { return nil }
            entry.autoRetried = true
            return entry
        }
    }

    func contains(rpcId: String, where matches: (OutboxEntry) -> Bool) -> Bool {
        let id = rpcId.lowercased()
        return entries.contains { $0.id.lowercased() == id && matches($0) }
    }

    func entry(rpcId: String) -> OutboxEntry? {
        let id = rpcId.lowercased()
        return entries.first { $0.id.lowercased() == id }
    }

    @MainActor
    func add(
        sessionId: String,
        rpcId: String,
        text: String,
        images: [PocketDraftImage] = [],
        recordDiagnostic: (String) -> Void
    ) {
        guard !text.isEmpty || !images.isEmpty else { return }
        var stored: [OutboxAttachment] = []
        if !images.isEmpty {
            let bytes = images.reduce(0) { $0 + $1.data.count }
            let withinMessage = OutboxAttachmentPolicy.canHold(imageCount: images.count, totalBytes: bytes)
            let withinBudget = OutboxAttachmentPolicy.fits(currentTotalBytes: OutboxImageStore.totalBytes(), adding: bytes)
            if withinMessage && withinBudget {
                stored = OutboxImageStore.save(images, rpcId: rpcId)
            } else {
                recordDiagnostic("图片未排队：超出暂存上限（\(images.count) 张 / \(bytes) 字节）")
            }
        }
        append(OutboxEntry(
            id: rpcId.lowercased(),
            sessionId: sessionId,
            text: text,
            createdAt: Date().timeIntervalSince1970,
            attachments: stored
        ))
    }

    @MainActor
    func applyTransition(_ event: SendTransitionPolicy.EntryTransition, rpcId: String) {
        update(rpcId: rpcId) { entry in
            let current = SendTransitionPolicy.EntryFlags(
                heldOffline: entry.heldOffline,
                sendFailed: entry.sendFailed,
                accepted: entry.accepted
            )
            guard let next = SendTransitionPolicy.transition(current, event: event) else { return nil }
            entry.heldOffline = next.heldOffline
            entry.sendFailed = next.sendFailed
            entry.accepted = next.accepted
            return entry
        }
    }

    @MainActor
    func applyFlags(to conversation: ConversationState, sessionId: String) {
        loadIfNeeded()
        for entry in entries where entry.sessionId == sessionId {
            let id = entry.id.lowercased()
            if entry.heldOffline { conversation.queuedRpcIds.insert(id) }
            if entry.sendFailed { conversation.failedRpcIds.insert(id) }
            if entry.accepted { conversation.ackedRpcIds.insert(id) }
        }
    }
}
