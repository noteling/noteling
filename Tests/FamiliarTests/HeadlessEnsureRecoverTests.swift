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
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave"])
    }

    @Test func pressesZoomsConfirmStepWhenItComes() {
        let world = T.World()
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

    @Test func noMeetingWindowIsAlreadyLeftWithNothingSpent() {
        let world = T.World()
        _ = Self.baseline(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.pressed == false && report.state_after == "left")
        #expect(world.spent.isEmpty)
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

    @Test func aHiddenLeaveIsRefusedAsControlsHidden() {
        let world = T.World()
        _ = Self.baseline(world)
        world.windows.append(HeadlessEnsureRecognitionTests.hiddenToolbar(muted: true))
        Self.leaves(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "controls_hidden")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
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
        _ = Self.baseline(world)
        world.windows.append(T.meeting(muted: true))
        let noToken = T.run(world, ["--ensure", "recover", "--profile", "zoom", "--json"])
        #expect(noToken.0 == HeadlessRead.Exit.usage.rawValue && world.pressed.isEmpty)
        Self.leaves(world)
        let (code, report, printed) = T.run(world, Self.recover)
        #expect(code == 0 && report.baseline == nil && !printed.contains(T.key))
    }
}
