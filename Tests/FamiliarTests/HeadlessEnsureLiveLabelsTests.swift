import AppKit
import Foundation
import Testing
@testable import Familiar

/// The #335 r6 f3 live read (12-17, Zoom joined with computer audio): Zoom's mic control was labelled "Mute my audio",
/// not the profile's "Mute audio", so `--ensure audio_joined` read state_unknown on a joined meeting. Fixtures follow
/// the shape of that dump (roles, labels, which windows), never its titles or names.
@Suite @MainActor
struct HeadlessEnsureLiveLabelsTests {
    typealias T = HeadlessEnsureTests
    typealias G = HeadlessEnsureGenericTests

    /// The meeting window as call 1 saw it ~8 s after the join: toolbar shown, live labels.
    static func liveMeeting(_ id: UInt32 = 77, muted: Bool) -> HeadlessEnsure.Window {
        T.window(id, [muted ? "Unmute my audio" : "Mute my audio", "Start Video", "Participants", "Share", "Leave"])
    }

    /// Zoom's camera check in a test meeting: a dialog over the already-joined meeting (no preflight label in it).
    static let cameraCheck = G.dialog(["Yes", "No, try another camera"], id: 91)

    /// The same window after the toolbar hid (calls 2-4): the buttons stay in the tree but carry no labels.
    static func unlabelled(_ id: UInt32 = 77) -> HeadlessEnsure.Window {
        var w = T.window(id, [])
        w.elements = (0..<3).map { _ in HeadlessReadTests.element("AXButton", "", CGRect(x: 10, y: 10, width: 40, height: 40)) }
        return w
    }

    static func joinedLive(muted: Bool, camera: Bool = false) -> (T.World, String) {
        let world = T.World()
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        world.windows.append(liveMeeting(muted: muted))
        if camera { world.windows.append(cameraCheck) }
        world.clock = world.clock.addingTimeInterval(5)
        return (world, report.baseline ?? "")
    }

    @Test(arguments: [false, true])
    func aJoinedMeetingWithLiveLabelsReadsJoined(muted: Bool) {
        let (world, b) = Self.joinedLive(muted: muted)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(code == 0 && report.ok)
        #expect(report.audio_state == "joined" && report.state_after == (muted ? "muted" : "unmuted"))
        #expect(world.pressed.isEmpty)
    }

    /// f3 call 1 exactly: the camera check is on top of the joined meeting; it doesn't stop the audio read.
    @Test func theCameraCheckOverAJoinedMeetingDoesNotBlockAudioJoined() {
        let (world, b) = Self.joinedLive(muted: false, camera: true)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == "unmuted")
        #expect(report.seen?.preflight_windows ?? 0 == 0)
        #expect(world.pressed.isEmpty)
    }

    @Test func muteWithLiveLabelsPressesTheLiveControlAndReadsItBack() {
        let (world, b) = Self.joinedLive(muted: false)
        world.onPress["Mute my audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.liveMeeting(muted: true) : $0 } }
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == "muted")
        #expect(world.pressed == ["Mute my audio"])
    }

    /// Quill 12-17 (#351 review): the camera check is not a preflight, so a mute ask with it up presses the bound
    /// window's visible, labelled mic control and reads it back. Nothing gates that press; this pins it.
    @Test func muteWithTheCameraCheckUpPressesTheBoundMicControl() {
        let (world, b) = Self.joinedLive(muted: false, camera: true)
        world.onPress["Mute my audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.liveMeeting(muted: true) : $0 } }
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == "muted")
        #expect(world.pressed == ["Mute my audio"])
        #expect(report.blocker == nil)
    }

    /// f3 calls 2-4: the bound window lost its labels and an OS authorization prompt is in front. The answer stays
    /// needs_person, with no model call and nothing pressed (Quill 12-17: the right product behaviour).
    @Test func anOSPromptInFrontOfAnUnlabelledMeetingNeedsAPerson() {
        let (world, b) = Self.joinedLive(muted: false, camera: true)
        let (first, _, _) = T.run(world, T.args("audio_joined", baseline: b))   // binds window 77
        #expect(first == 0)
        world.windows = world.windows.map { $0.id == 77 ? Self.unlabelled() : $0 }
        let model = G.Model(); model.answers = ["{\"press\": 0}"]
        let prompt = EnsureGeneric.Owner(pid: 2801, bundle: "com.apple.accessibility.universalAccessAuthWarn")
        let (code, report, _) = G.run(G.hands(world, model, owner: prompt),
                                         T.args("audio_joined", baseline: b, key: String(repeating: "cd", count: 32)))
        #expect(code == 17 && report.reason == "needs_person")
        #expect(report.blocker == "system_prompt")
        #expect(model.asked == 0)
        #expect(world.pressed.isEmpty)
    }
}
