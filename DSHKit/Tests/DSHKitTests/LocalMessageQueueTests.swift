import Foundation
import Testing
@testable import DSHKit

@Suite("LocalMessageQueue")
struct LocalMessageQueueTests {

    @Test("LMQ01: 繁忙期按用户偏好决定本地排队或立即插话，空闲期一律直接发送")
    func submitActionResolution() {
        #expect(LocalMessageQueue.resolveSubmitAction(isTurnRunning: false, preference: .queue) == .sendImmediately(.queue))
        #expect(LocalMessageQueue.resolveSubmitAction(isTurnRunning: false, preference: .steer) == .sendImmediately(.queue))
        #expect(LocalMessageQueue.resolveSubmitAction(isTurnRunning: true, preference: .queue) == .enqueueLocally)
        #expect(LocalMessageQueue.resolveSubmitAction(isTurnRunning: true, preference: .steer) == .sendImmediately(.steer))
    }

    @Test("LMQ02: 按会话隔离 FIFO 入队与出队")
    func fifoPerSessionIsolation() {
        var queue = LocalMessageQueue()
        let first = LocalQueuedMessageItem(id: "q1", sessionId: "s1", text: "第一条", imageCount: 0)
        let second = LocalQueuedMessageItem(id: "q2", sessionId: "s1", text: "第二条", imageCount: 1)
        let other = LocalQueuedMessageItem(id: "q3", sessionId: "s2", text: "其他会话", imageCount: 0)

        queue.enqueue(first)
        queue.enqueue(second)
        queue.enqueue(other)

        #expect(queue.count(forSessionId: "s1") == 2)
        #expect(queue.count(forSessionId: "s2") == 1)
        #expect(queue.items(forSessionId: "s1").map(\.id) == ["q1", "q2"])

        #expect(queue.popNext(forSessionId: "s1")?.id == "q1")
        #expect(queue.popNext(forSessionId: "s1")?.id == "q2")
        #expect(queue.popNext(forSessionId: "s1") == nil)
        #expect(queue.count(forSessionId: "s2") == 1)
    }

    @Test("LMQ03: 回填编辑、立即发送、删除与清空均保持队列一致")
    func editImmediateRemoveAndClear() {
        var queue = LocalMessageQueue()
        let a = LocalQueuedMessageItem(id: "a", sessionId: "s1", text: "A", imageCount: 0)
        let b = LocalQueuedMessageItem(id: "b", sessionId: "s1", text: "B", imageCount: 2)
        let c = LocalQueuedMessageItem(id: "c", sessionId: "s1", text: "C", imageCount: 0)

        queue.enqueue(a)
        queue.enqueue(b)
        queue.enqueue(c)

        let recalled = queue.takeForEdit(id: "b", sessionId: "s1")
        #expect(recalled == b)
        #expect(queue.items(forSessionId: "s1").map(\.id) == ["a", "c"])

        let immediate = queue.takeForImmediateSend(id: "c", sessionId: "s1")
        #expect(immediate == c)
        #expect(queue.items(forSessionId: "s1").map(\.id) == ["a"])

        #expect(queue.takeForEdit(id: "missing", sessionId: "s1") == nil)
        queue.remove(id: "a", sessionId: "s1")
        #expect(queue.count(forSessionId: "s1") == 0)

        queue.enqueue(a)
        queue.clear(forSessionId: "s1")
        #expect(queue.items(forSessionId: "s1").isEmpty)
    }
}
