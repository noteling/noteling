import Foundation
import Security

/// Reads the login Keychain, with or without macOS being allowed to ask the person (#404).
///
/// Only the app may put a Keychain prompt on screen. A headless command turns Keychain Services' user interaction off
/// for its whole process, so an item whose access list doesn't trust this build, or a locked keychain, gives a status
/// instead of a window. The switch is `SecKeychainSetUserInteractionAllowed`: it covers the login keychain's items,
/// which have access lists, and every call in the process, writes and deletes included. The newer per-query settings
/// (`kSecUseAuthenticationContext`) are for data-protection items, which Noteling has none of.
///
/// This file uses nothing else in Noteling, so scripts/keychain-silent-check compiles it as it is and runs it against a
/// throwaway keychain.
enum KeychainItems {
    enum Entry: Equatable, Sendable { case app, headless }

    /// - `interactive`: macOS may ask the person, in the app.
    /// - `silent`: user interaction is off for this process.
    /// - `refused`: it couldn't be turned off, or nothing chose yet, so the Keychain isn't read at all.
    enum Access: Equatable, Sendable { case interactive, silent, refused }

    enum Found: Equatable, Sendable {
        case value(String), missing
        /// The item is there, but macOS won't hand it over without asking the person.
        case needsOK
    }

    /// Sets this process's user interaction for `entry` and says how the Keychain may be read from now on.
    static func access(for entry: Entry, set: (Bool) -> OSStatus = { SecKeychainSetUserInteractionAllowed($0) }) -> Access {
        let status = set(entry == .app)
        if entry == .app { return .interactive }
        return status == errSecSuccess ? .silent : .refused
    }

    static func query(_ key: String, service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    }

    /// `narrowed` adds to the query; the check on a throwaway keychain names that keychain with it.
    static func read(_ key: String, service: String, access: Access, narrowed: [String: Any] = [:],
                     copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }) -> Found {
        guard access != .refused else { return .needsOK }
        var out: CFTypeRef?
        let status = copy(query(key, service: service).merging(narrowed) { _, own in own } as CFDictionary, &out)
        return found(status, out as? Data, access: access)
    }

    /// In the app, everything but a value is `missing`, as before: the person was asked and said no, or there is none.
    static func found(_ status: OSStatus, _ data: Data?, access: Access) -> Found {
        if status == errSecSuccess, let data {
            let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? .missing : .value(s)
        }
        guard access != .interactive else { return .missing }
        // With prompts off, macOS 26 answers errSecAuthFailed both for an access list that doesn't trust this build and for
        // a locked keychain (scripts/keychain-silent-check).
        return [errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed].contains(status) ? .needsOK : .missing
    }

    /// One key, looked for in the order Noteling always has: under `service`, then in the secrets file (copied into the
    /// Keychain with `adopt`), then under the names of older versions (copied, then dropped).
    static func find(service: String, older: [String], access: Access, read: (String) -> Found, inFile: () -> String?,
                     adopt: (String) -> Bool, drop: (String) -> Void) -> Found {
        let current = read(service)
        if current != .missing { return current }
        // Silent, a value in hand is used even when it can't be copied: the copy may need the person's OK too.
        if let v = inFile(), adopt(v) || access != .interactive { return .value(v) }
        var needsOK = false
        for name in older {
            switch read(name) {
            case .value(let old):
                if adopt(old) { drop(name) }
                return .value(old)
            case .needsOK: needsOK = true
            case .missing: continue
            }
        }
        return needsOK ? .needsOK : .missing
    }
}
