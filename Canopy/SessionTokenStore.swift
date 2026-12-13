import Foundation
import Security

/// The sign-in token, kept in the Keychain instead of the cookie file on disk.
/// Entries are per server, so a token is never sent to a different host.
enum SessionTokenStore {
    static let cookieName = "sp-session"
    private static let service = "canopy.session"

    private static func query(_ server: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: server]
    }

    static func load(server: String) -> String? {
        var q = query(server)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ token: String, server: String) -> Bool {
        SecItemDelete(query(server) as CFDictionary)
        var add = query(server)
        add[kSecValueData as String] = Data(token.utf8)
        // Never leaves this device (not in backups or iCloud Keychain).
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { NSLog("Canopy: could not save the sign-in to the Keychain (%d)", status) }
        return status == errSecSuccess
    }

    static func delete(server: String) {
        SecItemDelete(query(server) as CFDictionary)
    }

    /// Earlier versions kept the session as a cookie. Move it across once so
    /// updating the app doesn't sign anyone out. The cookie is removed only
    /// after the Keychain has the token.
    static func migrateLegacyCookie(server: String) -> String? {
        guard let url = URL(string: server),
              let cookie = HTTPCookieStorage.shared.cookies(for: url)?.first(where: { $0.name == cookieName }),
              !cookie.value.isEmpty else { return nil }
        if save(cookie.value, server: server) { HTTPCookieStorage.shared.deleteCookie(cookie) }
        return cookie.value
    }
}
