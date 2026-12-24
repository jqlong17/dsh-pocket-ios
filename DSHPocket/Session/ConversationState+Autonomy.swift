// ConversationState+Autonomy：单会话自治能力（过程步骤、回合生命周期、就地选字定位、按 turn 合并）
//
// 让每条 ConversationState 自己管自己的消息/步骤/选字/失败状态，彻底消除跨会话串读。

import UIKit
import DSHKit

extension ConversationState {
    // MARK: - 就地文本选择与长按命中

    @MainActor
    func beginMessageSelection(_ messageId: String) {
        if pendingPressMessageId != messageId {
            messageSelectionRawOffset = nil
            messagePressWindowPoint = nil
        }
        selectingMessageId = messageId
    }

    func rawOffset(forMessage id: String, windowPoint: CGPoint, recordDiagnostic: (String) -> Void) -> Int? {
        guard let message = messages.first(where: { $0.id == id }),
              let frames = messageRunFrames[id], !frames.isEmpty else {
            recordDiagnostic("定位失败：没有 run frame")
            return nil
        }
        guard let run = frames.first(where: { $0.frame.contains(windowPoint) }), run.frame.width > 1 else {
            let rects = frames.map { "(\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width))x\(Int($0.frame.height)))" }
            recordDiagnostic("定位失败：点 \(Int(windowPoint.x)),\(Int(windowPoint.y)) 不在 run 内 \(rects)")
            return nil
        }
        let local = CGPoint(x: windowPoint.x - run.frame.minX, y: windowPoint.y - run.frame.minY)

        let probe = UITextView()
        probe.font = UIFont.preferredFont(forTextStyle: .body)
        probe.textContainerInset = .zero
        probe.textContainer.lineFragmentPadding = 0
        probe.isScrollEnabled = false
        probe.text = run.plainText
        probe.frame = CGRect(origin: .zero, size: CGSize(width: run.frame.width, height: 20000))
        probe.layoutIfNeeded()
        guard let position = probe.closestPosition(to: local) else { return nil }
        let index = probe.offset(from: probe.beginningOfDocument, to: position)

        var offset = 0
        for line in run.plainText.components(separatedBy: "\n") {
            if index <= offset + line.count {
                var candidate = line.trimmingCharacters(in: .whitespaces)
                while let first = candidate.first, "•▍-*> \t".contains(first) {
                    candidate.removeFirst()
                }
                candidate = candidate.trimmingCharacters(in: .whitespaces)
                guard candidate.count >= 3 else { return nil }
                guard let range = message.text.range(of: String(candidate.prefix(12))) else {
                    recordDiagnostic("定位失败：行首在原文找不到「\(candidate.prefix(16))」")
                    return nil
                }
                return message.text.distance(from: message.text.startIndex, to: range.lowerBound)
            }
            offset += line.count + 1
        }
        return nil
    }

    @MainActor
    func handleMessageLongPress(
        at windowPoint: CGPoint,
        rowID: String? = nil,
        rowWindowFrame: CGRect? = nil,
        recordDiagnostic: (String) -> Void
    ) {
        let hitId: String
        let hitFrame: CGRect
        if let rowID, messages.contains(where: { $0.id == rowID }) {
            hitId = rowID
            hitFrame = rowWindowFrame ?? messageFrames[rowID] ?? CGRect(origin: windowPoint, size: .zero)
        } else if let hit = messageFrames.first(where: { $0.value.contains(windowPoint) }) {
            hitId = hit.key
            hitFrame = hit.value
        } else {
            return
        }
        guard selectingMessageId != hitId else { return }
        messagePressPoint = CGPoint(x: max(0, windowPoint.x - hitFrame.minX),
                                    y: max(0, windowPoint.y - hitFrame.minY))
        messagePressWindowPoint = windowPoint
        messageRenderedHeight = hitFrame.height
        messageSelectionRawOffset = rawOffset(forMessage: hitId, windowPoint: windowPoint, recordDiagnostic: recordDiagnostic)
        pendingPressMessageId = hitId
        beginMessageSelection(hitId)
        let offsetText = messageSelectionRawOffset.map { "\($0)" } ?? "nil"
        let total = messages.first(where: { $0.id == hitId })?.text.count ?? 0
        let runs = messageRunFrames[hitId]?.count ?? -1
        recordDiagnostic("长按消息进入选择：y=\(Int(messagePressPoint?.y ?? 0))/h\(Int(messageRenderedHeight)) offset=\(offsetText)/\(total) runs=\(runs)")
    }

    // MARK: - 过程步骤与回合生命周期

    @MainActor
    func applyToolCall(sequence: Int, turn: Int, callId: String, name: String, detail: String, recordDiagnostic: (String) -> Void) {
        if !steps.contains(where: { $0.id == callId }) {
            steps.append(PocketStep(id: callId, sequence: sequence, turn: turn, number: 0, name: name, detail: detail))
            steps.sort { $0.sequence < $1.sequence }
            recordDiagnostic("过程：\(name)\(detail.isEmpty ? "" : "（\(detail)）")")
        }
    }

    @MainActor
    func applyToolResult(callId: String, text: String, isError: Bool, images: [DSHImageRef], storeBodies: Bool, recordDiagnostic: (String) -> Void) {
        guard let index = steps.firstIndex(where: { $0.id == callId }) else { return }
        steps[index].isError = isError
        steps[index].finished = true
        guard storeBodies else { return }
        steps[index].resultText = text
        steps[index].detailsLoaded = true
        if !images.isEmpty {
            recordDiagnostic("工具结果包含图片：\(images.count) 张")
            steps[index].images = images.map {
                PocketImageRef(
                    attachmentId: $0.attachmentId,
                    mediaType: $0.mediaType,
                    bytes: $0.bytes ?? 0,
                    width: $0.width,
                    height: $0.height,
                    name: $0.name
                )
            }
        }
    }

    @MainActor
    func applyTurnStart(sequence: Int, turn: Int) -> Bool {
        if !turnStarts.contains(sequence) { turnStarts.append(sequence) }
        let shouldActivate = TurnLifecyclePolicy.shouldActivateTurn(
            sequence: sequence,
            turn: turn,
            endedTurns: endedTurnNumbers,
            turnEndSequences: turnEnds
        )
        if shouldActivate {
            isTurnRunning = true
            if turnStartedAt == nil { turnStartedAt = Date() }
        }
        return shouldActivate
    }

    @MainActor
    func recordTurnFailure(sequence: Int, failure: DSHTurnFailure?) {
        if !turnEnds.contains(sequence) { turnEnds.append(sequence) }
        isTurnRunning = false
        turnStartedAt = nil
        guard let failure else { return }
        guard !turnFailures.contains(where: { $0.sequence == sequence }) else { return }
        turnFailures.append(TurnFailureNotice(sequence: sequence, message: failure.message, code: failure.code))
        turnFailures.sort { $0.sequence < $1.sequence }
    }

    @MainActor
    @discardableResult
    func markUnfinishedStepsEnded(turn: Int) -> Bool {
        var changed = false
        for index in steps.indices where !steps[index].finished {
            guard turn == 0 || steps[index].turn == turn else { continue }
            steps[index].finished = true
            changed = true
        }
        return changed
    }

    @MainActor
    func dropProcessDetails(for group: PocketStepGroup) {
        let ids = Set(group.steps.map(\.id))
        for index in steps.indices where ids.contains(steps[index].id) {
            steps[index].resultText = ""
            steps[index].images = []
            steps[index].detailsLoaded = false
        }
    }

    /// 把同一个 turn 里连续的助手消息合并成一条（用户消息与待发消息永不参与合并）。
    static func mergeByTurn(_ messages: [PocketMessage]) -> [PocketMessage] {
        var result: [PocketMessage] = []
        var buffer: [PocketMessage] = []
        var bufferTurn: Int?

        func flush() {
            guard let first = buffer.first else { return }
            if buffer.count == 1 {
                result.append(first)
            } else {
                let merged = PocketMessage(
                    sequence: first.sequence,
                    kind: first.kind,
                    text: buffer.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                    isUser: false,
                    rpcId: nil,
                    images: buffer.flatMap(\.images),
                    turn: bufferTurn
                )
                result.append(merged)
            }
            buffer.removeAll()
            bufferTurn = nil
        }

        for message in messages {
            guard !message.isUser, !message.isPending, let turn = message.turn else {
                flush()
                result.append(message)
                continue
            }
            if bufferTurn == turn {
                buffer.append(message)
            } else {
                flush()
                buffer = [message]
                bufferTurn = turn
            }
        }
        flush()
        return result
    }
}
