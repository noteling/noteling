import Foundation
import Testing
@testable import Familiar

/// `--ensure audio` (read) and `--ensure audio_joined` (one press of "Join Audio") (#302), in the same made-up Zoom
/// world as `HeadlessEnsureTests`. Before audio is joined Zoom shows "Join Audio" and (assumed, unverified until #298)
/// no Mute/Unmute control.
@Suite @MainActor
struct HeadlessEnsureAudioTests {
    typealias T = HeadlessEnsureTests

    static func preAudio(_ id: UInt32 = 77, _ extra: [String] = []) -> HeadlessEnsure.Window {
        T.window(id, ["Join Audio", "Start video", "Leave"] + extra)
    }

    /// Baseline with only the home window, then a meeting window that hasn't joined audio appears.
    static func notJoined(_ window: HeadlessEnsure.Window? = nil) -> (T.World, String) {
        let world = T.World()
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        world.windows.append(window ?? preAudio())
        world.clock = world.clock.addingTimeInterval(5)
        return (world, report.baseline ?? "")
    }

    static func read(_ baseline: String) -> [String] { ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", baseline] }

    static func joins(_ world: T.World, muted: Bool) {
        world.onPress["Join Audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: muted) : $0 } }
    }

    // MARK: - --ensure audio (read only)

    @Test func notJoinedIsReadWithoutAPress() {
        let (world, baseline) = Self.notJoined()
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == 0 && report.ok && report.audio_state == "not_joined")
        #expect(report.pressed == false && report.state_after == nil)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func joinedReportsMutedOrUnmuted() {
        for muted in [true, false] {
            let (world, baseline) = T.joined(muted: muted)
            let (code, report, _) = T.run(world, Self.read(baseline))
            let state = muted ? "muted" : "unmuted"
            #expect(code == 0 && report.ok && report.audio_state == "joined")
            #expect(report.state_before == state && report.state_after == state && report.pressed == false)
            #expect(world.pressed.isEmpty && world.spent.isEmpty)
        }
    }

    @Test func bothOrNeitherIsUnknownAndStillExitZero() {
        let windows = [Self.preAudio(77, ["Mute audio"]),           // join audio and a mute control
                       T.window(77, ["Start video", "Leave"]),      // neither
                       Self.preAudio(77, ["Join Audio"])]           // two join audio controls
        for w in windows {
            let (world, baseline) = Self.notJoined(w)
            let (code, report, _) = T.run(world, Self.read(baseline))
            #expect(code == 0 && report.ok && report.audio_state == "unknown")
            #expect(world.pressed.isEmpty)
        }
    }

    @Test func aDisabledJoinAudioIsUnknown() {
        var w = Self.preAudio()
        w.elements[0] = T.control("Join Audio", enabled: false)
        let (world, baseline) = Self.notJoined(w)
        let (code, report, _) = T.run(world, Self.read(baseline))
        #expect(code == 0 && report.audio_state == "unknown")
    }

    @Test func theReadNeedsNoTokenAndNeverSpendsOne() {
        let (world, baseline) = Self.notJoined()
        #expect(T.run(world, Self.read(baseline)).0 == 0)
        #expect(T.run(world, Self.read(baseline) + ["--token", T.key]).0 == 0)
        #expect(world.spent.isEmpty)
        // The same token still presses afterwards.
        Self.joins(world, muted: true)
        #expect(T.run(world, T.args("audio_joined", baseline: baseline)).0 == 0)
    }

    @Test func theReadIsBoundLikeEveryOtherState() {
        let world = T.World()
        world.windows.append(Self.preAudio())
        let (nocode, noreport, _) = T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json"])
        #expect(nocode == HeadlessEnsure.Exit.ambiguous.rawValue && noreport.reason == "no_baseline")

        let (w2, baseline) = Self.notJoined()
        w2.windows.append(Self.preAudio(78))
        let (two, tworeport, _) = T.run(w2, Self.read(baseline))
        #expect(two == HeadlessEnsure.Exit.ambiguous.rawValue && tworeport.reason == "two_meetings")

        let (w3, b3) = Self.notJoined()
        #expect(T.run(w3, Self.read(b3)).0 == 0)        // the read makes the first bind
        w3.windows = [T.home, Self.preAudio(91)]
        let (lost, lostreport, _) = T.run(w3, Self.read(b3))
        #expect(lost == HeadlessEnsure.Exit.bindingLost.rawValue && lostreport.reason == "window_gone")
    }

    @Test func aBaselineRefusesAPreAudioWindowAlreadyOpen() {
        let world = T.World()
        world.windows.append(T.window(77, ["Join Audio"]))
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open")
    }

    // MARK: - --ensure audio_joined (one press)

    @Test func joinIsOnePressDoneOnlyOnAMuteOrUnmuteReadback() {
        for muted in [true, false] {
            let (world, baseline) = Self.notJoined()
            Self.joins(world, muted: muted)
            let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
            #expect(code == 0 && report.ok && report.pressed == true)
            #expect(report.state_before == "not_joined" && report.state_after == (muted ? "muted" : "unmuted"))
            #expect(report.audio_state == "joined")
            #expect(world.pressed == ["Join Audio"] && world.spent == [T.key])
        }
    }

    @Test func aJoinWithNoReadbackIsUnknownOutcome() {
        let (world, baseline) = Self.notJoined()
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok && report.pressed == true)
        #expect(report.reason == "no_readback" && world.pressed == ["Join Audio"])
    }

    @Test func aVanishedJoinAudioIsNotAReadback() {
        let (world, baseline) = Self.notJoined()
        world.onPress["Join Audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? T.window(77, ["Start video", "Leave"]) : $0 } }
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok)
        #expect(world.pressed == ["Join Audio"])
    }

    @Test func joinAudioStillShownBesideMuteIsNotAReadback() {
        let (world, baseline) = Self.notJoined()
        world.onPress["Join Audio"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? T.window(77, ["Join Audio", "Mute audio", "Leave"]) : $0 }
        }
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok && report.reason == "no_readback")
        #expect(world.pressed == ["Join Audio"])
    }

    @Test func alreadyJoinedPressesNothing() {
        let (world, baseline) = T.joined(muted: false)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == 0 && report.ok && report.pressed == false && report.state_after == "unmuted")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func anUnknownAudioStateIsNeverPressed() {
        for w in [Self.preAudio(77, ["Mute audio"]), T.window(77, ["Start video", "Leave"])] {
            let (world, baseline) = Self.notJoined(w)
            let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
            #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "state_unknown")
            #expect(world.pressed.isEmpty && world.spent.isEmpty)
        }
    }

    @Test func theJoinPressIsBound() {
        let (world, baseline) = Self.notJoined()
        #expect(T.run(world, Self.read(baseline)).0 == 0)
        world.windows = [T.home, Self.preAudio(91)]
        Self.joins(world, muted: true)
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone")

        let (w2, b2) = Self.notJoined()
        #expect(T.run(w2, Self.read(b2)).0 == 0)
        w2.copies = [HeadlessEnsure.Copy(pid: 501, started: 1500)]
        let (code2, report2, _) = T.run(w2, T.args("audio_joined", baseline: b2))
        #expect(code2 == HeadlessEnsure.Exit.bindingLost.rawValue && report2.reason == "pid_changed")
        #expect(world.pressed.isEmpty && w2.pressed.isEmpty)
    }

    @Test func audioJoinedBetweenReadAndPressIsNeverPressed() {
        let (world, baseline) = Self.notJoined()
        var reads = 0
        var hands = world.hands()
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in
            reads += 1
            // Zoom joins audio on its own after the first read.
            if reads > 1 { world.windows = world.windows.map { $0.id == 77 ? T.window(77, ["Mute audio", "Join Audio", "Leave"]) : $0 } }
            return windows(copy)
        }
        var printed = ""
        let code = HeadlessEnsure.run(T.args("audio_joined", baseline: baseline), hands: hands, stdin: { nil }, print: { printed += $0 })
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && printed.contains("\"state_changed\""))
        #expect(world.pressed.isEmpty)
    }

    @Test func aTokenJoinsAtMostOnce() {
        let (world, baseline) = Self.notJoined()
        _ = T.run(world, T.args("audio_joined", baseline: baseline))     // no readback
        let (code, report, _) = T.run(world, T.args("audio_joined", baseline: baseline))
        #expect(code == HeadlessClick.Exit.pageChanged.rawValue && report.reason == "token_used" && report.pressed == false)
        #expect(world.pressed == ["Join Audio"])
    }

    @Test func audioJoinedNeedsAToken() {
        let (world, baseline) = Self.notJoined()
        let (code, _, _) = T.run(world, ["--ensure", "audio_joined", "--profile", "zoom", "--json", "--baseline", baseline])
        #expect(code == HeadlessRead.Exit.usage.rawValue && world.pressed.isEmpty)
    }

    @Test func joinAudioIsNeverPressedByMutedOrUnmuted() {
        let (world, baseline) = Self.notJoined()
        Self.joins(world, muted: false)
        let (code, report, _) = T.run(world, T.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "state_unknown")
        #expect(world.pressed.isEmpty)
    }

    @Test func theDefaultJoinDeadlineIsFiveSeconds() {
        let (world, baseline) = Self.notJoined()
        let start = world.clock
        _ = T.run(world, T.args("audio_joined", baseline: baseline))
        let waited = world.clock.timeIntervalSince(start)
        #expect(waited > 4.5 && waited <= 5.05)
    }
}
