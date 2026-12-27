import AppKit
import Foundation
import Testing
@testable import Familiar

/// #410: once Zoom hides its meeting buttons, the bound window keeps only unnamed buttons and its video tiles
/// (#335 r6 f3). `left` and `recover` then leave by the window's own close button and the exact "Leave meeting".
/// Fixture labels carry no names. What a real Zoom shows after that close press is a guess until a live run.
@Suite @MainActor
struct HeadlessEnsureLeaveHiddenTests {
    typealias T = HeadlessEnsureTests
    typealias L = HeadlessEnsureLiveLabelsTests
    typealias R = HeadlessEnsureRecoverTests

    static let key2 = String(repeating: "cd", count: 32)
    static let tileButton = "View participant's profile"

    /// The f3 shape: three unnamed buttons, one tile and the named button inside that tile.
    static func hidden(_ id: UInt32 = 77) -> HeadlessEnsure.Window {
        var w = L.unlabelled(id)
        w.elements.append(T.control(tileButton))
        w.tiles = ["Self view, Computer audio unmuted"]
        w.tileControls = [tileButton]
        w.closable = true
        return w
    }

    static func replace(_ world: T.World, _ w: HeadlessEnsure.Window) {
        world.windows = world.windows.map { $0.id == w.id ? w : $0 }
    }

    /// Window 77 bound while its buttons were named, then hidden; Zoom's two meeting helpers are running.
    static func boundThenHidden(_ window: HeadlessEnsure.Window? = nil) -> (T.World, String) {
        let (world, b) = L.joinedLive(muted: false)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(code == 0 && report.ok)
        replace(world, window ?? hidden())
        world.helpers = 2
        world.clock = world.clock.addingTimeInterval(12)
        return (world, b)
    }

    /// The close press brings Zoom's confirm in a small window of its own; confirming ends the meeting.
    static func confirms(_ world: T.World) {
        world.onPress["close"] = { w in
            w.panels = [HeadlessEnsure.Window(id: 90, pid: 501, role: "AXWindow", subrole: "AXDialog", identifier: nil,
                                              elements: [T.control("End meeting for all"), T.control("Leave meeting")], layer: 3)]
        }
        world.onPress["Leave meeting"] = { w in
            w.panels = []; w.windows.removeAll { $0.id == 77 }; w.helpers = 0
        }
    }

    static func ask(_ world: T.World, _ state: String, _ b: String) -> (Int32, HeadlessEnsure.Report, String) {
        state == "recover" ? T.run(world, ["--ensure", "recover", "--profile", "zoom", "--json", "--token", key2])
            : T.run(world, T.args(state, baseline: b, key: key2))
    }

    // MARK: Leaving

    @Test(arguments: ["left", "recover"])
    func aBoundMeetingWithHiddenButtonsIsLeftByItsCloseButton(state: String) {
        let (world, b) = Self.boundThenHidden()
        Self.confirms(world)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "left")
        #expect(world.pressed == ["close", "Leave meeting"])
        #expect(world.spent.contains(Self.key2))
        // The binding is spent for good.
        let again = T.run(world, T.args("left", baseline: b, key: String(repeating: "9a", count: 32)))
        #expect(again.0 == HeadlessEnsure.Exit.bindingLost.rawValue && again.1.reason == "binding_left")
    }

    @Test func leftNamesTheBoundWindowInItsReport() {
        let (world, b) = Self.boundThenHidden()
        Self.confirms(world)
        let (_, report, printed) = Self.ask(world, "left", b)
        #expect(report.pid == 501 && report.window_id == 77 && report.binding == "token-only")
        #expect(!printed.contains(Self.tileButton) && !printed.contains("Self view"))
    }

    /// The press may bring the named buttons back before the confirm shows: Zoom's own "Leave" is not another way out.
    @Test(arguments: ["left", "recover"])
    func theButtonsComingBackAfterTheCloseIsNotADenial(state: String) {
        let (world, b) = Self.boundThenHidden()
        Self.confirms(world)
        let confirm = world.onPress["close"]
        var waits = 0
        world.onPress["close"] = { w in waits = 0; Self.replace(w, L.liveMeeting(muted: false)) }
        world.onWait = { w in
            waits += 1
            if waits == 3, w.pressed == ["close"] { confirm?(w) }
        }
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["close", "Leave meeting"])
    }

    // MARK: Not left without the readback, never End

    @Test(arguments: ["left", "recover"])
    func aMeetingStillThereAfterTheConfirmIsNotLeft(state: String) {
        let (world, b) = Self.boundThenHidden()
        Self.confirms(world)
        world.onPress["Leave meeting"] = { w in w.panels = [] }
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal" && !report.ok)
        #expect(world.pressed == ["close", "Leave meeting"])
    }

    @Test(arguments: ["left", "recover"])
    func helpersStillRunningIsNotLeft(state: String) {
        let (world, b) = Self.boundThenHidden()
        Self.confirms(world)
        world.onPress["Leave meeting"] = { w in w.panels = []; w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal" && !report.ok)
    }

    @Test(arguments: ["left", "recover"])
    func aSheetOfferingOnlyEndIsCancelledAndDenied(state: String) {
        let (world, b) = Self.boundThenHidden()
        world.onPress["close"] = { w in w.windows.append(T.window(90, ["End meeting for all", "Cancel"])) }
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessClick.Exit.guardRefused.rawValue && report.reason == "denied" && !report.ok)
        #expect(world.pressed == ["close", "Cancel"])
    }

    // MARK: Refusals: nothing pressed, no token spent

    static func refused(_ world: T.World, _ report: HeadlessEnsure.Report) {
        #expect(!report.ok && report.state_after != "left")
        #expect(world.pressed.isEmpty && !world.spent.contains(key2))
    }

    @Test(arguments: ["left", "recover"])
    func fullScreenIsRefused(state: String) {
        var w = Self.hidden(); w.fullScreen = true
        let (world, b) = Self.boundThenHidden(w)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "full_screen")
        Self.refused(world, report)
    }

    @Test(arguments: ["left", "recover"])
    func noCloseButtonIsRefused(state: String) {
        var w = Self.hidden(); w.closable = false
        let (world, b) = Self.boundThenHidden(w)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "no_control")
        Self.refused(world, report)
    }

    /// No helper running, or a count that can't be read: nothing says this window still holds a meeting.
    @Test(arguments: ["left", "recover"], [Int?.none, 0])
    func withoutRunningHelpersTheWindowIsNotClosed(state: String, helpers: Int?) {
        let (world, b) = Self.boundThenHidden()
        world.helpers = helpers
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == (state == "left" ? "not_recognized" : "no_meeting"))
        Self.refused(world, report)
    }

    enum Odd: CaseIterable { case namedControl, truncated, panel, changed }

    /// A named control outside the tiles, a read cut short, or a window of another kind isn't the hidden-button shape.
    @Test(arguments: ["left", "recover"], Odd.allCases)
    func anyOtherShapeIsNotClosed(state: String, odd: Odd) {
        var w = Self.hidden()
        switch odd {
        case .namedControl: w.elements.append(T.control("Submit feedback"))
        case .truncated: w.truncated = true
        case .panel: w.subrole = "AXDialog"
        case .changed: w.identifier = "another-window"
        }
        let (world, b) = Self.boundThenHidden(w)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        Self.refused(world, report)
    }

    /// The window's kind is part of its identity, so above a panel is already refused as a changed window. A window can also
    /// be bound while its kind can't be read; still unreadable once the buttons hide, it is the same window but not a
    /// standard one, and gets no close press.
    @Test(arguments: ["left", "recover"])
    func aBoundWindowOfUnreadableKindIsNotClosed(state: String) {
        let world = T.World()
        let b = R.baseline(world)
        var shown = L.liveMeeting(muted: false); shown.subrole = nil
        world.windows.append(shown)
        world.clock = world.clock.addingTimeInterval(5)
        let (bound, first, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(bound == 0 && first.ok && first.window_id == 77)
        var w = Self.hidden(); w.subrole = nil
        #expect(HeadlessEnsure.identity(w, secret: Self.key2) == HeadlessEnsure.identity(shown, secret: Self.key2))
        Self.replace(world, w)
        world.helpers = 2
        world.clock = world.clock.addingTimeInterval(12)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        Self.refused(world, report)
    }

    @Test func onlyAStandardWindowHasTheHiddenButtonShape() {
        #expect(HeadlessEnsure.controlsHidden(Self.hidden()))
        for kind in ["AXDialog", "AXSystemDialog", "AXFloatingWindow", nil] {
            var w = Self.hidden(); w.subrole = kind
            #expect(!HeadlessEnsure.controlsHidden(w))
        }
    }

    @Test(arguments: ["left", "recover"])
    func anotherMeetingWindowIsRefused(state: String) {
        let (world, b) = Self.boundThenHidden()
        world.windows.append(L.liveMeeting(78, muted: false))
        let (code, report, _) = Self.ask(world, state, b)
        #expect(state == "left" ? (code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone")
                : (code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings"))
        Self.refused(world, report)
    }

    /// A baseline that never bound can't tell this window from any other: it gets no close press.
    @Test(arguments: ["left", "recover"])
    func anUnboundBaselineNeverClosesAWindow(state: String) {
        let world = T.World()
        let b = R.baseline(world)
        world.windows.append(Self.hidden())
        world.helpers = 2
        world.clock = world.clock.addingTimeInterval(12)
        let (code, report, _) = Self.ask(world, state, b)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        Self.refused(world, report)
    }

    @Test(arguments: ["muted", "unmuted", "audio_joined"])
    func onlyLeavingEverPressesTheCloseButton(state: String) {
        let (world, b) = Self.boundThenHidden()
        _ = Self.ask(world, state, b)
        #expect(world.pressed.isEmpty)
    }

    /// The live read: names inside AXTabGroups only, at any depth; the tile's own label and other controls aren't in it.
    @Test func tileControlsAreReadFromInsideTilesOnly() {
        let window = FakeNode("AXWindow", [:], [
            FakeNode("AXButton", [kAXTitleAttribute: "Leave"]),
            FakeNode("AXTabGroup", [kAXTitleAttribute: "Self view, Computer audio unmuted"], [
                FakeNode("AXGroup", [:], [FakeNode("AXButton", [kAXDescriptionAttribute: Self.tileButton])]),
                FakeNode("AXButton", [:]),
            ]),
        ])
        #expect(HeadlessEnsure.tileControls(window) == [Self.tileButton])
    }
}
