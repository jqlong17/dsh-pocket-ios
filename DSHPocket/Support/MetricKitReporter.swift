// MetricKitReporter

import DSHKit
import Foundation
import MetricKit

/// 用系统自带的 MetricKit 收集崩溃/指标摘要，写进本机 diag.log。
///
/// 为什么用它（2026-11-27）：1.1.0 有 212 次线上崩溃，我们只能靠推测（`assumeIsolated` trap）
/// 才知道原因 —— 因为没有崩溃上报。MetricKit 是 Apple 提供的系统能力：
/// · 不需要任何第三方 SDK，隐私声明仍是「无第三方 SDK」
/// · 诊断只在本机生成，我们只写本地文件，不上传、不关联身份
/// · 崩溃诊断会在 App 下次启动时投递（通常一天内）
final class MetricKitReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricKitReporter()

    /// 启动即注册订阅。必须在主线程调用（App init 满足）。
    static func start() {
        MetricKitManagerWrapper.start()
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let crashes = (payload.crashDiagnostics ?? []).map { diagnostic in
                CrashSummary.Crash(
                    exceptionType: diagnostic.exceptionType?.intValue,
                    signal: diagnostic.signal?.intValue,
                    terminationReason: diagnostic.terminationReason,
                    topFrames: MetricKitReporter.frames(from: diagnostic.callStackTree)
                )
            }
            if !crashes.isEmpty {
                CrashSummary.format(crashes).forEach { DiagFileLog.log("metrickit \($0)") }
            }
            let hangs = payload.hangDiagnostics?.count ?? 0
            if hangs > 0 {
                DiagFileLog.log("metrickit hangs=\(hangs)")
            }
        }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let launchHistogram = payload.applicationLaunchMetrics?.histogrammedTimeToFirstDraw
            let launch = (launchHistogram?.totalBucketCount ?? 0) > 0 ? Self.averageBucket(of: launchHistogram) : nil
            let memory = payload.memoryMetrics?.peakMemoryUsage
            let hangHistogram = payload.applicationResponsivenessMetrics?.histogrammedApplicationHangTime
            let hang = (hangHistogram?.totalBucketCount ?? 0) > 0 ? Self.averageBucket(of: hangHistogram) : nil
            DiagFileLog.log("metrickit " + CrashSummary.metricsLine(
                launchSeconds: launch.map { $0 / 1000 },
                memoryPeakMB: memory.map { $0.converted(to: .megabytes).value },
                hangSeconds: hang.map { $0 / 1000 }
            ))
        }
    }

    /// MXHistogram 没有「取某个百分位」的公开 API：用「桶中点 × 计数」算加权平均，
    /// 足够回答「启动慢不慢、有没有卡顿」，不追求分位数精确。
    private static func averageBucket(of histogram: MXHistogram<UnitDuration>?) -> Double? {
        guard let histogram else { return nil }
        var total = 0.0
        var count = 0.0
        for bucket in histogram.bucketEnumerator {
            guard let bucket = bucket as? MXHistogramBucket<UnitDuration> else { continue }
            let ms = bucket.bucketStart.converted(to: .milliseconds).value
            total += ms * Double(bucket.bucketCount)
            count += Double(bucket.bucketCount)
        }
        return count > 0 ? total / count : nil
    }

    /// 从 callStackTree JSON 里取「根节点第一层」的若干帧，够定位是谁崩的就停。
    private static func frames(from tree: MXCallStackTree, limit: Int = 8) -> [String] {
        let json = tree.jsonRepresentation()
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]],
              let first = stacks.first,
              let rootFrames = first["callStackRootFrames"] as? [[String: Any]],
              let entry = rootFrames.first else { return [] }
        var frames: [String] = []
        var node: [String: Any]? = entry
        while let current = node, frames.count < limit {
            if let name = current["binaryName"] as? String {
                let offset = (current["offsetIntoBinaryTextSegment"] as? Int) ?? 0
                frames.append("\(name)+\(offset)")
            }
            node = (current["subFrames"] as? [[String: Any]])?.first
        }
        return frames
    }
}

/// 把 `MXMetricManager.add` 的可用性判断包一层，避免在 SwiftUI 视图里散落 #available。
enum MetricKitManagerWrapper {
    static func start() {
        if #available(iOS 14.0, *) {
            MXMetricManager.shared.add(MetricKitReporter.shared)
        }
    }
}
