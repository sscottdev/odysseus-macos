import Foundation
import Security

/// Generic-password items in the login Keychain.
struct Keychain {
    var service = "com.odysseus.app"

    func read(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ account: String, _ value: String) throws {
        let data = Data(value.utf8)
        var status = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String {
        "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown")"
    }
}

/// The two Fernet keys the bundled backend gets from the Keychain instead of
/// key files: `ODYSSEUS_APP_KEY` (src/secret_storage.py, file `.app_key`) and
/// `ODYSSEUS_API_KEY_KEY` (src/api_key_manager.py, file `.key`).
enum BackendKeys {
    static let files = ["ODYSSEUS_APP_KEY": ".app_key", "ODYSSEUS_API_KEY_KEY": ".key"]

    /// A Fernet key: 32 random bytes, urlsafe base64 with padding (44 chars).
    static func newFernetKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    static func isFernetKey(_ key: String) -> Bool {
        let standard = key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return key.count == 44 && Data(base64Encoded: standard)?.count == 32
    }

    /// The env for the backend. A key file in `dataDir` wins (it is what that
    /// data was encrypted with: an import from a checkout, or a run where the
    /// Keychain was unavailable): it moves into the Keychain and the file is
    /// deleted once the Keychain reads it back. Otherwise the Keychain value,
    /// else a new key.
    static func environment(dataDir: URL, keychain: Keychain = Keychain()) throws -> [String: String] {
        var env: [String: String] = [:]
        for (name, file) in files {
            let url = dataDir.appending(path: file)
            if let raw = try? String(contentsOf: url, encoding: .utf8),
               case let key = raw.trimmingCharacters(in: .whitespacesAndNewlines), isFernetKey(key) {
                try keychain.write(name, key)
                if keychain.read(name) == key { try? FileManager.default.removeItem(at: url) }
                env[name] = key
            } else if let key = keychain.read(name), isFernetKey(key) {
                env[name] = key
            } else {
                let key = newFernetKey()
                try keychain.write(name, key)
                env[name] = key
            }
        }
        return env
    }
}
