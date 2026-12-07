import Foundation
import Security

enum ProfileStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.github.excludebarrier.orsikrelay",
        kSecAttrAccount as String: "bridge-profile"
    ]

    static func load() throws -> BridgeProfile? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw BridgeError.storage }
        return try JSONDecoder().decode(BridgeProfile.self, from: data)
    }

    static func save(_ profile: BridgeProfile) throws {
        let data = try JSONEncoder().encode(profile)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw BridgeError.storage }
        } else if status != errSecSuccess {
            throw BridgeError.storage
        }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw BridgeError.storage }
    }
}
