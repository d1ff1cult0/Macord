import Foundation
import Security

/// The login token lives in the macOS keychain and nowhere else.
enum Keychain {
    private static let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Macord", kSecAttrAccount: "token"]

    static var token: String? {
        get {
            if Endpoint.mock != nil { return "mock" }
            var q = base
            q[kSecReturnData] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        set {
            if Endpoint.mock != nil { return }
            SecItemDelete(base as CFDictionary)
            guard let newValue else { return }
            var q = base
            q[kSecValueData] = Data(newValue.utf8)
            q[kSecAttrLabel] = "Macord login"
            q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
