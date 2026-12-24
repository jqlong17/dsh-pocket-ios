// 生命周期、选区、推送、钥匙串和调试日志

let pocketLogger = Logger(subsystem: "com.ruska.dsh-pocket-ios", category: "conversation")

/// 会话 id 的短形式：`session-76527050-...` → `76527050`。
///
/// 直接 `suffix(8)` 会拿到 `session-`（前 8 位是固定前缀），日志里等于没记。
func shortSessionId(_ id: String) -> String {
    let stripped = id.hasPrefix("session-") ? String(id.dropFirst("session-".count)) : id
    return String(stripped.prefix(8))
}

func timingLog(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) DSH_TIMING \(message)"
    NSLog("%@", line)
}

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications


extension Notification.Name { static let appLanguageChanged = Notification.Name("dsh-pocket.language-changed") }


/// 读屏播报。VoiceOver 关着时不发，避免干扰。
enum AccessibilityAnnouncer {
    static func announce(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}


/// 还活着的会话页数量。退出后应该回到 0；如果一直涨，就是页面没释放。
enum ConversationViewLifetime {
    static var liveCount = 0
}


/// SwiftUI 没有公开清除选区的 API（渲染器是自包含的，也没有 Textual 的协调层）：
/// 直接定位当前第一响应者的文本输入视图，
/// 把它选中的范围置空（不重建视图，避免列表闪动/跳到底部）。
enum TextSelectionDismisser {
    static func clear() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let responder = findFirstResponder(in: window), let input = responder as? UITextInput {
                    input.selectedTextRange = nil
                    responder.resignFirstResponder()
                    return
                }
            }
        }
    }

    private static func findFirstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let responder = findFirstResponder(in: subview) { return responder }
        }
        return nil
    }
}


extension Notification.Name {
}




/// 访问密码存 Keychain：通知回复在后台/冷启动时需要自动重连。
enum PinKeychain {
    private static let service = "com.ruska.dsh-pocket-ios.pin"
    private static let account = "access-pin"

    static func save(_ pin: String) {
        guard !pin.isEmpty else { clear(); return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(pin.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let pin = String(data: data, encoding: .utf8) else { return nil }
        return pin
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 服务器地址与登录 cookie 的 Keychain 存储。
///
/// 为什么要用 Keychain 而不是 UserDefaults：
/// 调试时反复 `devicectl install` 覆盖安装会清掉沙盒（UserDefaults 和 HTTPCookieStorage 都在里面），
/// 每次都要重新扫码配对。Keychain 数据在 App 被替换后仍然保留，
/// 所以把「地址 + dsh-auth cookie」放这里，重装后能自动恢复连接。
enum ConnectionVault {
    private static let addressService = "com.ruska.dsh-pocket-ios.address"
    private static let cookieServiceBase = "com.ruska.dsh-pocket-ios.auth-cookie"
    private static let account = "default"

    /// 把地址归一化成 Keychain key 的一部分。
    ///
    /// 为什么要按地址隔离：曾经设备凭证和 cookie 只有**一份**全局的，
    /// 切到另一台电脑时凭证对不上，只能重新输密码（2026-11-15 用户反馈）。
    ///
    /// 为什么 key 只取 host、**不含端口**（2026-11-26 修）：
    /// 同一台机器的同一个域名，写成 `host` 和 `host:443` 会得到两个 key，
    /// 于是「换了一种写法」就找不到设备凭证，退化成空密码登录 → 401。
    /// 端口变化不改变「这是哪台电脑」，所以不该参与身份判断；
    /// 真正的隔离靠 host 不同（局域网 IP / ts.net / 隧道域名各不相同）。
    private static func vaultKey(_ address: String) -> String {
        DSHVaultKeyPolicy.legacyHostKey(for: address)
    }

    private static func instanceMapKey(_ address: String) -> String {
        DSHVaultKeyPolicy.instanceMapKey(for: address)
    }

    /// 旧版 key（host-port）。只用于读取历史凭证，读到后迁移到新 key。
    private static func legacyVaultKey(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host else {
            return trimmed.replacingOccurrences(of: "/", with: "_")
        }
        let port = url.port.map { "-\($0)" } ?? ""
        return "\(host)\(port)"
    }

    private static func cookieService(_ address: String) -> String {
        "\(cookieServiceBase).\(vaultKey(address))"
    }

    // MARK: 地址

    static func saveAddress(_ address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "http://" else { return }
        write(trimmed, service: addressService)
    }

    static func loadAddress() -> String? {
        read(service: addressService)
    }

    // MARK: 长期设备凭证

    private static let deviceServiceBase = "com.ruska.dsh-pocket-ios.device"

    private static func deviceService(_ address: String) -> String {
        "\(deviceServiceBase).\(vaultKey(address))"
    }

    // MARK: 服务身份（instanceId）作用域

    /// host → instanceId 的映射（UserDefaults）。
    ///
    /// 为什么需要它：凭证真正属于「某个服务实例」，不属于地址。
    /// 同一个 host 上可以并存 DSH(443) 和 ACP 桥(8444)，
    /// 只用 host 做 key 会让两套凭证互相覆盖（2026-12-12 实测）。
    private static let hostInstanceDefaultsKey = "vault.hostInstanceIds"

    private static func instanceId(for address: String) -> String? {
        let map = (UserDefaults.standard.dictionary(forKey: hostInstanceDefaultsKey) as? [String: String]) ?? [:]
        return DSHVaultKeyPolicy.lookupInstanceId(for: address, in: map)
    }

    /// 按实例身份算 Keychain 槽位。与 host / 端口 / 网络路径全都无关。
    private static func deviceService(instanceId: String) -> String {
        "\(deviceServiceBase).iid.\(instanceId)"
    }

    /// 记录「这个地址背后是哪个服务实例」（区分非默认端口如 `:8444`），
    /// 仅在不存在同域名其他服务冲突时才把旧裸 host 槽凭证迁到实例槽，避免 DSH 与 ACP 互相覆盖。
    static func recordInstanceId(_ id: String, for address: String) {
        guard !id.isEmpty, !address.isEmpty else { return }
        let existing = (UserDefaults.standard.dictionary(forKey: hostInstanceDefaultsKey) as? [String: String]) ?? [:]
        let key = instanceMapKey(address)
        guard existing[key] != id else { return }
        let (updated, shouldMigrate) = DSHVaultKeyPolicy.recordInstanceId(id, for: address, in: existing)
        UserDefaults.standard.set(updated, forKey: hostInstanceDefaultsKey)
        if shouldMigrate, let legacy = read(service: deviceService(address)) {
            write(legacy, service: deviceService(instanceId: id))
        }
    }

    /// 直接保存指定的长期设备凭证（供 Pocket 中继等不经过 `HTTPCookieStorage` 的传输层使用）。
    static func saveDeviceToken(_ token: String, for address: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let iid = instanceId(for: address) {
            write(trimmed, service: deviceService(instanceId: iid))
        } else {
            write(trimmed, service: deviceService(address))
        }
    }

    /// 配对后插件会种一个 `dsh-pocket-device` cookie；把它单独存进 Keychain，
    /// 用来在 DSH 重启、session cookie 失效时静默换新票，不必重新扫码。
    static func saveDeviceToken(from url: URL, address: String) {
        let token = HTTPCookieStorage.shared.cookies(for: url)?
            .first { $0.name == "dsh-pocket-device" || $0.name == "dsh-acp-device" }?.value
        guard let token, !token.isEmpty else { return }
        saveDeviceToken(token, for: address)
    }

    /// 取某个地址的设备凭证。地址为 nil 时返回 nil（没有地址就无从查起）。
    static func loadDeviceToken(for address: String?) -> String? {
        guard let address, !address.isEmpty else { return nil }
        // 优先：实例槽（地址/端口怎么变都命中）
        if let iid = instanceId(for: address),
           let token = read(service: deviceService(instanceId: iid)) { return token }
        // 其次：host 槽（还没拿到 instanceId 时）
        if let token = read(service: deviceService(address)) { return token }
        // 兼容旧 key（host-port）：读到就迁移到新 key，避免每次都要兼容查找
        let legacyService = "\(deviceServiceBase).\(legacyVaultKey(address).replacingOccurrences(of: "/", with: "_"))"
        guard let migrated = read(service: legacyService) else { return nil }
        write(migrated, service: deviceService(address))
        return migrated
    }

    /// 诊断用：这台地址在 Keychain 里用的 key（只有主机名，不含端口/路径）。
    static func debugVaultKey(for address: String) -> String {
        vaultKey(address)
    }

    static func clearDeviceToken(for address: String) {
        delete(service: deviceService(address))
    }

    // MARK: 登录 cookie

    /// 只保存 dsh-auth 开头的 cookie（其余是无关的会话 cookie）。
    static func saveAuthCookies(from url: URL, address: String) {
        let cookies = HTTPCookieStorage.shared.cookies(for: url)?
            .filter { $0.name.hasPrefix("dsh-auth") } ?? []
        guard !cookies.isEmpty else { return }
        let payload = cookies.map { cookie -> [String: Any] in
            var dict: [String: Any] = [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path
            ]
            if let expires = cookie.expiresDate {
                dict["expires"] = expires.timeIntervalSince1970
            }
            return dict
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        write(String(decoding: data, as: UTF8.self), service: cookieService(address))
    }

    /// 把保存过的 cookie 放回 HTTPCookieStorage；过期的直接丢弃。
    static func restoreAuthCookies(to url: URL, address: String) {
        guard let raw = read(service: cookieService(address)),
              let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        var restored: [HTTPCookie] = []
        for item in list {
            guard let name = item["name"] as? String,
                  let value = item["value"] as? String,
                  let domain = item["domain"] as? String,
                  let path = item["path"] as? String else { continue }
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path
            ]
            if let expires = item["expires"] as? TimeInterval {
                let date = Date(timeIntervalSince1970: expires)
                guard date > Date() else { continue }
                props[.expires] = date
            }
            if let cookie = HTTPCookie(properties: props) {
                restored.append(cookie)
            }
        }
        guard !restored.isEmpty else { return }
        HTTPCookieStorage.shared.setCookies(restored, for: url, mainDocumentURL: nil)
    }

    /// 彻底忘记这台电脑：地址与登录 cookie 一并清除。
    /// 「断开连接」不调用它（用户只是暂时不连）；只有「删除这台电脑」才清。
    static func clear(address: String) {
        delete(service: addressService)
        delete(service: cookieService(address))
        delete(service: deviceService(address))
    }

    /// 只清某条地址的登录态（cookie + device），**不动**「当前地址」记录。
    /// 删除一台主机时用：它的其它地址也要清，但当前在用的那条地址不能被顺带抹掉。
    static func clearEndpointCredentials(address: String) {
        delete(service: cookieService(address))
        delete(service: deviceService(address))
    }

    /// 只清登录 cookie（认证失效时用，避免拿废凭证反复失败）。
    static func clearAuthCookies(for address: String) {
        delete(service: cookieService(address))
    }

    // MARK: 底层读写

    private static func write(_ value: String, service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func delete(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func read(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// 在主 actor 上同步执行一段代码。
///
/// 为什么不是 `MainActor.assumeIsolated`：那个是**断言**「我已经在主线程」，
/// 前提不成立就 `fatalError`（EXC_BREAKPOINT / SIGTRAP）。系统回调（BGTask、
/// URLSession delegate、通知、定时器）都不保证在主线程，用它就是在赌 ——
/// 2026-11-24 线上崩溃两次，根源就是后台刷新里这么用了。
///
/// 为什么不是 `DispatchQueue.main.sync`：已经在主线程时它会**死锁**。
///
/// 这个封装兼顾两者：在主线程就直接跑（不切、不锁），不在就同步切过去。
/// 仅用于诊断/遥测这类「读一点状态、绝不能崩」的场景；真正的业务逻辑应该用
/// `Task { @MainActor in }` 或把整条调用链标 `@MainActor`。
///
/// - Warning: 若主线程正在**同步等待**调用方，会死锁。诊断路径不满足该条件
///   （采样器是定时器、上报是 fire-and-forget），因此安全。
@inline(__always)
func onMainSync<T>(_ body: @MainActor () -> T) -> T {
    if Thread.isMainThread {
        return MainActor.assumeIsolated(body)
    }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}
