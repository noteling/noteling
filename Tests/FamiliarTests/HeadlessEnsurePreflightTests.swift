import Foundation
import Testing
@testable import Familiar

/// Zoom's pre-join "test microphone / test camera" dialog over the meeting (#298 r7). David: the r7 meeting wouldn't
/// close because Zoom was showing that dialog. Its AX shape is a GUESS until a consented live read: modelled here both
/// as a sheet that takes the meeting window's place in the tree (no meeting mark readable) and as a window of its own
/// beside the meeting window. Recognition reports it as its own state, `preflight`, never no_meeting; `recover`
/// dismisses it first through one exact named control, reads back that it is gone, then leaves per D1-D3.
@Suite @MainActor
struct HeadlessEnsurePreflightTests {
    typealias T = HeadlessEnsureTests
    typealias R = HeadlessEnsureRecoverTests

    /// The dialog as the meeting window's own content: the toolbar is not in the tree while it shows (guess).
    static func sheet(_ id: UInt32 = 77, dismiss: String? = "Close") -> HeadlessEnsure.Window {
        T.window(id, ["Test Microphone", "Test Camera", "Join with Video"] + (dismiss.map { [$0] } ?? []))
    }

    /// The dialog in a window of its own over the meeting window (guess).
    static func dialog(_ id: UInt32 = 78, dismiss: String? = "Close") -> HeadlessEnsure.Window { sheet(id, dismiss: dismiss) }

    static func read(_ baseline: String) -> [String] { HeadlessEnsureRecognitionTests.read(baseline) }

    // MARK: - Recognition

    @Test func theDialogInPlaceOfTheMeetingIsPreflightNotNoMeeting() {
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([Self.sheet()])
        let (code, report, printed) = T.run(world, Self.read(baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.ok == false && report.reason == "preflight")
        #expect(report.seen?.preflight_windows == 1 && report.seen?.windows == 2)
        #expect(!printed.contains("Test Microphone") && !printed.contains("Camera"))
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func theDialogBesideABoundMeetingIsPreflightAndNothingIsPressed() {
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([T.meeting(muted: false), Self.dialog()])
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "preflight" && report.pressed != true)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func theAudioReadBesideTheDialogIsPreflightToo() {
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([T.meeting(muted: true), Self.dialog()])
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "preflight")
    }

    @Test func aBoundWindowShowingTheDialogIsPreflightNotNotRecognized() {
        let (world, baseline) = T.joined(muted: false)
        _ = T.run(world, T.args("unmuted", baseline: baseline))
        world.windows = [T.home, Self.sheet()]
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "preflight" && report.state_after != "left")
        #expect(world.pressed.isEmpty)
    }

    @Test func aBaselineRefusesTheDialog() {
        let world = T.World()
        world.windows.append(Self.dialog())
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open" && report.baseline == nil)
    }

    @Test func theAudioJoinPromptIsStillAPromptNotPreflight() {
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([T.window(77, ["Gallery tile"]),
                                                                      HeadlessEnsureRecognitionTests.prompt()])
        let (_, report, _) = T.run(world, Self.read(baseline))
        #expect(report.reason == "audio_prompt_only")
    }

    // MARK: - Helpers in seen (counts only: Quill 12-17 ruling 3). Since #367 (Quill 12-18) they gate `left`.

    @Test func seenCountsTheCopysMeetingHelpers() {
        let world = T.World()
        _ = R.baseline(world)
        world.helpers = 2
        let (code, report, printed) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_meeting")
        #expect(report.seen?.helpers == 2 && printed.contains("\"helpers\":2"))
    }

    @Test func helpersStillUpGateALeftReadback() {
        // Was helpersAreNoGateOnALeftReadback (12-17 ruling 3). #367 (Quill 12-18): the helpers gone are the Zoom
        // profile's independent clear, so the windows clear with the helpers still up is no_left_signal, not left.
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.helpers = 2
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal" && !report.ok)
    }

    // MARK: - Recover: dismiss first, read back, then Leave

    @Test func recoverDismissesTheDialogInPlaceOfTheMeetingThenLeaves() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = R.baseline(world)
        world.windows.append(Self.sheet())
        world.onPress["Close"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: true) : $0 } }
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && report.pressed == true && report.state_after == "left")
        #expect(world.pressed == ["Close", "Leave"] && world.spent == [T.key])
    }

    @Test func recoverDismissesTheDialogBesideTheMeetingBeforeLeave() {
        let world = T.World()
        world.helpersFollowMeetings = true
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog()]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        // Leave does nothing while the dialog is up.
        world.onPress["Leave"] = { w in if !w.windows.contains(where: { $0.id == 78 }) { w.windows.removeAll { $0.id == 77 } } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Close", "Leave"] && world.spent == [T.key])
    }

    @Test func aDialogThatStaysIsUnknownOutcomeAndLeaveIsNeverPressed() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog()]
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "preflight_stayed")
        #expect(report.ok == false && report.state_after != "left" && report.pressed == true)
        #expect(world.pressed == ["Close"])
    }

    @Test func dismissingTheDialogThatLeavesNoMeetingIsNoMeetingNotLeft() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(Self.sheet())
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 77 } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_meeting" && report.ok == false)
        #expect(report.pressed == true && report.state_after == nil && report.seen != nil)
        #expect(world.pressed == ["Close"])
    }

    @Test func aDialogWithNoExactDismissIsNoDismissWithNothingPressed() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog(dismiss: nil)]
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "no_dismiss" && report.ok == false)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test(arguments: ["Join with Video", "Join without Video", "Join"])
    func onlyCloseOrCancelEverDismiss(label: String) {
        // A join button would join the meeting, never dismiss the dialog.
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(T.window(77, ["Test Microphone", "Test Camera", label]))
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "no_dismiss")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func anUnboundDialogIsRefusedWhenSomeoneUsedTheMacSinceTheBaseline() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(Self.sheet())
        world.clock = world.clock.addingTimeInterval(400)
        world.idle = 100
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessClick.Exit.userActive.rawValue && report.reason == "user_active")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aDialogOnABoundMeetingIsDismissedThenLeft() {
        let (world, b) = T.joined(muted: false)
        world.helpersFollowMeetings = true
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.idle = 0                                      // a bound record skips the idle check
        world.windows.append(Self.dialog())
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && world.pressed == ["Close", "Leave"])
    }

    @Test func twoDialogsAreRefused() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog(78), Self.dialog(79)]
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_preflight")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func leftNeedsNoDialogLeftEither() {
        // Leave closes the meeting window but a dialog comes back: windows aren't clear, so never left.
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog()]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.windows.append(Self.dialog(80)) }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code != 0 && report.ok == false && report.state_after != "left")
    }

    // MARK: - Pinned by the mutant run

    @Test func hiddenPreflightControlsAreNotPreflight() {
        var w = T.window(77, [])
        w.elements = ["Test Microphone", "Test Camera", "Close"].map(HeadlessEnsureRecognitionTests.hidden)
        let (world, baseline) = HeadlessEnsureRecognitionTests.after([w])
        let (_, report, _) = T.run(world, Self.read(baseline))
        #expect(report.reason == "no_meeting" && report.seen?.preflight_windows == 0)
    }

    @Test func aLeftCallNeedsNoDialogLeftEither() {
        let (world, baseline) = T.joined(muted: false)
        world.onPress["Leave"] = { w in w.windows.removeAll { $0.id == 77 }; w.windows.append(Self.dialog(80)) }
        let (code, report, _) = T.run(world, T.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "no_left_signal")
        #expect(report.ok == false && report.state_after != "left")
    }

    @Test func aDialogOverAMeetingWithNoLeaveRouteIsRefusedBeforeAnyPress() {
        let world = T.World()
        _ = R.baseline(world)
        var meeting = R.noLeave(); meeting.closable = false
        world.windows += [meeting, Self.dialog()]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessRead.Exit.notFound.rawValue && report.reason == "no_control")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aDialogThatComesUpJustBeforeLeaveStopsThePress() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(T.meeting(muted: true))
        R.leaves(world)
        world.onAlive = { if !world.windows.contains(where: { $0.id == 78 }) { world.windows.append(Self.dialog()) } }
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "binding_lost")
        #expect(world.pressed.isEmpty)
    }

    @Test func aDifferentMeetingUnderTheDialogIsNeverLeft() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), Self.dialog()]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 77 || $0.id == 78 }; w.windows.append(T.meeting(79, muted: true)) }
        R.leaves(world, id: 79)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings")
        #expect(world.pressed == ["Close"])
    }

    @Test func aDialogWithBothCloseAndCancelIsNotUniqueWithNothingPressed() {
        let world = T.World()
        _ = R.baseline(world)
        world.windows += [T.meeting(muted: true), T.window(78, ["Test Microphone", "Test Camera", "Close", "Cancel"])]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessClick.Exit.notUniqueOrNotExact.rawValue && report.reason == "not_unique")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aDisabledDismissIsRefusedWithNothingPressed() {
        let world = T.World()
        _ = R.baseline(world)
        var dialog = Self.dialog(dismiss: nil)
        dialog.elements.append(T.control("Close", enabled: false))
        world.windows += [T.meeting(muted: true), dialog]
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == 78 } }
        R.leaves(world)
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == HeadlessClick.Exit.notUniqueOrNotExact.rawValue && report.reason == "disabled")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aBoundRecordNeverDismissesAWindowThatWasThereAtItsBaseline() {
        // The home window (in the baseline's ids) later shows dialog-like content: not this meeting's dialog.
        let (world, b) = T.joined(muted: false)
        #expect(T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", b]).0 == 0)
        world.windows = world.windows.map { $0.id == T.home.id ? Self.sheet(T.home.id) : $0 }
        world.onPress["Close"] = { w in w.windows.removeAll { $0.id == T.home.id } }
        R.leaves(world)
        _ = T.run(world, R.recover)
        #expect(!world.pressed.contains("Close"))
    }
}
