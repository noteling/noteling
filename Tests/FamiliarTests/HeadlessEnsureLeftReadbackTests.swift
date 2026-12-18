import Foundation
import Testing
@testable import Familiar

/// #367 (#335 r7 f4, 0.10.53, 03:57Z 12-18): `--ensure left` printed ok/pressed/left while the meeting was still open.
/// After the Leave press Zoom kept the meeting window (same id) but exposed none of its toolbar marks, and showed the
/// exact "Leave meeting" confirm in a small window of its own that the window list never returned; the meeting
/// helpers stayed up. The readback took "no window has a mark" on one poll for left.
///
/// Quill's rule (12-18, event-1ca27e8c / event-457b369e): exit 0 `left` needs (a) the confirm resolved (pressed once,
/// or it never appeared and the meeting is gone), (b) the bound window id gone and no meeting window on 2 consecutive
/// polls at least 300 ms apart, (c) the profile's independent clear (Zoom: no meeting helper of that copy). Anything
/// else is exit 3 no_left_signal, with no tombstone.
@Suite @MainActor
struct HeadlessEnsureLeftReadbackTests {
    typealias T = HeadlessEnsureTests

    static let recover = ["--ensure", "recover", "--profile", "zoom", "--json", "--token", T.key]

    /// The meeting window as it looked after the press in f4: same id, no mark, only non-mark controls.
    static func unmarked(_ id: UInt32 = 77) -> HeadlessEnsure.Window { T.window(id, ["Participants", "Chat"]) }

    /// The bound window holding only these controls (a confirm that can be disabled).
    static func holding(_ id: UInt32 = 77, _ controls: [PageElement]) -> HeadlessEnsure.Window {
        HeadlessEnsure.Window(id: id, pid: 501, role: "AXWindow", subrole: "AXStandardWindow", identifier: nil, elements: controls)
    }

    /// Not tombstoned: a later call on the same baseline is not refused as binding_left.
    static func notTombstoned(_ world: T.World, _ baseline: String) {
        let again = T.run(world, T.args("muted", baseline: baseline, key: String(repeating: "cd", count: 32)))
        #expect(again.1.reason != "binding_left")
    }

    static func notLeft(_ code: Int32, _ report: HeadlessEnsure.Report) {
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue)
        #expect(report.reason == "no_left_signal")
        #expect(report.ok == false && report.state_after != "left")
    }

    // MARK: - Fail-first: each of these printed exit 0 left on 0.10.53 / main 89ee469

    @Test func theF4ReplayMarksLostAndTheConfirmUnseenIsNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 } }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
        Self.notTombstoned(world, baseline)
    }

    @Test func theMeetingHelpersStillUpIsNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.window(77, ["Leave meeting"]) : $0 } }
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave", "Leave meeting"])
        Self.notTombstoned(world, baseline)
    }

    @Test func oneClearPollIsNotLeft() {
        // The windows read clear once, then the meeting window is back on the next poll.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 0
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 } }
        var waits = 0
        world.onWait = { w in
            waits += 1
            if waits == 2 { w.windows.append(T.meeting(muted: false)) }
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        Self.notTombstoned(world, baseline)
    }

    @Test func aConfirmThatWasNeverPressedIsNotLeft() {
        // The confirm comes but can't be pressed (disabled); then the window goes anyway, helpers gone. (a) fails.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 0
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.holding(77, [T.control("Leave meeting", enabled: false)]) : $0 }
        }
        var waits = 0
        world.onWait = { w in
            waits += 1
            if waits == 2 { w.windows.removeAll { $0.id == 77 } }
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
    }

    @Test func aBoundWindowAlreadyGoneWithTheHelpersUpIsNotLeft() {
        // The already-left route (no press): the bound window is gone, but the copy still has its meeting helpers.
        let (world, baseline) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", baseline]).0 == 0)
        world.windows.removeAll { $0.id == 77 }
        world.helpers = 2
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed.isEmpty)
        Self.notTombstoned(world, baseline)
    }

    @Test func recoverWithTheHelpersStillUpIsNotLeft() {
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, Self.recover)
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
    }

    @Test func recoverWithTheMarksLostIsNotLeft() {
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 } }
        let (code, report, _) = T.run(world, Self.recover)
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
    }

    @Test func recoverByCloseWithOneClearPollIsNotLeft() {
        let world = T.World()
        _ = HeadlessEnsureRecoverTests.baseline(world)
        let meeting = HeadlessEnsureRecoverTests.noLeave()   // no Leave control: recover uses the close button
        world.windows.append(meeting)
        world.helpers = 0
        world.onPress["close"] = { w in w.windows.removeAll { $0.id == 77 } }
        var waits = 0
        world.onWait = { w in
            waits += 1
            if waits == 2 { w.windows.append(meeting) }
        }
        let (code, report, _) = T.run(world, Self.recover)
        Self.notLeft(code, report)
    }
}
