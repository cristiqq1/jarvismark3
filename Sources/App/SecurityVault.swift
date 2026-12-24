import Foundation
import Security
import LocalAuthentication

enum SecurityVault {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "ro.jarvis.app",
         kSecAttrAccount as String: key]
    }

    @discardableResult
    static func save(_ value: String, for key: String) -> Bool {
        SecItemDelete(query(key) as CFDictionary)
        guard !value.isEmpty else { return true }
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ key: String) -> String {
        var q = query(key)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func authenticate(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                                               localizedReason: reason)) ?? false
    }
}
