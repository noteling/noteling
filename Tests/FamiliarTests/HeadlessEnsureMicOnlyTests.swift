import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--ensure muted|unmuted --mic-only` (Quill ruling 12-17, M1-M6; asked for by Stand live speech): the strict mic
/// press on an already verified session, and nothing else. No first bind, never the generic loop, never a join, a hard
/// deadline from the call's start, the act lock, and refusals as exit 21 with a named reason. Made-up Zoom world.
@Suite(.serialized) @MainActor
struct HeadlessEnsureMicOnlyTests {
    typealias T = HeadlessEnsureTests
    typealias G = HeadlessEnsureGenericTests

    static let refused: Int32 = 21

    static func micOnly(_ state: String, baseline: String?, key: String = T.key) -> [String] {
        T.args(state, baseline: baseline, key: key) + ["--mic-only"]
    }

    /// A meeting already bound to B by an earlier plain call (already muted: nothing pressed), then unmuted by the person.
    static func bound(muted: Bool = false) -> (T.World, String) {
        let (world, b) = T.joined(muted: true)
        let (code, report, _) = T.run(world, T.args("muted", baseline: b, key: String(repeating: "cd", count: 32)))
        #expect(code == 0 && report.ok && report.pressed == false)
        world.windows = world.windows.map { $0.id == 77 ? T.meeting(muted: muted) : $0 }
        world.pressed = []
        return (world, b)
    }

    // MARK: - M1 usage

    @Test(arguments: ["left", "audio", "audio_joined", "recover", "baseline"])
    func micOnlyGoesOnlyWithMutedOrUnmuted(_ state: String) {
        let (world, b) = Self.bound()
        var args = ["--ensure", state, "--profile", "zoom", "--json", "--token", T.key, "--mic-only"]
        if state != "recover" && state != "baseline" { args += ["--baseline", b] }
        let (code, report, _) = T.run(world, args)
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(report.error?.contains("--mic-only") == true)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test(arguments: ["muted", "unmuted"])
    func micOnlyParsesOnlyForTheMicStates(_ state: String) throws {
        // Valid, with the mic states' own 2 s default deadline (Floor passes 2).
        let a = try HeadlessEnsure.ask(Self.micOnly(state, baseline: "b")).get()
        #expect(a.deadline == 2 && a.state.rawValue == state)
    }

    // MARK: - The one press on a verified session

    @Test
    func aBoundSessionIsMutedByTheStrictPress() {
        let (world, b) = Self.bound()
        T.mutes(world)
        let (code, report, _) = T.run(world, Self.micOnly("muted", baseline: b))
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "muted")
        #expect(world.pressed == ["Mute audio"])
        #expect(report.path == nil)
    }

    @Test
    func aBoundSessionIsUnmutedByTheStrictPress() {
        let (world, b) = Self.bound(muted: true)
        T.mutes(world)
        let (code, report, _) = T.run(world, Self.micOnly("unmuted", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == "unmuted")
        #expect(world.pressed == ["Unmute audio"])
    }

    @Test
    func aPressWithNoReadbackStaysUnknownOutcome() {
        let (world, b) = Self.bound()
        let (code, report, _) = T.run(world, Self.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.pressed == true)
    }

    // MARK: - M3 same verified session only

    @Test(arguments: ["muted", "unmuted"])
    func anUnboundBaselineIsNeverBoundByMicOnly(_ state: String) {
        // The meeting is new against a fresh baseline: a plain call would bind it. --mic-only refuses instead.
        let (world, b) = T.joined(muted: state == "unmuted")
        T.mutes(world)
        let (code, report, _) = T.run(world, Self.micOnly(state, baseline: b))
        #expect(code == Self.refused && report.reason == "not_bound")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
        // Nothing was bound: a later plain call still makes the first bind itself.
        let (again, after, _) = T.run(world, T.args(state, baseline: b))
        #expect(again == 0 && after.ok)
    }

    @Test
    func unmutedFromAPreJoinDialogNeverJoins() {
        // Zoom shows only the pre-join dialog: a plain unmuted call with generic hands may press Join (#335 r1);
        // --mic-only refuses before any look, and the model is never asked.
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(G.dialog(["Test Microphone", "Join"]))
        world.onPress["Join"] = { w in
            w.windows.removeAll { $0.id == 90 }
            w.windows.append(T.meeting(muted: false))
        }
        world.clock = world.clock.addingTimeInterval(5)
        let model = G.Model(); model.answers = ["{\"press\": 2}", "{\"press\": 2}"]
        let (code, report, _) = G.run(G.hands(world, model), Self.micOnly("unmuted", baseline: base.baseline))
        #expect(code == Self.refused && report.reason == "not_bound")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
        #expect(model.asked == 0)
        #expect(report.path == nil)
    }

    @Test
    func aLeftBindingIsRefusedByName() {
        let (world, b) = Self.bound()
        world.helpersFollowMeetings = true
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 } }
        #expect(T.run(world, T.args("left", baseline: b, key: String(repeating: "ef", count: 32))).0 == 0)
        world.pressed = []
        let (code, report, _) = T.run(world, Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "binding_left")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func bindingMismatchesKeepExit11() {
        let (world, b) = Self.bound()
        world.windows = world.windows.map { $0.id == 77 ? T.meeting(78, muted: false) : $0 }
        let (code, report, _) = T.run(world, Self.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue)
        #expect(report.reason == "window_gone")
        #expect(world.pressed.isEmpty)
    }

    // MARK: - M2 never the generic loop

    @Test
    func aDialogOverTheBoundMeetingIsRefusedNotCleared() {
        let (world, b) = Self.bound()
        world.windows.append(G.dialog(["Test Microphone", "Got it"]))
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 } }
        T.mutes(world)
        let model = G.Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = G.run(G.hands(world, model), Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "preflight")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
        #expect(model.asked == 0 && report.path == nil)
    }

    @Test
    func aBoundWindowThatLostItsMarksIsRefusedNotLooked() {
        let (world, b) = Self.bound()
        world.windows = world.windows.map { $0.id == 77 ? T.window(77, ["Start video"]) : $0 }
        let model = G.Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = G.run(G.hands(world, model), Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "not_recognized")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
        #expect(model.asked == 0 && report.path == nil)
    }

    // MARK: - M4 hard deadline from the call's start

    @Test
    func aDeadlinePassedAtTheGuardSpendsNothing() {
        let (world, b) = Self.bound()
        var hands = world.hands()
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in world.clock = world.clock.addingTimeInterval(2.5); return windows(copy) }
        let (code, report, _) = G.run(hands, Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "deadline_before_press")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test
    func aDeadlinePassedJustBeforeThePressIsRefusedByName() {
        let (world, b) = Self.bound()
        var hands = world.hands()
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in world.clock = world.clock.addingTimeInterval(1.5); return windows(copy) }
        let (code, report, _) = G.run(hands, Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "deadline_before_press")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func theDeadlineCountsFromTheCallsStart() {
        // Listing the Zoom copies is slow (1.5 s each): a deadline counted only from after the first listing would
        // still allow the press at 3.0 s; counted from the call's start, it passes before the press.
        let (world, b) = Self.bound()
        T.mutes(world)
        var hands = world.hands()
        let copies = hands.copies
        hands.copies = { world.clock = world.clock.addingTimeInterval(1.5); return copies() }
        let (code, report, _) = G.run(hands, Self.micOnly("muted", baseline: b))
        #expect(code == Self.refused && report.reason == "deadline_before_press")
        #expect(world.pressed.isEmpty)
    }

    // MARK: - M5 act lock

    @Test
    func aHeldActLockRefusesMicOnlyAtOnce() throws {
        let (world, b) = Self.bound()
        T.mutes(world)
        let holder = try HeadlessEnsureActLockTests.Holder(HeadlessEnsureActLockTests.lockFile(world))
        defer { holder.killHard() }
        let (code, report, _) = T.run(world, Self.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.busy.rawValue && report.reason == "ensure_busy")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }
}
