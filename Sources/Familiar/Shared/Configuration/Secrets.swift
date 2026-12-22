import Foundation
import Security

/// Secrets keyed by environment-variable name. Two stores:
/// - `file`: `~/.noteling/secrets.json`, owner-only. Used for dev builds, because a self-signed app is re-identified by
///   macOS on every rebuild and the Keychain prompts each time no matter what the user clicks.
/// - `keychain`: the login Keychain, for builds signed with a trusted (Developer ID) certificate. Never for a home
///   named by `$NOTELING_HOME` / `$FAMILIAR_HOME` (`chooseStore`).
enum Secrets {
    enum Store: String { case file, keychain }
    nonisolated(unsafe) static var store: Store = .file
    static let service = "app.noteling.mac"

    /// Which store this launch uses. A home named by `$NOTELING_HOME` or `$FAMILIAR_HOME` (a test or scratch copy of
    /// the app) always uses its own file store, so it never reads the person's Keychain, whatever the signing or its
    /// config.json says (#340). Otherwise config.json's `secretsStore` ("file" or "keychain") wins, else ("auto" or
    /// anything unknown) the Keychain for Developer ID builds and the file for dev builds.
    static func chooseStore(configValue: String, isDeveloperID: Bool, environment: [String: String]) -> Store {
        if Config.overrideDir(environment) != nil { return .file }
        return Store(rawValue: configValue) ?? (isDeveloperID ? .keychain : .file)
    }
    static var fileURL: URL { Config.dir.appendingPathComponent("secrets.json") }

    enum Source: Equatable, Sendable { case store, withheld, fixture }
    nonisolated(unsafe) static var source: Source = .store

    static func chooseSource(configValue: String, environment: [String: String]) -> Source { .store }

    static func resolve(_ name: String, for consumer: String) -> String? { resolve(name, for: consumer, source: source) { get($0) } }

    static func resolve(_ name: String, for consumer: String, source: Source, read: (String) -> String?) -> String? { read(name) }

    static func has(_ key: String, source: Source, read: (String) -> String?) -> Bool { read(key) != nil }

    static func sourceNotice(source: Source, secretsFileExists: Bool) -> String? { nil }

    private static func loadFile(_ url: URL = fileURL) -> [String: String] {
        guard let data = try? Data(contentsOf: url), let d = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return d
    }

    private static func saveFile(_ d: [String: String], to url: URL = fileURL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return false }
        do {
            try data.write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }

    /// One-time: copy known keys out of the Keychain into the file store (prompts once, then never again). The default
    /// home only; never a home set by the environment.
    static func migrateKeychainToFile(keys: [String]) {
        migrate(keys: keys, environment: ProcessInfo.processInfo.environment, file: fileURL) { k in
            read(k, service: service) ?? legacyServices.lazy.compactMap({ read(k, service: $0) }).first
        }
    }

    /// The migration with its inputs passed in: the keys it may copy, the environment that says which home is in use,
    /// the file store and a Keychain reader. Returns the keys it copied.
    @discardableResult
    static func migrate(keys: [String], environment: [String: String], file: URL, keychain: (String) -> String?) -> [String] {
        guard store == .file, loadFile(file).isEmpty else { return [] }
        // Only the person's own home takes their Keychain secrets: a home named by $NOTELING_HOME or $FAMILIAR_HOME
        // (a test or scratch copy of the app) would otherwise get a copy of every key its packs require.
        guard Config.overrideDir(environment) == nil else {
            if !keys.isEmpty { Log.info("secrets: Keychain not copied, the home is set by the environment (\(file.deletingLastPathComponent().path))") }
            return []
        }
        var d: [String: String] = [:]
        for k in keys {
            if let v = keychain(k) { d[k] = v }
        }
        guard !d.isEmpty, saveFile(d, to: file) else { return [] }
        Log.info("secrets: migrated \(d.keys.sorted()) from the Keychain to \(file.path)")
        return d.keys.sorted()
    }

    private static let legacyServices = ["com.isought.familiar", "com.familiar.app", "com.sidekick.app"]   // pre-rename entries are copied over on first read

    static func get(_ key: String) -> String? {
        if store == .file { let v = loadFile()[key]?.trimmingCharacters(in: .whitespacesAndNewlines); return (v?.isEmpty ?? true) ? nil : v }
        if let v = read(key, service: service) { return v }
        // A dev build may have left the value in the file store; adopt it into the Keychain first (no prompt),
        // and only then look at entries written under older bundle ids (those can prompt once).
        if let v = loadFile()[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, set(key, v) { return v }
        for legacy in legacyServices {
            if let old = read(key, service: legacy) {
                if set(key, old) { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: legacy, kSecAttrAccount as String: key] as CFDictionary) }
                return old
            }
        }
        return nil
    }

    private static func read(_ key: String, service: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// Empty value deletes the item.
    @discardableResult
    static func set(_ key: String, _ value: String) -> Bool {
        if store == .file {
            var d = loadFile()
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { d[key] = nil } else { d[key] = v }
            return saveFile(d)
        }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty {
            let st = SecItemDelete(base as CFDictionary)
            return st == errSecSuccess || st == errSecItemNotFound
        }
        let data = Data(v.utf8)
        let update = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Noteling: \(key)"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func keys() -> [String] {
        if store == .file { return loadFile().keys.sorted() }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    static func has(_ key: String) -> Bool { get(key) != nil }
}
