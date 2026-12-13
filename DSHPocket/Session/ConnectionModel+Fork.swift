// ConnectionModel+Fork
//
// 会话分叉：把当前会话（或某条消息之前）复制成一个新会话，原会话不受影响。
// DSH 侧接口：`session/fork`，请求 { sessionId, atSeq? }，返回 { sessionId }。
// 不传 atSeq = 从「最近一个已完成的 turn」分叉（长按列表时用这个）。

import Foundation

extension ConnectionModel {
    /// 分叉会话；成功返回新会话（已插入列表顶部），失败返回 nil 并给出提示。
    @MainActor
    @discardableResult
    func forkSession(_ session: PocketSession, atSeq: Int? = nil) async -> PocketSession? {
        if demo.isDemoMode {
            let child = PocketSession(
                sessionId: "demo-fork-\(Int(Date().timeIntervalSince1970))",
                updatedAt: Date().timeIntervalSince1970 * 1000,
                running: false, blank: false,
                title: (session.title ?? "会话") + "（分叉）",
                cwd: session.cwd, origin: session.origin,
                parentSessionId: session.sessionId
            )
            sessionStore.sessions.insert(child, at: 0)
            sessionStore.navigationPath = [child]
            return child
        }

        do {
            var request: [String: Any] = ["sessionId": session.sessionId]
            if let atSeq { request["atSeq"] = atSeq }
            let value = try await rpcClient.rpcAdapted("session/fork", args: ["request": request])
            guard let newId = value["sessionId"] as? String, !newId.isEmpty else {
                reportActionError(L10n.t("分叉失败：返回里没有新会话"))
                return nil
            }
            await loadSessions(silently: true)
            if let child = sessionStore.sessions.first(where: { $0.sessionId == newId }) {
                sessionStore.navigationPath = [child]
                return child
            }
            // 列表还没刷到：造一个占位，进页面后由历史加载补全。
            let child = PocketSession(
                sessionId: newId, updatedAt: Date().timeIntervalSince1970 * 1000,
                running: false, blank: true,
                title: (session.title ?? L10n.t("会话")) + L10n.t("（分叉）"),
                cwd: session.cwd, origin: session.origin,
                parentSessionId: session.sessionId
            )
            sessionStore.sessions.insert(child, at: 0)
            sessionStore.navigationPath = [child]
            return child
        } catch {
            reportActionError(L10n.t("分叉失败：") + error.localizedDescription)
            return nil
        }
    }
}
