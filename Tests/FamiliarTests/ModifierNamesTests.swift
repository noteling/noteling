import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// The code that posts a key and the checks before it read modifier names from one list, and a key with a modifier that
/// isn't on it is not posted. Before, the modifier was dropped and the bare key went out.
@Suite
@MainActor
struct ModifierNamesTests {
    typealias E = IrreversibleGuard.ElementInfo
    private static let all: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
    private static let draft = E(role: "AXTextArea", value: "draft")
    private static let names: [(String, CGEventFlags)] = [
        ("shift", .maskShift), ("⇧", .maskShift),
        ("ctrl", .maskControl), ("control", .maskControl), ("^", .maskControl), ("⌃", .maskControl),
        ("alt", .maskAlternate), ("option", .maskAlternate), ("opt", .maskAlternate), ("⌥", .maskAlternate),
        ("cmd", .maskCommand), ("command", .maskCommand), ("super", .maskCommand), ("meta", .maskCommand), ("win", .maskCommand), ("⌘", .maskCommand),
    ]

    // MARK: the list

    @Test
    func everyNameIsReadAsItsModifier() {
        for (name, flag) in Self.names {
            #expect(ComputerController.parseCombo("\(name)+s")?.1 == flag, "\(name)")
            #expect(ComputerController.parseCombo(" \(name.uppercased()) + S")?.1 == flag, "\(name)")
        }
        #expect(ComputerController.parseCombo("⇧+⌘+s")?.1 == [.maskShift, .maskCommand])
    }

    @Test(arguments: ["hyper+Return", "hyper+s", "cmd+hyper+s", "⇧⌘+s", "fn+F5"])
    func aComboWithAnUnknownModifierIsNoKey(combo: String) {
        #expect(ComputerController.parseCombo(combo) == nil)
    }

    @Test
    func theForbiddenKeysAreForbiddenUnderEveryName() {
        for (name, flag) in Self.names {
            let forbidden = if case .forbidden = IrreversibleGuard.classifyKey("\(name)+q") { true } else { false }
            #expect(forbidden == (flag == .maskCommand), "\(name)")
        }
        for combo in ["win+shift+w", "⇧+win+w", "win+⌥+w"] {
            #expect(IrreversibleGuard.classifyKey(combo) != .safe, "\(combo)")
        }
    }

    @Test
    func onlyExactlyShiftMakesReturnANewLine() {
        for (name, flag) in Self.names { #expect(IrreversibleGuard.isSendingReturn("\(name)+Return") == (flag != .maskShift), "\(name)") }
        for combo in ["Return", "hyper+Return", "shift+hyper+Return", "⇧+⌘+Return"] { #expect(IrreversibleGuard.isSendingReturn(combo), "\(combo)") }
    }

    // MARK: background

    @Test
    func inTheBackgroundShiftReturnWrittenWithTheSymbolIsPostedWithShift() async {
        let f = Fixture(Self.draft)
        let result = await f.ladder.run("key", ["text": "⇧+Return"])
        #expect(!result.isError)
        #expect(f.posted == [Key(code: 36, flags: .maskShift)])
    }

    @Test(arguments: [("⌥+s", .maskAlternate), ("⌃+s", .maskControl), ("^+s", .maskControl)] as [(String, CGEventFlags)])
    func inTheBackgroundASymbolIsNotDropped(combo: String, flags: CGEventFlags) async {
        let f = Fixture(Self.draft)
        _ = await f.ladder.run("key", ["text": combo])
        #expect(f.posted == [Key(code: 1, flags: flags)])
    }

    @Test
    func inTheBackgroundCommandWrittenWithTheSymbolNeedsTheForeground() async {
        let f = Fixture(Self.draft)
        let result = await f.ladder.run("key", ["text": "⌘+s"])
        #expect(f.text(result).hasPrefix("needs_foreground:"))
        #expect(f.posted.isEmpty)
    }

    @Test
    func inTheBackgroundWinQIsForbidden() async {
        let f = Fixture(Self.draft)
        let result = await f.ladder.run("key", ["text": "win+q"])
        #expect(result.isError)
        #expect(f.text(result).contains("quits the app"))
        #expect(f.posted.isEmpty)
    }

    @Test(arguments: ["key", "hold_key"], ["hyper+Return", "hyper+s"])
    func inTheBackgroundAnUnknownModifierPostsNothing(tool: String, combo: String) async {
        let f = Fixture(E(role: "AXTextField", title: "Name", value: ""))
        let result = await f.ladder.run(tool, ["text": combo, "duration": 0])
        #expect(result.isError)
        #expect(f.text(result).hasPrefix("Unknown key"))
        #expect(f.posted.isEmpty)
    }

    // MARK: on the mouse loan

    @Test(arguments: [("⇧+Return", 36, .maskShift), ("⌘+s", 1, .maskCommand), ("⌥+s", 1, .maskAlternate), ("⌃+s", 1, .maskControl)] as [(String, CGKeyCode, CGEventFlags)])
    func onTheLoanASymbolIsPostedAsItsModifier(combo: String, code: CGKeyCode, flags: CGEventFlags) async {
        for tool in ["key", "hold_key"] {
            let (control, box) = Self.loan(Self.draft)
            let result = await control.perform(tool, ["text": combo, "duration": 0])
            #expect(!result.isError, "\(tool)")
            #expect(box.posted == [Key(code: code, flags: flags), Key(code: code, flags: flags)], "\(tool)")
        }
    }

    @Test(arguments: ["key", "hold_key"], ["win+q", "win+w", "⇧+win+w"])
    func onTheLoanAForbiddenKeyWrittenWithWinIsRefused(tool: String, combo: String) async {
        let (control, box) = Self.loan(nil)
        let result = await control.perform(tool, ["text": combo, "duration": 0])
        #expect(result.isError)
        #expect(control.refusedBy?.contains("never does on its own") == true)
        #expect(box.posted.isEmpty)
    }

    @Test(arguments: ["key", "hold_key"], ["hyper+Return", "hyper+s"])
    func onTheLoanAnUnknownModifierPostsNothing(tool: String, combo: String) async {
        let (control, box) = Self.loan(nil)
        let result = await control.perform(tool, ["text": combo, "duration": 0])
        #expect(result.isError)
        #expect((result.content as? String)?.hasPrefix("Unknown key") == true)
        #expect(box.posted.isEmpty)
    }

    /// Clicks read the same names; one with an unknown modifier still goes, without it.
    @Test
    func aClicksModifiersKeepIgnoringUnknownOnes() {
        #expect(ComputerController.flags("⇧+hyper") == .maskShift)
        #expect(ComputerController.flags("cmd") == .maskCommand)
        #expect(ComputerController.flags("hyper") == [])
        #expect(ComputerController.flags(nil) == [])
    }

    // MARK: fixtures

    struct Key: Equatable {
        var code: CGKeyCode
        var flags: CGEventFlags
    }

    @MainActor final class Box { var posted: [Key] = [] }

    private static func loan(_ focused: E?) -> (ComputerController, Box) {
        let control = ComputerController(backgroundSession: Fixture(nil).ladder, mouseGranted: true)
        control.loanFront = .taskInFront
        control.asksFirst = true
        control.readForegroundFocus = { focused.map { .field($0, inSheetOrDialog: false) } ?? IrreversibleGuard.ForegroundFocus.none }
        control.readForegroundDefaultButton = { nil }
        let box = Box()
        control.dispatchEvent = { box.posted.append(Key(code: CGKeyCode($0.getIntegerValueField(.keyboardEventKeycode)), flags: $0.flags.intersection(all))) }
        return (control, box)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let element = AXUIElementCreateApplication(-23591)
        var posted: [Key] = []

        init(_ focused: E?) {
            let window = AXUIElementCreateApplication(-23590)
            let target = TargetWindow(pid: -23590, bundleID: "test.modifiernames", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            let element = self.element
            ladder.readTypingFocus = {
                focused.map { ActionLadder.TypingFocus(element: element, info: $0, belongsToTarget: true, inSheetOrDialog: false) }
            }
            ladder.readDefaultButton = { nil }
            ladder.requestApproval = { _ in .denied }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.postTypedText = { _, _, _ in Issue.record("typed text") }
            ladder.postKey = { [weak self] _, code, flags in self?.posted.append(Key(code: code, flags: flags)) }
            ladder.postHeldKey = { [weak self] _, code, flags, down in if down { self?.posted.append(Key(code: code, flags: flags)) } }
        }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
