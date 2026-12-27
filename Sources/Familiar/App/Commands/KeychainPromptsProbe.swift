#if DEBUG
import Foundation
import Security

/// Prints whether macOS may show a Keychain prompt for this process, as every headless command finds it: main.swift has
/// done all it does before it looks at which command this is (#404). Reads no Keychain.
enum KeychainPromptsProbe {
    static func run() -> Never {
        var allowed: DarwinBoolean = true
        let status = SecKeychainGetUserInteractionAllowed(&allowed)
        print("status \(status) allowed \(allowed.boolValue) access \(Secrets.keychain)")
        exit(0)
    }
}
#endif
