import Foundation
import Observation
import DSHKit

/// 异步的「从会话生成记忆」任务中心。
///
/// 为什么放全局单例：生成要几十秒，用户点完就应该能关掉弹窗、去别的页面；
/// 记忆页要能看到进行中的任务并停止。任务只活在内存里，App 重启就没了。
@MainActor
@Observable
final class MemoryGenerationCenter {
    static let shared = MemoryGenerationCenter()

    struct Job: Identifiable {
        let id = UUID()
        let sessionId: String
        let title: String
        let scope: MemoryScopeChoice
        let startedAt: Date
        var status: Status
        var candidates: [String]
        var error: String?

        enum Status {
            case running
            case done
            case failed
        }
    }

    private(set) var jobs: [Job] = []
    private var handles: [UUID: Task<Void, Never>] = [:]

    private init() {}

    func start(session: PocketSession, scope: MemoryScopeChoice,
               messages: [[String: String]], apiScope: String,
               targetPath: String?, targetSessionId: String?, client: DSHClient) {
        let job = Job(sessionId: session.sessionId, title: session.displayTitle,
                      scope: scope, startedAt: Date(), status: .running,
                      candidates: [], error: nil)
        jobs.insert(job, at: 0)
        handles[job.id] = Task { [weak self] in
            do {
                let candidates = try await client.generateMemories(
                    sessionId: session.sessionId,
                    messages: messages,
                    scope: apiScope,
                    path: targetPath,
                    scopeSessionId: targetSessionId
                )
                guard !Task.isCancelled else {
                    await MainActor.run { self?.remove(job.id) }
                    return
                }
                await MainActor.run {
                    guard let self, let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.jobs[index].candidates = candidates
                    if candidates.isEmpty {
                        self.jobs[index].status = .failed
                        self.jobs[index].error = L10n.t("没有提取到值得记住的内容")
                    } else {
                        self.jobs[index].status = .done
                    }
                    self.handles[job.id] = nil
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    let cancelled = Task.isCancelled || (error as? URLError)?.code == .cancelled
                    if cancelled {
                        self.remove(job.id)
                        return
                    }
                    if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                        self.jobs[index].status = .failed
                        self.jobs[index].error = error.localizedDescription
                        self.handles[job.id] = nil
                    }
                }
            }
        }
    }

    func cancel(_ id: UUID) {
        handles[id]?.cancel()
        remove(id)
    }

    func dismiss(_ id: UUID) {
        handles[id]?.cancel()
        remove(id)
    }

    private func remove(_ id: UUID) {
        handles[id] = nil
        jobs.removeAll { $0.id == id }
    }
}
