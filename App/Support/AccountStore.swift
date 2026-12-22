import CoveKit
import Foundation
import Security

struct StoredAccount: Codable, Sendable {
    let server: ServerAddress
    let user: User
    var tokens: TokenPair
}

/// 账号和令牌存钥匙串。不存密码，不同步 iCloud，不随备份迁到别的设备。
struct AccountStore: Sendable {
    struct Failure: Error { let status: OSStatus }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.awe0.cove",
            kSecAttrAccount as String: "account",
        ]
    }

    func load() throws -> StoredAccount? {
        var item: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(StoredAccount.self, from: data)
    }

    func save(_ account: StoredAccount) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}
