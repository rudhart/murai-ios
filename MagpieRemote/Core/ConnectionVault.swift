import Foundation
import Security

// The entire profile index lives in one small, atomic Keychain item. No keys,
// hostnames or passwords are placed in UserDefaults, iCloud or a diagnostic log.
struct SavedMagpieServer: Identifiable, Hashable {
    let id: UUID
    let address: String
    var title: String {
        guard let components = URLComponents(string: address), let host = components.host else { return address }
        let port = components.port.map { ":\($0)" } ?? ""
        return host + port + components.path
    }
}

protocol MagpieProfileStoring {
    func read() throws -> MagpieProfileVault.Contents
    func save(_ contents: MagpieProfileVault.Contents) throws
}

struct MagpieProfileVault: MagpieProfileStoring {
    struct Entry: Codable {
        var id: UUID
        var address: String
        var webKey: String
        var allowLoopbackHTTP: Bool
        // Optional for V6 migrations. Legacy blank remote keys require opt-in again.
        var trustExternalAuth: Bool? = nil
    }
    struct Contents: Codable {
        var selected: UUID?
        var entries: [Entry] = []
    }
    enum VaultError: LocalizedError {
        case unavailable
        var errorDescription: String? { String(localized: "Secure storage is unavailable. Unlock this device and try again.") }
    }

    private var selector: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "magpie.remote") + ".profiles.v1",
         kSecAttrAccount as String: "local-index",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Contents {
        var match = selector
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        match[kSecReturnData as String] = true
        var result: CFTypeRef?
        switch SecItemCopyMatching(match as CFDictionary, &result) {
        case errSecItemNotFound: return Contents()
        case errSecSuccess:
            guard let data = result as? Data,
                  let profiles = try? JSONDecoder().decode(Contents.self, from: data) else {
                throw VaultError.unavailable
            }
            return profiles
        default: throw VaultError.unavailable
        }
    }

    func save(_ contents: Contents) throws {
        if contents.entries.isEmpty {
            let status = SecItemDelete(selector as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.unavailable }
            return
        }
        let data = try JSONEncoder().encode(contents)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(selector as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            let item = selector.merging(attrs) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw VaultError.unavailable }
        } else if status != errSecSuccess {
            throw VaultError.unavailable
        }
    }
}
