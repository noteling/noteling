import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #454: a step that closes the task's own sheet used to stop the task. The app's windows are described here; what
/// happens to the task is decided by the real controller and ladder.
@MainActor
struct SheetClosesTests {
    // MARK: the task goes on

    @Test func theTaskGoesOnInTheWindowUnderTheSheet() async {
        let f = Fixture()
        f.afterKey = { $0.close(Fixture.sheet) }
        let r = await f.step("key", ["text": "Escape"])
        #expect(!r.isError && !f.control.stopped)
        #expect(f.text(r) == "OK\nThe sheet closed. This task now works in the window under it, “Letter”. Earlier positions and element ids don't count any more. Take a screenshot.")
        #expect(f.works(in: Fixture.window))
        f.afterKey = nil
        let next = await f.step("key", ["text": "Tab"])
        #expect(f.keys == [53, 48])
        #expect(f.text(next) == "OK", "told once")
    }

    @Test func everythingThatBelongsToTheTargetMoves() async {
        let f = Fixture()
        let monitor = ConflictMonitor(target: f.ladder.target, recordOutstanding: { false }, expectingActivation: { false },
                                      onStop: { _ in }, onDirty: {}, onAbortRecord: {})
        f.ladder.monitor = monitor
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(f.ladder.monitor !== monitor && f.ladder.monitor?.targetFrameCG == Fixture.windowFrame)
        #expect(f.feed.windowTitle == "Letter" && f.feed.phase == .working)
        #expect(f.control.space.sizePt == Fixture.windowFrame.size)
        #expect(f.ladder.ghostCG == CGPoint(x: Fixture.windowFrame.midX, y: Fixture.windowFrame.midY))
    }

    /// Saving can take a few seconds after OK.
    @Test func aSheetThatClosesByItselfLaterHandsOverToo() async {
        let f = Fixture()
        _ = await f.step("key", ["text": "Escape"])
        f.close(Fixture.sheet)
        await f.until { f.works(in: Fixture.window) }
        #expect(f.works(in: Fixture.window) && !f.control.stopped)
    }

    @Test func aClosingNobodyReportedIsNoticed() async {
        let f = Fixture()
        f.afterKey = { $0.state[Fixture.sheet] = .closed }
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.text(r).contains("The sheet closed."))
        #expect(f.works(in: Fixture.window))
    }

    // MARK: nothing left over lands in the window underneath

    @Test func aRepeatedKeyEndsWithTheSheet() async {
        let f = Fixture()
        f.afterKey = { $0.close(Fixture.sheet) }
        let r = await f.step("key", ["text": "Escape", "repeat": 3])
        #expect(f.keys == [53])
        #expect(f.text(r).hasPrefix("Pressed Escape 1 of 3 times"))
        #expect(f.works(in: Fixture.window))
    }

    @Test func typingEndsWithTheSheet() async {
        let f = Fixture()
        f.afterCharacter = { if $0.typed.count == 2 { $0.close(Fixture.sheet) } }
        let r = await f.step("type", ["text": "London"])
        #expect(f.typed == ["L", "o"])
        #expect(f.text(r).contains("Typing stopped partway") && !r.isError)
    }

    @Test func aBatchEndsWithTheSheet() async {
        let f = Fixture()
        f.ladder.setHitsForTesting([1: Fixture.el(Fixture.okButton), 2: Fixture.el(Fixture.okButton)])
        f.afterPress = { $0.close(Fixture.sheet) }
        var looks = 0
        f.ladder.finalLook = { looks += 1; return .text("look") }
        let r = await f.control.tool("do_steps") { await f.control.doSteps(["steps": [["press": 1], ["key": "Escape"], ["press": 2]]]) }
        #expect(f.presses == [Fixture.okButton] && f.keys.isEmpty && looks == 0)
        #expect(f.text(r).hasPrefix("1. done (press #1)\n2. not done: the sheet closed\n3. not run (press #2)\nThe sheet closed."))
        #expect(!r.isError)
    }

    @Test func aPressReadyToGoIsNotMadeOnceTheSheetClosed() async {
        let f = Fixture()
        f.ladder.setHitsForTesting([1: Fixture.el(Fixture.okButton)])
        f.duringCapture = { $0.close(Fixture.sheet) }
        let r = await f.control.tool("click_element") { await f.control.clickElement(["id": 1]) }
        #expect(f.presses.isEmpty)
        #expect(f.text(r).hasPrefix("Not done: the sheet closed first.\nThe sheet closed."))
    }

    @Test func aStepMeantForTheSheetIsNotDoneInTheWindow() async {
        let f = Fixture()
        f.close(Fixture.sheet)
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.keys.isEmpty && !r.isError)
        #expect(f.text(r).hasPrefix("Not done. The sheet closed."))
        _ = await f.step("key", ["text": "Tab"])
        #expect(f.keys == [48])
    }

    // MARK: old positions and ids

    @Test func oldIdsAndPositionsDontCount() async {
        let f = Fixture()
        f.ladder.setHitsForTesting([1: Fixture.el(Fixture.okButton)])
        f.ladder.viewportDirty = false
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        let press = await f.control.tool("click_element") { await f.control.clickElement(["id": 1]) }
        #expect(f.text(press).contains("No element #1") && f.presses.isEmpty)
        let click = await f.step("left_click", ["coordinate": [10, 10]])
        #expect(f.text(click).contains("Take a new screenshot before clicking"))
    }

    // MARK: open questions

    @Test func aQuestionEndsWithTheSheetAndALateYesDoesNothing() async {
        let f = Fixture()
        f.ladder.setHitsForTesting([1: Fixture.el(Fixture.okButton)])
        f.info = .init(role: "AXButton", title: "Place order")
        let press = Task { await f.control.tool("click_element") { await f.control.clickElement(["id": 1]) } }
        await f.until { f.feed.onGoAhead != nil }
        let yes = f.feed.onGoAhead
        #expect(yes != nil)
        f.close(Fixture.sheet)
        yes?()
        let r = await press.value
        yes?()
        #expect(f.presses.isEmpty && !r.isError && !f.control.stopped)
        #expect(f.text(r).contains("was cancelled") && f.text(r).contains("The sheet closed."))
        #expect(f.feed.phase == .working && f.feed.onGoAhead == nil && f.works(in: Fixture.window))
    }

    @Test func aMouseRequestEndsWithTheSheet() async {
        let f = Fixture()
        let ask = Task { await f.control.tool("ask_for_the_mouse") { await f.control.askForMouse(["reason": "to drag"]) } }
        await f.until { f.feed.onGoAhead != nil }
        let yes = f.feed.onGoAhead
        #expect(yes != nil)
        f.close(Fixture.sheet)
        #expect(f.feed.onGoAhead == nil, "the question is gone at once")
        yes?()
        let r = await ask.value
        #expect(!f.control.grantActive && !r.isError && f.feed.phase == .working)
        #expect(f.text(r).contains("You didn't get the mouse"))
    }

    @Test func aLoanOfTheMouseEndsWithTheSheet() async {
        let f = Fixture(mouseGranted: true)
        f.close(Fixture.sheet)
        #expect(!f.control.grantActive)
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.text(r).contains("You no longer have the mouse."))
        #expect(f.keys.isEmpty && f.works(in: Fixture.window))
    }

    /// #493: a button still down would leave the person in the middle of a drag.
    @Test func aButtonHeldOnTheLoanComesUpWithTheSheet() async {
        let f = Fixture(mouseGranted: true)
        var sent: [CGEventType] = []
        f.control.dispatchEvent = { sent.append($0.type) }
        f.control.cursorNow = { CGPoint(x: 90, y: 90) }
        f.control.readPointPress = { _ in .nothing }
        _ = await f.control.perform("left_mouse_down", [:])
        f.close(Fixture.sheet)
        #expect(sent.filter { $0 != .leftMouseDragged } == [.leftMouseDown, .leftMouseUp])
    }

    // MARK: the person

    @Test func aSheetThePersonClosedStopsTheTask() async {
        let f = Fixture()
        _ = await f.step("key", ["text": "Tab"])
        f.control.personUsedTheTarget()
        f.close(Fixture.sheet)
        await f.until { f.control.stopped }
        #expect(f.control.stopped && f.works(in: Fixture.sheet))
    }

    /// The person's Escape can be reported just after the sheet it closed.
    @Test func thePersonsKeyMayBeReportedAfterTheClosing() async {
        let f = Fixture()
        _ = await f.step("key", ["text": "Tab"])
        f.close(Fixture.sheet)
        f.control.personUsedTheTarget()
        await f.until { f.control.stopped }
        #expect(f.control.stopped)
    }

    @Test func whatThePersonDidBeforeTheTasksStepDoesntCount() async {
        let f = Fixture()
        f.control.personUsedTheTarget()
        f.afterKey = { $0.ladder.lastSent = Date().addingTimeInterval(1); $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(!f.control.stopped && f.works(in: Fixture.window))
    }

    @Test func onlyThePersonsClicksInTheSheetsAndKeysInTheAppCount() {
        let f = Fixture()
        var used = 0, front: pid_t = 1, top: CGWindowID = 0
        let m = ConflictMonitor(target: f.ladder.target, recordOutstanding: { false }, expectingActivation: { false },
                                onStop: { _ in }, onDirty: {}, onYield: { _ in }, onAbortRecord: {})
        m.sheetsUnder = [2]
        m.onUse = { used += 1 }; m.frontmostPID = { front }; m.topWindowAt = { _ in top }
        func send(_ kind: ConflictMonitor.Input.Kind, ours: Bool = false) -> Int {
            used = 0
            m.handle(.init(kind: kind, locationCG: CGPoint(x: 120, y: 120), isOurs: ours))
            return used
        }
        top = 1; #expect(send(.mouseDown) == 1, "the sheet")
        #expect(send(.scroll) == 0 && send(.mouseUp) == 0 && send(.mouseDown, ours: true) == 0)
        top = 2; #expect(send(.mouseDown) == 1, "the sheet under it")
        top = 3; #expect(send(.mouseDown) == 0, "another window")
        #expect(send(.keyDown(53)) == 0)
        front = Fixture.app
        #expect(send(.keyDown(53)) == 1 && send(.keyDown(53), ours: true) == 0)
    }

    // MARK: what still stops

    @Test func anOrdinaryWindowOrTheAppClosingStillStops() async {
        let window = Fixture(worksInWindow: true)
        window.close(Fixture.window)
        #expect(window.control.stopped)
        let app = Fixture()
        app.control.targetEvent(.appTerminated)
        #expect(app.control.stopped)
        let r = await app.step("key", ["text": "Escape"])
        #expect(app.keys.isEmpty && r.isError)
    }

    @Test(arguments: [TargetWindow.Presence.closed, .unknown])
    func aWindowThatIsGoneOrCantBeReadStops(_ state: TargetWindow.Presence) async {
        let f = Fixture()
        f.state[Fixture.window] = state
        f.afterKey = { $0.close(Fixture.sheet) }
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.control.stopped && r.isError && f.text(r) == "Stopped.")
    }

    @Test func aWindowNotelingMayNotWorkInStops() async {
        let f = Fixture()
        f.control.mayWorkIn = { _ in false }
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(f.control.stopped)
    }

    // MARK: a sheet on a sheet

    @Test func theNextSheetDownComesFirst() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.close(Fixture.sheet) }
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.works(in: Fixture.saveSheet) && f.text(r).contains("the sheet under it"))
        f.afterKey = { $0.close(Fixture.saveSheet) }
        let next = await f.step("key", ["text": "Escape"])
        #expect(f.works(in: Fixture.window) && f.text(next).contains("the window under it, “Letter”"))
    }

    @Test func bothSheetsGoneGoesOnInTheWindowAndSaysSoOnce() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.state[Fixture.saveSheet] = .closed; $0.close(Fixture.sheet) }
        let r = await f.step("key", ["text": "Escape", "repeat": 2])
        #expect(f.keys == [53] && f.works(in: Fixture.window) && !f.control.stopped)
        #expect(f.text(r).components(separatedBy: "The sheet closed.").count == 2)
        #expect(f.text(r).contains("the window under it, “Letter”"))
    }

    @Test func theLowerSheetClosingAMomentLaterEndsTheSame() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        f.close(Fixture.saveSheet)
        await f.until { f.works(in: Fixture.window) }
        #expect(f.works(in: Fixture.window) && !f.control.stopped)
    }

    /// Its closing is never reported when it closed before the task's new window watch began.
    @Test func theLowerSheetIsCheckedAgainAfterMoving() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.close(Fixture.sheet) }
        f.control.mayWorkIn = { t in
            if CFEqual(t.axWindow, Fixture.el(Fixture.saveSheet)) { f.state[Fixture.saveSheet] = .closed }
            return true
        }
        let r = await f.step("key", ["text": "Escape"])
        #expect(f.works(in: Fixture.window) && !f.control.stopped)
        #expect(f.text(r).components(separatedBy: "The sheet closed.").count == 2)
    }

    @Test func aLowerSheetThatCantBeReadStops() async {
        let f = Fixture(stacked: true)
        f.state[Fixture.saveSheet] = .unknown
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(f.control.stopped)
    }

    @Test func thePersonsInputInTheLowerSheetStops() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(f.works(in: Fixture.saveSheet))
        f.control.personUsedTheTarget()
        f.close(Fixture.saveSheet)
        await f.until { f.control.stopped }
        #expect(f.control.stopped)
    }

    /// Moving down isn't a step by the task: input from before the move still counts when the next sheet closes.
    @Test func movingDownIsNotAStep() async {
        let f = Fixture(stacked: true)
        _ = await f.step("key", ["text": "Tab"])
        let sent = f.ladder.lastSent
        f.close(Fixture.sheet)
        await f.until { f.works(in: Fixture.saveSheet) }
        #expect(sent != nil && f.ladder.lastSent == sent)
        #expect(f.control.usedSince == nil)
        let g = Fixture(stacked: true)
        g.ladder.lastSent = Date().addingTimeInterval(60)     // the input is from before this step…
        g.control.personUsedTheTarget()
        g.close(Fixture.sheet)
        await g.until { g.works(in: Fixture.saveSheet) }
        #expect(g.control.usedSince != nil, "…and is still known after the move")
    }

    @Test func everythingGoneStops() async {
        let f = Fixture(stacked: true)
        f.afterKey = { $0.state[Fixture.saveSheet] = .closed; $0.state[Fixture.window] = .closed; $0.close(Fixture.sheet) }
        _ = await f.step("key", ["text": "Escape"])
        #expect(f.control.stopped)
    }

    @Test func whatIsUnderASheetIsReadOneStepAtATime() {
        let roles = [1: "AXWindow", 2: "AXSheet", 3: "AXSheet", 4: "AXGroup", 5: "AXSheet"], parents = [2: 1, 3: 2, 5: 4]
        let w = KeyWindow<Int>(role: { roles[$0] }, subrole: { _ in nil }, parent: { parents[$0] }, minimized: { _ in false },
                               filePanel: { $0 == 2 }, setMain: { _ in }, isMain: { _ in false }, focused: { nil }, same: { $0 == $1 })
        #expect(w.directlyUnder(3) == 2 && w.directlyUnder(2) == 1, "an Open or Save panel too")
        #expect(w.directlyUnder(1) == nil && w.directlyUnder(5) == nil)
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        nonisolated static let app: pid_t = -45400, window: pid_t = -45401, sheet: pid_t = -45402, saveSheet: pid_t = -45403
        nonisolated static let field: pid_t = -45404, okButton: pid_t = -45405
        nonisolated static let windowFrame = CGRect(x: 50, y: 60, width: 900, height: 700)

        let ladder: ActionLadder
        let control: ComputerController
        let feed = PeekFeed()
        var state: [pid_t: TargetWindow.Presence] = [window: .open, sheet: .open, saveSheet: .open]
        var info = IrreversibleGuard.ElementInfo(role: "AXButton", title: "More")
        var afterKey: ((Fixture) -> Void)?, afterCharacter: ((Fixture) -> Void)?, afterPress: ((Fixture) -> Void)?
        var duringCapture: ((Fixture) -> Void)?
        var keys: [CGKeyCode] = [], typed: [String] = [], presses: [pid_t] = []

        nonisolated static func el(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }
        nonisolated static func id(_ el: AXUIElement) -> pid_t { (-45405 ... -45400).first { CFEqual(Self.el($0), el) } ?? 0 }

        private static func target(_ id: pid_t) -> TargetWindow {
            TargetWindow(pid: app, bundleID: "test.sheetcloses", appName: "Fixture", cgWindowID: [sheet: 1, saveSheet: 2, window: 3][id] ?? 0,
                         axApp: el(app), axWindow: el(id), toolkit: .appKit, backingScale: 1, scWindow: nil,
                         frameCG: id == window ? windowFrame : CGRect(x: 100, y: 100, width: 420, height: 200), title: id == window ? "Letter" : "")
        }

        init(stacked: Bool = false, worksInWindow: Bool = false, mouseGranted: Bool = false) {
            ladder = ActionLadder(target: Self.target(worksInWindow ? Self.window : Self.sheet), maxLongEdge: 640)
            control = ComputerController(backgroundSession: ladder, mouseGranted: mouseGranted)
            control.loanFront = .taskInFront
            control.peek = feed
            ladder.peek = feed
            feed.phase = .working
            let under = worksInWindow ? [] : (stacked ? [TargetWindow.Under(window: Self.target(Self.saveSheet), isSheet: true)] : [])
                + [TargetWindow.Under(window: Self.target(Self.window), isSheet: false)]
            control.readUnder = { CFEqual($0.axWindow, Self.el(Self.sheet)) ? under : [] }
            control.presence = { [unowned self] in state[Self.id($0.axWindow)] ?? .unknown }
            control.mayWorkIn = { _ in true }
            control.dispatchEvent = { _ in Issue.record("Unexpected native input") }
            control.rememberUnder(ladder.target)

            ladder.refreshWindow = { _ in true }
            ladder.captureOverride = { nil }
            // The app's keys go to the top open window.
            let focused = { [unowned self] in Self.el([Self.sheet, Self.saveSheet].first { state[$0] == .open && (stacked || $0 == Self.sheet) } ?? Self.window) }
            ladder.keyWindow = KeyWindow(
                role: { CFEqual($0, Self.el(Self.window)) ? "AXWindow" : "AXSheet" }, subrole: { _ in nil },
                parent: { _ in Self.el(Self.window) }, minimized: { _ in false }, filePanel: { _ in false },
                setMain: { _ in }, isMain: { _ in true }, focused: focused, same: { CFEqual($0, $1) })
            ladder.makeMainForTyping = { _ in true }
            ladder.readTypingFocus = { .init(element: Self.el(Self.field), info: .init(role: "AXTextField"), belongsToTarget: true) }
            ladder.readDefaultButton = { nil }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.capturePressState = { [unowned self] _ in duringCapture?(self); return AXSnapshot() }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.readPressInfo = { [unowned self] _ in info }
            ladder.readControlState = { _ in .active }
            ladder.approvalBindingOverride = { _ in true }
            ladder.performPress = { [unowned self] in presses.append(Self.id($0)); afterPress?(self) }
            ladder.postKey = { [unowned self] _, code, _ in keys.append(code); afterKey?(self) }
            ladder.postTypedText = { [unowned self] _, text, cancelled in
                for ch in text {
                    if cancelled() { return }
                    typed.append(String(ch))
                    afterCharacter?(self)
                }
            }
            ladder.logBatch = { _ in }
        }

        func close(_ window: pid_t) {
            state[window] = .closed
            control.targetEvent(.destroyed)
        }
        func works(in window: pid_t) -> Bool { CFEqual(ladder.target.axWindow, Self.el(window)) }
        func step(_ name: String, _ input: [String: Any]) async -> ToolResult { await control.tool(name) { await control.perform(name, input) } }
        /// The outcome, or five seconds.
        func until(_ done: () -> Bool) async {
            for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        }
        func text(_ r: ToolResult) -> String {
            if let s = r.content as? String { return s }
            return (r.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
