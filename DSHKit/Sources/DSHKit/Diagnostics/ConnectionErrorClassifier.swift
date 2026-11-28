// ConnectionErrorClassifier

import Foundation

/// 把「连不上」拆成用户能行动的五类（纯逻辑，可单测）。
///
/// 为什么需要（2026-11-28 P0 事故）：地址域名失效时 App 只显示「未连接」，
/// 用户不知道是**域名变了**、**证书有问题**还是**登录态失效** —— 三种下一步完全不同。
public enum ConnectionErrorClassifier {
    public enum Category: String, Equatable {
        /// 域名解析不到（Tailscale/CF 设备名变化、DNS 坏）：动作 = 重新扫码更新地址
        case hostNotFound
        /// TLS/证书问题：动作 = 检查地址协议与证书
        case tls
        /// 401/403：动作 = 重新配对登录
        case unauthorized
        /// 超时/网络不可达：动作 = 检查网络或换连接方式
        case network
        /// 连到了别的实例（identity 不匹配）
        case instanceMismatch
        /// 其他
        case other
    }

    /// - Parameters:
    ///   - urlErrorCode: `URLError.Code.rawValue`（没有则为 nil）
    ///   - status: HTTP 状态码（没有则为 nil）
    ///   - instanceMismatch: 上游 identity 核对是否判定实例不一致
    public static func classify(urlErrorCode: Int?, status: Int?, instanceMismatch: Bool = false) -> Category {
        if instanceMismatch { return .instanceMismatch }
        if let status {
            if status == 401 || status == 403 { return .unauthorized }
        }
        guard let code = urlErrorCode else { return .other }
        let urlError = URLError.Code(rawValue: code)
        switch urlError {
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return .hostNotFound
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
            return .tls
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotLoadFromNetwork:
            return .network
        default:
            return .other
        }
    }

    /// 面向用户的下一步动作（文案只给动作，不复述技术细节）。
    public static func action(for category: Category) -> String {
        switch category {
        case .hostNotFound: return "地址可能已变化，请重新扫码"
        case .tls: return "连接加密校验失败，请检查地址是 https 还是 http"
        case .unauthorized: return "登录已失效，请重新扫码配对"
        case .network: return "网络不可达，请检查网络或换一种连接方式"
        case .instanceMismatch: return "连到了另一个 DSH 实例，请重新选择主机"
        case .other: return "请复制诊断信息后重试"
        }
    }
}
