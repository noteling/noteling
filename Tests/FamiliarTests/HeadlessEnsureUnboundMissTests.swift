import AppKit
import Foundation
import Testing
@testable import Familiar

/// #347 (the #335 f2 recognition miss; Quill ruling 19:12Z 12-17): an unbound baseline whose Zoom has its meeting
/// helpers up and exactly ONE new window that is no meeting, prompt or preflight goes to the generic path
/// (not_recognized). Two or more new windows (a cold start: home window + panel) refuse with nothing pressed; with no
/// helpers it stays no_meeting; a stale baseline refuses as before. Every refusal of a look reports `seen`.
@Suite @MainActor
struct HeadlessEnsureUnboundMissTests {
    typealias T = HeadlessEnsureTests
    typealias G = HeadlessEnsureGenericTests

    /// Baseline with only the home window; then Zoom shows one new window with no mark the recognizer knows (the f2
    /// shape). Pressing "Got it" in it turns it into the meeting window.
    static func f2(helpers: Int?) -> (T.World, String) {
        let world = T.World()
        let (code, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0)
        world.windows.append(T.window(77, ["Got it"]))
        world.helpers = helpers
        world.clock = world.clock.addingTimeInterval(8)
        world.onPress["Got it"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: false) : $0 } }
        T.mutes(world)
        return (world, base.baseline ?? "")
    }

    @Test
    func theF2ShapeGoesToTheGenericPath() {
        let (world, b) = Self.f2(helpers: 2)
        let model = G.Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(report.ok)
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(world.pressed == ["Got it", "Mute audio"])
        #expect(model.asked == 1)
    }

    @Test
    func theModelIsShownOnlyTheNewWindowNeverTheHomeWindow() {
        let (world, b) = Self.f2(helpers: 2)
        var prompts: [String] = []
        var h = world.hands()
        h.generic = HeadlessEnsure.Generic(frontOwner: { G.zoom }, bundle: { _ in "us.zoom.xos" },
                                           ask: { p, _ in prompts.append(p); return "{\"press\": 1}" })
        _ = G.run(h, T.args("muted", baseline: b))
        #expect(!prompts.isEmpty)
        #expect(prompts.allSatisfy { !$0.contains("New Meeting") })
        #expect(!world.pressed.contains("New Meeting") && !world.pressed.contains("Join"))
    }

    @Test
    func whenTheNewWindowGoesTheLoopNeverFallsBackToTheHomeWindow() {
        // The press closes the one new window and nothing replaces it: the next look has no new window, so the model
        // is shown nothing (no `ws.first` fallback onto the baseline's home window) and nothing more is pressed.
        let (world, b) = Self.f2(helpers: 2)
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 77 } }
        var prompts: [String] = []
        var h = world.hands()
        h.generic = HeadlessEnsure.Generic(frontOwner: { G.zoom }, bundle: { _ in "us.zoom.xos" },
                                           ask: { p, _ in prompts.append(p); return "{\"press\": 1}" })
        let (code, _, _) = G.run(h, T.args("muted", baseline: b))
        #expect(code != 0)
        #expect(world.pressed == ["Got it"])
        #expect(prompts.allSatisfy { !$0.contains("New Meeting") })
    }

    @Test
    func aSecondNewWindowDuringTheLoopStopsTheLooking() {
        // After the first press a second new window opens: two new windows, so the next look shows the model nothing
        // and nothing more is pressed (the exactly-one rule holds on every look, not only the first).
        let (world, b) = Self.f2(helpers: 2)
        world.onPress["Got it"] = { w in w.windows.append(T.window(78, ["Continue"])) }
        let model = G.Model(); model.answers = Array(repeating: "{\"press\": 1}", count: 6)
        let (code, _, _) = G.run(G.hands(world, model), T.args("muted", baseline: b))
        #expect(code != 0)
        #expect(world.pressed == ["Got it"])
    }

    @Test
    func withoutGenericHandsItIsNotRecognizedNeverNoMeeting() {
        let (world, b) = Self.f2(helpers: 2)
        for state in ["muted", "left", "audio", "audio_joined"] {
            let (code, report, _) = T.run(world, T.args(state, baseline: b))
            #expect(code == HeadlessRead.Exit.noWindow.rawValue)
            #expect(report.reason == "not_recognized")
            #expect(report.seen?.helpers == 2)
        }
        #expect(world.pressed.isEmpty)
    }

    @Test
    func theReadOnlyAudioAskNeverRunsTheLoop() {
        let (world, b) = Self.f2(helpers: 2)
        let model = G.Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("audio", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "not_recognized")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aColdStartWithTwoNewWindowsRefusesAndPressesNothing() {
        // Zoom was not running at the baseline: the home window and a panel are both new against B.
        let world = T.World()
        world.windows = []
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows = [T.home, T.window(77, ["Got it"])]
        world.helpers = 2
        world.clock = world.clock.addingTimeInterval(8)
        let model = G.Model(); model.answers = ["{\"press\": 1}", "{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("muted", baseline: base.baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "not_recognized")
        #expect(report.seen?.windows == 2)
        #expect(report.path == nil)
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test(arguments: [0, nil] as [Int?])
    func noHelpersStaysNoMeetingWithNoLoop(helpers: Int?) {
        let (world, b) = Self.f2(helpers: helpers)
        let model = G.Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("muted", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "no_meeting")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aStaleBaselineRefusesWithNothingPressed() {
        let (world, b) = Self.f2(helpers: 2)
        world.clock = world.clock.addingTimeInterval(181)
        let model = G.Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), T.args("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue)
        #expect(report.reason == "baseline_stale")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aRefusalInsideTheBindLockReportsSeen() {
        let (world, b) = T.joined(muted: false)
        world.helpers = 2
        let (code, report, _) = T.run(world, T.args("muted", baseline: b, numberStdin: true), stdin: T.number)
        #expect(code == HeadlessEnsure.Exit.numberMismatch.rawValue)
        #expect(report.reason == "number_not_shown")
        #expect(report.seen?.copies == 1)
        #expect(report.seen?.windows == 2)
        #expect(report.seen?.helpers == 2)
        #expect(world.pressed.isEmpty)
    }
}
