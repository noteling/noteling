import Foundation
import Testing
@testable import Familiar

/// A joined Zoom meeting that `--ensure` must still recognise (#298 r6: 0.10.44 `--ensure audio` gave exit 3 with a
/// joined meeting on screen). Modelled causes, all unverified until a live read: the meeting toolbar auto-hidden (its
/// controls still in the tree but not visible), and the audio-join prompt in a window of its own.
@Suite @MainActor
struct HeadlessEnsureRecognitionTests {
    typealias T = HeadlessEnsureTests

    /// A control still in the tree while Zoom hides the toolbar: no size, so not visible.
    static func hidden(_ label: String) -> PageElement {
        HeadlessReadTests.element("AXButton", label, CGRect(x: 10, y: 10, width: 0, height: 0), visible: false)
    }

    static func hiddenToolbar(_ id: UInt32 = 77, muted: Bool) -> HeadlessEnsure.Window {
        var w = T.window(id, [])
        w.elements = [hidden(muted ? "Unmute audio" : "Mute audio"), hidden("Start video"), hidden("Leave")]
        return w
    }

    /// The audio-join prompt as its own window.
    static func prompt(_ id: UInt32 = 78) -> HeadlessEnsure.Window {
        T.window(id, ["Join with Computer Audio", "Test Speaker and Microphone"])
    }

    /// Baseline with only the home window, then these windows appear.
    static func after(_ windows: [HeadlessEnsure.Window]) -> (T.World, String) {
        let world = T.World()
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        world.windows += windows
        world.clock = world.clock.addingTimeInterval(5)
        return (world, report.baseline ?? "")
    }

    static func read(_ baseline: String) -> [String] { ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", baseline] }

    // MARK: - Toolbar auto-hidden

    @Test func aMeetingWithItsToolbarHiddenIsStillRecognisedAndRead() {
        let (world, baseline) = Self.after([Self.hiddenToolbar(muted: true)])
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == 0 && report.ok && report.audio_state == "joined" && report.state_after == "muted")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func alreadyInTheAskedStateNeedsNoVisibleToolbar() {
        let (world, baseline) = Self.after([Self.hiddenToolbar(muted: true)])
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == 0 && report.ok && report.pressed == false && report.state_after == "muted")
        #expect(world.spent.isEmpty)
    }

    @Test func aPressOnAHiddenToolbarIsRefusedAsControlsHidden() {
        let (world, baseline) = Self.after([Self.hiddenToolbar(muted: true)])
        let (code, report, _) = T.run(world, T.args("unmuted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "controls_hidden")
        #expect(report.pressed != true && world.pressed.isEmpty && world.spent.isEmpty)
    }

    /// A baseline must see a meeting someone is already in even while its toolbar is hidden; otherwise a later call
    /// could take that person's meeting for ours.
    @Test func aBaselineRefusesAMeetingWhoseToolbarIsHidden() {
        let world = T.World()
        world.windows.append(Self.hiddenToolbar(muted: false))
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open" && report.baseline == nil)
    }

    // MARK: - Audio prompt in its own window

    @Test func aPromptBesideTheMeetingWindowReadsNotJoined() {
        let (world, baseline) = Self.after([T.window(77, ["Start video", "Leave"]), Self.prompt()])
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == 0 && report.ok && report.audio_state == "not_joined")
        #expect(world.pressed.isEmpty)
    }

    @Test func onlyAPromptIsReportedAsAudioPromptOnly() {
        // The meeting window shows nothing Noteling knows (toolbar gone from the tree); only the prompt is new.
        let (world, baseline) = Self.after([T.window(77, ["Gallery tile"]), Self.prompt()])
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "audio_prompt_only")
        #expect(report.audio_state == "not_joined" && world.pressed.isEmpty)
    }

    @Test func aBaselineRefusesAnAudioPrompt() {
        let world = T.World()
        world.windows.append(Self.prompt())
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open")
    }

    // MARK: - What a no-meeting refusal says

    @Test func noMeetingSaysWhatWasSeenInCountsOnly() {
        let (world, baseline) = Self.after([T.window(77, ["Gallery tile", "Start video"])])
        let (code, report, printed) = T.run(world, Self.read(baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_meeting")
        #expect(printed.contains("\"seen\":{"))
        #expect(printed.contains("\"marks_hidden\":0") && printed.contains("\"marks_visible\":0"))
        #expect(printed.contains("\"prompt_windows\":0"))
        // Counts only: no label of what was seen.
        #expect(!printed.contains("Gallery") && !printed.contains("Start video"))
    }

    // MARK: - Host toolbar

    @Test func aHostsEndIsNeverPressedForLeft() {
        let (world, baseline) = Self.after([T.window(77, ["Unmute audio", "End"])])
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code != 0 && report.ok == false)
        #expect(!world.pressed.contains("End"))
    }
}
