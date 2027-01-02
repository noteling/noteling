import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #427: Space or Return on a focused control that isn't a text field gets the decision a direct press gets.
@Suite
@MainActor
struct FocusedKeyGuardTests {
    typealias E = IrreversibleGuard.ElementInfo
    private static let send = E(role: "AXButton", title: "Send")
    private static let terms = E(role: "AXCheckBox", title: "I accept the terms")

    // MARK: background, single key

    @Test(arguments: ["space", "Space", "Return", "enter", "KP_Enter", "shift+space", "ctrl+Return", "shift+Return"])
    func askFirstAsksBeforeAKeyPressesSendAndADeclinePostsNothing(combo: String) async {
        let f = Fixture(Self.send)
        f.answer = .denied
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.asked == ["Send"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
        #expect(f.text(result).contains("declined"))
        #expect(f.refusals.count == 1)
    }

    @Test(arguments: [("space", CGKeyCode(49)), ("Return", CGKeyCode(36))])
    func aYesPostsTheKeyOnce(combo: String, code: CGKeyCode) async {
        let f = Fixture(Self.send)
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.asked == ["Send"])
        #expect(f.keys == [code])
        #expect(!result.isError)
        #expect(f.text(result).contains("consumed by this press"))
    }

    @Test
    func withAskFirstOffTheKeyGoesAheadThroughTheSameApprovalPath() async {
        let f = Fixture(Self.send)
        let control = ComputerController(backgroundSession: f.ladder, mouseGranted: false)
        let feed = PeekFeed()
        control.peek = feed
        control.asksFirst = false
        defer { control.end() }
        var captions: [String] = []
        control.onCaption = { captions.append($0) }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys == [49])
        #expect(feed.onGoAhead == nil && feed.approvalRequestID == nil)
        #expect(!result.isError)
        #expect(captions.contains("Pressing “Send”"))   // the guard saw it, as it does for a direct press
    }

    @Test(arguments: ["space", "Return"])
    func focusThatMovesWhileTheApprovalIsOpenPostsNothing(combo: String) async {
        let f = Fixture(Self.send)
        f.duringApproval = { $0.focused = E(role: "AXButton", title: "Send"); $0.element = AXUIElementCreateApplication(-23482) }
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.asked == ["Send"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
        #expect(f.logged.contains { $0.contains("check=focus") })
    }

    @Test
    func focusLostWhileTheApprovalIsOpenPostsNothing() async {
        let f = Fixture(Self.send)
        f.duringApproval = { $0.focused = nil }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
    }

    @Test
    func focusThatMovesInTheLastLookAfterAYesPostsNothing() async {
        let f = Fixture(Self.send)
        f.duringSnapshot = { $0.element = AXUIElementCreateApplication(-23482) }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.asked == ["Send"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
    }

    @Test
    func focusThatMovesToSendJustBeforeAHarmlessKeyPostsNothing() async {
        let f = Fixture(Self.terms)
        f.duringSnapshot = { $0.focused = Self.send }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
    }

    @Test(arguments: [true, false])
    func aRepeatedKeyOnSendIsRefusedWithoutAsking(asksFirst: Bool) async {
        let f = Fixture(Self.send)
        f.ladder.asksFirst = asksFirst
        let result = await f.ladder.run("key", ["text": "space", "repeat": 2])
        #expect(f.keys.isEmpty)
        #expect(f.asked.isEmpty)
        #expect(result.isError)
    }

    @Test
    func aRepeatedKeyStopsWhenFocusReachesSend() async {
        let f = Fixture(E(role: "AXButton", title: "Next"))
        f.afterKey = { if $0.keys.count == 2 { $0.focused = Self.send } }
        let result = await f.ladder.run("key", ["text": "Return", "repeat": 4])
        #expect(f.keys == [36, 36])
        #expect(result.isError)
    }

    @Test
    func aMenuItemWithFocusIsRefusedAsADirectPressIs() async {
        let f = Fixture(E(role: "AXMenuItem", title: "Search by Id"))
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.keys.isEmpty)
        #expect(f.asked.isEmpty)
        #expect(f.refusals.count == 1)
        #expect(result.isError)
    }

    @Test
    func sendWithFocusInAnotherWindowOfTheAppIsNotPressed() async {
        let f = Fixture(Self.send)
        f.belongsToTarget = false
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys.isEmpty)
        #expect(f.asked.isEmpty)
        #expect(result.isError)
    }

    @Test
    func aNarrowedRequestAlsoRefusesTheKey() async {
        let f = Fixture(Self.terms)
        f.ladder.pressRefusal = { $0.label == "I accept the terms" ? "not in this request" : nil }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys.isEmpty)
        #expect(f.text(result) == "not in this request")
    }

    /// A yes must not get a key past a narrowed request, so it isn't asked for.
    @Test
    func aNarrowedRequestRefusesTheKeyOnSendWithoutAsking() async {
        let f = Fixture(Self.send)
        f.answer = .approved
        f.ladder.pressRefusal = { $0.label == "Send" ? "not in this request" : nil }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.keys.isEmpty)
        #expect(f.asked.isEmpty)
        #expect(f.text(result) == "not in this request")
    }

    // MARK: background, still free

    @Test
    func harmlessKeysAskNothing() async {
        let cases: [(E?, String)] = [
            (Self.terms, "space"), (Self.send, "Tab"), (Self.send, "shift+Tab"), (Self.send, "Down"), (Self.send, "Right"),
            (Self.send, "Escape"), (E(role: "AXSearchField", title: "Search posts to book", value: "shoes"), "Return"),
            (E(role: "AXTextField", title: "Post title", value: "hi"), "space"),
            (E(role: "AXTextArea", title: "Send a message", value: ""), "Return"),
            (E(role: "AXWebArea", title: "Send money"), "space"),   // scrolls the page
            (nil, "space"), (nil, "Return"),                        // focus can't be read: as before
        ]
        for (focused, combo) in cases {
            let f = Fixture(focused)
            let result = await f.ladder.run("key", ["text": combo])
            #expect(f.keys.count == 1, "\(combo) on \(focused?.label ?? "nothing")")
            #expect(f.asked.isEmpty, "\(combo) on \(focused?.label ?? "nothing")")
            #expect(!result.isError, "\(combo) on \(focused?.label ?? "nothing")")
        }
    }

    @Test
    func aRepeatedSpaceOnAHarmlessControlStillGoes() async {
        let f = Fixture(E(role: "AXButton", title: "Next"))
        let result = await f.ladder.run("key", ["text": "space", "repeat": 3])
        #expect(f.keys == [49, 49, 49])
        #expect(!result.isError)
    }

    @Test
    func aHeldKeyIsRefusedOnSendAndStillGoesOnAHarmlessControl() async {
        let guarded = Fixture(Self.send)
        let refused = await guarded.ladder.run("hold_key", ["text": "space", "duration": 1])
        #expect(refused.isError)
        #expect(guarded.held.isEmpty && guarded.asked.isEmpty)
        let harmless = Fixture(Self.terms)
        let result = await harmless.ladder.run("hold_key", ["text": "space", "duration": 0])
        #expect(!result.isError)
        #expect(harmless.held == [49])
    }

    // MARK: do_steps

    @Test(arguments: ["space", "Return"])
    func aKeyStepOnSendAsksAndADeclineEndsTheBatch(combo: String) async {
        let f = Fixture(Self.send)
        f.answer = .denied
        let result = await f.ladder.doSteps([["key": "Tab"], ["key": combo], ["key": "Tab"]])
        #expect(f.asked == ["Send"])
        #expect(f.keys == [48])
        #expect(result.isError)
        #expect(f.logged.last == "bg: do_steps n=3 ran=2 end=refused at=key")
    }

    @Test
    func anApprovedKeyStepGoesOnceAndTheBatchContinues() async {
        let f = Fixture(Self.send)
        let result = await f.ladder.doSteps([["key": "space"], ["key": "Tab"]])
        #expect(f.asked == ["Send"])
        #expect(f.keys == [49, 48])
        #expect(!result.isError)
    }

    @Test
    func anApprovedKeyStepThatChangesNothingEndsTheBatch() async {
        let f = Fixture(Self.send)
        f.verdict = .noEffect("no change")
        _ = await f.ladder.doSteps([["key": "space"], ["key": "Tab"]])
        #expect(f.keys == [49])
        #expect(f.logged.last?.contains("ran=1") == true)
    }

    // MARK: the mouse loan

    @Test(arguments: ["space", "Return", "cmd+Return", "KP_Enter"])
    func onTheLoanAKeyOnSendIsRefusedWhileAskFirstIsOn(combo: String) async {
        let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: true)
        let result = await control.perform("key", ["text": combo])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
        #expect(control.refusedBy != nil)
    }

    @Test
    func onTheLoanWithAskFirstOffOneKeyGoesAhead() async {
        let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: false)
        let result = await control.perform("key", ["text": "space"])
        #expect(!result.isError)
        #expect(posted.events == [.keyDown, .keyUp])
    }

    @Test
    func onTheLoanAHeldOrRepeatedKeyOnSendIsRefusedEvenWithAskFirstOff() async {
        for (name, input) in [("key", ["text": "space", "repeat": 2]), ("hold_key", ["text": "space", "duration": 0])] as [(String, [String: Any])] {
            let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: false)
            let result = await control.perform(name, input)
            #expect(result.isError, "\(name)")
            #expect(posted.events.isEmpty, "\(name)")
        }
    }

    @Test(arguments: [" ", "\n", "yes please"])
    func onTheLoanTypingASpaceOrNewlineOnSendIsRefused(text: String) async {
        let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: true)
        let result = await control.perform("type", ["text": text])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
    }

    /// `key` types a character it has no key code for, so a literal space or newline follows the rule `type` has.
    @Test(arguments: [" ", "\n", "\r"])
    func onTheLoanALiteralSpaceOrNewlineAsAKeyOnSendIsRefused(text: String) async {
        let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: true)
        let result = await control.perform("key", ["text": text])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
        #expect(control.refusedBy != nil)
    }

    @Test
    func onTheLoanARepeatedLiteralSpaceOnSendIsRefusedEvenWithAskFirstOff() async {
        let (control, posted) = Self.loan(.field(Self.send, inSheetOrDialog: false), asksFirst: false)
        let result = await control.perform("key", ["text": " ", "repeat": 2])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
    }

    @Test
    func onTheLoanALiteralNewlineAsAKeyInAFilledMessageBoxIsRefused() async {
        let (control, posted) = Self.loan(.field(E(role: "AXTextArea", value: "draft"), inSheetOrDialog: false), asksFirst: true)
        let result = await control.perform("key", ["text": "\n"])
        #expect(result.isError)
        #expect(result.content as? String == IrreversibleGuard.composerReturnMessage(IrreversibleGuard.composerReturnReason))
        #expect(posted.events.isEmpty)
    }

    @Test
    func onTheLoanALiteralSpaceOrNewlineAsAKeyStillGoesWhereTypingItWould() async {
        for (el, text, asksFirst) in [(Self.send, " ", false), (Self.terms, " ", true), (E(role: "AXTextArea", value: "draft"), " ", true),
                                      (E(role: "AXTextArea", value: ""), "\n", true), (Self.send, "é", true)] {
            let (control, posted) = Self.loan(.field(el, inSheetOrDialog: false), asksFirst: asksFirst)
            let result = await control.perform("key", ["text": text])
            #expect(!result.isError, "\(text.debugDescription) on \(el.label)")
            #expect(posted.events == [.keyDown, .keyUp], "\(text.debugDescription) on \(el.label)")
        }
    }

    @Test
    func onTheLoanANamelessButtonIsReadByTheTextInsideIt() async {
        let nameless = IrreversibleGuard.ForegroundFocus.field(E(role: "AXButton"), inSheetOrDialog: false,
                                                               inner: E(role: "AXStaticText", value: "Send"))
        let (control, posted) = Self.loan(nameless, asksFirst: true)
        let result = await control.perform("key", ["text": "space"])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
    }

    @Test
    func onTheLoanTheFocusedDefaultButtonOfASheetIsRefusedAsAClickIs() {
        let ok = E(role: "AXButton", title: "OK", isDefaultButton: true)
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: .field(ok, inSheetOrDialog: true, inSheet: true)) != nil)
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: .field(ok, inSheetOrDialog: true)) == nil)   // a dialog that isn't a sheet
    }

    @Test
    func onTheLoanHarmlessKeysStillGo() async {
        for (el, combo) in [(Self.terms, "space"), (Self.send, "Tab"), (Self.send, "Down"), (E(role: "AXSearchField", title: "Search posts", value: "x"), "Return"),
                            (E(role: "AXWebArea", title: "Send money"), "space")] {
            let (control, posted) = Self.loan(.field(el, inSheetOrDialog: false), asksFirst: true)
            let result = await control.perform("key", ["text": combo])
            #expect(!result.isError, "\(combo) on \(el.label)")
            #expect(posted.events == [.keyDown, .keyUp], "\(combo) on \(el.label)")
        }
        let (control, posted) = Self.loan(.unreadable, asksFirst: true)
        let unread = await control.perform("key", ["text": "space"])   // focus can't be read: as before
        #expect(!unread.isError)
        #expect(posted.events == [.keyDown, .keyUp])
    }

    // MARK: fixtures

    @MainActor final class Posted { var events: [CGEventType] = [] }

    private static func loan(_ focus: IrreversibleGuard.ForegroundFocus, asksFirst: Bool) -> (ComputerController, Posted) {
        let f = Fixture(nil)
        let control = ComputerController(backgroundSession: f.ladder, mouseGranted: true)
        control.loanFront = .taskInFront
        control.asksFirst = asksFirst
        control.readForegroundFocus = { focus }
        control.readForegroundDefaultButton = { nil }   // never the app in front on this Mac (#457)
        let posted = Posted()
        control.dispatchEvent = { posted.events.append($0.type) }
        return (control, posted)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var element = AXUIElementCreateApplication(-23481)
        var focused: E?
        var belongsToTarget = true
        var answer: BackgroundActionApproval.Decision = .approved
        var verdict: Verdict = .confirmed("changed")
        var duringApproval: ((Fixture) -> Void)?
        var duringSnapshot: ((Fixture) -> Void)?
        var afterKey: ((Fixture) -> Void)?
        var asked: [String] = []
        var keys: [CGKeyCode] = []
        var held: [CGKeyCode] = []
        var refusals: [String] = []
        var logged: [String] = []

        init(_ focused: E?) {
            self.focused = focused
            let window = AXUIElementCreateApplication(-23480)
            let target = TargetWindow(pid: -23480, bundleID: "test.focusedkey", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            // Weak: the loan tests keep the ladder longer than this fixture.
            ladder.readTypingFocus = { [weak self] in
                guard let self, let info = self.focused else { return nil }
                return ActionLadder.TypingFocus(element: element, info: info, belongsToTarget: belongsToTarget)
            }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [weak self] label in
                guard let self else { return .cancelled }
                asked.append(label)
                duringApproval?(self)
                return answer
            }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { [weak self] _ in
                if let self { duringSnapshot?(self) }
                return AXSnapshot()
            }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { _ in }
            ladder.verifyOverride = { [weak self] _ in self?.verdict ?? .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.postTypedText = { _, _, _ in }
            ladder.postKey = { [weak self] _, code, _ in
                guard let self else { return }
                keys.append(code)
                afterKey?(self)
            }
            ladder.postHeldKey = { [weak self] _, code, _, down in if down { self?.held.append(code) } }
            ladder.onRefused = { [weak self] in self?.refusals.append($0.line) }
            ladder.logBatch = { [weak self] in self?.logged.append($0) }
        }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
