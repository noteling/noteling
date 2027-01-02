import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #429: a Return can press the window's default button while something else has focus, so it gets that
/// button's decision too.
@Suite
@MainActor
struct DefaultButtonReturnTests {
    typealias E = IrreversibleGuard.ElementInfo
    private static let delete = E(role: "AXButton", title: "Delete", isDefaultButton: true)
    private static let ok = E(role: "AXButton", title: "OK", isDefaultButton: true)
    private static let cancel = E(role: "AXButton", title: "Cancel")
    private static let send = E(role: "AXButton", title: "Send")
    private static let name = E(role: "AXTextField", title: "Name", value: "x")

    // MARK: background

    /// With Shift too, and keypad Enter with any modifier: AppKit gives those to the default button (Cmd is below, and
    /// on the mouse loan).
    @Test(arguments: ["Return", "enter", "KP_Enter", "shift+Return", "⇧+Return", "shift+KP_Enter", "ctrl+KP_Enter", "opt+KP_Enter"], [cancel, name, E(role: "AXSearchField", title: "Search"), nil])
    func aReturnThatCanPressDeleteAsksForDeleteAndADeclinePostsNothing(combo: String, focused: E?) async {
        let f = Fixture(focused, button: Self.delete)
        f.answer = .denied
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.asked == ["Delete"])
        #expect(f.keys.isEmpty)
        #expect(result.isError && result.refused)
        #expect(f.refusals.count == 1)
    }

    @Test
    func aYesPostsReturnOnce() async {
        let f = Fixture(Self.cancel, button: Self.delete)
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["Delete"])
        #expect(f.keys == [36])
        #expect(!result.isError)
    }

    @Test(arguments: [("shift+Return", 36), ("ctrl+KP_Enter", 76)] as [(String, CGKeyCode)])
    func aYesPostsAReturnWithAModifierOnce(combo: String, code: CGKeyCode) async {
        let f = Fixture(Self.cancel, button: Self.delete)
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.asked == ["Delete"])
        #expect(f.keys == [code])
        #expect(!result.isError)
    }

    @Test(arguments: ["KP_Enter", "shift+KP_Enter", "ctrl+KP_Enter", "shift+Return"])
    func inATextAreaTheseAreANewLineAndAskNothing(combo: String) async {
        let f = Fixture(E(role: "AXTextArea", value: ""), button: Self.delete)
        let result = await f.ladder.run("key", ["text": combo])
        #expect(!result.isError)
        #expect(f.asked.isEmpty)
        #expect(f.keys.count == 1)
    }

    /// No key with Cmd is posted in the background, so there is nothing to ask about.
    @Test(arguments: ["cmd+KP_Enter", "cmd+Return", "shift+cmd+Return"], [cancel, E(role: "AXTextArea", value: "")])
    func aReturnWithCommandNeedsTheForegroundAndAsksNothing(combo: String, focused: E) async {
        let f = Fixture(focused, button: Self.delete)
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.text(result).hasPrefix("needs_foreground:"))
        #expect(f.asked.isEmpty)
        #expect(f.keys.isEmpty)
    }

    @Test
    func aSheetsDefaultButtonAsksWhateverItsName() async {
        let f = Fixture(Self.name, button: Self.ok)
        f.inSheet = true
        f.answer = .denied
        _ = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["OK"])
        #expect(f.keys.isEmpty)
    }

    @Test
    func whenBothAreGuardedOneQuestionNamesTheDefaultButton() async {
        let f = Fixture(Self.send, button: Self.delete)
        _ = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["Delete"])
        #expect(f.keys == [36])
    }

    @Test
    func aHarmlessDefaultButtonLeavesTheFocusedControlsQuestion() async {
        let f = Fixture(Self.send, button: Self.ok)
        _ = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["Send"])
        #expect(f.keys == [36])
    }

    @Test
    func aFocusedMenuItemIsStillRefusedWithoutAsking() async {
        let f = Fixture(E(role: "AXMenuItem", title: "Open"), button: Self.delete)
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(result.isError)
        #expect(f.asked.isEmpty)
        #expect(f.keys.isEmpty)
    }

    enum Change: CaseIterable { case focusMoves, focusGone, buttonMoves, buttonRenamed, buttonGone }

    /// Case by case: guarded default button, then guarded focused control with a harmless default button.
    @Test(arguments: Change.allCases, [true, false])
    func anyChangeWhileTheQuestionIsOpenPostsNothing(change: Change, defaultIsGuarded: Bool) async {
        let f = Fixture(defaultIsGuarded ? Self.cancel : Self.send, button: defaultIsGuarded ? Self.delete : Self.ok)
        f.duringApproval = { Self.apply(change, $0) }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked.count == 1)
        #expect(result.isError)
        #expect(f.keys.isEmpty)
    }

    @Test(arguments: Change.allCases)
    func anyChangeInTheLastLookAfterAYesPostsNothing(change: Change) async {
        let f = Fixture(Self.cancel, button: Self.delete)
        f.duringSnapshot = { Self.apply(change, $0) }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["Delete"])
        #expect(result.isError)
        #expect(f.keys.isEmpty)
    }

    private static func apply(_ change: Change, _ f: Fixture) {
        switch change {
        case .focusMoves: f.element = AXUIElementCreateApplication(-23582)
        case .focusGone: f.focused = nil
        case .buttonMoves: f.buttonElement = AXUIElementCreateApplication(-23583)
        case .buttonRenamed: f.button = E(role: "AXButton", title: "Erase", isDefaultButton: true)
        case .buttonGone: f.button = nil
        }
    }

    @Test
    func aDefaultButtonThatBecomesDeleteJustBeforeTheKeyPostsNothing() async {
        let f = Fixture(Self.name, button: Self.ok)
        f.duringSnapshot = { $0.button = Self.delete }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(result.isError)
        #expect(f.asked.isEmpty)
        #expect(f.keys.isEmpty)
    }

    @Test(arguments: [true, false])
    func aHeldOrRepeatedReturnIsRefusedWithoutAsking(asksFirst: Bool) async {
        for (tool, input) in [("key", ["text": "Return", "repeat": 2]), ("hold_key", ["text": "Return", "duration": 0])] as [(String, [String: Any])] {
            let f = Fixture(Self.cancel, button: Self.delete)
            let control = ComputerController(backgroundSession: f.ladder, mouseGranted: false)
            if !asksFirst { control.asksFirst = false }
            defer { control.end() }
            let result = await f.ladder.run(tool, input)
            #expect(result.isError, "\(tool)")
            #expect(f.asked.isEmpty && f.keys.isEmpty && f.held.isEmpty, "\(tool)")
        }
    }

    @Test
    func aRepeatedReturnStopsWhenTheDefaultButtonBecomesDelete() async {
        let f = Fixture(Self.cancel, button: Self.ok)
        f.afterKey = { $0.button = Self.delete }
        let result = await f.ladder.run("key", ["text": "Return", "repeat": 3])
        #expect(result.isError)
        #expect(f.keys == [36])
    }

    @Test
    func aDefaultButtonInAnotherWindowOfTheAppIsNotPressed() async {
        let f = Fixture(Self.cancel, button: Self.delete)
        f.belongsToTarget = false
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(result.isError)
        #expect(f.asked.isEmpty && f.keys.isEmpty)
    }

    @Test
    func aNarrowedRequestRefusesWithoutAsking() async {
        let f = Fixture(Self.cancel, button: Self.delete)
        f.ladder.pressRefusal = { $0.title == "Delete" ? "Not part of this request." : nil }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.text(result) == "Not part of this request.")
        #expect(f.asked.isEmpty && f.keys.isEmpty)
    }

    // MARK: the default-button mark (AXWindow may be the parent window, not the sheet, so a control can read as unmarked)

    @Test
    func aSheetsDefaultButtonThatReadsAsUnmarkedStillAsks() async {
        let f = Fixture(Self.name, button: Self.unmarked(Self.ok))
        f.inSheet = true
        f.answer = .denied
        _ = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["OK"])
        #expect(f.keys.isEmpty)
    }

    /// Marked at the question, unmarked when the control itself is read again after the yes.
    @Test(arguments: [ok, delete])
    func aYesHoldsWhenOnlyTheMarkReadsDifferently(button: E) async {
        let f = Fixture(Self.cancel, button: button)
        f.inSheet = true
        f.reread = Self.unmarked(button)
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == [button.label])
        #expect(f.rereads > 0)
        #expect(f.keys == [36])
        #expect(!result.isError)
    }

    @Test(arguments: [E(role: "AXButton", title: "Erase"), E(role: "AXCheckBox", title: "Delete"), E(role: "AXButton", title: "Delete", value: "2"),
                      E(role: "AXButton", title: "Erase", isDefaultButton: true)])
    func aYesDoesNotHoldWhenAnythingElseReadsDifferently(reread: E) async {
        let f = Fixture(Self.cancel, button: Self.delete)
        f.reread = reread
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["Delete"])
        #expect(result.isError)
        #expect(f.keys.isEmpty)
        #expect(f.logged.contains { $0.contains("check=element_info") })
    }

    /// The focused control is what is approved here; the default button is another one, or there is none.
    @Test(arguments: [ok, nil])
    func aChangedMarkOnAnyOtherControlStillRefuses(button: E?) async {
        for marked in [true, false] {
            var focused = Self.send
            focused.isDefaultButton = marked
            let f = Fixture(focused, button: button)
            f.reread = focused
            f.reread?.isDefaultButton = !marked
            let result = await f.ladder.run("key", ["text": "Return"])
            #expect(f.asked == ["Send"], "marked \(marked)")
            #expect(result.isError, "marked \(marked)")
            #expect(f.keys.isEmpty, "marked \(marked)")
            #expect(f.logged.contains { $0.contains("check=element_info") }, "marked \(marked)")
        }
    }

    @Test
    func aChangedMarkStillRefusesADirectPress() async {
        let f = Fixture(nil, button: Self.delete)
        var presses = 0
        f.ladder.readPressInfo = { _ in Self.delete }
        f.ladder.capturePressState = { _ in AXSnapshot() }
        f.ladder.performPress = { _ in presses += 1 }
        f.reread = Self.unmarked(Self.delete)
        let result = await f.ladder.pressElement(f.buttonElement)
        #expect(f.asked == ["Delete"])
        #expect(result.isError)
        #expect(presses == 0)
        #expect(f.logged.contains { $0.contains("check=element_info") })
    }

    private static func unmarked(_ el: E) -> E {
        var el = el
        el.isDefaultButton = false
        return el
    }

    /// Space presses only the focused control, a text area takes Return as a new line, and Return with Ctrl or
    /// Option didn't press the default button in AppKit.
    @Test
    func keysThatDontReachTheDefaultButtonAskNothing() async {
        for (focused, button, combo) in [(Self.cancel, Self.delete, "space"), (Self.cancel, Self.delete, "Tab"), (Self.cancel, Self.delete, "ctrl+Return"),
                                         (Self.cancel, Self.delete, "opt+Return"),
                                         (E(role: "AXTextArea", value: ""), Self.delete, "Return"),
                                         (Self.name, Self.ok, "Return"), (Self.cancel, nil, "Return")] as [(E, E?, String)] {
            let f = Fixture(focused, button: button)
            let result = await f.ladder.run("key", ["text": combo])
            #expect(!result.isError, "\(combo) on \(focused.label)")
            #expect(f.asked.isEmpty, "\(combo) on \(focused.label)")
            #expect(f.keys.count == 1, "\(combo) on \(focused.label)")
        }
    }

    @Test
    func typedTextWithANewLineIsRefusedBeforeTypingAndWithoutOneItIsTyped() async {
        for (text, goes) in [("report\n", false), ("\n", false), ("report", true)] {
            let f = Fixture(Self.name, button: Self.delete)
            let result = await f.ladder.run("type", ["text": text])
            #expect(result.isError == !goes, "\(text.debugDescription)")
            #expect(f.typed == (goes ? [text] : []), "\(text.debugDescription)")
            #expect(f.asked.isEmpty)
        }
    }

    // MARK: on the mouse loan

    @Test(arguments: [("key", "Return"), ("key", "KP_Enter"), ("key", "shift+Return"), ("key", "⇧+Return"), ("key", "cmd+KP_Enter"), ("key", "\n"), ("type", "report\n")])
    func onTheLoanAReturnThatCanPressDeleteIsRefusedWhileAskFirstIsOn(tool: String, text: String) async {
        for focus in [IrreversibleGuard.ForegroundFocus.field(Self.cancel, inSheetOrDialog: true), .field(Self.name, inSheetOrDialog: true), .none] {
            let (control, posted) = Self.loan(focus, button: Self.delete, asksFirst: true)
            let result = await control.perform(tool, ["text": text])
            #expect(result.isError)
            #expect(posted.events.isEmpty)
            #expect(control.refusedBy != nil)
        }
    }

    @Test
    func onTheLoanWithAskFirstOffOneReturnGoesAndAHeldOrRepeatedOneDoesNot() async {
        for (tool, input, goes) in [("key", ["text": "Return"], true), ("key", ["text": "Return", "repeat": 2], false),
                                    ("key", ["text": "\n", "repeat": 2], false), ("type", ["text": "\n\n"], false),
                                    ("hold_key", ["text": "Return", "duration": 0], false)] as [(String, [String: Any], Bool)] {
            let (control, posted) = Self.loan(.field(Self.cancel, inSheetOrDialog: true), button: Self.delete, asksFirst: false)
            let result = await control.perform(tool, input)
            #expect(result.isError == !goes, "\(tool) \(input)")
            #expect(posted.events == (goes ? [.keyDown, .keyUp] : []), "\(tool) \(input)")
        }
    }

    @Test
    func onTheLoanASheetsDefaultButtonThatReadsAsUnmarkedIsRefusedWhileAskFirstIsOn() async {
        for (tool, text, asksFirst) in [("key", "Return", true), ("type", "report\n", true), ("key", "Return", false)] {
            let (control, posted) = Self.loan(.field(Self.name, inSheetOrDialog: true), button: Self.unmarked(Self.ok), inSheet: true, asksFirst: asksFirst)
            let result = await control.perform(tool, ["text": text])
            #expect(result.isError == asksFirst, "\(tool) asksFirst \(asksFirst)")
            #expect(posted.events == (asksFirst ? [] : [.keyDown, .keyUp]), "\(tool) asksFirst \(asksFirst)")
        }
    }

    @Test
    func onTheLoanOtherKeysStillGo() async {
        for (focus, button, combo) in [(Self.cancel, Self.delete, "space"), (Self.cancel, Self.delete, "cmd+Return"), (Self.name, Self.ok, "Return"),
                                       (E(role: "AXTextArea", value: "draft"), Self.delete, "shift+KP_Enter"),
                                       (E(role: "AXTextArea", value: "draft"), Self.delete, "Return"), (Self.cancel, nil, "Return")] as [(E, E?, String)] {
            let (control, posted) = Self.loan(.field(focus, inSheetOrDialog: true), button: button, asksFirst: true)
            let result = await control.perform("key", ["text": combo])
            #expect(!result.isError, "\(combo) on \(focus.label)")
            #expect(posted.events == [.keyDown, .keyUp], "\(combo) on \(focus.label)")
        }
    }

    /// Cmd makes keypad Enter a key equivalent, which the window's buttons get before the text area does.
    @Test
    func onTheLoanCommandKeypadEnterInATextAreaIsRefusedWhileAskFirstIsOn() async {
        let (control, posted) = Self.loan(.field(E(role: "AXTextArea", value: "draft"), inSheetOrDialog: true), button: Self.delete, asksFirst: true)
        let result = await control.perform("key", ["text": "cmd+KP_Enter"])
        #expect(result.isError)
        #expect(posted.events.isEmpty)
    }

    // MARK: a filled field in a sheet (#433): Return goes only as far as the default button's own check

    private static let draft = E(role: "AXTextArea", value: "draft")
    /// Nothing checks these: the key doesn't reach the sheet's default button from this field, or the sheet has no enabled
    /// one (a disabled one reads as none), or the button found isn't the sheet's.
    private static let unchecked: [(focus: E, button: E?, buttonInSheet: Bool, combo: String)] = [
        (name, ok, true, "cmd+Return"), (name, ok, true, "ctrl+Return"), (name, ok, true, "opt+Return"),
        (draft, ok, true, "Return"), (draft, ok, true, "cmd+Return"), (draft, ok, true, "KP_Enter"),
        (name, nil, true, "Return"), (name, ok, false, "Return"),
    ]

    private static func inSheet(_ focused: E, button: E?, buttonInSheet: Bool = true) -> Fixture {
        let f = Fixture(focused, button: button)
        f.fieldInSheet = true
        f.inSheet = buttonInSheet
        return f
    }

    @Test(arguments: [BackgroundActionApproval.Decision.approved, .denied])
    func returnInAFilledFieldInASheetAsksForItsDefaultButton(answer: BackgroundActionApproval.Decision) async {
        let f = Self.inSheet(Self.name, button: Self.ok)
        f.answer = answer
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.asked == ["OK"])
        #expect(f.keys == (answer == .approved ? [36] : []))
        #expect(result.isError == (answer == .denied))
    }

    @Test
    func aReturnInASheetThatNothingChecksIsRefusedAsBefore() async {
        for (focus, button, buttonInSheet, combo) in Self.unchecked {
            let f = Self.inSheet(focus, button: button, buttonInSheet: buttonInSheet)
            let result = await f.ladder.run("key", ["text": combo])
            let about = "\(combo) \(focus.role ?? "") button \(button?.label ?? "none") \(buttonInSheet)"
            #expect(result.isError && f.text(result).contains(IrreversibleGuard.composerReturnReason), "\(about)")
            #expect(f.keys.isEmpty && f.asked.isEmpty, "\(about)")
            #expect(f.refusals.count == 1, "\(about)")
        }
    }

    @Test
    func aNewLineTypedInASheetPostsNoReturn() async {
        let area = Self.inSheet(Self.draft, button: Self.ok)
        let inserted = await area.ladder.run("type", ["text": "one\ntwo"])
        #expect(!inserted.isError)   // through Accessibility
        #expect(area.typed.isEmpty && area.asked.isEmpty)
        for button in [Self.ok, nil] {
            let field = Self.inSheet(Self.name, button: button)
            let result = await field.ladder.run("type", ["text": "report\n"])
            #expect(result.isError && field.typed.isEmpty)
            #expect(field.text(result).contains(button == nil ? IrreversibleGuard.composerReturnReason : "“OK”"))
        }
    }

    @Test
    func onTheLoanReturnInAFilledFieldInASheetGetsItsDefaultButtonsCheck() async {
        for asksFirst in [true, false] {
            let (control, posted) = Self.loan(.field(Self.name, inSheetOrDialog: true, inSheet: true), button: Self.ok, inSheet: true, asksFirst: asksFirst)
            let result = await control.perform("key", ["text": "Return"])
            #expect(result.isError == asksFirst)
            #expect(posted.events == (asksFirst ? [] : [.keyDown, .keyUp]))
            if asksFirst { #expect(Fixture(nil, button: nil).text(result).contains("“OK” needs")) }
        }
    }

    /// With ask-first off, so that only the message-box refusal can stop the key.
    @Test
    func onTheLoanAReturnInASheetThatNothingChecksIsRefusedAsBefore() async {
        for (focus, button, buttonInSheet, combo) in Self.unchecked {
            for (tool, text) in [("key", combo)] + (combo == "Return" ? [("type", "one\ntwo")] : []) {
                let (control, posted) = Self.loan(.field(focus, inSheetOrDialog: true, inSheet: true), button: button, inSheet: buttonInSheet, asksFirst: false)
                let result = await control.perform(tool, ["text": text])
                let about = "\(tool) \(combo) \(focus.role ?? "") button \(button?.label ?? "none") \(buttonInSheet)"
                #expect(result.isError && Fixture(nil, button: nil).text(result).contains(IrreversibleGuard.composerReturnReason), "\(about)")
                #expect(posted.events.isEmpty, "\(about)")
            }
        }
    }

    // MARK: which button (#429: the choice itself, without an app)

    /// A window as a tree of names. Every sheet is a child of what it is attached to.
    private struct Tree {
        var children: [String: [String]] = [:]
        var buttons: [String: String] = [:]
        var enabled: [String: Bool] = [:]

        @MainActor func pick(from start: String) -> String? {
            let found = ActionLadder.defaultButton(of: start, reading: .init(
                children: { children[$0] ?? [] }, role: { $0.hasPrefix("sheet") ? "AXSheet" : $0 == "window" ? "AXWindow" : "AXGroup" },
                defaultButton: { buttons[$0] }, enabled: { enabled[$0] }))
            return found.map { "\($0.element)\($0.inSheet ? " in sheet" : "")" }
        }
    }

    private static let stacked = Tree(children: ["window": ["group", "sheet1"], "sheet1": ["group", "sheet2"]],
                                      buttons: ["window": "Open", "sheet1": "Save", "sheet2": "Replace"],
                                      enabled: ["Open": true, "Save": true, "Replace": true])

    @Test
    func withoutASheetTheWindowsOwnButtonCounts() {
        #expect(Tree(children: ["window": ["group"]], buttons: ["window": "Open"], enabled: ["Open": true]).pick(from: "window") == "Open")
        #expect(Tree(children: ["window": ["group"]]).pick(from: "window") == nil)
    }

    @Test(arguments: ["window", "sheet1"])
    func anOpenSheetsButtonCounts(start: String) {
        var tree = Self.stacked
        tree.children["sheet1"] = ["group"]
        #expect(tree.pick(from: start) == "Save in sheet")
    }

    @Test(arguments: ["window", "sheet1", "sheet2"])
    func theInnermostOfTwoStackedSheetsCounts(start: String) {
        #expect(Self.stacked.pick(from: start) == "Replace in sheet")
    }

    @Test(arguments: ["window", "sheet1", "sheet2"])
    func aSheetWithoutADefaultButtonNeverFallsBack(start: String) {
        var tree = Self.stacked
        tree.buttons["sheet2"] = nil
        #expect(tree.pick(from: start) == nil)
    }

    @Test
    func aDisabledButtonDoesNotCountAndNothingReplacesIt() {
        var tree = Self.stacked
        tree.enabled["Replace"] = false
        #expect(tree.pick(from: "window") == nil)
        #expect(Tree(buttons: ["window": "Open"], enabled: ["Open": false]).pick(from: "window") == nil)
    }

    @Test
    func aButtonWhoseEnabledStateCannotBeReadStillCounts() {
        var tree = Self.stacked
        tree.enabled = [:]
        #expect(tree.pick(from: "window") == "Replace in sheet")
        #expect(Tree(buttons: ["window": "Open"]).pick(from: "window") == "Open")
    }

    @Test
    func sheetsThatNeverEndStillGiveAnAnswer() {
        let tree = Tree(children: ["window": ["sheet1"], "sheet1": ["sheet1"]], buttons: ["window": "Open", "sheet1": "Save"])
        #expect(tree.pick(from: "window") == "Save in sheet")
    }

    // MARK: fixtures

    @MainActor final class Posted { var events: [CGEventType] = [] }

    private static func loan(_ focus: IrreversibleGuard.ForegroundFocus, button: E?, inSheet: Bool = false, asksFirst: Bool) -> (ComputerController, Posted) {
        let control = ComputerController(backgroundSession: Fixture(nil, button: nil).ladder, mouseGranted: true)
        control.loanFront = .taskInFront
        control.asksFirst = asksFirst
        control.readForegroundFocus = { focus }
        control.readForegroundDefaultButton = { button.map { .control($0, inSheet: inSheet, inner: nil) } }
        let posted = Posted()
        control.dispatchEvent = { posted.events.append($0.type) }
        return (control, posted)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var element = AXUIElementCreateApplication(-23581)
        var buttonElement = AXUIElementCreateApplication(-23584)
        var focused: E?
        var button: E?
        var inSheet = false
        var fieldInSheet = false
        var belongsToTarget = true
        var answer: BackgroundActionApproval.Decision = .approved
        var duringApproval: ((Fixture) -> Void)?
        var duringSnapshot: ((Fixture) -> Void)?
        var afterKey: ((Fixture) -> Void)?
        var asked: [String] = []
        var keys: [CGKeyCode] = []
        var held: [CGKeyCode] = []
        var typed: [String] = []
        var refusals: [String] = []
        var logged: [String] = []
        /// What the approved control reads as after the yes; nil leaves that comparison out.
        var reread: E? {
            didSet {
                ladder.readApprovedInfo = { [weak self] _ in
                    guard let self, let info = reread else { return E() }
                    rereads += 1
                    return info
                }
            }
        }
        var rereads = 0

        init(_ focused: E?, button: E?) {
            self.focused = focused
            self.button = button
            let window = AXUIElementCreateApplication(-23580)
            let target = TargetWindow(pid: -23580, bundleID: "test.defaultbutton", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            // Weak: the loan tests keep the ladder longer than this fixture.
            ladder.readTypingFocus = { [weak self] in
                guard let self, let info = self.focused else { return nil }
                return ActionLadder.TypingFocus(element: element, info: info, belongsToTarget: belongsToTarget, inSheetOrDialog: true, inSheet: fieldInSheet)
            }
            ladder.readDefaultButton = { [weak self] in
                guard let self, let info = self.button else { return nil }
                return ActionLadder.DefaultButton(element: buttonElement, info: info, inSheet: inSheet, belongsToTarget: belongsToTarget)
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
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.postTypedText = { [weak self] _, text, _ in self?.typed.append(text) }
            ladder.postKey = { [weak self] _, code, _ in
                guard let self else { return }
                keys.append(code)
                afterKey?(self)
            }
            ladder.postHeldKey = { [weak self] _, code, _, down in if down { self?.held.append(code) } }
            ladder.logBatch = { [weak self] in self?.logged.append($0) }
            ladder.onRefused = { [weak self] in self?.refusals.append($0.line) }
        }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
