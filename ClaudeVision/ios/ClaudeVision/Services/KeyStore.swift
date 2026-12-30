import Foundation
import Security

/// Holds the one secret this phone has: the key it got by pairing with Docket.
protocol KeyStore: AnyObject {
    var key: String? { get set }
}

final class Keychain: KeyStore {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "visionclaude.docket",
        kSecAttrAccount as String: "device-key",
    ]

    var key: String? {
        get {
            var find = query
            find[kSecReturnData as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(find as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            var add = query
            add[kSecValueData as String] = Data(newValue.utf8)
            // Readable while the phone is locked in a pocket, but never copied to another device.
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
