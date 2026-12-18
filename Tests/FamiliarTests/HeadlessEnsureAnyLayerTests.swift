import Foundation
import Testing
@testable import Familiar

/// #368 (follow-up to #367): every `--ensure` path sees the copy's windows on any layer, not only layer 0. Until now
/// only the `left` readback did; binding the meeting window, mute/unmute, the baseline, the preflight check and
/// `recover` read the layer-0 list, so a window off layer 0 (`World.panels`) was invisible to them. r7 f4 (0.10.53,
/// screen f3): a 480x310 AXDialog with no layer-0 match while the report said `preflight_windows=0` (its layer was not
/// read, so a dialog off layer 0 is the likely, not the proven, cause).
///
/// Rule kept from #367: an AX window that matches no single window-server window, or can't be read (`World.unknown`),
/// never makes a readback succeed. Exit codes unchanged.
@Suite @MainActor
struct HeadlessEnsureAnyLayerTests {
    typealias T = HeadlessEnsureTests
    typealias R = HeadlessEnsureRecoverTests
    typealias P = HeadlessEnsurePreflightTests

    /// The pre-join dialog in a window of its own off layer 0 (the layer number is a stand-in).
    static func offLayer(_ w: HeadlessEnsure.Window, layer: Int = 3) -> HeadlessEnsure.Window {
        var w = w
        w.layer = layer
        return w
    }

    // MARK: - Fail-first: each of these went wrong on main cc1c7b5 (0.10.54)

    @Test func aDialogOffLayerZeroOverTheBoundMeetingStopsTheMutePress() {
        // main: the layer-0 list held only the meeting, so Mute was pressed through the dialog.
        let (world, baseline) = T.joined(muted: false)
        T.mutes(world)
        world.panels = [Self.offLayer(P.dialog())]
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "preflight" && report.pressed != true)
        #expect(report.seen?.preflight_windows == 1)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aDialogOffLayerZeroWithNoMeetingIsPreflightNotNoMeeting() {
        // main: seen.preflight_windows=0 and no_meeting, the f3 shape.
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([])
        world.panels = [Self.offLayer(P.dialog())]
        let (code, report, _) = T.run(world, P.read(baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "preflight")
        #expect(report.seen?.preflight_windows == 1)
        #expect(world.pressed.isEmpty)
    }

    @Test func aMeetingWindowOffLayerZeroIsBoundAndMuted() {
        // main: the meeting window off layer 0 was never seen, so the first bind said no_meeting.
        let world = T.World()
        let base = R.baseline(world)
        world.panels = [Self.offLayer(T.meeting(muted: false), layer: 101)]
        world.clock = world.clock.addingTimeInterval(5)
        world.onPress["Mute audio"] = { w in w.panels = [Self.offLayer(T.meeting(muted: true), layer: 101)] }
        let (code, report, _) = T.run(world, T.args("muted", baseline: base))
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "muted")
        #expect(report.window_id == 77)
        #expect(world.pressed == ["Mute audio"])
    }

    @Test func aBaselineRefusesADialogOffLayerZero() {
        // main: the baseline was issued over the dialog.
        let world = T.World()
        world.panels = [Self.offLayer(P.dialog())]
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open" && report.baseline == nil)
    }

    @Test func recoverSeesADialogOffLayerZeroAndDismissesItBeforeLeave() {
        // main: recover never saw the dialog and pressed Leave under it.
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true)]
        world.panels = [Self.offLayer(P.dialog())]
        world.onPress["Close"] = { w in w.panels = [] }
        world.onPress["Leave"] = { w in if w.panels.isEmpty { w.windows.removeAll { $0.id == 77 } } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Close", "Leave"] && world.spent == [T.key])
    }

    @Test func anUnknownWindowAfterTheDismissIsNotTheDialogGone() {
        // The dialog's window stops matching (unknown) instead of going: not a readback that it's gone.
        // main: "no preflight in the list" read as gone, and Leave was pressed.
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), P.dialog()]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 }; w.unknown = 1 }
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "preflight_stayed")
        #expect(report.ok == false && report.state_after != "left")
        #expect(world.pressed == ["Close"])
    }

    // MARK: - Each read on the path sees any layer (one fixture per read)

    @Test func aSecondMeetingOffLayerZeroBetweenBindAndPressStopsThePress() {
        // The continuity read just before the press sees it too: binding_lost, nothing pressed.
        let (world, baseline) = T.joined(muted: false)
        T.mutes(world)
        _ = T.run(world, T.args("unmuted", baseline: baseline))   // bind first
        var reads = 0
        var hands = world.hands()
        let windows = hands.anyLayer!
        hands.anyLayer = { copy in
            reads += 1
            if reads > 1 { world.panels = [Self.offLayer(T.meeting(88, muted: false), layer: 101)] }
            return windows(copy)
        }
        let (code, report, _) = HeadlessEnsureGenericTests.run(hands, T.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "binding_lost")
        #expect(world.pressed.isEmpty)
    }

    @Test func theGenericLookSeesADialogOffLayerZeroAndClearsIt() {
        let (world, b) = T.joined(muted: false)
        T.mutes(world)
        world.panels = [Self.offLayer(HeadlessEnsureGenericTests.dialog(["Test Microphone", "Got it"]))]
        world.onPress["Got it"] = { w in w.panels = [] }
        let model = HeadlessEnsureGenericTests.Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = HeadlessEnsureGenericTests.run(HeadlessEnsureGenericTests.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0 && report.ok && report.path == "generic" && report.state_after == "muted")
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    @Test func anUnknownWindowAfterTheGenericPressIsNotCleared() {
        // The dialog stops matching instead of going: the strict reread is not reached, Mute never pressed.
        let (world, b) = HeadlessEnsureGenericTests.preflightOver()
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 }; w.unknown = 1 }
        let model = HeadlessEnsureGenericTests.Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = HeadlessEnsureGenericTests.run(HeadlessEnsureGenericTests.hands(world, model), T.args("muted", baseline: b))
        #expect(code != 0 && !report.ok)
        #expect(!world.pressed.contains("Mute audio"))
    }

    @Test func recoverFindsAMeetingOffLayerZeroUnderADialogOffLayerZero() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = R.baseline(world)
        world.panels = [Self.offLayer(T.meeting(muted: true), layer: 101), Self.offLayer(P.dialog())]
        world.onPress["Close"] = { w in w.panels.removeAll { $0.id == 78 } }
        world.onPress["Leave"] = { w in if !w.panels.contains(where: { $0.id == 78 }) { w.panels.removeAll { $0.id == 77 } } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Close", "Leave"])
    }

    @Test func recoversNoMeetingCountsWindowsOffLayerZero() {
        let world = T.World()
        _ = R.baseline(world)
        world.panels = [Self.offLayer(T.window(85, ["Settings"]))]
        let layerZero = world.windows.count
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_meeting")
        #expect(report.seen?.windows == layerZero + 1)
    }

    // MARK: - Meeting-shaped or attached (Quill r1, event-a9c10548)

    @Test func aSecondMeetingShapedWindowOffLayerZeroIsTwoMeetings() {
        // Fixture (b): a marked AXStandardWindow on another layer is a meeting of its own: exit 12, nothing pressed.
        let (world, baseline) = T.joined(muted: false)
        T.mutes(world)
        world.panels = [Self.offLayer(T.meeting(88, muted: false), layer: 101)]
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aMarkedWindowWithNoReadableSubroleIsTwoMeetings() {
        // Fixture (c): can't tell its shape, so it counts as a meeting: exit 12.
        for subrole in [nil, ""] as [String?] {
            let (world, baseline) = T.joined(muted: false)
            T.mutes(world)
            var w = Self.offLayer(T.meeting(88, muted: false), layer: 3)
            w.subrole = subrole
            world.panels = [w]
            let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
            #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings", "\(String(describing: subrole))")
            #expect(world.pressed.isEmpty)
        }
    }

    @Test func anAttachedMarkedPopoverDuringMuteDoesNotBlockThePress() {
        // Fixture (e): the press goes to the bound window; 0 only on the bound window's own readback.
        for readsBack in [true, false] {
            let (world, baseline) = T.joined(muted: false)
            var pop = Self.offLayer(T.window(81, ["Leave meeting"]), layer: 101)
            pop.subrole = "AXUnknown"
            world.panels = [pop]
            if readsBack { T.mutes(world) }
            let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
            #expect(world.pressed == ["Mute audio"])
            if readsBack { #expect(code == 0 && report.ok && report.state_after == "muted") }
            else { #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_readback") }
        }
    }

    @Test func anAttachedDialogWithAMarkIsNeverARecoverCandidate() {
        // recover presses only in a meeting-shaped window: a marked AXDialog alone is no candidate, nothing pressed.
        let world = T.World()
        _ = R.baseline(world)
        var d = Self.offLayer(T.window(83, ["Leave", "Mute audio"]), layer: 3)
        d.subrole = "AXDialog"
        world.panels = [d]
        world.clock = world.clock.addingTimeInterval(5)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_candidate" && !report.ok)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func anAttachedPopoverLeftBehindBlocksLeft() {
        // Leave closes the bound window and the helpers go, but the attached marked popover stays: not left (exit 13).
        let (world, baseline) = T.joined(muted: false)
        world.helpers = 2
        var pop = Self.offLayer(T.window(81, ["Leave meeting"]), layer: 101)
        pop.subrole = "AXUnknown"
        world.panels = [pop]
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.helpers = 0 }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal")
        #expect(report.ok == false && report.state_after != "left")
        #expect(world.pressed == ["Leave"])
    }

    // MARK: - The live matcher: layer 0 first (every window main found, found the same), else any layer

    typealias CG = LiveZoom.CGWin
    static let frame = CGRect(x: 600, y: 400, width: 480, height: 310)

    @Test func aFrameOnlyOffLayerZeroMatchesWithItsLayer() {
        // main's layer-0 list: no window for it (the f3 AXDialog shape).
        let cg = [CG(id: 10, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800), layer: 0), CG(id: 81, bounds: Self.frame, layer: 3)]
        #expect(LiveZoom.matchAnyLayer(Self.frame.offsetBy(dx: 1, dy: -1), in: cg) == cg[1])
        #expect(LiveZoom.windowID(Self.frame, in: cg.filter { $0.layer == 0 }.map { ($0.id, $0.bounds) }) == nil)
    }

    @Test func aFrameOnLayerZeroKeepsItsLayerZeroMatchEvenWithATwinOffIt() {
        // The `left` scan's strict rule calls this unknown (#367 ruling 2); every other path keeps main's match.
        let cg = [CG(id: 80, bounds: Self.frame, layer: 0), CG(id: 81, bounds: Self.frame, layer: 101)]
        #expect(LiveZoom.matchAnyLayer(Self.frame, in: cg) == cg[0])
        #expect(LiveZoom.match(Self.frame, in: cg) == nil)
    }

    @Test func twoFitsOnLayerZeroOrNoneAnywhereIsNoMatch() {
        let two = [CG(id: 80, bounds: Self.frame, layer: 0), CG(id: 82, bounds: Self.frame, layer: 0)]
        #expect(LiveZoom.matchAnyLayer(Self.frame, in: two) == nil)
        let twoOff = [CG(id: 81, bounds: Self.frame, layer: 3), CG(id: 83, bounds: Self.frame, layer: 101)]
        #expect(LiveZoom.matchAnyLayer(Self.frame, in: twoOff) == nil)
        #expect(LiveZoom.matchAnyLayer(nil, in: twoOff) == nil)
        #expect(LiveZoom.matchAnyLayer(Self.frame.offsetBy(dx: 5, dy: 0), in: [CG(id: 81, bounds: Self.frame, layer: 3)]) == nil)
    }

    // MARK: - Kept

    @Test func anUnknownWindowNeverMakesAMuteReadbackSucceedWithoutTheBoundWindowSayingSo() {
        let (world, baseline) = T.joined(muted: false)
        world.onPress["Mute audio"] = { w in w.unknown = 1 }   // the bound window still says unmuted
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_readback" && !report.ok)
    }

    @Test func aPlainLayerZeroMuteIsUnchanged() {
        let (world, baseline) = T.joined(muted: false)
        T.mutes(world)
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == 0 && report.ok && report.state_after == "muted" && world.pressed == ["Mute audio"])
        // Not a left call: still no layers or unknown count in the report (Quill 12-18 ruling 3).
        #expect(report.window_layers == nil && report.unknown_windows == nil)
    }
}
