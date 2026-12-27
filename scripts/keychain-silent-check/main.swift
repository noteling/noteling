import Foundation
import Security

// See check.sh. Compiled with Sources/Familiar/Shared/Configuration/KeychainItems.swift, unchanged.
// User interaction is off before anything else, in `setup` too, so no step can put a prompt on screen.
setvbuf(stdout, nil, _IOLBF, 0)
func stop(_ why: String, _ status: OSStatus = 0) -> Never { print("STOP \(why) status=\(status)"); exit(3) }

let access = KeychainItems.access(for: .headless)
var allowed: DarwinBoolean = true
let asked = SecKeychainGetUserInteractionAllowed(&allowed)
guard access == .silent, asked == errSecSuccess, !allowed.boolValue else { stop("prompts are not off", asked) }

let arguments = CommandLine.arguments
guard arguments.count == 3 else { stop("usage: setup|read <keychain file>") }
let path = arguments[2]
let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
guard !home.isEmpty, path.hasPrefix(home + "/"), home.contains("/keychain-silent-check.") else { stop("not in a throwaway home") }

let current = "app.noteling.mac.check", older = "com.isought.familiar.check"

func add(_ account: String, _ service: String, trusted: [SecTrustedApplication]?, to keychain: SecKeychain) {
    var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                               kSecAttrAccount as String: account, kSecValueData as String: Data("dummy-value".utf8),
                               kSecUseKeychain as String: keychain]
    if let trusted {
        var list: SecAccess?
        let made = SecAccessCreate("dummy" as CFString, trusted as CFArray, &list)
        guard made == errSecSuccess, let list else { stop("SecAccessCreate", made) }
        item[kSecAttrAccess as String] = list
    }
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { stop("SecItemAdd \(account)", status) }
}

var keychain: SecKeychain?
switch arguments[1] {
case "setup":
    let password = "throwaway"
    let status = SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &keychain)
    guard status == errSecSuccess, let keychain else { stop("SecKeychainCreate", status) }
    add("UNTRUSTED", current, trusted: [], to: keychain)
    add("UNTRUSTED_OLD", older, trusted: [], to: keychain)
    print("setup done")
case "read":
    let opened = SecKeychainOpen(path, &keychain)
    guard opened == errSecSuccess, let keychain else { stop("SecKeychainOpen", opened) }
    let narrowed = [kSecMatchSearchList as String: [keychain]]
    var failures = 0
    func read(_ account: String, _ service: String) -> KeychainItems.Found {
        KeychainItems.read(account, service: service, access: access, narrowed: narrowed) { query, out in
            let status = SecItemCopyMatching(query, out)
            print("  SecItemCopyMatching \(service) \(account): \(status)")
            return status
        }
    }
    func check(_ name: String, _ got: KeychainItems.Found, _ want: KeychainItems.Found) {
        print("\(got == want ? "ok  " : "FAIL") \(name): \(got)")
        if got != want { failures += 1 }
    }
    func find(_ account: String) -> KeychainItems.Found {
        KeychainItems.find(service: current, older: [older], access: access, read: { read(account, $0) }, inFile: { nil },
                           adopt: { _ in false }, drop: { _ in })
    }
    add("OWN", current, trusted: nil, to: keychain)   // this binary made it, so it's trusted
    check("an item this binary is trusted for", find("OWN"), .value("dummy-value"))
    check("no such item", find("ABSENT"), .missing)
    check("an item it isn't trusted for, current name", find("UNTRUSTED"), .needsOK)
    check("an item it isn't trusted for, older name", find("UNTRUSTED_OLD"), .needsOK)
    let locked = SecKeychainLock(keychain)
    guard locked == errSecSuccess else { stop("SecKeychainLock", locked) }
    check("its own item in a locked keychain", find("OWN"), .needsOK)
    print(failures == 0 ? "PASS" : "FAILED \(failures)")
    exit(failures == 0 ? 0 : 1)
default: stop("unknown step")
}
