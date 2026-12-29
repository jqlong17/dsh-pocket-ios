// PushRegistrationManager

import Foundation
import UIKit
import UserNotifications
import DSHKit

/// 极轻 APNs 设备令牌注册与主机同步器（零第三方依赖，去重 + 404 旧插件静默跳过）。
final class PushRegistrationManager: @unchecked Sendable {
    static let shared = PushRegistrationManager()

    private static let tokenDefaultsKey = "dsh-pocket.apns-device-token"
    private let lock = NSLock()
    private var syncedKeys: Set<String> = []
    private var legacyHosts: Set<String> = []
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        self.session = URLSession(configuration: config, delegate: NoRedirectSessionDelegate.shared, delegateQueue: nil)
    }

    private var currentSandboxFlag: Bool {
#if DEBUG
        return true
#else
        return false
#endif
    }

    var apnsToken: String? {
        let raw = UserDefaults.standard.string(forKey: Self.tokenDefaultsKey)
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// 通知授权通过后向 APNs 申请设备令牌（未授权时静默跳过，绝不额外弹窗）。
    func registerForRemoteNotificationsIfAuthorized() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            default:
                break
            }
        }
    }

    /// 由 `AppDelegate` 收到 APNs 令牌后调用：转小写 hex 持久化并向当前主机同步。
    func didRegisterDeviceToken(_ deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard hex.count >= 64 else { return }
        DiagFileLog.log("apns-token-received len=\(hex.count) sandbox=\(currentSandboxFlag)")
        UserDefaults.standard.set(hex, forKey: Self.tokenDefaultsKey)
        let savedAddress = DSHURL.normalizedStoredAddress(UserDefaults.standard.string(forKey: HostConnectionStore.savedServerAddressKey))
            ?? DSHURL.normalizedStoredAddress(ConnectionVault.loadAddress())
        guard let address = savedAddress else { return }
        syncToHost(address: address, deviceToken: ConnectionVault.loadDeviceToken(for: address))
    }

    /// 将本机 APNs 令牌同步到当前活动主机（按 `host+token+sandbox` 去重；旧版 404 静默缓存）。
    func syncToHost(address: String, deviceToken: String?) {
        guard let apns = apnsToken,
              let normalized = DSHURL.normalizedStoredAddress(address),
              let url = URL(string: normalized) else { return }
        let sandbox = currentSandboxFlag
        let dedupeKey = "\(normalized)|\(apns)|\(sandbox ? 1 : 0)"

        lock.lock()
        let skip = syncedKeys.contains(dedupeKey) || legacyHosts.contains(normalized)
        lock.unlock()
        guard !skip else { return }

        let base = url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let targetURL = URL(string: base + "/dsh-pocket-ios/approvals/push-device"),
              let body = try? JSONSerialization.data(withJSONObject: [
                  "deviceToken": apns,
                  "sandbox": sandbox,
                  "enabled": true,
              ]) else { return }

        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let deviceToken, !deviceToken.isEmpty {
            request.setValue(deviceToken, forHTTPHeaderField: "x-dsh-pocket-device")
        }
        request.httpBody = body

        Task {
            do {
                let statusCode: Int
                if DSHRelayURL.isRelayAddress(normalized) {
                    guard let relay = RelayConnectionManager.shared.session(for: normalized) else { return }
                    let (_, http) = try await DSHRelayHTTPTransport(session: relay).data(for: request)
                    statusCode = http.statusCode
                } else {
                    let (_, response) = try await self.session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { return }
                    statusCode = http.statusCode
                }
                self.lock.lock()
                if statusCode == 404 {
                    self.legacyHosts.insert(normalized)
                } else if (200..<300).contains(statusCode) {
                    self.syncedKeys.insert(dedupeKey)
                }
                self.lock.unlock()
                DiagFileLog.log("push-device sync status=\(statusCode)")
            } catch {
                DiagFileLog.log("push-device sync failed err=\(error.localizedDescription)")
            }
        }
    }
}

/// 最小 AppDelegate 适配层：仅接收 APNs 设备令牌回调。
final class DSHPocketAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistrationManager.shared.didRegisterDeviceToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        DiagFileLog.log("apns-register-failed err=\(error.localizedDescription)")
    }
}
