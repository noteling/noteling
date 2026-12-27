import Foundation
import Testing
@testable import Familiar

/// #410 (Quill 12-27): once Zoom's buttons have hidden, nothing in the window says for certain whether our microphone is
/// on. A tile's label carries no sign of whose it is, and a menu label can be out of date. So `muted` and `unmuted`
/// refuse and press nothing, and `audio` says joined without a microphone state.
@Suite @MainActor
struct HeadlessEnsureHiddenMicTests {
    typealias T = HeadlessEnsureTests
    typealias H = HeadlessEnsureLeaveHiddenTests
    typealias G = HeadlessEnsureGenericTests

    nonisolated static func tile(_ s: String) -> String { "Self view, Computer audio \(s)" }

    /// Bound, then hidden, with these tiles.
    static func world(_ tiles: [String]) -> (T.World, String) {
        var w = H.hidden(); w.tiles = tiles
        return H.boundThenHidden(w)
    }

    enum Tiles: CaseIterable { case oneMuted, oneUnmuted, none, withoutAudio, two
        var labels: [String] {
            switch self {
            case .oneMuted: [tile("muted")]
            case .oneUnmuted: [tile("unmuted")]
            case .none: []
            case .withoutAudio: ["Self view"]
            case .two: [tile("muted"), "Participant tile, Computer audio muted"]
            }
        }
    }

    /// Whatever the tiles say, "already muted" included: no press, no token spent, no model asked, no state claimed.
    @Test(arguments: ["muted", "unmuted"], Tiles.allCases)
    func muteAndUnmuteRefuse(state: String, tiles: Tiles) {
        for micOnly in [false, true] {
            let (world, b) = Self.world(tiles.labels)
            let model = G.Model(); model.answers = ["{\"press\": 0}"]
            let (code, report, _) = G.run(G.hands(world, model), T.args(state, baseline: b, key: H.key2) + (micOnly ? ["--mic-only"] : []))
            #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && !report.ok && report.reason == "hidden_mic_unconfirmed")
            #expect(report.pressed != true && report.state_before == nil && report.state_after == nil && report.path == nil)
            #expect(report.pid == 501 && report.window_id == 77 && report.binding == "token-only")
            #expect(world.pressed.isEmpty && !world.spent.contains(H.key2) && model.asked == 0)
        }
    }

    /// A changed window isn't the bound one with its buttons hidden: the answer stays what it was.
    @Test func anotherIdentityIsNotTheHiddenWindow() {
        var w = H.hidden(); w.tiles = [Self.tile("muted")]; w.identifier = "another-window"
        let (world, b) = H.boundThenHidden(w)
        let (code, report, _) = H.ask(world, "muted", b)
        #expect(code != 0 && report.reason == "not_recognized" && world.pressed.isEmpty)
    }

    /// Joined is all a lone tile shows: `audio` and `audio_joined` succeed without a state, before or after.
    @Test(arguments: ["audio", "audio_joined"], ["muted", "unmuted"])
    func audioSaysJoinedWithoutAMicState(ask: String, tile: String) {
        let (world, b) = Self.world([Self.tile(tile)])
        let (code, report, printed) = H.ask(world, ask, b)
        #expect(code == 0 && report.ok && report.audio_state == "joined" && report.pressed == false)
        #expect(report.state_before == nil && report.state_after == nil)
        #expect(!printed.contains("state_after") && !printed.contains("Self view"))
        #expect(world.pressed.isEmpty && !world.spent.contains(H.key2))
    }

    /// Joining by a press waits for the microphone's own button; only when none shows by the deadline is it joined
    /// without a state.
    @Test(arguments: [true, false])
    func afterJoiningTheMicButtonIsWaitedFor(shows: Bool) {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(T.window(77, ["Join Audio", "Leave"]))
        world.clock = world.clock.addingTimeInterval(5)
        world.onPress["Join Audio"] = { w in
            var tileOnly = T.window(77, ["Start video", "Leave"]); tileOnly.tiles = [Self.tile("unmuted")]
            H.replace(w, tileOnly)
            var n = 0
            w.onWait = { w in n += 1; if shows, n == 4 { H.replace(w, T.window(77, ["Mute audio", "Leave"])) } }
        }
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: base.baseline))
        #expect(code == 0 && report.ok && report.audio_state == "joined" && report.pressed == true)
        #expect(report.state_after == (shows ? "unmuted" : nil))
        #expect(world.pressed == ["Join Audio"])
    }

    /// `left` no longer says what the tile showed.
    @Test func leavingClaimsNoMicState() {
        let (world, b) = Self.world([Self.tile("muted")])
        let (_, report, _) = H.ask(world, "left", b)
        #expect(report.state_before == nil && world.pressed.first == "close")
    }
}
