import Foundation
import Security

/// The app was called OpenWhisper before; its Keychain items (API keys, Spotify token, voice
/// profiles) move to the new service names once, on the first launch after the rename.
enum KeychainMigration {
    private static let doneKey = "keychainMigratedFromOpenWhisper"
    private static let services = [
        ("com.openwhisper.app.llm", "com.jarvis.app.llm"),
        ("com.openwhisper.app.tts", "com.jarvis.app.tts"),
        ("com.openwhisper.app.search", "com.jarvis.app.search"),
        ("com.openwhisper.app.spotify", "com.jarvis.app.spotify"),
        ("com.openwhisper.target-speaker", "com.jarvis.target-speaker"),
    ]

    static func run() {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        var ok = true
        for (old, new) in services where !move(from: old, to: new) { ok = false }
        if ok { UserDefaults.standard.set(true, forKey: doneKey) }
    }

    /// False when an item could not be copied; the old one is then kept for the next launch.
    private static func move(from old: String, to new: String) -> Bool {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: old,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ] as CFDictionary, &result)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            owLog("[KeychainMigration] \(old) read failed: \(status)")
            return false
        }
        var ok = true
        for item in items {
            // The macOS file keychain can't return data for kSecMatchLimitAll; read each one.
            guard let account = item[kSecAttrAccount as String] as? String else { continue }
            var value: CFTypeRef?
            let readStatus = SecItemCopyMatching([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: old,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ] as CFDictionary, &value)
            guard readStatus == errSecSuccess, let data = value as? Data else {
                owLog("[KeychainMigration] \(old)/\(account) read failed: \(readStatus)")
                ok = false
                continue
            }
            var add: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: new,
                kSecAttrAccount as String: account,
                kSecValueData as String: data,
            ]
            if let accessible = item[kSecAttrAccessible as String] { add[kSecAttrAccessible as String] = accessible }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
                owLog("[KeychainMigration] \(new)/\(account) add failed: \(addStatus)")
                ok = false
                continue
            }
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: old,
                kSecAttrAccount as String: account,
            ] as CFDictionary)
            owLog("[KeychainMigration] moved \(old)/\(account) to \(new)")
        }
        return ok
    }
}
