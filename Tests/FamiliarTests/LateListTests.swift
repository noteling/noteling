import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #483: a dropdown's list that opens only after a choose step gave it up.
@Suite
@MainActor
struct LateListTests {
    // MARK: the watching

    @Test
    func aLateListGetsOneEscape() async {
        let p = Page(opensAt: 30)
        await p.list.run()
        #expect(p.escapes == 1 && !p.isOpen && p.list.over)
        #expect(p.time < 31)
    }

    @Test
    func aListThatEscapeDoesntCloseGetsNoSecondOne() async {
        let p = Page(opensAt: 3)
        p.closes = false
        await p.list.run()
        #expect(p.escapes == 1 && p.list.over)
        #expect(p.time >= 5 && p.time < 5.3)
        #expect(p.logged.first?.contains("NOT closed") == true)
    }

    @Test
    func itIsWatchedForAMinute() async {
        let p = Page(opensAt: 61)
        await p.list.run()
        #expect(p.escapes == 0 && p.time > 59.9 && p.time < 60.2)
    }

    @Test
    func aListThatCantBeReadGetsNoEscape() async {
        let p = Page(opensAt: nil)
        p.unreadable = true
        await p.list.run()
        #expect(p.escapes == 0)
    }

    /// A busy page may not answer for a while; that doesn't end the watching.
    @Test
    func aLateListIsClosedThoughItCouldntBeReadBefore() async {
        let p = Page(opensAt: 3)
        p.unreadable = true
        p.onPause = { if p.time >= 2 { p.unreadable = false } }
        await p.list.run()
        #expect(p.escapes == 1 && !p.isOpen)
    }

    /// 3.07: reported just after the list was seen open.
    @Test(arguments: [1, 3.07])
    func aListIsLeftToAPersonWhoClickedThere(at click: TimeInterval) async {
        let p = Page(opensAt: 3.02)
        p.clickAt = click
        await p.list.run()
        #expect(p.escapes == 0 && p.list.over)
        #expect(p.isOpen == (click > 3))
    }

    @Test
    func aListThatWasOpenOnlyForAMomentGetsNoEscape() async {
        let p = Page(opensAt: 3.02)
        p.closesItselfAt = 3.07
        await p.list.run()
        #expect(p.escapes == 0)
    }

    // MARK: the next step

    @Test
    func aStepWaitsTenSecondsAndThenTheWatchingEnds() async {
        let p = Page(opensAt: nil)
        await p.list.settle(isStopped: { false })
        #expect(p.time > 9.9 && p.time < 10.2 && p.list.over)
        p.opensAt = p.time
        await p.list.run()
        #expect(p.escapes == 0)   // that one is the step's own
    }

    @Test
    func aStepNeverGoesOnWhileTheListIsBeingClosed() async {
        for opensAt in [9.88, 9.93, 9.98] {
            let p = Page(opensAt: opensAt)
            let watching = Task { await p.list.run() }
            await p.list.settle(isStopped: { false })
            #expect(!p.isOpen, "opened at \(opensAt)")
            await watching.value
        }
    }

    @Test
    func aStoppedStepDoesntWaitAndTheListIsStillClosed() async {
        let p = Page(opensAt: 3)
        await p.list.settle(isStopped: { true })
        #expect(p.time == 0 && !p.list.over)
        await p.list.run()
        #expect(p.escapes == 1)
    }

    // MARK: which steps wait

    @Test(arguments: ["left_click", "type", "key", "hold_key", "scroll"])
    func whatIsSentToTheAppWaits(tool: String) async {
        let f = Fixture()
        _ = await f.ladder.run(tool, ["text": "a", "coordinate": [1, 1], "duration": 0])
        #expect(f.page.list.over)
    }

    @Test(arguments: ["screenshot", "zoom", "mouse_move", "cursor_position", "wait"])
    func whatSendsNothingDoesntWait(tool: String) async {
        let f = Fixture()
        _ = await f.ladder.run(tool, ["coordinate": [1, 1], "duration": 0])
        #expect(!f.page.list.over && f.page.time == 0)
    }

    @Test
    func aPressByIDWaits() async {
        let f = Fixture()
        _ = await f.ladder.clickElement(id: 1)
        #expect(f.page.list.over && f.pressed == 1)
    }

    @Test
    func aStopDuringTheWaitSendsNothing() async {
        let f = Fixture()
        f.page.onPause = { f.stopped = true }
        #expect(await f.ladder.clickElement(id: 1).isError)
        #expect(await f.ladder.run("key", ["text": "a"]).isError)
        #expect(f.pressed == 0 && f.keys == 0 && !f.page.list.over)
        #expect(f.ladder.step == 0)   // neither was begun
    }

    @Test
    func anotherAppDoesntWait() async {
        let f = Fixture(watched: -50_999)
        _ = await f.ladder.clickElement(id: 1)
        #expect(!f.page.list.over && f.pressed == 1)
    }

    @Test
    func withTheMouseOnLoanItWaitsToo() async {
        let f = Fixture()
        let c = ComputerController(backgroundSession: f.ladder, mouseGranted: true)
        c.loanFront = .taskInFront
        defer { c.end() }
        c.readForegroundFocus = { .none }
        c.readForegroundDefaultButton = { nil }
        var overAtKey: [Bool] = []
        c.dispatchEvent = { _ in overAtKey.append(f.page.list.over) }   // nothing real is sent
        _ = await c.perform("key", ["text": "a"])
        #expect(overAtKey == [true, true])
    }

    @Test
    func aMessageWaitsBeforeItIsSent() async {
        let f = Fixture()
        let c = ComputerController(backgroundSession: f.ladder, mouseGranted: false)
        defer { c.end() }
        c.asksFirst = false
        c.readMessageDraft = { t in
            KeyboardMessageDraft(pid: t.pid, windowID: t.cgWindowID, window: t.axWindow, field: t.axWindow, windowTitle: "", windowFrame: t.frameCG,
                                 role: "AXTextArea", context: ["Message to Avery"], text: "Hello")
        }
        var overAtReturn = false
        f.ladder.makeMainForTyping = { _ in true }
        f.ladder.postMessageReturn = { _ in overAtReturn = f.page.list.over }
        _ = await c.sendMessage(["recipient": "Avery", "message": "Hello"])
        #expect(overAtReturn)
    }

    /// A page whose list opens at some time, and a clock that only moves when something waits.
    @MainActor
    private final class Page {
        var time: TimeInterval = 0, opensAt: TimeInterval?, closesItselfAt: TimeInterval?, clickAt: TimeInterval?
        var isOpen = false, closes = true, unreadable = false, escapes = 0
        var logged: [String] = [], onPause: () -> Void = {}
        private(set) var list: LateList!

        init(opensAt: TimeInterval?) {
            self.opensAt = opensAt
            list = LateList(
                isOpen: { [self] in
                    if let at = self.opensAt, time >= at { isOpen = true; self.opensAt = nil }
                    if let at = closesItselfAt, time >= at { isOpen = false }
                    return unreadable ? nil : isOpen
                },
                escape: { [self] in escapes += 1; if closes { isOpen = false } },
                personClicked: { [self] in clickAt.map { time >= $0 } ?? false },
                now: { [self] in Date(timeIntervalSince1970: time) },
                pause: { [self] in time += $0; onPause(); await Task.yield() },
                log: { [self] in logged.append($0) })
        }
    }

    /// A ladder on an app of its own, whose dropdown was just given up. The watching itself isn't run.
    @MainActor
    private final class Fixture {
        private static var used: pid_t = 0
        let ladder: ActionLadder, page = Page(opensAt: nil)
        var stopped = false, pressed = 0, keys = 0

        init(watched: pid_t? = nil) {
            Self.used += 1
            let pid = -50_000 - Self.used, ax = AXUIElementCreateApplication(-23456)
            let quiet = AXSnapshot(value: nil, focused: false, appFocusedElementID: nil, windowTitle: "", windowCount: 1)
            ladder = ActionLadder(target: TargetWindow(pid: pid, bundleID: "test.late", appName: "Fixture", cgWindowID: 0, axApp: ax, axWindow: ax, toolkit: .chromium,
                                                       backingScale: 1, scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: ""), maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            ladder.setHitsForTesting([1: AXUIElementCreateApplication(-30001)])
            ladder.readPressInfo = { _ in .init(role: "AXButton", title: "Next") }
            ladder.readControlState = { _ in .active }
            ladder.takeSnapshot = { quiet }
            ladder.captureTypingState = { _ in quiet }
            ladder.verifyOverride = { _ in .confirmed("test") }
            ladder.captureOverride = { nil }
            ladder.readTypingFocus = { nil }
            ladder.makeMainForTyping = { _ in true }
            ladder.clearOverride = { true }
            ladder.isStopped = { [unowned self] in stopped }
            ladder.performPress = { [unowned self] _ in pressed += 1 }
            ladder.postKey = { [unowned self] _, _, _ in keys += 1 }
            ladder.postHeldKey = { _, _, _, _ in }
            ladder.postTypedText = { _, _, _ in }
            ladder.postScroll = { _ in }
            LateList.plantForTesting(page.list, app: watched ?? pid)
        }
    }
}
