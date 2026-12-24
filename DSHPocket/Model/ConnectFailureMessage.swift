// 连接失败分型：暂时性 / 认证失效 / 地址无效 / 未知

import Foundation
import DSHKit

/// 把连接失败归成四类，并给出下一步该做什么。
///
/// 为什么单独做这一层：
/// - 以前超时、断连、认证失效、地址错误最后都落到一句笼统的红字，用户不知道该「重试」还是「重新配对」。
///   同样是 20 秒没响应，网络抖一下要重试，二维码过期要重新扫码，这两件事必须长得不一样。
/// - 「是不是网络抖动」的判断在 DSHKit.DSHNetworkErrorPolicy 里已经有一份（自动重试就用它），
///   这里直接复用，不再写第二份瞬时错误表，避免两边慢慢走偏。
/// - 分类和文案放在同一个文件里：调用点只取结果，模型和视图不会各写一句、说法不一致。
///
/// 各类的边界：
/// - 暂时性：原地重试可能成功（超时、断连、无网络、DNS、限流）。提示「稍后重试」，`needsRescan` 为 false。
/// - 认证失效：凭据不对或过期（401/403、配对码失效、密码不对），重试没用，必须重新扫码或重新输密码。
/// - 地址无效：地址本身用不了（URL 解析失败、host 为空、证书对不上、公网隧道换了地址），要重新扫码取新地址。
/// - 未知：不猜原因，只给「先重试，还不行再重新配对」的兜底；原始错误类型留进诊断日志。
struct ConnectFailureMessage: Equatable {
    /// 失败类型。界面只需要知道「重试有没有用、要不要重新扫码」，所以类型只影响文案和 `needsRescan`。
    enum Kind: String, Equatable {
        /// 暂时性：超时、断连、无网络、DNS、限流。
        case transient
        /// 认证失效：401/403、配对码/登录 token/访问密码失效或不对。
        case auth
        /// 地址无效：URL 解析失败、host 为空、证书对不上、公网地址已变化。
        case invalidAddress
        /// 未知：其余情况。
        case unknown

        /// 写进诊断日志的中文标签，方便按类型捞记录。
        var label: String {
            switch self {
            case .transient: return "暂时性"
            case .auth: return "认证失效"
            case .invalidAddress: return "地址无效"
            case .unknown: return "未知"
            }
        }
    }

    /// 调用场景。同一个错误在不同流程里要指向不同的下一步动作：
    /// `invalidPin` 在一次性配对里是「二维码过期」，在密码登录里是「密码不对」。
    enum Context {
        /// 扫码后的一次性配对（POST /pair）。
        case pairing
        /// 带 ?token= 的登录链接。
        case loginToken
        /// 手动输入访问密码登录。
        case password
        /// 地址格式校验。
        case address
        /// 拉会话、切换地址、恢复连接等通用场景。
        case general
    }

    let kind: Kind
    /// 给用户看的一句话：短、具体、包含下一步动作。不写「操作失败」这类没有信息量的句子。
    let text: String
    /// 是否需要用户重新扫码/重新配对。true 时界面给「重新扫码」入口，而不是让用户原地重试。
    let needsRescan: Bool

    /// - Parameter address: 出错的那条地址。5xx 的归因要看它是局域网、Tailscale
    ///   还是 Cloudflare——只有后者会「地址自己变」。不传时按「不确定」处理。
    init(error: Error, context: Context = .general, address: String? = nil) {
        if let connectionError = error as? ConnectionError {
            self = Self.from(connectionError, context: context, address: address)
        } else if let relayError = error as? DSHRelayError {
            self = Self.from(relayError)
        } else if let urlError = error as? URLError {
            self = Self.from(urlError, address: address)
        } else if error is CancellationError {
            self = Self(.unknown, L10n.t("这次连接被取消了。等准备好了再点一次「连接」。"), needsRescan: false)
        } else {
            self = Self(.unknown, L10n.t("这次连接没有成功，原因没认出来。先点「连接」重试一次；反复这样的话，回电脑重新扫码配对。"), needsRescan: false)
        }
    }

    private init(_ kind: Kind, _ text: String, needsRescan: Bool) {
        self.kind = kind
        self.text = text
        self.needsRescan = needsRescan
    }
}

// MARK: - 输入校验（不是从 Error 来的，但同样属于「连接失败」文案，集中放这里）

extension ConnectFailureMessage {
    /// 手动输入/粘贴的地址格式不对（URL 解析失败、host 为空、协议不是 http/https）。
    static func addressFormatInvalid(rawAddress: String? = nil) -> ConnectFailureMessage {
        let base = L10n.t("地址格式不对：要 http:// 或 https:// 开头的电脑地址，例如 http://192.168.1.10:3081。也可以直接扫码。")
        let text: String
        if let rawAddress {
            let redacted = DSHURL.redactedInvalidAddress(rawAddress)
            text = base + L10n.tf("（当前地址：%@）", redacted)
        } else {
            text = base
        }
        return Self(.invalidAddress, text, needsRescan: true)
    }

    /// 扫到的二维码里没有可用的 HTTP(S) 地址。
    static func scannedAddressInvalid() -> ConnectFailureMessage {
        Self(.invalidAddress,
             L10n.t("这个二维码里没有电脑地址（要 http:// 或 https:// 开头）。换成 DSH「手机访问」页面上的二维码再扫一次。"),
             needsRescan: true)
    }

    /// 访问密码格式不合法：只允许 8–64 位字母或数字，避免密码管理器填入的长密码被当成「密码错误」。
    static func pinFormatInvalid() -> ConnectFailureMessage {
        Self(.auth,
             L10n.t("访问密码要 8–64 位英文字母或数字。重新输入一次，别用密码管理器自动填入的长密码。"),
             needsRescan: false)
    }

    /// 还没输入访问密码就点了连接。
    static func pinMissing() -> ConnectFailureMessage {
        Self(.auth, L10n.t("先输入电脑上显示的访问密码，再点「连接」。"), needsRescan: false)
    }
}

// MARK: - 分类规则

private extension ConnectFailureMessage {
    /// DSH 自己抛的连接错误：认证、地址、限流、协议异常。
    static func from(_ error: ConnectionError, context: Context, address: String? = nil) -> ConnectFailureMessage {
        switch error {
        case .invalidPin:
            switch context {
            case .pairing:
                return Self(.auth,
                            // 不要断言「就是过期了」：这个分支只代表「配对请求没换来 dsh-auth」。
                            // 过期、网络中断、隧道冷启动超时都会落到这里，写死一个原因是误导
                            // （2026-11-15 用户明明扫的是刚生成的码，却被告知「60 秒有效」）。
                            L10n.t("这次配对没成功。二维码可能已过期（10 分钟有效），也可能是网络没通——回电脑重新生成一张再扫；反复失败可以改用访问密码登录。"),
                            needsRescan: true)
            case .loginToken:
                return Self(.auth,
                            L10n.t("这个登录链接失效了（DSH 重启后 token 会变）。回电脑的「手机访问」重新复制地址，或改用访问密码登录。"),
                            needsRescan: true)
            case .password, .general, .address:
                return Self(.auth,
                            L10n.t("访问密码不对，或电脑那边改过密码。核对电脑上显示的密码再输一次；也可以回上一步重新扫码。"),
                            needsRescan: true)
            }
        case .invalidURL(let raw):
            let actual = raw.isEmpty ? (address ?? raw) : raw
            return addressFormatInvalid(rawAddress: actual)
        case .server(let code):
            return fromStatusCode(code, address: address)
        case .rateLimited(let seconds):
            return Self(.transient,
                        L10n.tf("试得太频繁，电脑暂时挡住了。等 %d 秒再点「连接」就行，不用重新配对。", max(seconds, 1)),
                        needsRescan: false)
        case .unexpectedResponse, .invalidPayload:
            return Self(.unknown,
                        L10n.t("电脑回的内容对不上，可能连到了别的服务，或 DSH 版本不一致。确认地址来自 DSH 的「手机访问」页，再试一次。"),
                        needsRescan: false)
        case .remote(let message):
            return Self(.unknown,
                        L10n.tf("电脑那边回了错误：%@。先点「连接」重试一次；反复出现就回电脑重新扫码配对。", message),
                        needsRescan: false)
        }
    }

    /// HTTP 状态码：401/403 是认证；5xx 要看地址类型——只有 Cloudflare quick tunnel
    /// 的地址会自己变，局域网 / Tailscale 的 5xx 是「上游 DSH 没响应」，地址仍然有效。
    static func fromStatusCode(_ code: Int, address: String? = nil) -> ConnectFailureMessage {
        if code == 401 || code == 403 {
            return Self(.auth,
                        L10n.t("登录失效了（电脑可能重启过 DSH，或改过密码）。重新扫一次码，或重新输入访问密码。"),
                        needsRescan: true)
        }
        if DSHConnectFailurePolicy.isAddressStale(status: code, address: address) {
            return Self(.invalidAddress,
                        L10n.tf("电脑的公网隧道连不上（HTTP %d），公网地址多半已经换了。在电脑上重新打开「手机访问」再扫一次码；同一 Wi-Fi 也可以改用局域网地址。", code),
                        needsRescan: true)
        }
        if DSHConnectFailurePolicy.isTunnelDownStatus(code) {
            // 地址没变，是代理后面的 DSH 没起来（插件在上游挂掉时也回 502）。
            return Self(.transient,
                        L10n.tf("电脑上的 DSH 没有响应（HTTP %d）。地址本身没变——确认电脑上 DSH 还在运行，或重启 DSH 后再点「连接」。", code),
                        needsRescan: false)
        }
        if (500..<600).contains(code) {
            return Self(.transient,
                        L10n.tf("电脑那边出错了（HTTP %d），像是暂时的。等一会儿再点「连接」就行，不用重新配对。", code),
                        needsRescan: false)
        }
        return Self(.unknown,
                    L10n.tf("电脑回了 HTTP %d，不像是网络断了。先点「连接」重试一次；还是这样就回电脑重新扫码配对。", code),
                    needsRescan: false)
    }

    /// Pocket 中继 (E2EE) 传输层错误。
    static func from(_ error: DSHRelayError) -> ConnectFailureMessage {
        switch error {
        case .timeout, .notConnected:
            return Self(.transient,
                        L10n.t("中继连接超时或电脑暂不在线。请确认电脑端 DSH 正在运行且已开启 Pocket 中继，稍后再试。"),
                        needsRescan: false)
        case .invalidKey, .invalidConfig, .decryptionFailed, .unsupportedVersion:
            return Self(.invalidAddress,
                        L10n.t("中继配对密钥无效或已变更，请回电脑重新扫码配对。"),
                        needsRescan: true)
        case .upstreamError(let msg):
            return Self(.transient,
                        L10n.tf("电脑那边回了错误：%@。先点「连接」重试一次；反复出现就回电脑重新扫码配对。", msg),
                        needsRescan: false)
        case .frameTooShort, .invalidChunkHeader, .chunkCountMismatch, .messageTooLarge:
            return Self(.transient,
                        L10n.t("网络暂时不通。等几秒再点「连接」就行，不用重新配对。"),
                        needsRescan: false)
        }
    }

    /// URLSession 的网络错误。先处理证书/地址，再复用 DSHNetworkErrorPolicy 判断瞬时故障。
    static func from(_ error: URLError, address: String? = nil) -> ConnectFailureMessage {
        if DSHConnectFailurePolicy.route(of: address) == .tailscale {
            switch error.code {
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut:
                return Self(.transient,
                            L10n.t("连不上这个 Tailscale 地址。请确认手机上的 Tailscale 已开启并登录同一账号，且电脑端 DSH 正在运行，然后再试。"),
                            needsRescan: false)
            default:
                break
            }
        }
        switch error.code {
        case .timedOut:
            return Self(.transient,
                        L10n.t("电脑没有响应（连接超时）。多半是电脑正忙或路上网络不稳，等几秒再点「连接」就行，不用重新配对。"),
                        needsRescan: false)
        case .notConnectedToInternet:
            return Self(.transient,
                        L10n.t("手机现在没有网络。先连上 Wi-Fi 或蜂窝，再点「连接」就行，不用重新配对。"),
                        needsRescan: false)
        case .networkConnectionLost:
            return Self(.transient,
                        L10n.t("连接中途断了（Wi-Fi 切换或信号抖动）。等网络稳定后点「连接」就行，不用重新配对。"),
                        needsRescan: false)
        case .cannotConnectToHost:
            return Self(.transient,
                        L10n.t("连不上这台电脑。确认电脑还开着 DSH、手机和电脑在同一个网络，再点「连接」；不用重新配对。"),
                        needsRescan: false)
        case .cannotFindHost, .dnsLookupFailed:
            // P0 事故（2026-11-28）：Tailscale 重装后设备名从 xxx-1 变成 xxx，
            // 旧地址解析不到 —— 这时「不用重新配对」是**错误建议**，必须重新扫码。
            return Self(.invalidAddress,
                        L10n.t("找不到这台电脑（地址解析失败）。多半是这台电脑的地址变了（重装、换网络或换了隧道），回电脑重新生成二维码再扫一次。"),
                        needsRescan: true)
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return Self(.invalidAddress,
                        L10n.t("这个地址的 HTTPS 证书对不上（公网地址可能已经变了）。在电脑上重新打开「手机访问」再扫一次码；同一 Wi-Fi 也可以改用局域网地址。"),
                        needsRescan: true)
        case .userAuthenticationRequired:
            return Self(.auth,
                        L10n.t("电脑要求先登录，这一步没通过。重新扫一次码，或重新输入访问密码。"),
                        needsRescan: true)
        case .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection:
            return addressFormatInvalid(rawAddress: address)
        default:
            // 剩余情况交给 DSHKit 那一份瞬时判断，保持和自动重试的边界一致。
            if DSHNetworkErrorPolicy.isTransient(error) {
                return Self(.transient,
                            L10n.t("网络暂时不通。等几秒再点「连接」就行，不用重新配对。"),
                            needsRescan: false)
            }
            return Self(.unknown,
                        L10n.t("这次连接没有成功，原因没认出来。先点「连接」重试一次；反复这样的话，回电脑重新扫码配对。"),
                        needsRescan: false)
        }
    }
}

// MARK: - 诊断与「地址是否已失效」

extension ConnectFailureMessage {
    /// 公网隧道下线的状态码（Cloudflare quick tunnel 重启后常见）。
    /// 判据的真源在 DSHKit（可单测），这里只是引用，避免两处各写一份。
    static let tunnelDownStatusCodes = DSHConnectFailurePolicy.tunnelDownStatusCodes

    /// 证书类错误：地址对得上的 HTTPS 不该失败，失败基本意味着公网地址换了。
    static let certificateErrorCodes: Set<URLError.Code> = [
        .secureConnectionFailed,
        .serverCertificateUntrusted,
        .serverCertificateHasBadDate,
        .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot,
        .clientCertificateRejected
    ]

    /// 是否是「公网隧道地址已失效 / 证书对不上」这类错误。
    /// 自动重试（Live、会话列表）用它把「该重新扫码」和「该退避重试」区分开。
    static func isStaleTunnel(_ error: Error) -> Bool {
        if let connectionError = error as? ConnectionError,
           case .server(let code) = connectionError {
            return tunnelDownStatusCodes.contains(code)
        }
        if let urlError = error as? URLError {
            return certificateErrorCodes.contains(urlError.code)
        }
        return false
    }

    /// 诊断日志里的原始错误，保留类型和 code，不把地址里可能存在的 token 写出去。
    /// 用户看到的红字是分型文案，排查时需要的是这一行，所以两者都要留。
    static func diagnosticText(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue))：\(urlError.localizedDescription)"
        }
        if let connectionError = error as? ConnectionError {
            if case .invalidURL(let raw) = connectionError {
                return "ConnectionError(invalidURL)：\(DSHURL.redactedInvalidAddress(raw))"
            }
            return "ConnectionError(\(String(describing: connectionError)))：\(connectionError.localizedDescription)"
        }
        return "\(type(of: error))：\(error.localizedDescription)"
    }
}
