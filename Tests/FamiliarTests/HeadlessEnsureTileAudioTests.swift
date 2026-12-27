import AppKit
import Foundation
import Testing
@testable import Familiar

/// #335 r6 f3, Quill's rulings of 12-17 (20:40Z / 20:44Z):
/// - F1: a mic control's label matches on its prefix, so a shortcut suffix such as " (⇧⌘A)" doesn't break it.
/// - F2: once Zoom hides its toolbar the controls lose their labels; the one signal left is a video tile whose label ends
///   ", computer audio muted|unmuted". Read-only, and only when exactly ONE tile in the bound window ends that way. It
///   says joined, never muted or unmuted: nothing says whose tile it is (#410). Never a bind mark or a press target.
/// - F3: an OS prompt in front is reported as a `system_prompt` blocker, never as a step's owner.
/// Fixture labels carry no names.
@Suite @MainActor
struct HeadlessEnsureTileAudioTests {
    typealias T = HeadlessEnsureTests
    typealias G = HeadlessEnsureGenericTests
    typealias L = HeadlessEnsureLiveLabelsTests

    static let mutedTile = "Self view, Computer audio muted"
    static let unmutedTile = "Self view, Computer audio unmuted"

    /// The bound window after the toolbar hid: three unlabelled buttons and these tiles.
    static func hidden(_ tiles: [String], id: UInt32 = 77) -> HeadlessEnsure.Window {
        var w = L.unlabelled(id)
        w.tiles = tiles
        return w
    }

    /// Bind window 77 with call 1 (live labels shown), then hide the toolbar.
    static func boundThenHidden(_ tiles: [String], muted: Bool = false) -> (T.World, String) {
        let (world, b) = L.joinedLive(muted: muted)
        let (first, report, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(first == 0 && report.ok)
        world.windows = world.windows.map { $0.id == 77 ? Self.hidden(tiles) : $0 }
        world.clock = world.clock.addingTimeInterval(5)
        return (world, b)
    }

    // MARK: - F1: prefix match

    @Test(arguments: [false, true])
    func aShortcutSuffixOnTheMicLabelStillReads(muted: Bool) {
        let (world, b) = { () -> (T.World, String) in
            let world = T.World()
            let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
            #expect(code == 0)
            world.windows.append(T.window(77, [muted ? "Unmute my audio (⇧⌘A)" : "Mute my audio (⇧⌘A)", "Leave"]))
            world.clock = world.clock.addingTimeInterval(5)
            return (world, report.baseline ?? "")
        }()
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == (muted ? "muted" : "unmuted"))
        #expect(world.pressed.isEmpty)
    }

    @Test func theSuffixedControlIsTheOnePressed() {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(T.window(77, ["Mute my audio (⇧⌘A)", "Leave"]))
        world.clock = world.clock.addingTimeInterval(5)
        world.onPress["Mute my audio (⇧⌘A)"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? T.window(77, ["Unmute my audio (⇧⌘A)", "Leave"]) : $0 }
        }
        let (code, report, _) = T.run(world, T.args("muted", baseline: base.baseline))
        #expect(code == 0 && report.ok && report.state_after == "muted")
        #expect(world.pressed == ["Mute my audio (⇧⌘A)"])
    }

    /// The prefix must end at the label or at " (": a longer, different control is not the mic control.
    @Test func aLongerLabelIsNotTheMicControl() {
        #expect(HeadlessEnsure.labelMatches("Mute my audio (⇧⌘A)", HeadlessEnsure.Zoom.mute))
        #expect(HeadlessEnsure.labelMatches("mute my audio", HeadlessEnsure.Zoom.mute))
        #expect(!HeadlessEnsure.labelMatches("Mute my audio options", HeadlessEnsure.Zoom.mute))
        #expect(!HeadlessEnsure.labelMatches("Mute my audio(⇧⌘A)", HeadlessEnsure.Zoom.mute))
        #expect(!HeadlessEnsure.labelMatches("Unmute my audio (⇧⌘A)", HeadlessEnsure.Zoom.mute))
        #expect(HeadlessEnsure.labelMatches("Leave (⌘W)", [HeadlessEnsure.Zoom.leave]))
    }

    /// The meeting marks take the same shortcut suffix: a window whose only marks carry one is still a meeting window.
    @Test func suffixedMarksAloneMakeAMeetingWindow() {
        #expect(HeadlessEnsure.isMeeting(T.window(77, ["Mute my audio (⇧⌘A)", "Leave (⌘W)"])))
        #expect(!HeadlessEnsure.isMeeting(T.window(78, ["Mute my audio options", "Leave the lobby"])))
    }

    // MARK: - F2: the one tile, read-only

    @Test(arguments: [false, true])
    func oneTileReadsJoinedOnceTheToolbarHid(muted: Bool) {
        let (world, b) = Self.boundThenHidden([muted ? Self.mutedTile : Self.unmutedTile, "Shared screen"], muted: muted)
        let model = G.Model(); model.answers = ["{\"press\": 0}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("audio_joined", baseline: b, key: String(repeating: "ab", count: 32)))
        #expect(code == 0 && report.ok)
        #expect(report.audio_state == "joined" && report.state_after == nil)
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    /// Other participants' tiles can carry the same suffix: two matching tiles read nothing.
    @Test func twoMatchingTilesReadNothing() {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        var w = T.window(77, ["Start video", "Leave"])
        w.tiles = [Self.unmutedTile, "Participant tile, Computer audio muted"]
        world.windows.append(w)
        world.clock = world.clock.addingTimeInterval(5)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: base.baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "state_unknown")
        #expect(world.pressed.isEmpty)
    }

    @Test func theSuffixMidLabelIsNoMatch() {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        var w = T.window(77, ["Start video", "Leave"])
        w.tiles = ["Self view, Computer audio muted, pinned"]
        world.windows.append(w)
        world.clock = world.clock.addingTimeInterval(5)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: base.baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "state_unknown")
    }

    @Test func aTileIsReadOnlyWithAMicControlPresent() {
        // A labelled control wins; the tile is only for when no mute/unmute control is there at all.
        var w = T.window(77, ["Mute my audio", "Leave"])
        w.tiles = [Self.mutedTile]
        #expect(HeadlessEnsure.audio(w) == .unmuted)
    }

    @Test func aMuteAskOnATileOnlyReadIsRefused() {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        var w = T.window(77, ["Start video", "Leave"])
        w.tiles = [Self.unmutedTile]
        world.windows.append(w)
        world.clock = world.clock.addingTimeInterval(5)
        let (code, report, _) = T.run(world, T.args("muted", baseline: base.baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "hidden_mic_unconfirmed")
        #expect(report.state_before == nil)
        #expect(world.pressed.isEmpty)
    }

    /// A hidden mic control still wins over a tile: the tile is read only when no control exists at all.
    @Test func aHiddenMicControlWinsOverTheTile() {
        var w = T.window(77, ["Leave"])
        w.elements.append(HeadlessReadTests.element("AXButton", "Unmute my audio", CGRect(x: 0, y: 0, width: 9, height: 9), visible: false))
        w.tiles = [Self.unmutedTile]
        #expect(HeadlessEnsure.audio(w) == .muted)
    }

    /// The unrecognized bound window is read from its tile only while it is the same window (identity) and only for
    /// the audio reads, with no pre-join dialog up; anything else keeps the generic path.
    @Test func aChangedWindowIsNotReadFromItsTile() {
        let (world, b) = Self.boundThenHidden([Self.unmutedTile])
        world.windows = world.windows.map { w in
            guard w.id == 77 else { return w }
            var c = w; c.subrole = "AXDialog"; return c
        }
        let model = G.Model()
        let (_, report, _) = G.run(G.hands(world, model), T.args("audio_joined", baseline: b, key: String(repeating: "ef", count: 32)))
        #expect(!report.ok)
        #expect(world.pressed.isEmpty)
    }

    @Test func aPreflightDialogStopsTheTileRead() {
        let (world, b) = Self.boundThenHidden([Self.unmutedTile])
        world.windows.append(G.dialog(["Test Microphone", "Got it"]))
        let model = G.Model()
        let (_, report, _) = G.run(G.hands(world, model), T.args("audio_joined", baseline: b, key: String(repeating: "ef", count: 32)))
        #expect(!report.ok)
        #expect(world.pressed.isEmpty)
    }

    @Test func aMuteAskOnAnUnrecognizedWindowIsNotAnsweredFromTheTile() {
        let (world, b) = Self.boundThenHidden([Self.mutedTile], muted: true)
        let model = G.Model()
        let (code, report, _) = G.run(G.hands(world, model), T.args("muted", baseline: b, key: String(repeating: "ef", count: 32)))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && !report.ok && report.reason == "hidden_mic_unconfirmed")
        #expect(report.path == nil && model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    /// A tile is never a bind mark: a window with tiles and no known control is not a meeting window.
    @Test func aTileAloneNeverBinds() {
        let w = Self.hidden([Self.unmutedTile])
        #expect(!HeadlessEnsure.isMeeting(w))
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(w)
        world.clock = world.clock.addingTimeInterval(5)
        let (_, report, _) = T.run(world, T.args("audio_joined", baseline: base.baseline))
        #expect(!report.ok)
        #expect(report.binding == nil)
        #expect(world.pressed.isEmpty)
    }

    /// The live read: AXTabGroup labels anywhere under the window (title, else description); other roles are skipped.
    @Test func tileLabelsAreReadFromTabGroupsOnly() {
        let window = FakeNode("AXWindow", [:], [
            FakeNode("AXTabGroup", [kAXTitleAttribute: Self.unmutedTile]),
            FakeNode("AXGroup", [:], [FakeNode("AXTabGroup", [kAXDescriptionAttribute: "Participant tile, Computer audio muted"])]),
            FakeNode("AXButton", [kAXTitleAttribute: "Self view, Computer audio muted"]),
            FakeNode("AXTabGroup", [kAXTitleAttribute: "  "]),
        ])
        #expect(HeadlessEnsure.tileLabels(window) == [Self.unmutedTile, "Participant tile, Computer audio muted"])
        #expect(HeadlessEnsure.tileLabels(window, maxNodes: 1) == [Self.unmutedTile])
    }

    // MARK: - F3: the OS prompt is a blocker, never an owner

    @Test func anOSPromptInFrontIsASystemPromptBlocker() {
        let (world, b) = Self.boundThenHidden([])
        let model = G.Model(); model.answers = ["{\"press\": 0}"]
        let prompt = EnsureGeneric.Owner(pid: 2801, bundle: "com.apple.accessibility.universalAccessAuthWarn")
        let (code, report, printed) = G.run(G.hands(world, model, owner: prompt),
                                            T.args("audio_joined", baseline: b, key: String(repeating: "cd", count: 32)))
        #expect(code == 17 && report.reason == "needs_person")
        #expect(report.blocker == "system_prompt")
        #expect((report.steps ?? []).allSatisfy { $0.owner == nil })
        #expect(!printed.contains("universalAccessAuthWarn"))
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }
}
