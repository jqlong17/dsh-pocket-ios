// LayoutLoopProbe
//
// App 侧的接线：只在 DEBUG 生效，Release 下 tick 是内联空函数（零成本）。
// 命中回路时写一条 diag 日志（真机可回溯），并打一条 console fault。
//
// 用法：在「测量并写回状态」的地方调用 LayoutLoopProbe.tick("conversation-height")。

import Foundation
import DSHKit
import os

enum LayoutLoopProbe {
    #if DEBUG
    private static var guardLoop = LayoutLoopGuard()
    private static let lock = NSLock()
    /// 每个名字每 30 秒最多写一次日志，避免刷爆 diag.log
    private static var lastLogged: [String: TimeInterval] = [:]
    #endif

    @inline(__always)
    static func tick(_ name: String) {
        #if DEBUG
        let now = Date().timeIntervalSince1970
        lock.lock()
        let tripped = guardLoop.tick(name, now: now)
        var shouldLog = false
        if tripped {
            let last = lastLogged[name] ?? 0
            if now - last > 30 {
                lastLogged[name] = now
                shouldLog = true
            }
        }
        lock.unlock()
        if shouldLog {
            DiagFileLog.log("layout-loop: \(name) 超过阈值 \(guardLoop.limit)/s")
            #if canImport(os)
            os_log(.fault, "layout-loop: %{public}@ 超过阈值", name)
            #endif
        }
        #endif
    }
}
