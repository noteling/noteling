import Carbon.HIToolbox
import Foundation
import Testing
import FamiliarContracts
import FamiliarRuntime
@testable import Familiar

/// The pen's hotkey: what can be parsed, a change that keeps the old key working when the new one can't be had, a
/// Settings save that says plainly when a combination can't be used, and every caption naming the key in effect.
@Suite
struct HotKeyTests {
    // MARK: parse and captions

    @Test(arguments: [
        ("control+option+space", UInt32(kVK_Space), UInt32(controlKey | optionKey)),
        ("cmd+shift+k", UInt32(kVK_ANSI_K), UInt32(cmdKey | shiftKey)),
        ("ctrl+alt+f5", UInt32(kVK_F5), UInt32(controlKey | optionKey)),
        ("Command-7", UInt32(kVK_ANSI_7), UInt32(cmdKey)),
        ("⌘ /", UInt32(kVK_ANSI_Slash), UInt32(cmdKey)),
    ])
    func combinationsThatParse(spec: String, code: UInt32, mods: UInt32) {
        let parsed = HotKey.parse(spec)
        #expect(parsed?.keyCode == code)
        #expect(parsed?.modifiers == mods)
    }

    @Test(arguments: ["f5", "k", "cmd+,", "hyper+k", "control+option+", "", "control+option+spacebar", "cmd+shift+kk"])
    func combinationsThatDont(spec: String) {
        #expect(HotKey.parse(spec) == nil)
    }

    @Test func emptyMeansTheDefaultAndCaptionsFollowTheSetting() {
        #expect(HotKey.spec("") == "control+option+space")
        #expect(HotKey.spec("  ") == "control+option+space")
        #expect(HotKey.label("") == "⌃⌥Space")
        #expect(HotKey.label("cmd+shift+k") == "⇧⌘K" || HotKey.label("cmd+shift+k") == "⌘⇧K")
        #expect(HotKey.label("control+option+f5") == "⌃⌥F5")
    }

    // MARK: changing the key

    @MainActor final class Registrar {
        var log: [String] = []
        var refuse: Set<UInt32> = []
        final class Key: HotKeyRegistration {
            let code: UInt32; let registrar: Registrar
            init(code: UInt32, registrar: Registrar) { self.code = code; self.registrar = registrar }
            func unregister() { MainActor.assumeIsolated { registrar.log.append("unregister \(code)") } }
        }
        func register(_ code: UInt32, _ mods: UInt32) -> HotKeyRegistration? {
            log.append("register \(code)")
            return refuse.contains(code) ? nil : Key(code: code, registrar: self)
        }
    }

    @Test @MainActor func aNewKeyIsRegisteredBeforeTheOldOneGoes() {
        let r = Registrar()
        let pen = PenHotKey(register: r.register)
        #expect(pen.change(to: "").outcome == .registered)
        let change = pen.change(to: "cmd+shift+k")
        #expect(change == .init(outcome: .registered, inEffect: "cmd+shift+k", message: nil))
        #expect(r.log == ["register \(kVK_Space)", "register \(kVK_ANSI_K)", "unregister \(kVK_Space)"])
        #expect(pen.inEffect == "cmd+shift+k")
    }

    @Test @MainActor func aKeyMacOSRefusesLeavesTheOldOneWorkingAndSaysSo() {
        let r = Registrar()
        r.refuse = [UInt32(kVK_ANSI_K)]
        let pen = PenHotKey(register: r.register)
        _ = pen.change(to: "")
        let change = pen.change(to: "cmd+shift+k")
        #expect(change.outcome == .refused)
        #expect(change.inEffect == "control+option+space")
        #expect(pen.inEffect == "control+option+space")
        #expect(!r.log.contains("unregister \(kVK_Space)"))
        #expect(change.message?.contains("keeps ⌃⌥Space") == true)
    }

    @Test @MainActor func aKeyThatCantBeParsedChangesNothing() {
        let r = Registrar()
        let pen = PenHotKey(register: r.register)
        _ = pen.change(to: "")
        let change = pen.change(to: "f5")
        #expect(change.outcome == .cantUse)
        #expect(change.inEffect == "control+option+space")
        #expect(r.log == ["register \(kVK_Space)"])
        #expect(change.message?.contains("keeps ⌃⌥Space") == true)
    }

    @Test @MainActor func theSameKeySpelledAnotherWayIsLeftAlone() {
        let r = Registrar()
        let pen = PenHotKey(register: r.register)
        _ = pen.change(to: "control+option+space")
        #expect(pen.change(to: "ctrl+alt+space").outcome == .unchanged)
        #expect(pen.change(to: "").outcome == .unchanged)
        #expect(r.log == ["register \(kVK_Space)"])
    }

    @Test @MainActor func withNothingRegisteredARefusalSaysThePenHasNoKey() {
        let r = Registrar()
        r.refuse = [UInt32(kVK_Space)]
        let change = PenHotKey(register: r.register).change(to: "")
        #expect(change.outcome == .refused)
        #expect(change.inEffect == nil)
        #expect(change.message?.contains("no hotkey") == true)
    }

    // MARK: Settings

    @Test @MainActor func settingsWontSaveAKeyThatCantBeUsed() {
        let model = SettingsModel()
        model.load(config: Config(), packs: [])
        model.hotkey = "f5"
        #expect(model.checkedFields(into: Config()) == nil)
        #expect(model.message != "Saved.")
        #expect(model.message.contains("\"f5\" can't be used as the pen hotkey"))
        model.hotkey = "cmd+shift+k"
        model.message = ""
        #expect(model.checkedFields(into: Config())?.hotkey == "cmd+shift+k")
        #expect(model.message.isEmpty)
        model.hotkey = ""
        #expect(model.checkedFields(into: Config())?.hotkey == "")
    }

    // MARK: captions

    @Test @MainActor func everyCaptionNamesTheKeyInEffect() {
        #expect(AppDelegate.penMenuTitle("cmd+shift+k").hasSuffix(HotKey.label("cmd+shift+k")))
        #expect(AppDelegate.penMenuTitle("") == "Point the Pen   ⌃⌥Space")
        #expect(AppDelegate.watchMenuTitle(watching: true, hotkey: "control+option+f5") == "Stop Watching   ⌃⌥F5")
        #expect(AppDelegate.watchMenuTitle(watching: false, hotkey: "control+option+f5") == "Watch Me")
        #expect(BubbleView.footerKeyWords(watching: false, working: false, hotkey: "⌃⌥F5") == "⌃⌥F5 pen")
        #expect(BubbleView.footerKeyWords(watching: true, working: false, hotkey: "⌃⌥F5") == "⌃⌥F5 stop watching")
        #expect(BubbleView.footerKeyWords(watching: false, working: true, hotkey: "⌃⌥F5") == "⌃⌥F5 stop")
    }

    @Test @MainActor func thePadFollowsTheSettingAfterASave() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hotkey-pad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = Config()
        config.apiKey = "fixture-no-network"
        let learning = WatchLearnSession(operations: .init(
            start: { _ in }, stop: { Recording(dir: root, events: [], meta: WatchMeta(startedAt: "test", clicks: 0)) }, abandon: {},
            summarize: { _, _, _ in throw ClaudeError(message: "Not recording") }, write: { _ in [] }, reload: {}
        ))
        let assistant = Assistant(config: config, watcher: ContextWatcher(), registry: ToolRegistry(root: root, runner: ScriptRunner(config: config)),
                                  shell: ShellState(), learning: learning)
        #expect(assistant.hotkeyLabel == "⌃⌥Space")
        config.hotkey = "control+option+f5"
        assistant.reconfigure(config)
        #expect(assistant.hotkeyLabel == "⌃⌥F5")
    }
}
