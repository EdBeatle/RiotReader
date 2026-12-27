import Foundation
import Security

/// Keeps a login in the keychain. If the keychain refuses (possible for
/// sideloaded apps), falls back to an encrypted-at-rest file.
struct ConfigStore<Value: Codable> {
    let account: String

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "RiotReader",
            kSecAttrAccount as String: account,
        ]
    }

    private var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(account).json")
    }

    func load() -> Value? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        let data = status == errSecSuccess ? item as? Data : try? Data(contentsOf: file)
        return data.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    func save(_ value: Value) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        delete()
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(item as CFDictionary, nil) != errSecSuccess {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: file)
    }
}

enum Logins {
    static let komga = ConfigStore<ServerConfig>(account: "server")
    static let cloud = ConfigStore<CloudConfig>(account: "cloud")
    /// An API token.
    static let metron = ConfigStore<String>(account: "metron")
    static let anilist = ConfigStore<AniListLogin>(account: "anilistLogin")
}
