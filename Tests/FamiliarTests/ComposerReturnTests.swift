import AppKit
import ApplicationServices
import Testing
@testable import Familiar

/// #333 (Quill ruling A + amendments 1-6): Return in a filled message box goes the send_message way. The single key,
/// a do_steps key step and a "\n" posted while typing are refused there, in ask-first and smooth alike; Shift+Return,
/// an empty box, a search field and a sheet or dialog keep working, and a text area still takes several lines.
@Suite
struct ComposerReturnGuardTests {
    typealias G = IrreversibleGuard

    private func field(_ role: String = "AXTextArea", value: String? = "draft", title: String? = nil,
                       description: String? = nil) -> G.ElementInfo {
        G.ElementInfo(role: role, title: title, description: description, value: value, isSecure: role == "AXSecureTextField")
    }

    @Test(arguments: ["Return", "return", "enter", "Enter", "kp_enter", "cmd+return", "Command+Return", "ctrl+return",
                      "control+enter", "cmd+shift+return", "option+return", "alt+enter", "hyper+return"])
    func aReturnThatCanSendIsRefusedInAFilledMessageBox(combo: String) {
        for role in ["AXTextField", "AXTextArea"] {
            #expect(G.classifyKey(combo, focused: field(role), inSheetOrDialog: false) == .forbidden(G.composerReturnReason), "\(combo) \(role)")
        }
    }

    @Test(arguments: ["shift+return", "Shift+Enter", "⇧+return", "shift + kp_enter"])
    func shiftReturnIsANewLineAndStaysAllowed(combo: String) {
        #expect(G.classifyKey(combo, focused: field(), inSheetOrDialog: false) == .safe)
    }

    @Test
    func otherKeysInAFilledMessageBoxAreUnchanged() {
        for combo in ["tab", "a", "space", "backspace", "cmd+a", "up"] {
            #expect(G.classifyKey(combo, focused: field(), inSheetOrDialog: false) == .safe, "\(combo)")
        }
        // The old forbidden combos keep their own reasons.
        #expect(G.classifyKey("cmd+w", focused: field(), inSheetOrDialog: false) == G.classifyKey("cmd+w"))
    }

    @Test
    func anEmptyBoxASearchFieldASheetAndNoFocusLetReturnThrough() {
        #expect(G.classifyKey("return", focused: field(value: ""), inSheetOrDialog: false) == .safe)
        #expect(G.classifyKey("return", focused: field("AXSearchField"), inSheetOrDialog: false) == .safe)
        #expect(G.classifyKey("return", focused: field("AXComboBox"), inSheetOrDialog: false) == .safe)
        #expect(G.classifyKey("return", focused: field(), inSheetOrDialog: true) == .safe)
        #expect(G.classifyKey("return", focused: nil, inSheetOrDialog: false) == .safe)
        #expect(G.classifyKey("return", focused: G.ElementInfo(role: "AXButton", title: "OK"), inSheetOrDialog: false) == .safe)
    }

    @Test
    func anUnreadableValueCountsAsText() {
        #expect(G.classifyKey("return", focused: field(value: nil), inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
    }

    @Test
    func theAddressBarIsNotExemptAndPointsToOpenURL() {
        let bar = field("AXTextField", value: "example.com", description: "Address and search bar")
        #expect(G.classifyKey("return", focused: bar, inSheetOrDialog: false) == .forbidden(G.addressBarReturnReason))
        #expect(G.classifyTypedReturn("example.com\n", into: field("AXTextField", value: "", description: "Address and search bar"),
                                      inSheetOrDialog: false) == .forbidden(G.addressBarReturnReason))
        let message = G.composerReturnMessage(G.addressBarReturnReason)
        #expect(message.contains("open_url"))
        #expect(!message.contains("send_message"))
    }

    @Test
    func theRefusalNamesOnlySendMessageAndShiftReturn() {
        let message = G.composerReturnMessage(G.composerReturnReason)
        #expect(message.contains("send_message"))
        #expect(message.contains("Shift+Return"))
        #expect(!message.contains("open_url"))
        #expect(!message.lowercased().contains("newline in the type text"))
        #expect(G.composerReturnReason == "Return in a message box with text")
        #expect(G.addressBarReturnReason == "Return in the address bar")
    }

    @Test
    func aTypedNewlineThatCanSendIsRefused() {
        let empty = field(value: "")
        #expect(G.classifyTypedReturn("hello\n", into: empty, inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
        #expect(G.classifyTypedReturn("hello\r", into: empty, inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
        #expect(G.classifyTypedReturn("a\r\nb", into: empty, inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
        #expect(G.classifyTypedReturn("\nhello\n", into: empty, inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
        #expect(G.classifyTypedReturn("\n", into: field(), inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
        #expect(G.classifyTypedReturn("line 1\nline 2", into: field("AXTextField"), inSheetOrDialog: false) == .forbidden(G.composerReturnReason))
    }

    @Test
    func typingWithoutANewlineOrOutsideAComposerIsUnchanged() {
        #expect(G.classifyTypedReturn("hello", into: field(), inSheetOrDialog: false) == .safe)
        #expect(G.classifyTypedReturn("\n\n", into: field(value: ""), inSheetOrDialog: false) == .safe)
        #expect(G.classifyTypedReturn("query\n", into: field("AXSearchField"), inSheetOrDialog: false) == .safe)
        #expect(G.classifyTypedReturn("hello\n", into: field(), inSheetOrDialog: true) == .safe)
        #expect(G.classifyTypedReturn("pw\n", into: field("AXSecureTextField"), inSheetOrDialog: false) == .forbidden("a password field"))
    }
}

@Suite
@MainActor
struct ComposerReturnLadderTests {
    @Test(arguments: [true, false])
    func aSingleReturnKeyInAFilledBoxIsRefusedWithoutAKey(asksFirst: Bool) async {
        for combo in ["return", "cmd+return", "ctrl+return", "enter"] {
            let f = Fixture(role: "AXTextArea", value: "hello team")
            f.ladder.asksFirst = asksFirst
            let result = await f.ladder.run("key", ["text": combo])
            #expect(result.isError, "\(combo)")
            #expect(f.keys.isEmpty, "\(combo)")
            #expect(f.refusals.count == 1, "\(combo)")
            #expect((result.content as? String)?.contains("send_message") == true, "\(combo)")
        }
    }

    @Test(arguments: [true, false])
    func holdingReturnInAFilledBoxIsRefusedToo(asksFirst: Bool) async {
        let f = Fixture(role: "AXTextField", value: "hello")
        f.ladder.asksFirst = asksFirst
        let result = await f.ladder.run("hold_key", ["text": "return", "duration": 1])
        #expect(result.isError)
        #expect(f.refusals.count == 1)
    }

    @Test
    func shiftReturnInAFilledBoxIsPostedOnce() async {
        let f = Fixture(role: "AXTextArea", value: "hello team")
        let result = await f.ladder.run("key", ["text": "shift+return"])
        #expect(!result.isError)
        #expect(f.keys.count == 1)
        #expect(f.keys.first?.1.contains(.maskShift) == true)
        #expect(f.refusals.isEmpty)
    }

    @Test
    func returnInAnEmptyBoxASearchFieldOrADialogIsPosted() async {
        for (role, value, dialog) in [("AXTextArea", "", false), ("AXSearchField", "query", false), ("AXTextField", "name", true)] {
            let f = Fixture(role: role, value: value, inSheetOrDialog: dialog)
            let result = await f.ladder.run("key", ["text": "return"])
            #expect(!result.isError, "\(role)")
            #expect(f.keys.count == 1, "\(role)")
        }
    }

    @Test
    func aFilledBoxFocusedInAnotherWindowOfTheAppIsGuardedToo() async {
        let f = Fixture(role: "AXTextArea", value: "hello", belongsToTarget: false)
        let result = await f.ladder.run("key", ["text": "return"])
        #expect(result.isError)
        #expect(f.keys.isEmpty)
        #expect(f.refusals.count == 1)
    }

    @Test
    func aBoxThatFillsWhileWaitingForThePersonIsCheckedAgainBeforeTheKey() async {
        let f = Fixture(role: "AXTextArea", value: "")
        f.ladder.clearOverride = { [unowned f] in
            f.value = "typed meanwhile"
            return true
        }
        let result = await f.ladder.run("key", ["text": "return"])
        #expect(result.isError)
        #expect(f.keys.isEmpty)
        #expect(f.refusals.count == 1)
    }

    @Test(arguments: [true, false])
    func typingANewlineIntoAFilledTextFieldIsRefusedBeforeAnyInput(asksFirst: Bool) async {
        let f = Fixture(role: "AXTextField", value: "hello")
        f.ladder.asksFirst = asksFirst
        let result = await f.ladder.run("type", ["text": " team\n"])
        #expect(result.isError && result.refused)
        #expect(f.typed.isEmpty)
        #expect(f.refusals.count == 1)
        #expect((result.content as? String)?.contains("send_message") == true)
    }

    @Test(arguments: [true, false])
    func severalLinesGoIntoAFilledTextAreaWithoutPostingReturn(asksFirst: Bool) async {
        let f = Fixture(role: "AXTextArea", value: "Dear team,")
        f.ladder.asksFirst = asksFirst
        let result = await f.ladder.run("type", ["text": "\nline one\nline two"])
        #expect(!result.isError)
        #expect(f.typed.isEmpty)   // no posted keys: the Accessibility insert carries the newlines
        #expect(f.refusals.isEmpty)
    }

    @Test
    func plainTextStillGoesThroughPostedKeys() async {
        let f = Fixture(role: "AXTextArea", value: "Dear team,")
        _ = await f.ladder.run("type", ["text": " see you soon"])
        #expect(f.typed == [" see you soon"])
    }

    @Test(arguments: [true, false])
    func aDoStepsReturnAfterTypingIsRefused(asksFirst: Bool) async {
        let f = Fixture(role: "AXTextArea", value: "hello")
        f.ladder.asksFirst = asksFirst
        f.ladder.setHitsForTesting([1: f.element])
        let result = await f.ladder.doSteps([["type": "hi", "into": 1], ["key": "return"]])
        #expect(result.isError)
        #expect(f.keys.isEmpty)
        #expect(f.refusals.count == 1)
        #expect(f.logged.last == "bg: do_steps n=2 ran=2 end=refused at=key")
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let element = AXUIElementCreateApplication(-23466)
        var keys: [(CGKeyCode, CGEventFlags)] = []
        var typed: [String] = []
        var refusals: [String] = []
        var logged: [String] = []
        var value: String?

        init(role: String, value: String?, inSheetOrDialog: Bool = false, belongsToTarget: Bool = true) {
            self.value = value
            let element = self.element
            let target = TargetWindow(pid: -23466, bundleID: "test.composer", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            ladder.readTypingFocus = { [unowned self] in
                ActionLadder.TypingFocus(element: element, info: IrreversibleGuard.ElementInfo(role: role, value: self.value),
                                         belongsToTarget: belongsToTarget, inSheetOrDialog: inSheetOrDialog)
            }
            ladder.readPressInfo = { [unowned self] _ in IrreversibleGuard.ElementInfo(role: role, value: self.value) }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { _ in }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.postTypedText = { [unowned self] _, text, _ in typed.append(text) }
            ladder.postKey = { [unowned self] _, code, flags in keys.append((code, flags)) }
            ladder.onRefused = { [unowned self] in refusals.append($0.line) }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }
    }
}
