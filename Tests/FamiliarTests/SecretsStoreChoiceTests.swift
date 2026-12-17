import Foundation
import Testing
@testable import Familiar

/// #340: which secrets store a launch uses. A home named by `$NOTELING_HOME` or `$FAMILIAR_HOME` (a test or scratch
/// copy of the app) always uses its own file store and never reads the person's Keychain, whatever the signing or
/// config.json says. Pure inputs only: nothing here touches the Keychain.
@Suite
struct SecretsStoreChoiceTests {
    private static let configValues = ["auto", "file", "keychain", "", "bogus"]

    @Test(arguments: ["NOTELING_HOME", "FAMILIAR_HOME"], configValues)
    func overriddenHomeAlwaysUsesTheFileStore(variable: String, configValue: String) {
        for developerID in [true, false] {
            #expect(Secrets.chooseStore(configValue: configValue, isDeveloperID: developerID,
                                        environment: [variable: "/tmp/scratch-home"]) == .file,
                    "\(variable) set, config \(configValue), developerID \(developerID)")
        }
    }

    /// Both variables set (the earlier name alongside the new one) is still an override.
    @Test func bothVariablesSetIsAnOverride() {
        let env = ["NOTELING_HOME": "/tmp/a", "FAMILIAR_HOME": "/tmp/b"]
        #expect(Secrets.chooseStore(configValue: "keychain", isDeveloperID: true, environment: env) == .file)
    }

    /// An empty variable doesn't name a home (`Config.dir` falls back to the default), so the default rules apply.
    @Test func emptyVariableKeepsTheDefaultRules() {
        let env = ["NOTELING_HOME": "", "FAMILIAR_HOME": ""]
        #expect(Secrets.chooseStore(configValue: "auto", isDeveloperID: true, environment: env) == .keychain)
        #expect(Secrets.chooseStore(configValue: "keychain", isDeveloperID: false, environment: env) == .keychain)
    }

    /// The default home keeps today's choice: an explicit value wins, else Developer ID picks the Keychain.
    @Test func defaultHomeKeepsTodaysChoice() {
        #expect(Secrets.chooseStore(configValue: "file", isDeveloperID: true, environment: [:]) == .file)
        #expect(Secrets.chooseStore(configValue: "keychain", isDeveloperID: false, environment: [:]) == .keychain)
        #expect(Secrets.chooseStore(configValue: "auto", isDeveloperID: true, environment: [:]) == .keychain)
        #expect(Secrets.chooseStore(configValue: "auto", isDeveloperID: false, environment: [:]) == .file)
        #expect(Secrets.chooseStore(configValue: "bogus", isDeveloperID: true, environment: [:]) == .keychain)
        #expect(Secrets.chooseStore(configValue: "bogus", isDeveloperID: false, environment: [:]) == .file)
    }

    /// Unrelated variables are not an override.
    @Test func otherVariablesDoNotCount() {
        #expect(Secrets.chooseStore(configValue: "auto", isDeveloperID: true, environment: ["HOME": "/tmp/x", "NOTELING_HOMEX": "/tmp/y"]) == .keychain)
    }
}
