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
/// else is no_left_signal (exit 13, `Exit.unknownOutcome`; Quill wrote "exit 3"), with no tombstone.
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

    // MARK: - The confirm in a window of its own off layer 0 (the f4 popover), and the rule's success path

    /// The confirm popover: a small untitled window of its own holding only the exact confirm.
    /// Its layer here (101) is a stand-in: f4's popover matched no layer-0 window, but its real layer wasn't read.
    static func popover(_ id: UInt32 = 81, _ labels: [String] = ["Leave meeting"]) -> HeadlessEnsure.Window {
        var w = T.window(id, labels)
        w.subrole = "AXUnknown"
        w.layer = 101
        return w
    }

    /// The f4 sequence: Leave makes the meeting window lose its marks and shows the confirm in a popover; the confirm
    /// closes both and the helpers go.
    static func f4(_ world: T.World, confirmLeaves: Bool = true) {
        world.helpers = 2
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 }
            w.panels = [Self.popover()]
        }
        if confirmLeaves {
            world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 }; w.panels = []; w.helpers = 0 }
        }
    }

    @Test func theConfirmInAPopoverIsPressedOnceThenLeft() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == 0 && report.ok && report.state_after == "left" && report.pressed == true)
        #expect(world.pressed == ["Leave", "Leave meeting"])
        // Tombstoned: B never binds again.
        let again = T.run(world, T.args("muted", baseline: baseline, key: String(repeating: "cd", count: 32)))
        #expect(again.1.reason == "binding_left")
    }

    @Test func aPopoverConfirmThatDoesNothingIsNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world, confirmLeaves: false)
        world.onPress["Leave meeting"] = { _ in }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave", "Leave meeting"])
    }

    @Test func theWindowsClearButTheHelpersStayIsNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 }; w.panels = [] }   // helpers stay 2
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        Self.notTombstoned(world, baseline)
    }

    @Test func unreadableHelpersAreNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 }; w.panels = []; w.helpers = nil }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
    }

    @Test func aProfileWithNoIndependentClearIsNeverLeft() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.profile = HeadlessEnsure.Profile(independentClear: nil)
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave", "Leave meeting"])
        Self.notTombstoned(world, baseline)
    }

    @Test func aDeniedControlBesideThePopoverConfirmIsNeverPressed() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 }
            w.panels = [Self.popover(81, ["End meeting for all", "Leave meeting"])]
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(!world.pressed.contains("End meeting for all"))
        #expect(code == 0 && report.state_after == "left")
    }

    @Test func twoConfirmsAreNeverPressed() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 }
            w.panels = [Self.popover(81), Self.popover(82)]
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
    }

    @Test func aConfirmThereBeforeThePressIsNotTaken() {
        // Only the bound window or one new since the press: an old popover's confirm is never pressed.
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        world.panels = [Self.popover(81)]
        world.onPress["Leave"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 } }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        // Since #368 the bind sees that popover too (any layer), as attached to the bound meeting (Quill r1): Leave is
        // still pressed in the bound window, the old popover's confirm never is, and it blocks exit 0.
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
    }

    @Test func anOldPopoverThatGoesWithTheMeetingIsLeftOnACleanReadback() {
        // #368 (Quill r1 fixture (a)): the same popover before the press, then Leave closes the meeting and it, helpers gone.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.panels = [Self.popover(81)]
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.panels = []; w.helpers = 0 }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave"])
    }

    @Test func clearOnTwoPollsAtLeast300msApartIsLeft() {
        // The bound window goes with Leave (no confirm), helpers gone: left, after the second clear poll.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.helpers = 0 }
        let start = world.clock
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == 0 && report.state_after == "left")
        #expect(world.clock.timeIntervalSince(start) >= HeadlessEnsure.LeftReadback.clearSpan)
    }

    @Test func twoClearPollsUnder300msApartAreNotLeft() {
        // Clear on the polls 100 ms apart, then the meeting window is back: (b) needs the clear to span 300 ms.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.helpers = 0 }
        var waits = 0
        world.onWait = { w in
            waits += 1
            if waits == 3 { w.windows.append(Self.unmarked()) }
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        Self.notTombstoned(world, baseline)
    }

    @Test func theAlreadyLeftRouteIsLeftOnceTheHelpersAreGone() {
        let (world, baseline) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", baseline]).0 == 0)
        world.windows.removeAll { $0.id == 77 }
        world.helpers = 0
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == 0 && report.ok && report.state_after == "left" && report.pressed == false)
        #expect(world.pressed.isEmpty)
    }

    @Test func recoverPressesThePopoverConfirmThenLeft() {
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        Self.f4(world)
        let (code, report, _) = T.run(world, Self.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave", "Leave meeting"])
    }

    @Test func recoverWithNoIndependentClearIsNeverLeft() {
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        Self.f4(world)
        world.profile = HeadlessEnsure.Profile(independentClear: nil)
        let (code, report, _) = T.run(world, Self.recover)
        Self.notLeft(code, report)
    }

    @Test func theBoundWindowStillThereIsNotLeftEvenWithTheHelpersGone() {
        // (b) on its own: marks lost, no confirm anywhere, helpers read 0, but the bound window id is still there.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        world.onPress["Leave"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.unmarked() : $0 }; w.helpers = 0 }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        Self.notTombstoned(world, baseline)
    }

    // MARK: - Drops made visible (Quill 12-18 ruling 2-4): any layer, unknown windows block left

    @Test func aConfirmStillUpOnANonZeroLayerIsNotLeft() {
        // Fail-first: the bound window goes and the helpers read 0, but the confirm (disabled, never pressable) stays
        // up in its own window off layer 0. main 89ee469 never saw that window and printed exit 0 left.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 0
        world.onPress["Leave"] = { w in
            w.windows.removeAll { $0.id == 77 }
            var confirm = Self.popover(81, [])
            confirm.elements = [T.control("Leave meeting", enabled: false)]
            w.panels = [confirm]
        }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
        #expect(report.window_layers?.contains(101) == true)
        Self.notTombstoned(world, baseline)
    }

    @Test func anAXWindowWithNoWindowServerMatchIsNotLeft() {
        // Fail-first: the bound window goes and the helpers read 0, but one AX window of the copy matches no single
        // window-server window (or can't be read). It may be the meeting or its confirm: never left, never pressed.
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 0
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.unknown = 1 }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed == ["Leave"])
        #expect(report.unknown_windows == 1)
        Self.notTombstoned(world, baseline)
    }

    @Test func recoverWithAnUnknownWindowIsNotLeft() {
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        Self.f4(world)
        world.onPress["Leave meeting"] = { w in w.windows.removeAll { $0.id == 77 }; w.panels = []; w.helpers = 0; w.unknown = 1 }
        let (code, report, _) = T.run(world, Self.recover)
        Self.notLeft(code, report)
        #expect(report.unknown_windows == 1)
    }

    @Test func theAlreadyLeftRouteWithAnUnknownWindowIsNotLeft() {
        let (world, baseline) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", baseline]).0 == 0)
        world.windows.removeAll { $0.id == 77 }
        world.helpers = 0
        world.unknown = 1
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        Self.notLeft(code, report)
        #expect(world.pressed.isEmpty)
    }

    @Test func aLeftReportCarriesTheLayersAndUnknownCountOnly() {
        let (world, baseline) = T.joined(muted: false)
        Self.f4(world)
        let (code, report, json) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == 0 && report.unknown_windows == 0 && report.window_layers != nil)
        #expect(json.contains("\"unknown_windows\"") && json.contains("\"window_layers\""))
        #expect(!json.contains("Leave meeting") && !json.contains("Participants"))
        // Not a left call: no layers or unknown count.
        let (_, muted, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(muted.window_layers == nil && muted.unknown_windows == nil)
    }

    // MARK: - The live matcher: one window-server window on any layer, the unique-frame rule kept

    typealias CG = LiveZoom.CGWin
    static let popoverFrame = CGRect(x: 600, y: 400, width: 248, height: 121)

    @Test func aFrameOffLayerZeroMatchesWithItsLayer() {
        let cg = [CG(id: 10, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800), layer: 0),
                  CG(id: 81, bounds: Self.popoverFrame, layer: 101)]
        #expect(LiveZoom.match(Self.popoverFrame.offsetBy(dx: 1, dy: -1), in: cg) == cg[1])
    }

    @Test func aFrameTwoWindowsFitAcrossLayersIsNoMatch() {
        let cg = [CG(id: 80, bounds: Self.popoverFrame, layer: 0), CG(id: 81, bounds: Self.popoverFrame, layer: 101)]
        #expect(LiveZoom.match(Self.popoverFrame, in: cg) == nil)
    }

    @Test func noFrameOrNoFitIsNoMatch() {
        let cg = [CG(id: 81, bounds: Self.popoverFrame, layer: 101)]
        #expect(LiveZoom.match(nil, in: cg) == nil)
        #expect(LiveZoom.match(Self.popoverFrame.offsetBy(dx: 5, dy: 0), in: cg) == nil)
    }
}
