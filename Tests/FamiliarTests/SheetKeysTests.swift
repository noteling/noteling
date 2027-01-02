import AppKit
import FamiliarContracts
import Foundation
import Testing
@testable import Familiar

/// #449: keys for a task that works in a sheet. The app's windows are described here, but which window is made main
/// and which one takes the keys is decided by the real code.
@MainActor
struct SheetKeysTests {
    private typealias E = IrreversibleGuard.ElementInfo
    private static let ok = E(role: "AXButton", title: "OK", isDefaultButton: true)

    // MARK: getting keys to the sheet

    @Test(arguments: ["Tab", "Escape", "Down", "BackSpace", "space"])
    func aKeyReachesTheSheetThroughTheWindowUnderIt(_ combo: String) async {
        let f = Fixture()
        let r = await f.key(combo)
        #expect(f.keys.count == 1, "\(f.text(r))")
        #expect(f.madeMain == [Fixture.parent])
        #expect(f.presses.isEmpty)
    }

    @Test func aSheetOnASheetUsesTheWindowUnderBoth() async {
        let f = Fixture()
        f.parents[Fixture.sheet] = Fixture.outerSheet
        f.parents[Fixture.outerSheet] = Fixture.parent
        _ = await f.key("Tab")
        #expect(f.keys.count == 1)
        #expect(f.madeMain == [Fixture.parent])
    }

    @Test func nothingIsSentWhenTheAppsKeysGoToAnotherWindow() async {
        let f = Fixture()
        f.focusAfterMain = Fixture.other
        let r = await f.key("Tab")
        #expect(f.keys.isEmpty)
        #expect(f.text(r).contains("keys don't go to this sheet"))
        #expect(!r.isError)
    }

    @Test func aMinimizedWindowUnderTheSheetIsLeftAlone() async {
        let f = Fixture()
        f.minimized = [Fixture.parent]
        let r = await f.key("Tab")
        #expect(f.keys.isEmpty)
        #expect(f.madeMain.isEmpty)
        #expect(f.text(r).contains("Not done"))
    }

    @Test func aSheetWhoseWindowCantBeReadGetsNoKey() async {
        let f = Fixture()
        f.parents[Fixture.sheet] = nil
        _ = await f.key("Tab")
        #expect(f.keys.isEmpty)
        #expect(f.madeMain.isEmpty)
    }

    @Test func anOrdinaryWindowIsNotHeldToTheSheetsCheck() async {
        let f = Fixture()
        f.roles[Fixture.sheet] = "AXWindow"
        f.ladder.makeMainForTyping = { _ in true }
        f.focus = Fixture.other
        _ = await f.key("Return")
        #expect(f.keys == [36])
        #expect(f.presses.isEmpty)
    }

    @Test func aWindowThatDoesNotBecomeMainGetsNoKey() async {
        let f = Fixture()
        f.focus = Fixture.sheet
        f.becomesMain = false
        let r = await f.key("Tab")
        #expect(f.keys.isEmpty)
        #expect(f.text(r).contains("isn't the app's main window"))
    }

    @Test func nobodyIsAskedAboutAKeyThatCantReachTheSheet() async {
        let f = Fixture()
        f.focused = E(role: "AXButton", title: "Place order")
        f.focusAfterMain = Fixture.other
        let r = await f.key("space")
        #expect(f.asked.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("keys don't go to this sheet"))
    }

    /// The person's answer is a click elsewhere, and the app can take a moment to give the sheet its keys back.
    @Test func theSheetGetsAMomentToTakeKeysAgainAfterTheAnswer() async {
        let f = Fixture()
        f.duringApproval = { $0.looksElsewhere = 1 }
        _ = await f.key("Return")
        #expect(f.presses == [Fixture.okButton])
    }

    // MARK: Open and Save panels

    @Test(arguments: [Fixture.sheet, Fixture.outerSheet])
    func anOpenOrSavePanelStaysRefused(_ panel: pid_t) async {
        for combo in ["Return", "Tab", "Escape"] {
            let f = Fixture()
            f.parents[Fixture.sheet] = Fixture.outerSheet
            f.parents[Fixture.outerSheet] = Fixture.parent
            f.panels = [panel]
            let r = await f.key(combo)
            #expect(f.keys.isEmpty && f.presses.isEmpty && f.asked.isEmpty)
            #expect(f.madeMain.isEmpty)
            #expect(f.text(r).contains("isn't the app's main window"))
        }
        let f = Fixture()
        f.panels = [Fixture.sheet]
        _ = await f.ladder.run("type", ["text": "report"])
        #expect(f.typed.isEmpty)
    }

    // MARK: every key is checked

    @Test func theSecondKeyIsNotSentOnceTheSheetClosed() async {
        let f = Fixture()
        f.afterKey = { $0.focus = Fixture.parent; $0.focused = E(role: "AXSecureTextField", isSecure: true) }
        let r = await f.ladder.run("key", ["text": "Escape", "repeat": 2])
        #expect(f.keys == [53])
        #expect(f.text(r).contains("Pressed Escape 1 of 2 times"))
        #expect(f.refusals.isEmpty, "what is behind the sheet isn't judged")
    }

    @Test func aButtonBehindAClosedSheetIsNotNamed() async {
        let f = Fixture()
        f.focused = E(role: "AXButton", title: "More")
        f.afterKey = { $0.focus = Fixture.parent; $0.focused = E(role: "AXButton", title: "Place order") }
        let r = await f.ladder.run("key", ["text": "space", "repeat": 2])
        #expect(f.keys == [49])
        #expect(f.text(r).contains("Pressed space 1 of 2 times"))
    }

    @Test func theWindowIsCheckedAgainJustBeforeTheKey() async {
        let f = Fixture()
        f.duringSnapshot = { $0.focus = Fixture.parent }
        _ = await f.key("Tab")
        #expect(f.keys.isEmpty)
    }

    /// The sheet can also close while the checks between two keys run.
    @Test func theWindowIsCheckedAfterTheOtherChecksToo() async {
        let f = Fixture()
        f.onFocusRead = { if !$0.keys.isEmpty { $0.focus = Fixture.parent } }
        _ = await f.ladder.run("key", ["text": "Tab", "repeat": 2])
        #expect(f.keys.count == 1)
    }

    @Test func aHeldKeyIsRefused() async {
        let f = Fixture()
        let r = await f.ladder.run("hold_key", ["text": "Down", "duration": 1])
        #expect(f.held.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("held down"))
    }

    // MARK: typing

    @Test func textIsTypedIntoTheSheet() async {
        let f = Fixture()
        let r = await f.ladder.run("type", ["text": "Ada"])
        #expect(f.typed == ["A", "d", "a"])
        #expect(f.text(r) == "OK")
    }

    @Test func typingStopsWhereTheSheetStopsTakingKeys() async {
        let f = Fixture()
        f.afterCharacter = { if $0.typed.count == 2 { $0.focus = Fixture.parent } }
        let r = await f.ladder.run("type", ["text": "Ada"])
        #expect(f.typed == ["A", "d"])
        #expect(f.text(r).contains("may already be there"))
        #expect(f.verified == 0, "neither checked as typed nor inserted a second time")
    }

    @Test func textThatWasNeverStartedIsInsertedInstead() async {
        let f = Fixture()
        f.duringSnapshot = { $0.focus = Fixture.parent }
        let r = await f.ladder.run("type", ["text": "Ada"])
        #expect(f.typed.isEmpty)
        #expect(f.verified == 1)
        #expect(f.text(r) == "OK")
    }

    @Test(arguments: ["Ada\n", "\nAda", "Ada\tLovelace"])
    func aNewLineOrATabIsNeverTypedAsAKey(_ text: String) async {
        let f = Fixture()
        f.button = nil
        f.focused = E(role: "AXTextArea", value: "")   // empty: the composer guard lets a leading new line through
        _ = await f.ladder.run("type", ["text": text])
        #expect(f.typed.isEmpty)
        #expect(f.verified == 1)
    }

    // MARK: Return presses the default button

    @Test(arguments: ["Return", "KP_Enter"])
    func returnPressesTheDefaultButtonOnce(_ combo: String) async {
        let f = Fixture()
        let r = await f.key(combo)
        #expect(f.asked == ["OK"])
        #expect(f.presses == [Fixture.okButton])
        #expect(f.keys.isEmpty)
        #expect(f.text(r).contains("Noteling pressed “OK” instead of sending Return."))
        #expect(f.text(r).contains("The user approved"))
    }

    @Test func withAskingOffNobodyIsSaidToHaveApproved() async {
        let f = Fixture()
        f.answer = .notAsked
        let r = await f.key("Return")
        #expect(f.presses == [Fixture.okButton])
        #expect(f.text(r).contains("Noteling pressed “OK” instead of sending Return."))
        #expect(!f.text(r).contains("The user approved"))
        #expect(f.text(r).contains("without asking"))
    }

    @Test(arguments: [Verdict.noEffect("same"), .unverifiable("no reading")])
    func anUncertainPressIsNotRepeated(_ verdict: Verdict) async {
        let f = Fixture()
        f.verdict = verdict
        let r = await f.key("Return")
        #expect(f.presses.count == 1)
        #expect(f.keys.isEmpty)
        #expect(f.text(r).contains("do not press again"))
    }

    @Test func aButtonWithoutAPressIsNotAskedAbout() async {
        let f = Fixture()
        f.pressable = false
        let r = await f.key("Return")
        #expect(f.asked.isEmpty && f.presses.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("Click it instead"))
    }

    @Test func aButtonThatLostItsPressWhileAskingIsNotPressed() async {
        let f = Fixture()
        f.duringSnapshot = { $0.pressable = false }
        let r = await f.key("Return")
        #expect(f.asked == ["OK"])
        #expect(f.presses.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("Click it instead"))
        #expect(f.text(r).contains("needs a new approval"))
    }

    @Test func aSheetThatLostTheKeysWhileAskingIsNotAnswered() async {
        let f = Fixture()
        f.duringSnapshot = { $0.focus = Fixture.other }
        let r = await f.key("Return")
        #expect(f.presses.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("needs a new approval"))
        let during = Fixture()
        during.duringApproval = { $0.focusAfterMain = Fixture.other }
        let r2 = await during.key("Return")
        #expect(during.presses.isEmpty && during.keys.isEmpty)
        #expect(during.text(r2).contains("needs a new approval"))
    }

    @Test func aChangedOrDeclinedButtonIsNotPressed() async {
        let changed = Fixture()
        changed.duringApproval = { $0.button = E(role: "AXButton", title: "Delete", isDefaultButton: true) }
        _ = await changed.key("Return")
        #expect(changed.presses.isEmpty && changed.keys.isEmpty)
        let declined = Fixture()
        declined.answer = .denied
        _ = await declined.key("Return")
        #expect(declined.presses.isEmpty && declined.keys.isEmpty)
    }

    /// Return can mean something else there, so it stays a key.
    @Test(arguments: ["search", "combo", "cell", "web", "unknown container", "shift", "button"])
    func returnFromAnythingElseIsSentAsAKey(_ kind: String) async {
        let f = Fixture()
        switch kind {
        case "search": f.focused = E(role: "AXTextField", subrole: "AXSearchField")
        case "combo": f.focused = E(role: "AXComboBox")
        case "cell": f.roles[Fixture.group] = "AXCell"
        case "web": f.roles[Fixture.group] = "AXWebArea"
        case "unknown container": f.roles[Fixture.group] = nil
        case "button": f.focused = E(role: "AXButton", title: "More")
        default: break
        }
        _ = await f.key(kind == "shift" ? "shift+Return" : "Return")
        #expect(f.keys == [36])
        #expect(f.presses.isEmpty)
    }

    @Test func aFieldInAPlainGroupOrStraightInTheSheetIsOrdinary() async {
        let f = Fixture()
        f.parents[Fixture.field] = Fixture.sheet
        _ = await f.key("Return")
        #expect(f.presses == [Fixture.okButton])
    }

    // MARK: Return while the task works in the window behind the sheet

    @Test func fromTheWindowBehindReturnPressesTheSheetsButtonOnce() async {
        let f = Fixture(worksIn: Fixture.parent)
        let r = await f.key("Return")
        #expect(f.asked == ["OK"])
        #expect(f.presses == [Fixture.okButton])
        #expect(f.keys.isEmpty)
        #expect(f.text(r).contains("Noteling pressed “OK” instead of sending Return."))
        let unasked = Fixture(worksIn: Fixture.parent)
        unasked.answer = .notAsked
        #expect(!unasked.text(await unasked.key("Return")).contains("The user approved"))
        #expect(unasked.presses == [Fixture.okButton])
    }

    @Test func fromTheWindowBehindAButtonWithoutAPressIsNotAskedAbout() async {
        let f = Fixture(worksIn: Fixture.parent)
        f.pressable = false
        _ = await f.key("Return")
        #expect(f.asked.isEmpty && f.presses.isEmpty && f.keys.isEmpty)
    }

    /// The field, the button and the window with focus must be one sheet of our window, or nobody is asked.
    @Test(arguments: ["button in a sheet on it", "field in a sheet on it", "focus on another sheet"])
    func fromTheWindowBehindAnotherSheetsButtonIsNotPressed(_ kind: String) async {
        let f = Fixture(worksIn: Fixture.parent)
        f.parents[Fixture.outerSheet] = Fixture.sheet
        switch kind {
        case "button in a sheet on it": f.parents[Fixture.okButton] = Fixture.outerSheet
        case "field in a sheet on it": f.parents[Fixture.group] = Fixture.outerSheet; f.focusAfterMain = Fixture.outerSheet
        default: f.focusAfterMain = Fixture.outerSheet
        }
        let r = await f.key("Return")
        #expect(f.asked.isEmpty && f.presses.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("Not "))
    }

    @Test func fromTheWindowBehindASheetOnASheetIsAnswered() async {
        let f = Fixture(worksIn: Fixture.parent)
        f.parents[Fixture.sheet] = Fixture.outerSheet
        f.parents[Fixture.outerSheet] = Fixture.parent
        _ = await f.key("Return")
        #expect(f.presses == [Fixture.okButton])
    }

    /// The key goes on as it did before: another window's sheet, a panel, no readable field, another kind of field.
    @Test(arguments: ["another window's sheet", "panel", "sheet on a panel", "no focus", "search"])
    func fromTheWindowBehindEverythingElseStaysAKey(_ kind: String) async {
        let f = Fixture(worksIn: Fixture.parent)
        switch kind {
        case "another window's sheet": f.parents[Fixture.sheet] = Fixture.other
        case "panel": f.panels = [Fixture.sheet]
        case "sheet on a panel":
            f.parents[Fixture.sheet] = Fixture.outerSheet
            f.parents[Fixture.outerSheet] = Fixture.parent
            f.panels = [Fixture.outerSheet]
        case "no focus": f.focused = nil
        default: f.focused = E(role: "AXTextField", subrole: "AXSearchField")
        }
        _ = await f.key("Return")
        #expect(f.keys == [36])
        #expect(f.presses.isEmpty)
    }

    @Test func fromTheWindowBehindOtherKeysAreSentAsBefore() async {
        for combo in ["Tab", "Escape"] {
            let f = Fixture(worksIn: Fixture.parent)
            _ = await f.key(combo)
            #expect(f.keys.count == 1 && f.presses.isEmpty)
        }
    }

    /// The sheet closes, or another one opens, while the person decides or in the last moment before the press.
    @Test(arguments: ["closed", "button moved", "field moved", "field gone", "sheet moved", "all moved"], [true, false])
    func fromTheWindowBehindAChangedSheetIsNotAnswered(_ kind: String, _ whileAsking: Bool) async {
        let f = Fixture(worksIn: Fixture.parent)
        f.parents[Fixture.outerSheet] = Fixture.sheet
        let change: (Fixture) -> Void = {
            switch kind {
            case "closed": $0.focus = Fixture.parent; $0.focusAfterMain = Fixture.parent
            case "button moved": $0.parents[Fixture.okButton] = Fixture.outerSheet
            case "field moved": $0.parents[Fixture.group] = Fixture.outerSheet
            case "field gone": $0.focused = nil
            case "all moved":
                $0.parents[Fixture.group] = Fixture.outerSheet; $0.parents[Fixture.okButton] = Fixture.outerSheet
                $0.focus = Fixture.outerSheet; $0.focusAfterMain = Fixture.outerSheet
            default: $0.parents[Fixture.sheet] = Fixture.other
            }
        }
        if whileAsking { f.duringApproval = change } else { f.duringSnapshot = change }
        let r = await f.key("Return")
        #expect(f.asked == ["OK"])
        #expect(f.presses.isEmpty && f.keys.isEmpty)
        #expect(f.text(r).contains("new approval"))
    }

    // MARK: what stays refused

    @Test func aFilledFieldWithoutADefaultButtonAndASharedAppStayRefused() async {
        let filled = Fixture()
        filled.focused = E(role: "AXTextField", value: "hello")
        filled.button = nil
        _ = await filled.key("Return")
        #expect(filled.keys.isEmpty && filled.presses.isEmpty)
        #expect(filled.refusals.count == 1)
        let shared = Fixture()
        shared.ladder.target.sharedWithHuman = true
        let r = await shared.key("Return")
        #expect(shared.keys.isEmpty && shared.presses.isEmpty && shared.asked.isEmpty)
        #expect(shared.text(r).contains("needs_foreground"))
    }

    @Test func aMessageIsNeverSentFromASheet() async {
        let f = Fixture()
        var returns = 0
        f.ladder.postMessageReturn = { _ in returns += 1 }
        let r = await f.ladder.sendCheckedMessage(asked: true) { true }
        #expect(returns == 0)
        #expect(f.madeMain.isEmpty)
        #expect(f.text(r).contains("cannot receive a background Return"))
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        nonisolated static let app: pid_t = -44900, parent: pid_t = -44901, sheet: pid_t = -44902, outerSheet: pid_t = -44903
        nonisolated static let other: pid_t = -44904, field: pid_t = -44905, okButton: pid_t = -44906, group: pid_t = -44907

        let ladder: ActionLadder
        var roles: [pid_t: String] = [parent: "AXWindow", sheet: "AXSheet", outerSheet: "AXSheet", other: "AXWindow", group: "AXGroup"]
        var parents: [pid_t: pid_t] = [sheet: parent, field: group, group: sheet, okButton: sheet]
        var minimized: Set<pid_t> = []
        var panels: Set<pid_t> = []
        /// The window the app's keys go to; making the window under the sheet main moves them to `focusAfterMain`.
        var focus = other
        var focusAfterMain = sheet
        var main = other
        var madeMain: [pid_t] = []
        var becomesMain = true
        /// How many looks still find the keys in another window.
        var looksElsewhere = 0
        var focused: E? = E(role: "AXTextField")
        var button: E? = SheetKeysTests.ok
        var pressable = true
        var answer: BackgroundActionApproval.Decision = .approved
        var verdict: Verdict = .confirmed("changed")
        var duringApproval: ((Fixture) -> Void)?
        var duringSnapshot: ((Fixture) -> Void)?
        var afterKey: ((Fixture) -> Void)?
        var afterCharacter: ((Fixture) -> Void)?
        var onFocusRead: ((Fixture) -> Void)?
        var asked: [String] = [], refusals: [String] = [], typed: [String] = []
        var keys: [CGKeyCode] = [], held: [CGKeyCode] = []
        var presses: [pid_t] = []
        var verified = 0

        nonisolated static func el(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }
        /// macOS gives no process ID back for these made-up elements, so they are told apart by comparing them.
        nonisolated static func id(_ el: AXUIElement) -> pid_t {
            [app, parent, sheet, outerSheet, other, field, okButton, group].first { CFEqual(Self.el($0), el) } ?? 0
        }

        /// `worksIn`: the window the task works in, the sheet or the window behind it.
        init(worksIn window: pid_t = sheet) {
            let target = TargetWindow(pid: Self.app, bundleID: "test.sheetkeys", appName: "Fixture", cgWindowID: 0,
                                      axApp: Self.el(Self.app), axWindow: Self.el(window), toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 420, height: 200), title: "")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            ladder.keyWindow = KeyWindow(
                role: { [unowned self] in roles[Self.id($0)] }, subrole: { _ in nil },
                parent: { [unowned self] in parents[Self.id($0)].map(Self.el) },
                minimized: { [unowned self] in minimized.contains(Self.id($0)) },
                filePanel: { [unowned self] in panels.contains(Self.id($0)) },
                setMain: { [unowned self] in
                    let window = Self.id($0)
                    madeMain.append(window)
                    // As measured: a sheet refuses to become main.
                    guard roles[window] == "AXWindow", becomesMain else { return }
                    main = window
                    if window == Self.parent { focus = focusAfterMain }
                },
                isMain: { [unowned self] in main == Self.id($0) },
                focused: { [unowned self] in
                    if looksElsewhere > 0 { looksElsewhere -= 1; return Self.el(Self.other) }
                    return Self.el(focus)
                }, same: { CFEqual($0, $1) })
            ladder.readTypingFocus = { [unowned self] in
                onFocusRead?(self)
                return focused.map { .init(element: Self.el(Self.field), info: $0, belongsToTarget: true, inSheetOrDialog: true, inSheet: true) }
            }
            ladder.readDefaultButton = { [unowned self] in
                button.map { .init(element: Self.el(Self.okButton), info: $0, inSheet: true, belongsToTarget: true) }
            }
            ladder.isPressable = { [unowned self] _ in pressable }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [unowned self] label in
                asked.append(label)
                duringApproval?(self)
                return answer
            }
            ladder.captureTypingState = { [unowned self] _ in duringSnapshot?(self); return AXSnapshot() }
            ladder.verifyOverride = { [unowned self] _ in verified += 1; return verdict }
            ladder.clearOverride = { true }
            ladder.performPress = { [unowned self] in presses.append(Self.id($0)) }
            ladder.postKey = { [unowned self] _, code, _ in keys.append(code); afterKey?(self) }
            ladder.postHeldKey = { [unowned self] _, code, _, down in if down { held.append(code) } }
            // As PidEvents.type: asks before each character.
            ladder.postTypedText = { [unowned self] _, text, cancelled in
                for ch in text {
                    if cancelled() { return }
                    typed.append(String(ch))
                    afterCharacter?(self)
                }
            }
            ladder.logBatch = { _ in }
            // An ordinary window is made main by the app itself, which isn't there.
            if window == Self.parent { ladder.makeMainForTyping = { [unowned self] _ in focus = focusAfterMain; return true } }
            ladder.onRefused = { [unowned self] in refusals.append($0.line) }
        }

        func key(_ combo: String) async -> ToolResult { await ladder.run("key", ["text": combo]) }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
