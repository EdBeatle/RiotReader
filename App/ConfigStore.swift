import Foundation
import Security

/// Keeps the server address and login in the keychain. If the keychain refuses
/// (possible for sideloaded apps), falls back to an encrypted-at-rest file.
enum ConfigStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "RiotReader",
        kSecAttrAccount as String: "server",
    ]

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("server.json")
    }

    static func load() -> ServerConfig? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        let data = status == errSecSuccess ? item as? Data : try? Data(contentsOf: file)
        return data.flatMap { try? JSONDecoder().decode(ServerConfig.self, from: $0) }
    }

    static func save(_ config: ServerConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        delete()
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(item as CFDictionary, nil) != errSecSuccess {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: file)
    }
}
