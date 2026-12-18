import AppKit
import Foundation
import Testing
@testable import Familiar

/// #298 generic path wired into `--ensure` (Quill scope r2, rulings event-b865e0fa and event-c8ef4d31): on
/// not_recognized or a dialog with no known route, look → one press → strict reread; on cleared the strict path runs
/// once more (never a second loop) and does the asked press itself. Made-up Zoom world, fake model answers.
@Suite @MainActor
struct HeadlessEnsureGenericTests {
    typealias T = HeadlessEnsureTests
    static let zoom = EnsureGeneric.Owner(pid: 501, bundle: "us.zoom.xos")

    /// A dialog window of the copy: a preflight-looking sheet unless `labels` says otherwise.
    static func dialog(_ labels: [String], id: UInt32 = 90) -> HeadlessEnsure.Window {
        HeadlessEnsure.Window(id: id, pid: 501, role: "AXWindow", subrole: "AXDialog", identifier: nil,
                              elements: labels.map { T.control($0) })
    }

    final class Model {
        var answers: [String?] = []
        var asked = 0
        func ask(_ p: String, _ d: Date) -> String? { asked += 1; return answers.isEmpty ? nil : answers.removeFirst() }
    }

    static func hands(_ world: T.World, _ model: Model, owner: EnsureGeneric.Owner? = zoom) -> HeadlessEnsure.Hands {
        var h = world.hands()
        h.generic = HeadlessEnsure.Generic(frontOwner: { owner }, bundle: { _ in "us.zoom.xos" }, ask: model.ask)
        return h
    }

    static func run(_ h: HeadlessEnsure.Hands, _ args: [String]) -> (Int32, HeadlessEnsure.Report, String) {
        var printed = ""
        let code = HeadlessEnsure.run(args, hands: h, stdin: { nil }, print: { printed += $0 })
        let report = try! JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(printed.utf8))
        return (code, report, printed)
    }

    /// The meeting is up and unmuted; a pre-join dialog then sits over it (new since the baseline).
    static func preflightOver() -> (T.World, String) {
        let (world, b) = T.joined(muted: false)
        world.windows.append(dialog(["Test Microphone", "Got it"]))
        T.mutes(world)
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 } }
        return (world, b)
    }

    @Test
    func withoutGenericHandsTheStrictRefusalIsUnchanged() {
        let (world, b) = Self.preflightOver()
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(report.path == nil)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aDialogOverTheMeetingIsClearedThenTheStrictPathPresses() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(report.ok)
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(report.state_after == "muted")
        #expect(world.pressed == ["Got it", "Mute audio"])
        #expect(model.asked == 1)
    }

    @Test
    func theDialogBeforeTheFirstBindIsClearedToo() {
        // Baseline, then Zoom shows only the pre-join dialog (no meeting window yet); pressing it brings the meeting.
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(Self.dialog(["Test Microphone", "Got it"]))
        world.onPress["Got it"] = { w in
            w.windows.removeAll { $0.id == 90 }
            w.windows.append(T.meeting(muted: false))
        }
        T.mutes(world)
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: base.baseline))
        #expect(code == 0)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    @Test
    func anUnrecognizedBoundWindowRunsTheLoop() {
        let (world, b) = T.joined(muted: false)
        T.mutes(world)
        #expect(T.run(world, T.args("audio", baseline: b)).0 == 0)   // binds window 77
        world.windows = world.windows.map { $0.id == 77 ? T.window(77, ["Got it"]) : $0 }
        world.onPress["Got it"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: false) : $0 } }
        let model = Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    @Test
    func stuckReportsThePathStepsAndDetailAndPressesNothingAsked() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["nonsense", "{\"press\": 7}"]
        let (code, report, printed) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 16)
        #expect(report.reason == "generic_stuck")
        #expect(report.detail == "bad_answers")
        #expect(report.path == "generic")
        #expect(report.steps == [])
        #expect(world.pressed.isEmpty)
        #expect(!printed.contains("nonsense"))
    }

    @Test
    func aNeverDoPickIsNineteenWithNothingPressed() {
        let (world, b) = T.joined(muted: false)
        world.windows.append(Self.dialog(["Test Microphone", "Upgrade now"]))
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func anotherAppInFrontNeedsAPersonBeforeAnyModelCall() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let h = Self.hands(world, model, owner: EnsureGeneric.Owner(pid: 9, bundle: "com.apple.UserNotificationCenter"))
        let (code, report, _) = Self.run(h, T.args("muted", baseline: b))
        #expect(code == 17)
        #expect(report.reason == "needs_person")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func theReadOnlyAudioCallNeverRunsTheLoop() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("audio", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aPersonAtTheMacStopsTheLoop() {
        let (world, b) = Self.preflightOver()
        world.idle = 0
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == HeadlessClick.Exit.userActive.rawValue)
        #expect(report.reason == "user_active")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func anUnreadableIdleCountsAsAPerson() {
        let (world, b) = Self.preflightOver()
        world.idle = nil
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == HeadlessClick.Exit.userActive.rawValue)
        #expect(report.reason == "user_active")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func clearedRunsTheStrictPathOnceAndNeverASecondLoop() {
        // The press clears the dialog for the generic reread; by the strict path's own read it is back. The strict
        // path then refuses as it always did: no second loop, no second model call.
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}", "{\"press\": 2}"]
        var h = Self.hands(world, model)
        var pressed = false, readsAfter = 0
        let windows = h.anyLayer!   // #368: every window read on these paths
        h.anyLayer = { copy in
            if pressed {
                readsAfter += 1
                if readsAfter == 2 { world.windows.append(Self.dialog(["Test Microphone", "Got it"])) }
            }
            return windows(copy)
        }
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 }; pressed = true }
        let (code, report, _) = Self.run(h, T.args("muted", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(model.asked == 1)
        #expect(world.pressed == ["Got it"])
    }

    // Quill event-a71fdd0d (b): one token per call, whatever the path. The generic loop spends ask.key before its first
    // press; on cleared the strict rerun reuses that spend. So a stuck call that pressed can't be replayed.
    @Test
    func replayingTheTokenAfterAGenericPressIsRefusedWithZeroPresses() {
        let (world, b) = T.joined(muted: false)
        world.windows.append(Self.dialog(["Test Microphone", "Got it"]))   // pressing it changes nothing
        T.mutes(world)
        let model = Model(); model.answers = ["{\"press\": 2}", "{\"give_up\": true}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 16)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Got it"])
        #expect(world.spent == [T.key])
        let again = Model(); again.answers = ["{\"press\": 2}"]
        let (code2, report2, _) = Self.run(Self.hands(world, again), T.args("muted", baseline: b))
        #expect(code2 == HeadlessClick.Exit.pageChanged.rawValue)
        #expect(report2.reason == "token_used")
        #expect(report2.path == "generic")
        #expect(world.pressed == ["Got it"])
    }

    @Test
    func aClearedCallSpendsOneTokenAndTheStrictPressReusesIt() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, _, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(world.pressed == ["Got it", "Mute audio"])
        #expect(world.spent == [T.key])
    }

    @Test
    func theStrictRerunReusesTheLoopsSpendOnceOnly() {
        // Quill event-a71fdd0d (b): the strict rerun counts the loop's spend as its own, once. A second spend of the
        // same token in that call goes to the real spend (already used, so refused), and so does any other token.
        let (world, _) = Self.preflightOver()
        var real: [String] = []
        var h = world.hands()
        h.spend = { k in real.append(k); return false }
        let strict = HeadlessEnsure.strictAfterLoop(h, spent: true, key: T.key)
        #expect(strict.generic == nil)
        #expect(strict.spend(T.key))
        #expect(real.isEmpty)
        #expect(!strict.spend(T.key))
        #expect(real == [T.key])
        let other = String(repeating: "cd", count: 32)
        #expect(!strict.spend(other))
        #expect(real == [T.key, other])
        // Nothing was spent by a loop: no reuse at all.
        let fresh = HeadlessEnsure.strictAfterLoop(h, spent: false, key: T.key)
        #expect(!fresh.spend(T.key))
        #expect(real == [T.key, other, T.key])
    }

    @Test
    func aStuckCallThatPressedNothingLeavesTheTokenUnspent() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"give_up\": true}"]
        let (code, _, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 16)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    // Quill PR #335 r1 (1): a call for left or muted that meets a pre-join dialog never joins: any join is 19 with
    // nothing pressed and nothing spent. Joining is allowed only when the call asks for audio_joined or unmuted.
    @Test(arguments: ["left", "muted"])
    func ensuresLoopNeverJoinsForLeftOrMuted(_ state: String) {
        let (world, b) = T.joined(muted: false)
        world.windows.append(Self.dialog(["Test Microphone", "Join without Video"]))
        T.mutes(world)
        world.onPress["Join without Video"] = { w in w.windows.removeAll { $0.id == 90 } }
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 } }
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args(state, baseline: b))
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(report.path == "generic")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func ensuresLoopMayPressJoinWithoutVideoForUnmuted() {
        let (world, b) = T.joined(muted: true)
        world.windows.append(Self.dialog(["Test Microphone", "Join without Video"]))
        T.mutes(world)
        world.onPress["Join without Video"] = { w in w.windows.removeAll { $0.id == 90 } }
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, _, _) = Self.run(Self.hands(world, model), T.args("unmuted", baseline: b))
        #expect(code == 0)
        #expect(world.pressed == ["Join without Video", "Unmute audio"])
    }

    @Test(arguments: [(HeadlessEnsure.State.left, true), (.muted, true), (.unmuted, false), (.audio_joined, false)])
    func onlyLeftAndMutedRefuseJoins(_ state: HeadlessEnsure.State, _ refuses: Bool) {
        let join = IrreversibleGuard.ElementInfo(role: "AXButton", title: "Join without Video")
        let other = IrreversibleGuard.ElementInfo(role: "AXButton", title: "Got it")
        #expect(HeadlessEnsure.ensureRefuse(state)(join) == refuses)
        #expect(!HeadlessEnsure.ensureRefuse(state)(other))
    }

    // Quill event-a71fdd0d (d): a sheet's default button stays forbidden in ensure mode (nobody can approve it), and
    // the refusal names the sheet's label in detail so the 12-21 run shows whether a plain OK sheet blocks the path.
    @Test
    func aSheetsDefaultButtonIsNeverPressedAndItsLabelIsInDetail() {
        let (world, b) = T.joined(muted: false)
        var sheet = Self.dialog(["Test Microphone", "OK"])
        sheet.defaultIndex = 1
        world.windows.append(sheet)
        T.mutes(world)
        world.onPress["OK"] = { w in w.windows.removeAll { $0.id == 90 } }
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(report.detail == "sheet_default: OK")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func theSameLabelThatIsNotTheDefaultButtonIsPressable() {
        let (world, b) = T.joined(muted: false)
        var sheet = Self.dialog(["Test Microphone", "Got it", "OK"])
        sheet.defaultIndex = 2
        world.windows.append(sheet)
        T.mutes(world)
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 } }
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, _, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    // MARK: - recover (Quill scope r2: the same loop on its no-route dismiss paths; Leave stays on D1-D3)

    typealias R = HeadlessEnsureRecoverTests

    /// The meeting with a pre-join dialog over it that has no exact Close or Cancel.
    static func recoverWorld(_ dialogLabels: [String]) -> T.World {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), T.window(78, dialogLabels)]
        R.leaves(world)
        return world
    }

    @Test
    func recoverWithoutGenericHandsIsStillNoDismiss() {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue)
        #expect(report.reason == "no_dismiss")
        #expect(report.path == nil)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func recoverClearsAnUnknownDialogThenLeavesByTheStrictRoute() {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])
        world.helpersFollowMeetings = true
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 78 } }
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, report, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 0)
        #expect(report.ok)
        #expect(report.state_after == "left")
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(world.pressed == ["Got it", "Leave"])
        #expect(model.asked == 1)
    }

    @Test
    func recoverWithTwoDismissersAlsoUsesTheLoop() {
        let world = Self.recoverWorld(["Test Microphone", "Close", "Cancel"])
        world.helpersFollowMeetings = true
        world.onPress["Cancel"] = { w in w.windows.removeAll { $0.id == 78 } }
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, report, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 0)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Cancel", "Leave"])
    }

    @Test
    func recoversLoopNeverPressesAnythingOnTheNeverDoList() {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Upgrade now"])
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, report, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(report.path == "generic")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func recoversLoopLooksOnlyAtTheDialog() {
        // The dialog went away by itself before the look: nothing else on the copy (the meeting, Zoom's home) is shown
        // to the model, so the turn has no controls and stops without a call.
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])
        var h = Self.hands(world, Model())
        let model = Model(); model.answers = ["{\"press\": 1}"]
        h.generic?.ask = model.ask
        var reads = 0
        let windows = h.anyLayer!   // #368: every window read on these paths
        h.anyLayer = { copy in
            reads += 1
            if reads == 2 { world.windows.removeAll { $0.id == 78 } }   // after recover's own read, before the look
            return windows(copy)
        }
        let (code, report, _) = Self.run(h, R.recover)
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
        #expect(code == 16)
        #expect(report.detail == "no_ax_controls")
    }

    // Quill event-a71fdd0d (c): recover only exists to get out, so its loop never enters a meeting or audio: any label
    // with "join" in it (any case) is 19 with nothing pressed and nothing spent. Of Quill's three labels only "Join
    // without Video" can sit in a dialog the loop is shown: "Join with Computer Audio" makes the window the audio prompt
    // and "Join Audio" is a meeting mark, both the strict path's. All three go through `joins` in the loop tests.
    @Test(arguments: ["Join without Video", "join without video"])
    func recoversLoopRefusesAnyJoin(_ label: String) {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", label])
        world.onPress[label] = { w in w.windows.removeAll { $0.id == 78 } }
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, report, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(report.path == "generic")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    // Quill event-a71fdd0d (b), recover's side.
    @Test
    func recoverReplayedAfterAGenericPressIsRefusedWithZeroPresses() {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])   // pressing it changes nothing
        let model = Model(); model.answers = ["{\"press\": 3}", "{\"give_up\": true}"]
        let (code, _, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 16)
        #expect(world.pressed == ["Got it"])
        #expect(world.spent == [T.key])
        let again = Model(); again.answers = ["{\"press\": 3}"]
        let (code2, report2, _) = Self.run(Self.hands(world, again), R.recover)
        #expect(code2 == HeadlessClick.Exit.pageChanged.rawValue)
        #expect(report2.reason == "token_used")
        #expect(world.pressed == ["Got it"])
    }

    @Test(arguments: ["Join without Video", "Join Audio", "Join with Computer Audio", "JOIN", "Rejoin"])
    func joinsMatchesAnyJoinInTheLabelValueOrID(_ label: String) {
        #expect(HeadlessEnsure.joins(IrreversibleGuard.ElementInfo(role: "AXButton", title: label)))
        #expect(HeadlessEnsure.joins(IrreversibleGuard.ElementInfo(role: "AXButton", title: "Close", domID: label)))
        #expect(!HeadlessEnsure.joins(IrreversibleGuard.ElementInfo(role: "AXButton", title: "Got it")))
    }

    @Test
    func recoverClearedByTheLoopSpendsOneTokenForTheDismissAndTheLeave() {
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])
        world.helpersFollowMeetings = true
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 78 } }
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, _, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 0)
        #expect(world.pressed == ["Got it", "Leave"])
        #expect(world.spent == [T.key])
    }

    @Test
    func recoversLoopNeverPressesTheDialogsDefaultButton() {
        // A dialog (AXDialog), so its default button counts as a sheet's.
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "OK"])
        world.windows.removeAll { $0.id == 78 }
        var sheet = Self.dialog(["Test Microphone", "Test Camera", "OK"], id: 78)
        sheet.defaultIndex = 2
        world.windows.append(sheet)
        world.onPress["OK"] = { w in w.windows.removeAll { $0.id == 78 } }
        let model = Model(); model.answers = ["{\"press\": 3}"]
        let (code, report, _) = Self.run(Self.hands(world, model), R.recover)
        #expect(code == 19)
        #expect(report.detail == "sheet_default: OK")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func theDefaultButtonIsTheOneButtonAtItsFrame() {
        func el(_ role: String, _ x: CGFloat) -> PageElement {
            PageElement(kind: "button", role: role, label: "b", frame: CGRect(x: x, y: 0, width: 60, height: 30),
                        visible: true, enabled: true, document: 0)
        }
        let els = [el("AXButton", 0), el("AXButton", 100), el("AXStaticText", 200)]
        #expect(LiveZoom.defaultIndex(CGRect(x: 101, y: 1, width: 60, height: 30), in: els) == 1)
        #expect(LiveZoom.defaultIndex(nil, in: els) == nil)
        #expect(LiveZoom.defaultIndex(CGRect(x: 200, y: 0, width: 60, height: 30), in: els) == nil)   // not a button
        #expect(LiveZoom.defaultIndex(CGRect(x: 0, y: 0, width: 60, height: 30), in: [el("AXButton", 0), el("AXButton", 1)]) == nil)
    }

    @Test
    func recoversRerunAfterTheLoopNeverLoopsAgain() {
        // The loop clears one unknown dialog and its readback sees it gone; then another unknown dialog shows up before
        // the strict rerun reads. The rerun refuses it as no_dismiss: never a second loop, never a second model call.
        let world = Self.recoverWorld(["Test Microphone", "Test Camera", "Got it"])
        var pressedAt: Int?
        var reads = 0
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 78 }; pressedAt = reads }
        let model = Model(); model.answers = ["{\"press\": 3}", "{\"press\": 3}"]
        var h = Self.hands(world, model)
        let windows = h.anyLayer!   // #368: every window read on these paths
        h.anyLayer = { copy in
            reads += 1
            if let at = pressedAt, reads == at + 2, !world.windows.contains(where: { $0.id == 79 }) {
                world.windows.append(T.window(79, ["Test Microphone", "Test Camera", "Okay then"]))
            }
            return windows(copy)
        }
        let (code, report, _) = Self.run(h, R.recover)
        #expect(model.asked == 1)
        #expect(code == HeadlessRead.Exit.notFound.rawValue)
        #expect(report.reason == "no_dismiss")
        #expect(world.pressed == ["Got it"])
    }

    @Test
    func aControlGoneAtPressTimeIsAmbiguousTargetAndNotPressed() {
        let (world, b) = T.joined(muted: false)
        world.windows.append(Self.dialog(["Test Microphone", "Got it"]))
        T.mutes(world)
        let model = Model(); model.answers = ["{\"press\": 2}", "{\"press\": 2}"]
        var h = Self.hands(world, model)
        var owners = 0
        h.generic?.frontOwner = {
            owners += 1
            // Checked before the turn and again just before the press: the control goes in between.
            if owners == 2, let i = world.windows.firstIndex(where: { $0.id == 90 }) {
                world.windows[i].elements.removeAll { $0.label == "Got it" }
            }
            return Self.zoom
        }
        let (code, report, _) = Self.run(h, T.args("muted", baseline: b))
        #expect(code == 16)
        #expect(report.detail == "ambiguous_target")
        #expect(world.pressed.isEmpty)
        #expect(model.asked == 1)
    }
}
