import Foundation
import Security

/// The services and their keys, in the keychain group that the app and the keyboard share.
enum AiStore {
    private static let service = "com.atlanyuey.ayime.ai"
    private static let account = "data"
    /// Only used when the keychain is not available (a build without the entitlement).
    private static var fallbackURL: URL { AppGroup.root.appendingPathComponent("ai.json") }

    /// Several connections read and write at the same time.
    private static let lock = NSRecursiveLock()

    static func load() -> AiData {
        guard let data = read(), let value = try? JSONDecoder().decode(AiData.self, from: data) else { return AiData() }
        return value
    }

    /// Reads, changes and writes back; the other process is told if anything changed.
    @discardableResult
    static func update(_ change: (inout AiData) -> Void) -> AiData {
        lock.lock()
        defer { lock.unlock() }
        let before = load()
        var value = before
        change(&value)
        guard value != before else { return value }
        value.forgetOldMarkers()
        if let data = try? JSONEncoder().encode(value) { write(data) }
        CrossProcessNotification.aiChanged.post()
        return value
    }

    // MARK: keychain

    private static func query(_ group: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    private static func read() -> Data? {
        var q = query(nil)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data { return data }
        return try? Data(contentsOf: fallbackURL)
    }

    private static func write(_ data: Data) {
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(nil) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(nil).merging(values) { $1 } as CFDictionary, nil)
        }
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackURL)
        } else {
            try? data.write(to: fallbackURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

/// Translates with the service in use. What only the computer can reach (its ChatGPT account,
/// models running on it) goes through a computer of the group.
enum AiTranslator {
    static func translate(_ text: String, service id: String? = nil) async throws -> String {
        let data = AiStore.load()
        guard let id = id ?? data.activeID else { throw AiFailure(message: "还没有添加 AI 服务") }
        if id != AiData.chatGPT {
            guard let service = data.service(id) else { throw AiFailure(message: "还没有添加 AI 服务") }
            if !AiURL.isLoopback(service.url) {
                return try await AiClient.translate(text, with: service, to: data.prefs.target)
            }
        }
        do {
            return try await SyncClient.translate(text, service: id, target: data.prefs.target)
        } catch SyncError.notPaired {
            throw AiFailure(message: "这个服务在电脑上，请先在「设备互联」里添加电脑")
        } catch SyncError.unreachable {
            throw AiFailure(message: "连不上电脑，它要开机并和这台设备在同一个网络里")
        }
    }
}
