import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

extension LoanFront {
    /// The task's window is in front everywhere, and nothing on this Mac is read or changed.
    static var taskInFront: LoanFront {
        LoanFront(atPoint: { _, _ in nil }, atKeys: { _ in nil }, panelAtPoint: { _ in false }, panelAtKeys: { false },
                  bringForward: { _ in nil }, frontmost: { nil }, activate: { _ in })
    }
}

/// #493: clicks and keys on the mouse loan are real ones, so they go to whatever is in front. Nothing is sent unless
/// that is the task's window.
@Suite
@MainActor
struct LoanFrontTests {
    typealias Block = LoanFront.Block
    typealias Owner = LoanFront.Owner
    nonisolated static let blocks: [Block] = [.app("TextEdit"), .otherWindow("Fixture"), .prompt, .noteling, .unreadable]
    nonisolated static let clicks = ["left_click", "right_click", "middle_click", "double_click", "triple_click", "left_mouse_down"]
    static let buttons: Set<CGEventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]

    // MARK: clicks

    @Test(arguments: clicks, blocks)
    func noButtonIsSentWhenSomethingElseIsInFrontThere(_ name: String, _ block: Block) async {
        let f = Fixture()
        f.point = { _ in block }
        let r = await f.control.perform(name, ["coordinate": [100, 100]])
        #expect(f.buttonEvents.isEmpty && !r.isError)
        #expect(f.text(r).hasPrefix("Not done: "))
        #expect(f.forward == 0 && f.control.refusedBy == nil)
    }

    @Test(arguments: clicks)
    func withTheTaskInFrontEveryClickStillGoes(_ name: String) async {
        let f = Fixture()
        let r = await f.control.perform(name, ["coordinate": [100, 100]])
        #expect(!r.isError && f.text(r) == "OK" && !f.buttonEvents.isEmpty)
    }

    @Test func theAnswerNamesTheAppAndLeavesItToThePerson() async {
        let f = Fixture()
        f.point = { _ in .app("TextEdit") }
        f.control.readPointPress = { _ in .control(.init(role: "AXButton", title: "Send"), inSheet: false, inner: nil) }
        let said = f.text(await f.control.perform("left_click", ["coordinate": [100, 100]]))
        #expect(said.contains("TextEdit is in front there") && said.contains("let them decide"))
        #expect(!said.contains("Send"), "another app's button isn't the task's")
    }

    /// The guard reads the control for a moment; a window can come up meanwhile.
    @Test func aWindowThatComesUpWhileTheControlIsReadStopsTheClick() async {
        let f = Fixture()
        var readControl = false
        f.control.readPointPress = { _ in readControl = true; return .nothing }
        f.point = { _ in readControl ? .app("TextEdit") : nil }
        _ = await f.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(readControl && f.buttonEvents.isEmpty)
    }

    @Test(arguments: [("double_click", 2), ("triple_click", 3)])
    func aWindowBetweenTwoClicksGetsNone(_ name: String, _ count: Int) async {
        let f = Fixture()
        f.point = { [unowned f] _ in f.buttonEvents.isEmpty ? nil : .app("TextEdit") }
        let r = await f.control.perform(name, ["coordinate": [100, 100]])
        #expect(f.buttonEvents == [.leftMouseDown, .leftMouseUp])
        #expect(f.text(r).hasPrefix("Stopped after 1 of \(count) clicks: TextEdit"))
    }

    // MARK: drags, a held button, scrolling

    @Test(arguments: [true, false])
    func aDragNeedsTheTaskAtBothEnds(_ atStart: Bool) async {
        let f = Fixture()
        f.point = { ($0.x < 150) == atStart ? .app("TextEdit") : nil }
        let r = await f.control.perform("left_click_drag", ["start_coordinate": [100, 100], "coordinate": [200, 200]])
        #expect(f.buttonEvents.isEmpty && f.text(r).hasPrefix("Not done: TextEdit"))
    }

    @Test func aWindowThatComesUpDuringADragGetsNoDrop() async {
        let f = Fixture()
        f.point = { [unowned f] in f.buttonEvents.isEmpty || $0.x < 150 ? nil : .app("TextEdit") }
        let r = await f.control.perform("left_click_drag", ["start_coordinate": [100, 100], "coordinate": [200, 200]])
        #expect(f.buttonEvents == [.leftMouseDown, .leftMouseUp])
        #expect(f.at(.leftMouseUp) == f.at(.leftMouseDown), "let go where it began")
        #expect(f.text(r).hasPrefix("Not dropped"))
    }

    @Test func aHeldButtonIsLetGoWhereItWentDown() async {
        let f = Fixture()
        f.cursor = CGPoint(x: 90, y: 90)
        _ = await f.control.perform("left_mouse_down", [:])
        f.cursor = CGPoint(x: 400, y: 300)
        f.point = { _ in .app("TextEdit") }
        let r = await f.control.perform("left_mouse_up", [:])
        #expect(f.buttonEvents == [.leftMouseDown, .leftMouseUp] && f.at(.leftMouseUp) == CGPoint(x: 90, y: 90))
        #expect(f.text(r).hasPrefix("Not dropped"))
    }

    @Test func aHeldButtonOverTheTaskIsLetGoThere() async {
        let f = Fixture()
        _ = await f.control.perform("left_mouse_down", [:])
        f.cursor = CGPoint(x: 400, y: 300)
        let r = await f.control.perform("left_mouse_up", [:])
        #expect(f.at(.leftMouseUp) == CGPoint(x: 400, y: 300) && f.text(r) == "OK")
    }

    /// Left down, it would hand the person their Mac in the middle of a drag.
    @Test(arguments: ["prompt", "given back", "person", "pointer moved", "end", "stop", "new request"])
    func aHeldButtonComesUpOnceWhenTheLoanEnds(_ how: String) async {
        let f = Fixture()
        _ = await f.control.perform("left_mouse_down", [:])
        f.cursor = CGPoint(x: 400, y: 300)
        f.front = Fixture.pid
        #expect(f.buttonEvents == [.leftMouseDown])
        switch how {
        case "prompt": f.keys = { .prompt }; _ = await f.control.perform("key", ["text": "a"])
        case "given back": _ = f.control.giveMouseBack()
        case "person": f.control.humanInput("keyboard")
        case "pointer moved": f.control.humanInput("mouse moved")
        case "end": f.control.end()
        case "stop": f.control.stop(reason: "request cancelled")
        default: f.control.reset()
        }
        #expect(f.buttonEvents == [.leftMouseDown, .leftMouseUp] && f.at(.leftMouseUp) == CGPoint(x: 90, y: 90))
        f.control.end()
        #expect(f.buttonEvents.count == 2, "once")
    }

    @Test(arguments: ["left_mouse_up", "left_click", "left_click_drag"])
    func aButtonThatIsAlreadyUpIsNotLetGoAgain(_ name: String) async {
        let f = Fixture()
        _ = await f.control.perform("left_mouse_down", [:])
        _ = await f.control.perform(name, ["start_coordinate": [100, 100], "coordinate": [200, 200]])
        let sent = f.buttonEvents
        _ = f.control.giveMouseBack()
        #expect(f.buttonEvents == sent && sent.last == .leftMouseUp)
    }

    /// The pointer can be over another app's window by then.
    @Test(arguments: ["person", "stop", "given back"])
    func aDragThatIsCutShortEndsWhereItBegan(_ how: String) async {
        let f = Fixture()
        f.onSend = { [unowned f] in
            guard $0 == .leftMouseDragged, f.types.filter({ $0 == .leftMouseDragged }).count == 2 else { return }
            switch how {
            case "person": f.control.humanInput("mouse")
            case "stop": f.control.stop(reason: "request cancelled")
            default: _ = f.control.giveMouseBack()
            }
        }
        _ = await f.control.perform("left_click_drag", ["start_coordinate": [100, 100], "coordinate": [600, 400]])
        #expect(f.buttonEvents == [.leftMouseDown, .leftMouseUp])
        #expect(f.at(.leftMouseUp) == f.at(.leftMouseDown))
    }

    /// Left down, the person would have their Mac back with our key still pressed.
    @Test(arguments: ["prompt", "given back", "person", "pointer moved", "end", "stop", "cancelled", "new request"])
    func aHeldKeyComesUpOnceWhenTheLoanEnds(_ how: String) async {
        let f = Fixture()
        let held = await f.startHolding("shift+Down")
        #expect(f.types == [.keyDown])
        switch how {
        case "prompt": f.keys = { .prompt }; _ = await f.control.perform("key", ["text": "a"])
        case "given back": _ = f.control.giveMouseBack()
        case "person": f.control.humanInput("keyboard")
        case "pointer moved": f.control.humanInput("mouse moved")
        case "end": f.control.end()
        case "stop": f.control.stop(reason: "request cancelled")
        case "cancelled": held.cancel()
        default: f.control.reset()
        }
        if how != "cancelled" { #expect(f.types == [.keyDown, .keyUp], "up by the time the loan is over") }
        let cut = Date()
        let r = await held.value
        #expect(Date().timeIntervalSince(cut) < 10, "the rest of the 30 s isn't waited out")
        #expect(f.types == [.keyDown, .keyUp], "once")
        #expect(f.sent.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [125, 125] && f.sent.allSatisfy { $0.flags.contains(.maskShift) })
        if ["person", "pointer moved"].contains(how) { #expect(f.text(r).contains("took the mouse back")) } else { #expect(f.text(r) == "Stopped." && r.isError) }
        f.control.end()
        #expect(f.types.count == 2)
    }

    /// `onGrant(false)` comes before the person's app is brought back.
    @Test func aHeldKeyIsUpBeforeTheirAppComesBack() async {
        let f = Fixture()
        var before: [CGEventType] = []
        f.control.onGrant = { [unowned f] on in if !on { before = f.types } }
        let held = await f.startHolding("Down")
        _ = f.control.giveMouseBack()
        _ = await held.value
        #expect(before == [.keyDown, .keyUp])
    }

    /// Full-screen control, without a loan.
    @Test(arguments: ["person", "stop", "end"])
    func aHeldKeyComesUpWhenTheTaskStops(_ how: String) async {
        let f = Fixture(loan: false)
        f.control.lane = .foreground
        let held = await f.startHolding("Down")
        switch how {
        case "person": f.control.humanInput("keyboard")
        case "stop": f.control.stop(reason: "request cancelled")
        default: f.control.end()
        }
        #expect(f.types == [.keyDown, .keyUp])
        let r = await held.value
        #expect(f.types == [.keyDown, .keyUp] && f.text(r) == "Stopped." && r.isError)
    }

    /// On a clock of its own, a second per look: on a busy Mac a hold that is too short would look long enough.
    @Test(arguments: [0, 1, 30])
    func aHoldThatIsNotCutShortKeepsItsTime(_ seconds: Int) async {
        let f = Fixture()
        var now = Date(timeIntervalSince1970: 0), at: [Date] = []
        f.control.clock = { now += 1; return now }
        f.onSend = { _ in at.append(now) }
        let r = await f.control.perform("hold_key", ["text": "Down", "duration": seconds])
        #expect(f.types == [.keyDown, .keyUp] && f.text(r) == "OK" && !r.isError)
        #expect(at.count == 2 && at[1].timeIntervalSince(at[0]) == Double(max(1, seconds)))
        _ = f.control.giveMouseBack()
        #expect(f.types.count == 2, "a key that is up isn't let go again")
    }

    @Test func twoHeldKeysBothComeUp() async {
        let f = Fixture()
        let one = await f.startHolding("Down"), two = await f.startHolding("Right")
        _ = f.control.giveMouseBack()
        _ = await (one.value, two.value)
        #expect(f.types == [.keyDown, .keyDown, .keyUp, .keyUp])
        #expect(Set(f.sent.suffix(2).map { $0.getIntegerValueField(.keyboardEventKeycode) }) == [124, 125])
    }

    @Test(arguments: [[:], ["coordinate": [100, 100]]] as [[String: [Int]]])
    func scrollingChecksWhatIsUnderThePointer(_ input: [String: [Int]]) async {
        let f = Fixture()
        f.point = { _ in .app("TextEdit") }
        let r = await f.control.perform("scroll", input)
        #expect(!f.types.contains(.scrollWheel) && f.text(r).hasPrefix("Not done: TextEdit"))
        f.point = { _ in nil }
        _ = await f.control.perform("scroll", input)
        #expect(f.types.contains(.scrollWheel))
    }

    // MARK: keys

    @Test(arguments: [("type", "An"), ("key", "a"), ("hold_key", "a"), ("key", "Tab")], blocks)
    func noKeyIsSentWhenSomethingElseHasTheKeyboard(_ step: (String, String), _ block: Block) async {
        let f = Fixture()
        f.keys = { block }
        let r = await f.control.perform(step.0, ["text": step.1, "duration": 0])
        #expect(f.types.isEmpty && !r.isError && f.text(r).hasPrefix("Not done: "))
        #expect(f.forward == 0 && f.control.refusedBy == nil)
    }

    @Test(arguments: [("type", "An"), ("key", "a"), ("hold_key", "a")])
    func withTheTaskInFrontKeysStillGo(_ step: (String, String)) async {
        let f = Fixture()
        let r = await f.control.perform(step.0, ["text": step.1, "duration": 0])
        #expect(f.text(r) == "OK" && f.types.filter { $0 == .keyDown }.count == (step.0 == "type" ? 2 : 1))
    }

    /// A line break and a tab go another way than the letters.
    @Test(arguments: ["Hello", "He\nlo", "He\tlo"])
    func aWindowThatComesUpHalfwayGetsNoneOfTheText(_ text: String) async {
        let f = Fixture()
        for sent in 1...4 {
            f.types = []
            f.keys = { [unowned f] in f.types.filter { $0 == .keyDown }.count < sent ? nil : .app("TextEdit") }
            let r = await f.control.perform("type", ["text": text])
            #expect(f.types.filter { $0 == .keyDown }.count == sent && f.types.last == .keyUp)
            #expect(f.text(r).hasPrefix("Stopped: only the first \(sent) of 5 characters were typed: TextEdit"))
        }
    }

    @Test func everyRepeatOfAKeyIsChecked() async {
        let f = Fixture()
        f.keys = { [unowned f] in f.types.count < 4 ? nil : .app("TextEdit") }
        let r = await f.control.perform("key", ["text": "Down", "repeat": 5])
        #expect(f.types == [.keyDown, .keyUp, .keyDown, .keyUp])
        #expect(f.text(r).hasPrefix("Stopped after 2 of 5 presses: TextEdit"))
    }

    // MARK: macOS prompts

    /// Even when its button looks harmless.
    @Test(arguments: ["left_click", "type"])
    func aMacOSPromptEndsTheLoan(_ name: String) async {
        let f = Fixture()
        f.point = { _ in .prompt }
        f.keys = { .prompt }
        f.control.readPointPress = { _ in .control(.init(role: "AXButton", title: "OK"), inSheet: false, inner: nil) }
        let r = await f.control.perform(name, ["coordinate": [100, 100], "text": "a"])
        #expect(f.buttonEvents.isEmpty && !f.types.contains(.keyDown))
        #expect(!f.control.grantActive && !f.control.stopped)
        #expect(f.text(r).contains("macOS is asking the user something") && f.text(r).contains("You gave the mouse back"))
    }

    @Test func anotherAppInFrontDoesntEndTheLoan() async {
        let f = Fixture()
        f.keys = { .app("TextEdit") }
        _ = await f.control.perform("key", ["text": "a"])
        #expect(f.control.grantActive)
    }

    /// The person may have just switched: pulling the window forward would take them back.
    @Test func nothingBringsTheWindowForwardASecondTime() async {
        let f = Fixture()
        f.point = { _ in .app("TextEdit") }
        f.keys = { .app("TextEdit") }
        _ = await f.control.perform("left_click", ["coordinate": [100, 100]])
        _ = await f.control.perform("type", ["text": "a"])
        try? await Task.sleep(for: .milliseconds(100))
        #expect(f.forward == 0 && f.activated.isEmpty)
    }

    // MARK: the start of a loan

    /// Only loans that don't start: a real one watches the person's own mouse and keys.
    @Test func aWindowThatStaysBehindGetsNoLoan() async {
        let f = Fixture(loan: false)
        f.onForward = { .app("TextEdit") }
        let r = await f.ask()
        #expect(f.forward == 1 && !f.control.grantActive && r.isError)
        #expect(f.text(r).contains("TextEdit stayed in front") && f.feed.phase == .working)
        #expect(f.activated.isEmpty, "the person's app never left the front")
    }

    /// The app came forward, its window didn't: the person gets their own app back.
    @Test func afterAFailedStartTheirAppComesBack() async {
        let f = Fixture(loan: false)
        f.front = 77
        f.onForward = { [unowned f] in f.front = Fixture.pid; return .otherWindow("Fixture") }
        let r = await f.ask()
        #expect(f.activated == [77] && f.text(r).contains("another window of Fixture stayed in front"))
    }

    @Test func aTaskStoppedWhileItsWindowComesForwardGetsNoLoan() async {
        let f = Fixture(loan: false)
        f.onForward = { [unowned f] in f.control.stop(reason: "test"); return nil }
        let r = await f.ask()
        #expect(f.forward == 1 && !f.control.grantActive && f.text(r).contains("You didn't get the mouse"))
    }

    @Test func aNoDoesntBringTheWindowForward() async {
        let f = Fixture(loan: false)
        let r = await f.ask(yes: false)
        #expect(f.forward == 0 && !f.control.grantActive && r.isError)
    }

    @Test(arguments: [(Fixture.pid, [77]), (88, []), (77, [])] as [(pid_t, [pid_t])])
    func afterTheLoanTheirAppComesBackUnlessTheyWentElsewhere(_ now: pid_t, _ expected: [pid_t]) async {
        let f = Fixture(loan: false)
        f.front = 77
        f.onForward = { [unowned f] in f.front = now; return .unreadable }
        _ = await f.ask()
        #expect(f.activated == expected)
    }

    @Test func theLoanShowsTheDisplayTheWindowIsOn() {
        let displays = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        #expect(LoanFront.display(showing: CGRect(x: 900, y: 0, width: 400, height: 300), among: displays) == 1)
        #expect(LoanFront.display(showing: CGRect(x: 700, y: 0, width: 400, height: 300), among: displays) == 0)
        #expect(LoanFront.display(showing: CGRect(x: 5000, y: 0, width: 400, height: 300), among: displays) == nil)
    }

    // MARK: the rules

    @Test func onlyTheTasksWindowAndWhatHangsOnItCount() {
        let app = Owner(pid: Fixture.pid, name: "Fixture", bundleID: "test.loanfront")
        func at(_ id: CGWindowID, _ owner: Owner?, _ place: LoanFront.Place = .unreadable) -> Block? {
            LoanFront.block(id: id, owner: owner, target: Fixture.target, me: 5, place: { place })
        }
        #expect(at(14, app) == nil)
        #expect(at(15, app, .task) == nil && at(15, app, .menu) == nil)
        #expect(at(15, app, .otherWindow) == .otherWindow("Fixture"))
        #expect(at(15, app, .unreadable) == .unreadable)
        #expect(at(0, app) == .unreadable && at(14, nil) == .unreadable)
        #expect(at(9, Owner(pid: 77, name: "TextEdit", bundleID: nil), .task) == .app("TextEdit"))
        #expect(at(9, Owner(pid: 5, name: "Noteling", bundleID: nil), .task) == .noteling)
        let bar = Owner(pid: 1, name: "Window Server", bundleID: nil)
        #expect(at(9, bar, .menu) == nil && at(9, bar, .task) == .app("Window Server"))
        for bundle in EnsureGeneric.promptBundles {
            #expect(at(9, Owner(pid: 78, name: "x", bundleID: bundle), .task) == .prompt)
            #expect(LoanFront.keyBlock(owner: Owner(pid: 78, name: "x", bundleID: bundle), target: Fixture.target, me: 5, place: { .task }) == .prompt)
        }
    }

    @Test func theKeyboardMustBeWithTheTasksWindow() {
        let app = Owner(pid: Fixture.pid, name: "Fixture", bundleID: nil)
        func keys(_ owner: Owner?, _ place: LoanFront.Place) -> Block? {
            LoanFront.keyBlock(owner: owner, target: Fixture.target, me: 5, place: { place })
        }
        #expect(keys(app, .task) == nil && keys(app, .otherWindow) == .otherWindow("Fixture"))
        #expect(keys(app, .unreadable) == .unreadable)
        #expect(keys(nil, .task) == .unreadable)
        #expect(keys(Owner(pid: 77, name: "TextEdit", bundleID: nil), .task) == .app("TextEdit"))
        #expect(keys(Owner(pid: 5, name: "Noteling", bundleID: nil), .task) == .noteling)
    }

    @Test func whereAnElementIs() {
        // child: parent
        let parents: [String: String] = ["button": "window", "sheet": "window", "ok": "sheet", "option": "list", "list": "popup", "popup": "window",
                       "item": "menu", "menu": "app", "barItem": "bar", "bar": "app", "window": "app", "other": "app", "text": "other",
                       "otherSheet": "other", "loose": "app", "loop": "loop"]
        let roles: [String: String] = ["window": "AXWindow", "other": "AXWindow", "sheet": "AXSheet", "otherSheet": "AXSheet",
                     "menu": "AXMenu", "bar": "AXMenuBar", "app": "AXApplication"]
        func place(_ of: String, target: String = "window") -> LoanFront.Place {
            LoanFront.place(of: of, target: target, role: { (e: String) -> String? in e == "silent" ? nil : roles[e] ?? "AXGroup" },
                            parent: { (e: String) -> String? in parents[e] }, same: { (a: String, b: String) -> Bool in a == b }, filePanel: { _ in false })
        }
        for inside in ["window", "button", "sheet", "ok", "option"] { #expect(place(inside) == .task) }
        for menu in ["item", "barItem"] { #expect(place(menu) == .menu) }
        for other in ["other", "text", "otherSheet"] { #expect(place(other) == .otherWindow) }
        for unknown in ["silent", "loose", "loop", "orphan"] { #expect(place(unknown) == .unreadable) }
        #expect(place("ok", target: "sheet") == .task && place("button", target: "sheet") == .otherWindow)
    }

    /// The shapes macOS 26.6 showed in run r1 (#493): a sheet on the window that opened it, or a window of its own, which
    /// names no other window. "Replace the file?" is a sheet on the panel.
    @Test func anOpenOrSavePanelCountsUnlessItHangsOnAnotherWindow() {
        let parents = ["sheetPanel": "window", "name": "sheetPanel", "replace": "sheetPanel", "ownPanel": "app", "file": "ownPanel", "replaceOwn": "ownPanel",
                       "otherPanel": "other", "otherName": "otherPanel", "otherReplace": "otherPanel", "window": "app", "other": "app"]
        let roles = ["window": "AXWindow", "other": "AXWindow", "ownPanel": "AXWindow", "sheetPanel": "AXSheet", "otherPanel": "AXSheet",
                     "replace": "AXSheet", "replaceOwn": "AXSheet", "otherReplace": "AXSheet", "app": "AXApplication"]
        func place(_ of: String) -> LoanFront.Place {
            LoanFront.place(of: of, target: "window", role: { (e: String) -> String? in roles[e] ?? "AXGroup" }, parent: { (e: String) -> String? in parents[e] },
                            same: { (a: String, b: String) -> Bool in a == b }, filePanel: { $0.hasSuffix("Panel") })
        }
        for ours in ["sheetPanel", "name", "replace", "ownPanel", "file", "replaceOwn"] { #expect(place(ours) == .task, "\(ours)") }
        for theirs in ["otherPanel", "otherName", "otherReplace", "other"] { #expect(place(theirs) == .otherWindow, "\(theirs)") }
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        nonisolated static let pid: pid_t = -23601
        static var target: TargetWindow {
            let el = AXUIElementCreateApplication(pid)
            return TargetWindow(pid: pid, bundleID: "test.loanfront", appName: "Fixture", cgWindowID: 14, axApp: el, axWindow: el,
                                toolkit: .appKit, backingScale: 1, scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
        }
        let ladder: ActionLadder, control: ComputerController
        let feed = PeekFeed()
        var point: (CGPoint) -> Block? = { _ in nil }, keys: () -> Block? = { nil }
        var onForward: () -> Block? = { .unreadable }, onSend: (CGEventType) -> Void = { _ in }
        var forward = 0, front: pid_t = 77, activated: [pid_t] = []
        var cursor = CGPoint(x: 90, y: 90)
        var types: [CGEventType] = [], places: [(CGEventType, CGPoint)] = []
        var sent: [CGEvent] = []
        var buttonEvents: [CGEventType] { types.filter { LoanFrontTests.buttons.contains($0) } }

        init(loan: Bool = true) {
            ladder = ActionLadder(target: Self.target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: loan)
            control.hudEnabled = false
            control.asksFirst = true
            control.peek = feed
            control.readForegroundFocus = { .none }
            control.readForegroundDefaultButton = { nil }
            control.readPointPress = { _ in .nothing }
            control.cursorNow = { [unowned self] in cursor }
            control.loanFront = LoanFront(atPoint: { [unowned self] _, p in point(p) }, atKeys: { [unowned self] _ in keys() },
                                          panelAtPoint: { _ in false }, panelAtKeys: { false },
                                          bringForward: { [unowned self] _ in forward += 1; return onForward() },
                                          frontmost: { [unowned self] in front }, activate: { [unowned self] in activated.append($0) })
            control.dispatchEvent = { [unowned self] in types.append($0.type); sent.append($0); places.append(($0.type, $0.location)); onSend($0.type) }
        }

        func at(_ type: CGEventType) -> CGPoint? { places.first { $0.0 == type }?.1 }

        func startHolding(_ combo: String) async -> Task<ToolResult, Never> {
            let before = types.count
            let t = Task { @MainActor in await control.perform("hold_key", ["text": combo, "duration": 30]) }
            for _ in 0..<2_000 where types.count == before { await Task.yield() }
            return t
        }

        func ask(yes: Bool = true) async -> ToolResult {
            async let result = control.askForMouse(["reason": "a drag"])
            for _ in 0..<2_000 where feed.onGoAhead == nil { await Task.yield() }
            if yes { feed.onGoAhead?() } else { feed.onNotNow?() }
            return await result
        }

        func text(_ r: ToolResult) -> String { r.content as? String ?? "" }
    }
}
