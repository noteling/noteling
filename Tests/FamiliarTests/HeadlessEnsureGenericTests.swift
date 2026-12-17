import AppKit
import Foundation
import Testing
@testable import Familiar

/// #298 generic path wired into `--ensure` (Quill scope r2, rulings event-b865e0fa and event-c8ef4d31): on
/// not_recognized or a dialog with no known route, look → one press → strict reread; on cleared the strict path runs
/// once more (never a second loop) and does the asked press itself. Made-up Zoom world, fake model answers.
@Suite @MainActor
struct HeadlessEnsureGenericTests {
    typealias T = HeadlessEnsureTests
    static let zoom = EnsureGeneric.Owner(pid: 501, bundle: "us.zoom.xos")

    /// A dialog window of the copy: a preflight-looking sheet unless `labels` says otherwise.
    static func dialog(_ labels: [String], id: UInt32 = 90) -> HeadlessEnsure.Window {
        HeadlessEnsure.Window(id: id, pid: 501, role: "AXWindow", subrole: "AXDialog", identifier: nil,
                              elements: labels.map { T.control($0) })
    }

    final class Model {
        var answers: [String?] = []
        var asked = 0
        func ask(_ p: String, _ d: Date) -> String? { asked += 1; return answers.isEmpty ? nil : answers.removeFirst() }
    }

    static func hands(_ world: T.World, _ model: Model, owner: EnsureGeneric.Owner? = zoom) -> HeadlessEnsure.Hands {
        var h = world.hands()
        h.generic = HeadlessEnsure.Generic(frontOwner: { owner }, bundle: { _ in "us.zoom.xos" }, ask: model.ask)
        return h
    }

    static func run(_ h: HeadlessEnsure.Hands, _ args: [String]) -> (Int32, HeadlessEnsure.Report, String) {
        var printed = ""
        let code = HeadlessEnsure.run(args, hands: h, stdin: { nil }, print: { printed += $0 })
        let report = try! JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(printed.utf8))
        return (code, report, printed)
    }

    /// The meeting is up and unmuted; a pre-join dialog then sits over it (new since the baseline).
    static func preflightOver() -> (T.World, String) {
        let (world, b) = T.joined(muted: false)
        world.windows.append(dialog(["Test Microphone", "Got it"]))
        T.mutes(world)
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 } }
        return (world, b)
    }

    @Test
    func withoutGenericHandsTheStrictRefusalIsUnchanged() {
        let (world, b) = Self.preflightOver()
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(report.path == nil)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aDialogOverTheMeetingIsClearedThenTheStrictPathPresses() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(report.ok)
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(report.state_after == "muted")
        #expect(world.pressed == ["Got it", "Mute audio"])
        #expect(model.asked == 1)
    }

    @Test
    func theDialogBeforeTheFirstBindIsClearedToo() {
        // Baseline, then Zoom shows only the pre-join dialog (no meeting window yet); pressing it brings the meeting.
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        world.windows.append(Self.dialog(["Test Microphone", "Got it"]))
        world.onPress["Got it"] = { w in
            w.windows.removeAll { $0.id == 90 }
            w.windows.append(T.meeting(muted: false))
        }
        T.mutes(world)
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: base.baseline))
        #expect(code == 0)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    @Test
    func anUnrecognizedBoundWindowRunsTheLoop() {
        let (world, b) = T.joined(muted: false)
        T.mutes(world)
        #expect(T.run(world, T.args("audio", baseline: b)).0 == 0)   // binds window 77
        world.windows = world.windows.map { $0.id == 77 ? T.window(77, ["Got it"]) : $0 }
        world.onPress["Got it"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: false) : $0 } }
        let model = Model(); model.answers = ["{\"press\": 1}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 0)
        #expect(report.path == "generic")
        #expect(world.pressed == ["Got it", "Mute audio"])
    }

    @Test
    func stuckReportsThePathStepsAndDetailAndPressesNothingAsked() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["nonsense", "{\"press\": 7}"]
        let (code, report, printed) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 16)
        #expect(report.reason == "generic_stuck")
        #expect(report.detail == "bad_answers")
        #expect(report.path == "generic")
        #expect(report.steps == [])
        #expect(world.pressed.isEmpty)
        #expect(!printed.contains("nonsense"))
    }

    @Test
    func aNeverDoPickIsNineteenWithNothingPressed() {
        let (world, b) = T.joined(muted: false)
        world.windows.append(Self.dialog(["Test Microphone", "Upgrade now"]))
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == 19)
        #expect(report.reason == "never_do_refused")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func anotherAppInFrontNeedsAPersonBeforeAnyModelCall() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let h = Self.hands(world, model, owner: EnsureGeneric.Owner(pid: 9, bundle: "com.apple.UserNotificationCenter"))
        let (code, report, _) = Self.run(h, T.args("muted", baseline: b))
        #expect(code == 17)
        #expect(report.reason == "needs_person")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func theReadOnlyAudioCallNeverRunsTheLoop() {
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("audio", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test
    func aPersonAtTheMacStopsTheLoop() {
        let (world, b) = Self.preflightOver()
        world.idle = 0
        let model = Model(); model.answers = ["{\"press\": 2}"]
        let (code, report, _) = Self.run(Self.hands(world, model), T.args("muted", baseline: b))
        #expect(code == HeadlessClick.Exit.userActive.rawValue)
        #expect(report.reason == "user_active")
        #expect(world.pressed.isEmpty)
    }

    @Test
    func clearedRunsTheStrictPathOnceAndNeverASecondLoop() {
        // The press clears the dialog for the generic reread; by the strict path's own read it is back. The strict
        // path then refuses as it always did: no second loop, no second model call.
        let (world, b) = Self.preflightOver()
        let model = Model(); model.answers = ["{\"press\": 2}", "{\"press\": 2}"]
        var h = Self.hands(world, model)
        var pressed = false, readsAfter = 0
        let windows = h.windows
        h.windows = { copy in
            if pressed {
                readsAfter += 1
                if readsAfter == 2 { world.windows.append(Self.dialog(["Test Microphone", "Got it"])) }
            }
            return windows(copy)
        }
        world.onPress["Got it"] = { w in w.windows.removeAll { $0.id == 90 }; pressed = true }
        let (code, report, _) = Self.run(h, T.args("muted", baseline: b))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(report.reason == "preflight")
        #expect(report.path == "generic")
        #expect(report.steps?.map(\.pressed) == ["Got it"])
        #expect(model.asked == 1)
        #expect(world.pressed == ["Got it"])
    }
}
