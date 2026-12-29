import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// do_steps (handback slice 2): several press/type/key steps per look, each verified, guarded and yielding like a
/// single step; the batch stops at the first step that isn't verified and takes exactly one look at the end.
@Suite
@MainActor
struct DoStepsTests {
    // MARK: whole-call checks before any step

    @Test(arguments: [0, 13])
    func batchSizeOutsideOneToTwelveIsRejectedBeforeAnyStep(count: Int) async {
        let f = Fixture(ids: 13)
        let steps: [[String: Any]] = (0..<count).map { ["press": NSNumber(value: $0 % 13 + 1)] }

        let result = await f.ladder.doSteps(steps)

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
        #expect(f.looks == 0)
    }

    @Test
    func twelveStepsRunInOneBatch() async {   // an 11-field form and its Save button in one call (slice 3)
        let f = Fixture(ids: 12)

        let result = await f.ladder.doSteps((1...12).map { ["press": NSNumber(value: $0)] })

        #expect(!result.isError)
        #expect(f.pressed == Array(1...12))
        #expect(f.looks == 1)
    }

    @Test
    func oneStaleIdRejectsTheWholeCallWithNothingPressed() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 9]])

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
        #expect((result.content as? String)?.contains("#9") == true)
    }

    @Test
    func anUnknownStepKindRejectsTheWholeCall() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["press": 1], ["scroll": 2]])

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
    }

    // MARK: in order, stop at the first step that isn't verified

    @Test
    func allVerifiedStepsRunInOrder() async {
        let f = Fixture(ids: 3)

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(!result.isError)
        #expect(f.pressed == [1, 2, 3])
    }

    @Test
    func batchStopsAtTheFirstUnverifiableStep() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .unverifiable("nothing to read"), .confirmed("changed")]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1, 2])
        #expect(!result.isError)   // a stop is a normal result: it must not latch later actions
        let text = f.text(result)
        #expect(text.contains("not run"))
    }

    @Test
    func batchStopsAtTheFirstNoEffectStep() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.noEffect("no change"), .confirmed("changed"), .confirmed("changed")]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(!result.isError)
        #expect(f.text(result).contains("not run"))
    }

    // MARK: the guard applies per step

    // A confirm-class press in a batch goes through the same approval as click_element (#381, Quill event-77ccc040):
    // smooth presses without asking, ask-first asks with the same screen and stops only on a decline or cancel.

    @Test
    func smoothModeRunsABatchWithAGuardedPressToTheEndWithoutAsking() async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"
        let (control, feed) = f.controlled(asksFirst: false)
        defer { control.end() }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1, 2, 3])
        #expect(feed.approvalRequestID == nil && feed.onGoAhead == nil)   // nothing was asked
        #expect(!result.isError)
        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    @Test
    func askFirstAsksOnceAndADeclineStopsTheBatchWithNothingPressed() async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"
        f.labels[3] = "Delete"
        let (control, feed) = f.controlled(asksFirst: true)
        defer { control.end() }

        let batch = Task { await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]]) }
        for _ in 0..<400 where feed.onNotNow == nil { await Task.yield() }
        #expect(feed.onNotNow != nil)        // asked, with the task screen's own buttons
        #expect(f.pressed == [1])            // and nothing guarded was pressed while asking
        feed.onNotNow?()
        let result = await batch.value

        #expect(f.pressed == [1])
        #expect(feed.approvalRequestID == nil)   // step 3 was never asked: the batch ended at the decline
        #expect(result.isError)
        #expect(f.text(result).contains("declined"))
        #expect(f.text(result).contains("not run"))
        #expect(f.logged == ["bg: do_steps n=3 ran=2 end=refused at=press"])
    }

    @Test
    func askFirstApprovedPressesOnceAndTheBatchGoesOn() async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"
        let (control, feed) = f.controlled(asksFirst: true)
        defer { control.end() }

        let batch = Task { await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]]) }
        for _ in 0..<400 where feed.onGoAhead == nil { await Task.yield() }
        #expect(f.pressed == [1])
        feed.onGoAhead?()
        let result = await batch.value

        #expect(f.pressed == [1, 2, 3])
        #expect(!result.isError)
        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    @Test(arguments: [false, true])
    func aForbiddenPressIsStillRefusedInEitherMode(asksFirst: Bool) async {
        let f = Fixture(ids: 3)
        f.roles[2] = "AXMenuItem"
        let (control, feed) = f.controlled(asksFirst: asksFirst)
        defer { control.end() }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(feed.onGoAhead == nil)       // never offered for approval
        #expect(result.isError)
        #expect(f.logged == ["bg: do_steps n=3 ran=2 end=refused at=press"])
    }

    // A guarded press refused after its approval logs which check refused it and how long after the approval
    // (Quill event-00a65e4c, log-only): kinds and ms only, never the control's label or the window's title.
    // The binding check is asked before the approval (call 1), right after it (2) and just before AXPress (3).

    @Test(arguments: [(2, "granted"), (3, "press")])
    func aGuardedPressRefusedAfterItsApprovalLogsTheCheckAndTheMsSince(failingCall: Int, site: String) async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"
        var calls = 0
        f.ladder.approvalBindingOverride = { _ in calls += 1; return calls != failingCall }
        let (control, _) = f.controlled(asksFirst: false)
        defer { control.end() }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(result.isError)
        let prefix = "bg: approved press refused at=\(site) check=binding ms="
        let line = f.logged.first { $0.hasPrefix(prefix) }
        #expect(line.flatMap { Int($0.dropFirst(prefix.count)) }.map { $0 >= 0 } == true, "\(f.logged)")
        #expect(!f.logged.joined().contains("Send") && !f.logged.joined().contains("Fixture"))
    }

    @Test
    func anApprovedPressThatGoesThroughLogsNoRefusal() async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"
        let (control, _) = f.controlled(asksFirst: false)
        defer { control.end() }

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    // MARK: a guarded press is tied to the window as it is when approval is requested (#409)

    /// `t` as a later refresh might report it.
    private static func window(_ t: TargetWindow, title: String? = nil, frame: CGRect? = nil, pid: pid_t? = nil,
                               windowID: CGWindowID? = nil, axWindow: AXUIElement? = nil) -> TargetWindow {
        TargetWindow(pid: pid ?? t.pid, bundleID: t.bundleID, appName: t.appName, cgWindowID: windowID ?? t.cgWindowID,
                     axApp: t.axApp, axWindow: axWindow ?? t.axWindow, toolkit: t.toolkit, backingScale: t.backingScale,
                     scWindow: nil, frameCG: frame ?? t.frameCG, title: title ?? t.title)
    }

    /// Ids 1 ("Next") and 2 (`second`) from a real find call, so each id carries what the find read for it.
    private func foundTwo(second: String = "Send") -> Fixture {
        let f = Fixture(ids: 2)
        f.labels = [1: "Next", 2: second]
        let els = f.elements
        f.ladder.matchOverride = { query, _ in [(els[query == "Next" ? 1 : 2]!, "Button “\(query)”")] }
        _ = f.ladder.find(queries: ["Next", second])
        f.logged = []
        return f
    }

    @Test
    func aTitleAndFrameChangedEarlierInTheBatchDoNotRefuseAGuardedPress() async {
        let f = foundTwo()
        f.ladder.refreshWindow = { [unowned f] t in
            if !f.pressed.isEmpty { t = Self.window(t, title: "Edited", frame: CGRect(x: 5, y: 5, width: 640, height: 480)) }
            return true
        }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(!result.isError, "\(f.text(result))")
        #expect(f.pressed == [1, 2])
        #expect(f.approvals == 1)
        #expect(f.logged == ["bg: do_steps n=2 ran=2 end=done"])
    }

    @Test
    func aTitleThatChangesWhileApprovalIsPendingStillRefuses() async {
        let f = foundTwo()
        var title = "Fixture"
        f.ladder.refreshWindow = { t in t = Self.window(t, title: title); return true }
        f.ladder.requestApproval = { _ in title = "Another page"; return .approved }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.logged.contains { $0.hasPrefix("bg: approved press refused at=granted check=title ") }, "\(f.logged)")
    }

    @Test
    func aTitleThatChangesBetweenTheGrantAndThePressStillRefuses() async {
        let f = foundTwo()
        var title = "Fixture"
        var captures = 0
        f.ladder.refreshWindow = { t in t = Self.window(t, title: title); return true }
        f.ladder.capturePressState = { _ in      // call 2 is the guarded press's, after its grant
            captures += 1
            if captures == 2 { title = "Another page" }
            return AXSnapshot()
        }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.logged.contains { $0.hasPrefix("bg: approved press refused at=press check=title ") }, "\(f.logged)")
    }

    @Test(arguments: ["pid", "window_id", "ax_window"])
    func theProcessWindowIDAndAXWindowMustStayTheOnesTheBatchStartedWith(changed: String) async {
        let f = foundTwo()
        f.ladder.refreshWindow = { [unowned f] t in
            guard !f.pressed.isEmpty else { return true }
            switch changed {
            case "pid": t = Self.window(t, pid: -23457)
            case "window_id": t = Self.window(t, windowID: 7)
            default: t = Self.window(t, axWindow: AXUIElementCreateApplication(-23457))
            }
            return true
        }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.logged.contains("bg: batch press refused check=\(changed)"), "\(f.logged)")
        #expect(f.approvals == 0)
        #expect(f.text(result).contains("changed since the steps began, before approval was requested"), "\(f.text(result))")
    }

    /// click_element shares the check but isn't a batch, so neither its reply nor its log line says it was.
    @Test
    func aWindowChangedDuringAGuardedClickElementIsRefusedAsAClick() async {
        let f = foundTwo()
        var refreshes = 0
        f.ladder.refreshWindow = { t in      // call 1 is click_element's own; call 2 is just before approval
            refreshes += 1
            if refreshes == 2 { t = Self.window(t, windowID: 7) }
            return true
        }

        let result = await f.ladder.clickElement(id: 2)

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
        #expect(f.approvals == 0)
        #expect(f.logged == ["bg: press refused check=window_id"])
        #expect(f.text(result).contains("changed since the click began, before approval was requested"), "\(f.text(result))")
    }

    @Test
    func aWindowGoneBeforeAGuardedPressPressesNothing() async {
        let f = foundTwo()
        f.ladder.refreshWindow = { [unowned f] _ in f.pressed.isEmpty }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.approvals == 0)       // nobody is asked about a window that is gone
    }

    // The title used to catch a page that changed under the batch; now the control itself has to be the one found.

    enum PageChange: String, CaseIterable { case gone, role, name, nameNowHarmless }

    @Test(arguments: PageChange.allCases)
    func aGuardedControlThatIsNoLongerTheOneFoundIsRefusedBeforeAsking(change: PageChange) async {
        let f = foundTwo()
        f.ladder.verifyOverride = { [unowned f] _ in    // the page redraws as the first press lands
            switch change {
            case .gone: f.gone = [2]
            case .role: f.roles[2] = "AXLink"
            case .name: f.labels[2] = "Delete account"
            case .nameNowHarmless: f.labels[2] = "Cancel"
            }
            return .confirmed("changed")
        }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.approvals == 0)
        #expect(f.text(result).contains("find_on_screen"))
        let check = change == .gone ? "gone" : change == .role ? "role" : "name"
        #expect(f.logged == ["bg: batch press refused check=\(check)", "bg: do_steps n=2 ran=2 end=refused at=press"])
    }

    /// Typing and ticking change a control's value; it is still the control that was found.
    @Test
    func aGuardedControlWhoseValueChangedIsStillPressed() async {
        let f = foundTwo(second: "Send me the newsletter")
        f.ladder.verifyOverride = { [unowned f] _ in f.values[2] = "1"; return .confirmed("changed") }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(!result.isError, "\(f.text(result))")
        #expect(f.pressed == [1, 2])
        #expect(f.approvals == 1)
    }

    @Test
    func aHarmlessControlThatBecameGuardedIsRefused() async {
        let f = foundTwo(second: "Details")
        f.ladder.verifyOverride = { [unowned f] _ in f.labels[2] = "Send"; return .confirmed("changed") }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(result.isError)
        #expect(f.pressed == [1])
        #expect(f.approvals == 0)
    }

    @Test
    func aHarmlessControlRenamedDuringTheBatchIsStillPressed() async {
        let f = foundTwo(second: "Show more")
        f.ladder.verifyOverride = { [unowned f] _ in f.labels[2] = "Show less"; return .confirmed("changed") }

        let result = await f.ladder.doSteps([["press": 1], ["press": 2]])

        #expect(!result.isError, "\(f.text(result))")
        #expect(f.pressed == [1, 2])
    }

    // A key that changes nothing is often harmless (End with the caret already at the end): note it and go on.
    // A press or a typing that changes nothing is a real failure and still stops (#381).

    @Test
    func aKeyThatChangesNothingIsNotedAndTheBatchGoesOn() async {
        let f = Fixture(ids: 2)
        f.verdicts = [.noEffect("nothing changed"), .confirmed("changed")]

        let result = await f.ladder.doSteps([["key": "End"], ["press": 1], ["press": 2]])

        #expect(f.keys == [119])   // End, once
        #expect(f.pressed == [1, 2])
        #expect(!result.isError)
        #expect(f.text(result).contains("key End changed nothing, carried on"))
        #expect(!f.text(result).contains("not run"))
        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    @Test
    func aTypeStepThatChangesNothingStillStopsTheBatch() async {
        let f = Fixture(ids: 2)
        f.roles[1] = "AXTextField"
        f.focusedID = 1
        f.verdicts = [.confirmed("focused"), .noEffect("keys did not take"), .noEffect("value did not take")]   // both typing rungs

        let result = await f.ladder.doSteps([["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(f.pressed.isEmpty)
        #expect(f.text(result).contains("not run"))
        #expect(f.logged == ["bg: do_steps n=2 ran=1 end=stop:no_effect at=type"])
    }

    @Test
    func aForbiddenPressStopsAndRecordsTheRefusal() async {
        let f = Fixture(ids: 3)
        f.roles[2] = "AXMenuItem"

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(f.refusals.count == 1)  // so the task is not offered Keep going (#306)
        #expect(result.isError)
    }

    @Test
    func aForbiddenKeyStepStopsAndRecordsTheRefusal() async {
        let f = Fixture(ids: 1)

        let result = await f.ladder.doSteps([["press": 1], ["key": "cmd+w"]])

        #expect(f.pressed == [1])
        #expect(f.refusals.count == 1)
        #expect(result.isError)
    }

    // MARK: the yield applies per step

    @Test
    func aBusyPersonBeforeStepThreeStopsTheBatchThere() async {
        let f = Fixture(ids: 3)
        f.clearAnswers = [true, true, false]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1, 2])
        #expect(f.clearCalls == 3)      // the yield runs before every step, presses included
        #expect(!result.isError)
        #expect(f.text(result).contains("not run") || f.text(result).lowercased().contains("waiting"))
    }

    @Test
    func stopDuringTheBatchEndsItAsStopped() async {
        let f = Fixture(ids: 3)
        f.stopAfterPresses = 1

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(result.isError)
        #expect(f.text(result).contains("Stopped"))
    }

    // MARK: type into a field

    @Test
    func typeIntoANonTextControlStopsWithoutTyping() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(f.posted.isEmpty)
        #expect(f.pressed.isEmpty)
        #expect(!result.isError)
        #expect(f.text(result).contains("not run"))
    }

    @Test
    func typeIntoAFieldFocusesItThenTypesThenGoesOn() async {
        let f = Fixture(ids: 2)
        f.roles[1] = "AXTextField"
        f.focusedID = 1

        let result = await f.ladder.doSteps([["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(f.posted == ["Ada Field"])
        #expect(f.pressed == [2])
        #expect(!result.isError)
    }

    // MARK: one look at the end

    @Test
    func exactlyOneLookAfterAFinishedBatch() async {
        let f = Fixture(ids: 3)

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.looks == 1)
    }

    @Test
    func exactlyOneLookAfterAStoppedBatch() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .noEffect("no change")]

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.looks == 1)
    }

    // MARK: one log line per batch: kinds and counts only (Quill event-0efc0ae4, measured in the after-runs)

    @Test
    func aFinishedBatchLogsOneLineWithCountsAndDone() async {
        let f = Fixture(ids: 3)

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    @Test
    func aStoppedBatchLogsTheStopKindAndTheStepKindWhereItStopped() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .unverifiable("nothing to read")]
        let a = await logLine(f, [["press": 1], ["press": 2], ["press": 3]])
        #expect(a == "bg: do_steps n=3 ran=2 end=stop:not_verified at=press")

        let g = Fixture(ids: 3)
        g.verdicts = [.noEffect("no change")]
        #expect(await logLine(g, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stop:no_effect at=press")

        let h = Fixture(ids: 3)
        h.labels[2] = "Send"
        h.approvalAnswer = .denied
        #expect(await logLine(h, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=2 end=refused at=press")

        let k = Fixture(ids: 2)
        #expect(await logLine(k, [["type": "Ada Field", "into": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stop:not_text at=type")
    }

    @Test
    func aTypeStepWhoseFocusIsNotVerifiedLogsAsATypeStop() async {
        let f = Fixture(ids: 2)
        f.roles[1] = "AXTextField"
        f.verdicts = [.unverifiable("focus can't be read")]

        let line = await logLine(f, [["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(line == "bg: do_steps n=2 ran=1 end=stop:not_verified at=type")
        #expect(f.posted.isEmpty)
    }

    @Test
    func refusedStoppedWaitingAndRejectedBatchesLogTheirKind() async {
        let r = Fixture(ids: 3)
        r.roles[2] = "AXMenuItem"
        #expect(await logLine(r, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=2 end=refused at=press")

        let s = Fixture(ids: 3)
        s.stopAfterPresses = 1
        #expect(await logLine(s, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stopped at=press")

        let w = Fixture(ids: 3)
        w.clearAnswers = [true, false]
        #expect(await logLine(w, [["press": 1], ["key": "tab"]]) == "bg: do_steps n=2 ran=2 end=waiting at=key")

        let x = Fixture(ids: 2)
        #expect(await logLine(x, [["press": 1], ["press": 9]]) == "bg: do_steps n=2 ran=0 end=rejected")

        let y = Fixture(ids: 2)
        #expect(await logLine(y, [["press": 1], ["scroll": 2]]) == "bg: do_steps n=2 ran=0 end=rejected")

        let z = Fixture(ids: 13)
        #expect(await logLine(z, (0..<13).map { ["press": NSNumber(value: $0 % 13 + 1)] }) == "bg: do_steps n=13 ran=0 end=rejected")

        let gone = Fixture(ids: 2)
        gone.ladder.refreshWindow = { _ in false }
        #expect(await logLine(gone, [["press": 1]]) == "bg: do_steps n=1 ran=0 end=no_target")
        #expect(gone.pressed.isEmpty)
    }

    @Test
    func theLogLineNeverCarriesLabelsTypedTextOrTheAppName() async {
        let f = Fixture(ids: 3)
        f.roles[1] = "AXTextField"
        f.focusedID = 1
        f.labels[2] = "Secret Label"
        f.verdicts = [.confirmed("changed"), .confirmed("changed"), .noEffect("Secret Label did not change")]

        _ = await f.ladder.doSteps([["type": "hunter2 typed", "into": 1], ["press": 2], ["press": 3]])

        #expect(f.logged.count == 1)
        let line = f.logged.first ?? ""
        for secret in ["Secret", "hunter2", "Fixture", "Item", "#"] { #expect(!line.contains(secret), "\(line)") }
    }

    private func logLine(_ f: Fixture, _ steps: [[String: Any]]) async -> String? {
        _ = await f.ladder.doSteps(steps)
        #expect(f.logged.count == 1, "\(f.logged)")
        return f.logged.first
    }

    // MARK: find with several queries

    @Test
    func singleQueryFindIsUnchangedThroughTheQueriesForm() {
        let f = Fixture(ids: 0)

        let single = f.ladder.find("Save")
        let multi = f.ladder.find(queries: ["Save"])

        #expect(single.content as? String == multi.content as? String)
        #expect(single.isError == multi.isError)
    }

    @Test(arguments: [0, 13])
    func queriesOutsideOneToTwelveAreRejected(count: Int) {
        let f = Fixture(ids: 0)

        let result = f.ladder.find(queries: (0..<count).map { "q\($0)" })

        #expect(result.isError)
    }

    // MARK: find_on_screen log line: counts only, so an a-run tells "never looked" from "looked, then typed" (#324)

    /// Plants `hits[query]` result lines per query; the walk itself needs a live Accessibility tree.
    private func plantFind(_ f: Fixture, _ hits: [String: Int]) {
        f.ladder.matchOverride = { query, limit in
            (0..<min(hits[query] ?? 0, limit)).map { (AXUIElementCreateApplication(pid_t(-40000 - $0)), "Button “\(query) \($0)”") }
        }
    }

    @Test
    func aMultiQueryFindLogsQueryHitAndEmptyCountsOnly() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Full Name": 3, "Email": 1, "Postcode": 0])   // 4 hits over 3 queries: hits counts ids, not queries

        _ = f.ladder.find(queries: ["Full Name", "Email", "Postcode"])

        #expect(f.logged == ["bg: find q=3 hits=4 empty=1"])
        #expect(!f.logged.joined().contains("Name") && !f.logged.joined().contains("Email") && !f.logged.joined().contains("#"))
    }

    @Test
    func aSingleQueryFindLogsTheSameLine() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Save": 2])

        _ = f.ladder.find("Save")
        _ = f.ladder.find(queries: ["Nothing here"])

        #expect(f.logged == ["bg: find q=1 hits=2 empty=0", "bg: find q=1 hits=0 empty=1"])
    }

    @Test
    func aRejectedFindLogsNothing() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Save": 1])

        _ = f.ladder.find("")
        _ = f.ladder.find(queries: (0..<13).map { "q\($0)" })
        _ = f.ladder.find(queries: ["Save", ""])

        #expect(f.logged.isEmpty)
    }

    // MARK: hits per query: more queries never leave a label fewer hits than before (slice 3)

    /// Every query has `available` matches; returns how many ids each query's section got.
    private func hitsPerQuery(_ f: Fixture, queries n: Int, available: Int) -> [Int] {
        f.ladder.matchOverride = { query, limit in
            (0..<min(available, limit)).map { (AXUIElementCreateApplication(pid_t(-41000 - $0)), "Button “\(query) \($0)”") }
        }
        let text = f.text(f.ladder.find(queries: (0..<n).map { "q\($0)" }))
        var counts: [Int] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("“") { counts.append(0) } else if line.hasPrefix("#") { counts[counts.count - 1] += 1 }
        }
        return counts
    }

    @Test(arguments: [2, 3, 4, 6, 7, 9, 12])
    func eachQueryKeepsAtLeastTheOldShareAndFourHits(queries n: Int) {
        let f = Fixture(ids: 0)

        let counts = hitsPerQuery(f, queries: n, available: 20)

        #expect(counts.count == n)
        let oldShare = n <= 6 ? 24 / n : 4   // 24 ids over 1-6 queries before slice 3
        #expect(counts.allSatisfy { $0 >= max(4, oldShare) }, "\(counts)")
        #expect(counts.allSatisfy { $0 <= 12 }, "\(counts)")   // never more than a single-query find
        #expect(counts.reduce(0, +) <= ActionLadder.maxMultiHits)
    }

    @Test
    func twelveQueriesGiveFourHitsEach() {
        let f = Fixture(ids: 0)

        #expect(hitsPerQuery(f, queries: 12, available: 20) == Array(repeating: 4, count: 12))
    }

    // MARK: ids: an id from an earlier find in the task never names a different element (slice 3)

    /// Plants one distinct element per query, named by its query; returns the planted elements.
    @discardableResult
    private func plantOne(_ f: Fixture, _ labels: [String]) -> [String: AXUIElement] {
        var els: [String: AXUIElement] = [:]
        for (i, l) in labels.enumerated() { els[l] = AXUIElementCreateApplication(pid_t(-42000 - i)) }
        f.ladder.matchOverride = { query, _ in els[query].map { [($0, "TextField “\(query)”")] } ?? [] }
        return els
    }

    /// The #id the result line for `label` carries.
    private func id(of label: String, in result: ToolResult, _ f: Fixture) -> Int? {
        for line in f.text(result).split(separator: "\n") where line.contains("“\(label)”") && line.hasPrefix("#") {
            return Int(line.dropFirst().prefix(while: \.isNumber))
        }
        return nil
    }

    @Test
    func anIdFromTheFirstOfTwoFindsStillPressesItsOwnElement() async {
        let f = Fixture(ids: 0)
        let els = plantOne(f, ["Name", "Email"])

        let first = f.ladder.find("Name")
        let second = f.ladder.find("Email")
        let nameID = id(of: "Name", in: first, f), emailID = id(of: "Email", in: second, f)
        #expect(nameID != nil && emailID != nil)
        #expect(nameID != emailID)

        let result = await f.ladder.doSteps([["press": NSNumber(value: nameID ?? -1)]])

        #expect(!result.isError, "\(f.text(result))")
        #expect(f.pressedElements.count == 1)
        #expect(f.pressedElements.first.map { CFEqual($0, els["Name"]!) } == true)
    }

    @Test
    func twoParallelMultiQueryFindsKeepEveryIdOnItsOwnElement() async {
        let f = Fixture(ids: 0)
        let labels = (1...11).map { "Field \($0)" }
        let els = plantOne(f, labels)

        let a = f.ladder.find(queries: Array(labels[0..<6]))
        let b = f.ladder.find(queries: Array(labels[6...]))
        let ids = labels.enumerated().map { i, l in id(of: l, in: i < 6 ? a : b, f) ?? -1 }
        #expect(Set(ids).count == 11, "\(ids)")

        let result = await f.ladder.doSteps(ids.map { ["press": NSNumber(value: $0)] })

        #expect(!result.isError, "\(f.text(result))")
        #expect(f.pressedElements.count == 11)
        for (i, l) in labels.enumerated() where i < f.pressedElements.count {
            #expect(CFEqual(f.pressedElements[i], els[l]!), "\(l)")
        }
    }

    @Test
    func clickElementWithAnEarlierFindsIdPressesItsOwnElement() async {
        let f = Fixture(ids: 0)
        let els = plantOne(f, ["Name", "Email"])

        let first = f.ladder.find("Name")
        _ = f.ladder.find("Email")
        _ = await f.ladder.clickElement(id: id(of: "Name", in: first, f) ?? -1)

        #expect(f.pressedElements.count == 1)
        #expect(f.pressedElements.first.map { CFEqual($0, els["Name"]!) } == true)
    }

    @Test
    func anIdFromBeforeTheWindowMovedIsRefusedNotReused() async {
        let f = Fixture(ids: 0)
        plantOne(f, ["Name", "Email"])

        let first = f.ladder.find("Name")
        f.ladder.windowPlacementChanged()
        let second = f.ladder.find("Email")
        let nameID = id(of: "Name", in: first, f) ?? -1
        #expect(id(of: "Email", in: second, f) != nameID)   // numbering goes on; the old number is never handed out again

        let result = await f.ladder.doSteps([["press": NSNumber(value: nameID)]])

        #expect(result.isError)
        #expect(f.pressedElements.isEmpty)
        #expect(f.text(result).contains("find_on_screen"))
    }

    // MARK: prompt: say plainly to fill forms with find_on_screen queries + do_steps (#324, variant P)

    @Test(arguments: [false, true])
    func theBackgroundPromptSaysToFillFormsWithOneFindAndDoSteps(smooth: Bool) {
        let lane = Prompt.background(smooth: smooth)

        #expect(lane.contains("To fill a form or do several known steps: call find_on_screen once with queries for every label you need (up to 12), then do them with do_steps (up to 12 steps per call)."))
        #expect(lane.contains("Don't fill a form field by field with click and type."))
        #expect(lane.contains("Use single actions only when do_steps stopped or nothing has a label."))
        #expect(!lane.contains("For several known steps in one go"))
    }

    // MARK: wiring

    @Test
    func doStepsIsABackgroundToolAndFindTakesQueries() {
        let names = ComputerController.backgroundDefinitions.compactMap { $0["name"] as? String }
        #expect(names.contains("do_steps"))
        #expect(ComputerController.backgroundToolNames.contains("do_steps"))
        let schema = ComputerController.findDefinition["input_schema"] as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        #expect(properties?["queries"] != nil)
        #expect(properties?["query"] != nil)
    }

    @Test
    func theToolSchemasCarryTheTwelveCaps() {
        let find = (ComputerController.findDefinition["input_schema"] as? [String: Any])?["properties"] as? [String: Any]
        let steps = (ComputerController.doStepsDefinition["input_schema"] as? [String: Any])?["properties"] as? [String: Any]
        #expect((find?["queries"] as? [String: Any])?["maxItems"] as? Int == 12)
        #expect((steps?["steps"] as? [String: Any])?["maxItems"] as? Int == 12)
        #expect(ActionLadder.maxQueries == 12 && ActionLadder.maxSteps == 12)
    }

    @Test
    func handbackNamesDoStepsInPlainWords() {
        #expect(TaskHandback.plainStep("do_steps") == "A few steps in a row")
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var pressed: [Int] = []
        var pressedElements: [AXUIElement] = []
        var verdicts: [Verdict] = []
        var labels: [Int: String] = [:]
        var roles: [Int: String] = [:]
        var values: [Int: String] = [:]
        var approvals = 0
        var approvalAnswer: BackgroundActionApproval.Decision = .approved
        var refusals: [String] = []
        var clearAnswers: [Bool] = []
        var clearCalls = 0
        var looks = 0
        var stopAfterPresses: Int?
        var posted: [String] = []
        var keys: [CGKeyCode] = []
        var focusedID: Int?
        /// Ids whose control has left the page: every attribute reads as missing.
        var gone: Set<Int> = []
        private(set) var elements: [Int: AXUIElement] = [:]
        var logged: [String] = []
        private var stopped = false
        private var verifyCalls = 0

        init(ids: Int) {
            let window = AXUIElementCreateApplication(-23456)
            let target = TargetWindow(pid: -23456, bundleID: "test.dosteps", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            var map: [Int: AXUIElement] = [:]
            for id in 0..<ids { map[id + 1] = AXUIElementCreateApplication(pid_t(-30000 - id - 1)) }
            ladder.setHitsForTesting(map)
            elements = map
            // AXUIElementGetPid doesn't answer for these fake elements; match the planted handle instead.
            func idOf(_ el: AXUIElement) -> Int {
                map.first(where: { CFEqual($0.value, el) })?.key ?? -1
            }
            ladder.readPressInfo = { [unowned self] el in
                let id = idOf(el)
                if gone.contains(id) { return IrreversibleGuard.ElementInfo() }
                return IrreversibleGuard.ElementInfo(role: roles[id] ?? "AXButton", title: labels[id] ?? "Item \(id)", value: values[id])
            }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { [unowned self] el in
                pressed.append(idOf(el))
                pressedElements.append(el)
                if let n = stopAfterPresses, pressed.count >= n { stopped = true }
            }
            ladder.verifyOverride = { [unowned self] _ in
                defer { verifyCalls += 1 }
                return verifyCalls < verdicts.count ? verdicts[verifyCalls] : .confirmed("changed")
            }
            ladder.clearOverride = { [unowned self] in
                defer { clearCalls += 1 }
                return clearCalls < clearAnswers.count ? clearAnswers[clearCalls] : true
            }
            ladder.finalLook = { [unowned self] in
                looks += 1
                return .text("look")
            }
            ladder.requestApproval = { [unowned self] _ in
                approvals += 1
                return approvalAnswer
            }
            ladder.approvalBindingOverride = { _ in true }
            ladder.onRefused = { [unowned self] in refusals.append($0.line) }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.postTypedText = { [unowned self] _, text, _ in posted.append(text) }
            ladder.postKey = { [unowned self] _, code, _ in keys.append(code) }   // never a real key (#416)
            ladder.readTypingFocus = { [unowned self] in
                guard let id = focusedID, let el = map[id] else { return nil }
                return ActionLadder.TypingFocus(element: el, info: IrreversibleGuard.ElementInfo(role: roles[id] ?? "AXButton"),
                                                belongsToTarget: true)
            }
            ladder.isStopped = { [unowned self] in stopped }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }

        /// The app's own approval path: a controller wires the ladder's requestApproval, smooth or asking first.
        func controlled(asksFirst: Bool) -> (ComputerController, PeekFeed) {
            let feed = PeekFeed()
            let control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            control.peek = feed
            control.asksFirst = asksFirst
            return (control, feed)
        }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            if let blocks = result.content as? [[String: Any]] {
                return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            return ""
        }
    }
}
