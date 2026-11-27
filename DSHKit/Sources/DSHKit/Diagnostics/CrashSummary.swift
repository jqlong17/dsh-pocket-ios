// CrashSummary

import Foundation

/// MetricKit 崩溃摘要的纯格式化（可单测）。
///
/// 为什么自己拼字符串：DSH Pocket 不接任何崩溃 SDK（隐私声明写明「无第三方 SDK」）；
/// MetricKit 是系统自带能力，崩溃诊断只在本机生成，我们仅写进 diag.log，
/// 不上传、不关联身份 —— 既能看线上崩溃，又不用改隐私口径。
public enum CrashSummary {
    public struct Crash: Equatable {
        public let exceptionType: Int?
        public let signal: Int?
        public let terminationReason: String?
        public let topFrames: [String]

        public init(exceptionType: Int?, signal: Int?, terminationReason: String?, topFrames: [String]) {
            self.exceptionType = exceptionType
            self.signal = signal
            self.terminationReason = terminationReason
            self.topFrames = topFrames
        }
    }

    public static func format(_ crashes: [Crash], maxFrames: Int = 6) -> [String] {
        crashes.enumerated().map { index, crash in
            var parts: [String] = ["crash#\(index + 1)"]
            if let type = crash.exceptionType { parts.append("exception=\(type)") }
            if let signal = crash.signal { parts.append("signal=\(signal)") }
            if let reason = crash.terminationReason, !reason.isEmpty { parts.append("reason=\(reason)") }
            let frames = crash.topFrames.prefix(maxFrames).joined(separator: " < ")
            if !frames.isEmpty { parts.append("frames=\(frames)") }
            return parts.joined(separator: " ")
        }
    }

    public static func metricsLine(launchSeconds: Double?, memoryPeakMB: Double?, hangSeconds: Double?) -> String {
        var parts = ["metrics"]
        if let launchSeconds { parts.append(String(format: "launch=%.2fs", launchSeconds)) }
        if let memoryPeakMB { parts.append(String(format: "memPeak=%.0fMB", memoryPeakMB)) }
        if let hangSeconds { parts.append(String(format: "hang=%.1fs", hangSeconds)) }
        return parts.joined(separator: " ")
    }
}
