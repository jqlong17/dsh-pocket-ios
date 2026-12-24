import Foundation
import Security
import DSHKit

/// Manages persisted `DSHRelayConfig` entries (in Keychain) and active `DSHRelaySession` instances.
/// Each relay host is keyed by its secret-free `canonicalAddress` (`dsh-relay://<host>/<room_id>`).
final class RelayConnectionManager: @unchecked Sendable {
    static let shared = RelayConnectionManager()

    private static let service = "com.ruska.dsh-pocket-ios.relay"
    private let lock = NSLock()
    private var sessions: [String: DSHRelaySession] = [:]

    private init() {}

    // MARK: - Keychain Persistence

    func saveConfig(_ config: DSHRelayConfig) {
        guard config.isValid, let data = try? JSONEncoder().encode(config) else { return }
        let account = config.canonicalAddress
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    func loadConfig(for canonicalAddress: String) -> DSHRelayConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: canonicalAddress,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(DSHRelayConfig.self, from: data)
    }

    func removeConfig(for canonicalAddress: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: canonicalAddress,
        ]
        SecItemDelete(query as CFDictionary)
        lock.lock()
        let existing = sessions.removeValue(forKey: canonicalAddress)
        lock.unlock()
        if let existing {
            Task { await existing.stop() }
        }
    }

    // MARK: - Active Session Management

    func session(for canonicalAddress: String) -> DSHRelaySession? {
        guard DSHRelayURL.isRelayAddress(canonicalAddress) else { return nil }
        lock.lock()
        if let existing = sessions[canonicalAddress] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        guard let config = loadConfig(for: canonicalAddress),
              let session = try? DSHRelaySession(config: config) else {
            return nil
        }
        lock.lock()
        sessions[canonicalAddress] = session
        lock.unlock()
        Task { await session.start() }
        return session
    }

    @discardableResult
    func activate(config: DSHRelayConfig) -> DSHRelaySession? {
        saveConfig(config)
        let key = config.canonicalAddress
        lock.lock()
        let existing = sessions.removeValue(forKey: key)
        lock.unlock()
        if let existing {
            Task { await existing.stop() }
        }
        guard let session = try? DSHRelaySession(config: config) else { return nil }
        lock.lock()
        sessions[key] = session
        lock.unlock()
        Task { await session.start() }
        return session
    }

    func stopAll() {
        lock.lock()
        let active = Array(sessions.values)
        sessions.removeAll()
        lock.unlock()
        Task {
            for s in active { await s.stop() }
        }
    }
}
