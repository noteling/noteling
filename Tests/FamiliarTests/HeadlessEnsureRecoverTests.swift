import Foundation
import Testing
@testable import Familiar

/// `--ensure recover --profile zoom --json --token T`: leave the meeting a Noteling baseline let in, from Noteling's own
/// records alone: no `--baseline`, nothing the caller kept. It acts only on a meeting window that appeared after a
/// baseline Noteling measured, never on two, never presses "End", and is done only when no meeting window is left.
@Suite @MainActor
struct HeadlessEnsureRecoverTests {
    typealias T = HeadlessEnsureTests

    static let recover = ["--ensure", "recover", "--profile", "zoom", "--json", "--token", T.key]

    static func baseline(_ world: T.World) -> String {
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        return report.baseline ?? ""
    }

    /// "Leave" closes the meeting window (Zoom's confirm step skipped).
    static func leaves(_ world: T.World, id: UInt32 = 77) {
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == id } }
    }

    @Test func leavesAMeetingThatWasNeverBound() {
        // #298 r6: the first call failed before it bound anything; the meeting is still open.
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(400)   // past the 180 s first-bind limit
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "left")
        #expect(world.pressed == ["Leave"] && world.spent == [T.key])
    }

    @Test func leavesABoundMeeting() {
        let (world, b) = T.joined(muted: false)
        world.helpersFollowMeetings = true
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave"])
    }

    @Test func pressesZoomsConfirmStepWhenItComes() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? T.window(77, ["Unmute audio", "Leave meeting", "End meeting for all"]) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave", "Leave meeting"])
    }

    @Test func aMeetingOpenBeforeAnyBaselineIsNeverTouched() {
        let world = T.World()
        world.windows.append(T.meeting(muted: true))
        #expect(T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"]).1.reason == "meeting_open")
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_candidate" && report.ok == false)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func twoCandidatesAreRefused() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows += [T.meeting(77, muted: true), T.meeting(78, muted: false)]
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func noMeetingWindowIsNoMeetingNotLeft() {
        // Quill 12-17 (#298 r7): "left" only on a readback that the meeting is gone, never because nothing was found.
        let world = T.World()
        _ = Self.baseline(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.ok == false && report.reason == "no_meeting")
        #expect(report.pressed == false && report.state_after == nil && report.state_before == nil)
        #expect(report.seen?.copies == 1 && report.seen?.windows == 1 && report.seen?.marks_visible == 0)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aMeetingTheRecognizerMissesIsNeverReportedLeft() {
        // #298 r7 on 0.10.49: a new meeting window was open (helpers running) but carried no mark the recognizer
        // knows, so recover found no meeting and printed left with exit 0. It must say no_meeting and press nothing.
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.window(77, ["Participants", "Chat", "Share Screen"]))
        world.clock = world.clock.addingTimeInterval(400)
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code != 0 && report.ok == false && report.state_after != "left")
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_meeting")
        #expect(world.pressed.isEmpty && world.spent.isEmpty && world.windows.contains { $0.id == 77 })
    }

    @Test func endIsNeverPressed() {
        // A host's toolbar: "End", no "Leave".
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.window(77, ["Unmute audio", "End"]))
        world.onPress["End"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code != 0 && report.ok == false && report.reason != nil)
        #expect(!world.pressed.contains("End") && !world.pressed.contains("End meeting for all"))
    }

    @Test func noReadbackIsUnknownOutcomeNeverSuccess() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal" && report.ok == false)
        #expect(world.pressed == ["Leave"])
    }

    @Test func aRecoveredMeetingIsTombstoned() {
        let world = T.World()
        world.helpersFollowMeetings = true
        let b = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        Self.leaves(world)
        #expect(T.run(world, Self.recover).0 == 0)
        // The same baseline can't bind or reach another meeting afterwards.
        world.windows.append(T.meeting(79, muted: true))
        let (code, report, _) = T.run(world, T.args("muted", baseline: b, key: String(repeating: "cd", count: 32)))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "binding_left")
        // Nor can recovery take that later window for the recovered baseline's.
        let again = T.run(world, ["--ensure", "recover", "--profile", "zoom", "--json", "--token", String(repeating: "ef", count: 32)])
        #expect(again.0 == HeadlessRead.Exit.noWindow.rawValue && again.1.reason == "no_candidate")
    }

    @Test func aBaselineTooOldGivesNoCandidate() {
        let world = T.World()
        _ = Self.baseline(world)
        world.clock = world.clock.addingTimeInterval(7 * 3600)
        world.windows.append(T.meeting(muted: true))
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_candidate")
        #expect(world.pressed.isEmpty)
    }

    @Test func aHiddenLeaveIsPressedByRecovery() {
        // Quill D1: AXPress on a Leave that is present but hidden posts no input; recovery Leave only.
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(HeadlessEnsureRecognitionTests.hiddenToolbar(muted: true))
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "left")
        #expect(world.pressed == ["Leave"] && world.spent == [T.key])
    }

    @Test func aHiddenMuteIsStillNeverPressed() {
        // D1 is for recovery Leave only: muted/unmuted on a hidden toolbar still refuse as controls_hidden.
        let world = T.World()
        let b = Self.baseline(world)
        world.windows.append(HeadlessEnsureRecognitionTests.hiddenToolbar(muted: false))
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "controls_hidden")
        #expect(world.pressed.isEmpty)
    }

    // MARK: D2: an unbound baseline's candidate only while nobody has touched the Mac since that baseline

    @Test func anUnboundCandidateIsRefusedWhenSomeoneUsedTheMacSinceTheBaseline() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(400)
        world.idle = 100                                    // touched 100 s ago, after the baseline 400 s ago
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessClick.Exit.userActive.rawValue && report.reason == "user_active" && report.ok == false)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func anUnboundCandidatePassesWhenTheMacHasBeenIdleSinceTheBaseline() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(400)
        world.idle = 500                                    // nobody has touched it since before the baseline
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && world.pressed == ["Leave"])
    }

    @Test func anUnreadableIdleTimeRefusesAnUnboundCandidate() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(400)
        world.idle = nil
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessClick.Exit.userActive.rawValue && report.reason == "user_active")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aBoundCandidateSkipsTheIdleCheck() {
        let (world, b) = T.joined(muted: false)
        world.helpersFollowMeetings = true
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.idle = 0
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && world.pressed == ["Leave"])
    }

    // MARK: D3: the window's own close button, last, then only an exact "Leave meeting" or the sheet's Cancel

    /// A joined meeting whose toolbar is out of the tree (no Leave at all), with a close button.
    static func noLeave(fullScreen: Bool = false) -> HeadlessEnsure.Window {
        var w = T.window(77, ["Unmute audio"])
        w.elements[0].visible = false
        w.closable = true
        w.fullScreen = fullScreen
        return w
    }

    static func sheet(_ world: T.World, _ labels: [String]) {
        world.onPress["close"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? { var n = $0; n.elements += labels.map { T.control($0) }; return n }($0) : $0 }
        }
    }

    @Test func theCloseButtonThenLeaveMeetingLeaves() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave())
        Self.sheet(world, ["Leave meeting", "End meeting for all", "Cancel"])
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["close", "Leave meeting"] && world.spent == [T.key])
    }

    @Test func theCloseButtonThatClosesTheMeetingLeaves() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave())
        world.onPress["close"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && world.pressed == ["close"])
    }

    @Test func theCloseButtonIsNeverPressedInFullScreen() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave(fullScreen: true))
        world.onPress["close"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "full_screen" && report.ok == false)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test(arguments: [["End meeting for all", "Cancel"], ["Assign and leave", "Cancel"], ["End", "Cancel"]])
    func aSheetWithoutLeaveMeetingIsCancelledAndDenied(labels: [String]) {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave())
        Self.sheet(world, labels)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessClick.Exit.guardRefused.rawValue && report.reason == "denied" && report.ok == false)
        #expect(report.pressed == true)
        #expect(world.pressed == ["close", "Cancel"])
    }

    @Test func aSheetWithNeitherLeaveMeetingNorCancelIsDeniedWithNothingMorePressed() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave())
        Self.sheet(world, ["End meeting for all"])
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessClick.Exit.guardRefused.rawValue && report.reason == "denied" && report.pressed == true)
        #expect(world.pressed == ["close"])
    }

    @Test func aConfirmInAWindowOfItsOwnIsFoundToo() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(Self.noLeave())
        world.onPress["close"] = { w in w.windows.append(T.window(90, ["Leave meeting", "Cancel"])) }
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 || $0.id == 90 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && world.pressed == ["close", "Leave meeting"])
    }

    @Test func noCloseButtonAndNoLeaveIsNoControl() {
        let world = T.World()
        _ = Self.baseline(world)
        var w = Self.noLeave(); w.closable = false
        world.windows.append(w)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "no_control")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aHostsToolbarEndIsNotTakenForTheSheet() {
        // A host's toolbar shows "End" before the close press; only what the sheet adds counts as the sheet.
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        var w = Self.noLeave(); w.elements.append(T.control("End"))
        world.windows.append(w)
        var waits = 0
        world.onPress["close"] = { _ in waits = 0 }
        world.onWait = { w in
            waits += 1
            guard waits == 3, w.pressed == ["close"] else { return }
            w.windows = w.windows.map { $0.id == 77 ? { var n = $0; n.elements += [T.control("Leave meeting"), T.control("Cancel")]; return n }($0) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && world.pressed == ["close", "Leave meeting"])
    }

    // MARK: Guards the mutants asked for

    @Test func anotherMeetingWindowOnTheBoundCopyIsRefused() {
        // A bound record vouches for its window only; a second meeting window on that copy is no guess to make.
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.windows.append(T.meeting(79, muted: true))
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aWindowThatWasThereAtTheBaselineIsNoCandidate() {
        // The baseline's own window ids: a window already open then that later shows meeting controls isn't new.
        let world = T.World()
        _ = Self.baseline(world)
        world.windows = world.windows.map { $0.id == 10 ? T.window(10, ["Unmute audio", "Leave"]) : $0 }
        Self.leaves(world, id: 10)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_candidate")
        #expect(world.pressed.isEmpty)
    }

    @Test func aMeetingWindowStillOnTheCopyAfterLeaveIsNotDone() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.windows.append(T.meeting(80, muted: true)) }
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal" && report.ok == false)
    }

    @Test func aCopyThatWasRunningButNotAtTheBaselineGivesNoCandidate() {
        // A Zoom copy started before the baseline that the baseline didn't see is no copy Noteling vouches for.
        let world = T.World()
        _ = Self.baseline(world)
        world.copies.append(HeadlessEnsure.Copy(pid: 502, started: 500))
        world.alive.insert(502)
        world.windows.append(T.meeting(77, pid: 502, muted: true))
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_candidate")
        #expect(world.pressed.isEmpty)
    }

    @Test func recoverNeedsAFreshTokenAndPrintsNone() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        let noToken = T.run(world, ["--ensure", "recover", "--profile", "zoom", "--json"])
        #expect(noToken.0 == HeadlessRead.Exit.usage.rawValue && world.pressed.isEmpty)
        Self.leaves(world)
        let (code, report, printed) = T.run(world, Self.recover)
        #expect(code == 0 && report.baseline == nil && !printed.contains(T.key))
    }
}
