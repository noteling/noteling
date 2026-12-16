import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--ensure STATE --profile zoom` (0.10.43): a made-up Zoom world through stand-in hands, so no test presses
/// anything or touches a real Zoom. The Zoom labels the profile uses are unverified until a consented live probe.
@Suite @MainActor
struct HeadlessEnsureTests {
    static let key = String(repeating: "ab", count: 32)
    static let secret = String(repeating: "5e", count: 32)
    static let number = "81234567890"

    static func control(_ label: String, enabled: Bool = true) -> PageElement {
        HeadlessReadTests.element("AXButton", label, CGRect(x: 10, y: 10, width: 60, height: 30), enabled: enabled)
    }

    /// One window of a fake Zoom copy: its CGWindowID, its AX identity and what is in it.
    static func window(_ id: UInt32, pid: Int32 = 501, _ labels: [String], numberShown: String? = nil) -> HeadlessEnsure.Window {
        var elements = labels.map { control($0) }
        if let numberShown {
            elements.append(PageElement(kind: "text", role: "AXStaticText", label: "Meeting ID: " + numberShown,
                                        frame: CGRect(x: 0, y: 0, width: 9, height: 9), visible: true, enabled: true, document: 0))
        }
        return HeadlessEnsure.Window(id: id, pid: pid, role: "AXWindow", subrole: "AXStandardWindow", identifier: nil,
                                     elements: elements)
    }

    static let home = window(10, ["New Meeting", "Join"])
    static func meeting(_ id: UInt32 = 77, pid: Int32 = 501, muted: Bool, numberShown: String? = nil) -> HeadlessEnsure.Window {
        window(id, pid: pid, [muted ? "Unmute audio" : "Mute audio", "Start video", "Leave"], numberShown: numberShown)
    }

    /// A fake Zoom: copies and windows as they are now, changed by presses through `onPress`.
    final class World {
        var copies: [HeadlessEnsure.Copy] = [HeadlessEnsure.Copy(pid: 501, started: 1000)]
        var windows: [HeadlessEnsure.Window] = [HeadlessEnsureTests.home]
        var alive: Set<Int32> = [501]
        var pressed: [String] = []
        var spent: Set<String> = []
        var clock = Date(timeIntervalSince1970: 2_000_000)
        /// What a press of a label does to the world; nil leaves it unchanged (the readback never comes).
        var onPress: [String: (World) -> Void] = [:]
        /// Applied on each wait, for worlds that change on their own (a window id replaced, a pid restarted).
        var onWait: ((World) -> Void)? = nil

        func hands() -> HeadlessEnsure.Hands {
            HeadlessEnsure.Hands(
                trusted: { true },
                copies: { self.copies },
                alive: { self.alive.contains($0.pid) },
                windows: { copy in self.windows.filter { $0.pid == copy.pid } },
                press: { copy, windowID, element in
                    guard self.windows.contains(where: { $0.id == windowID && $0.pid == copy.pid
                        && $0.elements.contains(where: { NoteAnchor.norm($0.label) == NoteAnchor.norm(element.label) }) })
                    else { return nil }
                    return {
                        let label = element.label ?? ""
                        self.pressed.append(label)
                        self.onPress[label]?(self)
                        return true
                    }
                },
                spend: { self.spent.insert($0).inserted },
                secret: { HeadlessEnsureTests.secret },
                now: { self.clock },
                wait: { seconds in
                    self.clock = self.clock.addingTimeInterval(seconds)
                    self.onWait?(self)
                })
        }
    }

    static func run(_ world: World, _ args: [String], stdin: String? = nil) -> (Int32, HeadlessEnsure.Report, String) {
        var printed = ""
        let code = HeadlessEnsure.run(args, hands: world.hands(), stdin: { stdin }, print: { printed += $0 })
        let report = try! JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(printed.utf8))
        return (code, report, printed)
    }

    static func args(_ state: String, bind: String? = nil, baseline: String? = nil, numberStdin: Bool = false,
                     key: String = key) -> [String] {
        var a = ["--ensure", state, "--profile", "zoom", "--json", "--token", key]
        if let bind { a += ["--bind", bind] }
        if let baseline { a += ["--baseline", baseline] }
        if numberStdin { a += ["--number-stdin"] }
        return a
    }

    /// Baseline taken with only the home window, then the meeting window appears (our own zoom_launch).
    static func joined(muted: Bool, numberShown: String? = nil) -> (World, String) {
        let world = World()
        let (code, report, _) = run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        world.windows.append(meeting(muted: muted, numberShown: numberShown))
        world.clock = world.clock.addingTimeInterval(5)
        return (world, report.baseline ?? "")
    }

    static func mutes(_ world: World) {
        world.onPress["Mute audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? meeting(muted: true) : $0 } }
        world.onPress["Unmute audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? meeting(muted: false) : $0 } }
    }

    // MARK: - Usage and scope

    @Test func onlyMutedUnmutedLeftAndBaselineAreStates() {
        let world = World()
        for state in ["video-on", "video-off", "deafened", ""] {
            #expect(Self.run(world, Self.args(state)).0 == HeadlessRead.Exit.usage.rawValue)
        }
        #expect(Self.run(world, ["--ensure", "muted", "--profile", "teams", "--json", "--token", Self.key]).0
                == HeadlessRead.Exit.usage.rawValue)
        #expect(Self.run(world, ["--ensure", "muted", "--profile", "zoom", "--json"]).0 == HeadlessRead.Exit.usage.rawValue)
        #expect(world.pressed.isEmpty)
    }

    @Test func numberIsNeverAFlag() {
        let world = World()
        let (code, _, _) = Self.run(world, Self.args("muted") + ["--number", Self.number])
        #expect(code == HeadlessRead.Exit.usage.rawValue)
    }

    // MARK: - Baseline

    @Test func baselineRefusesWhenAMeetingWindowIsAlreadyOpen() {
        let world = World()
        world.windows.append(Self.meeting(muted: false))
        let (code, report, _) = Self.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "meeting_open" && report.baseline == nil)
    }

    @Test func baselineCountsEveryZoomCopy() {
        let world = World()
        world.copies.append(HeadlessEnsure.Copy(pid: 602, started: 1100))
        world.alive.insert(602)
        world.windows.append(Self.meeting(88, pid: 602, muted: false))
        #expect(Self.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"]).1.reason == "meeting_open")
    }

    @Test func noBaselineAndNoBindIsRefused() {
        let world = World()
        world.windows.append(Self.meeting(muted: false))
        let (code, report, _) = Self.run(world, Self.args("muted"))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "no_baseline")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
    }

    @Test func aForgedOrStaleBaselineIsRefused() {
        var (world, baseline) = Self.joined(muted: false)
        let forged = String(baseline.dropLast()) + (baseline.hasSuffix("0") ? "1" : "0")
        #expect(Self.run(world, Self.args("muted", baseline: forged)).1.reason == "no_baseline")
        (world, baseline) = Self.joined(muted: false)
        world.clock = world.clock.addingTimeInterval(HeadlessEnsure.baselineFresh + 1)
        #expect(Self.run(world, Self.args("muted", baseline: baseline)).1.reason == "baseline_stale")
        #expect(world.pressed.isEmpty)
    }

    @Test func aMeetingWindowFromBeforeTheBaselineIsNeverBound() {
        let world = World()
        let (_, base, _) = Self.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        // The same window id was known at baseline (as a home window) and now reads as a meeting window.
        world.windows = [Self.meeting(10, muted: false)]
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: base.baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "not_new")
        #expect(world.pressed.isEmpty)
    }

    // MARK: - Mute and readback

    @Test func alreadyInTheTargetStatePressesNothing() {
        let (world, baseline) = Self.joined(muted: true)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == 0 && report.ok && report.pressed == false && report.state_before == "muted" && report.state_after == "muted")
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
        #expect(report.binding == "token-only" && report.bind != nil)
    }

    @Test func muteIsDoneOnlyOnPositiveReadback() {
        let (world, baseline) = Self.joined(muted: false)
        Self.mutes(world)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == 0 && report.ok && report.pressed == true)
        #expect(report.state_before == "unmuted" && report.state_after == "muted")
        #expect(world.pressed == ["Mute audio"])
    }

    @Test func noReadbackIsUnknownOutcomeNeverSuccess() {
        let (world, baseline) = Self.joined(muted: false)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok && report.pressed == true)
        #expect(world.pressed == ["Mute audio"])
    }

    @Test func aVanishedLabelIsNotAReadback() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Mute audio"] = { w in w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Start video", "Leave"]) : $0 } }
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok)
    }

    @Test func theDeadlineIsHard() {
        let (world, baseline) = Self.joined(muted: false)
        var late = false
        world.onWait = { w in if w.clock.timeIntervalSince1970 > 2_000_005 + 2.5 { late = true } }
        let (code, _, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue)
        #expect(!late)
        #expect(world.pressed.count == 1)
    }

    @Test func noPressOnceTheDeadlineHasPassed() {
        let (world, baseline) = Self.joined(muted: false)
        // A slow Accessibility read: each window read takes 1.5 s, so the 2 s deadline passes before the press.
        var hands = world.hands()
        let windows = hands.windows
        hands.windows = { copy in world.clock = world.clock.addingTimeInterval(1.5); return windows(copy) }
        var printed = ""
        let code = HeadlessEnsure.run(Self.args("muted", baseline: baseline), hands: hands, stdin: { nil }, print: { printed += $0 })
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && printed.contains("\"deadline\""))
        #expect(world.pressed.isEmpty)
    }

    @Test func theConfirmStepIsPressedOnce() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "Leave meeting"]) : $0 }
        }
        // "Leave meeting" does nothing: the window stays.
        let (code, _, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue)
        #expect(world.pressed == ["Leave", "Leave meeting"])
    }

    @Test func aTokenPressesAtMostOnce() {
        let (world, baseline) = Self.joined(muted: false)
        let first = Self.run(world, Self.args("muted", baseline: baseline)).1
        world.windows = world.windows.map { $0.id == 77 ? Self.meeting(muted: false) : $0 }
        let (code, report, _) = Self.run(world, Self.args("muted", bind: first.bind))
        #expect(code == HeadlessClick.Exit.pageChanged.rawValue && report.reason == "token_used" && report.pressed == false)
        #expect(world.pressed.count == 1)
    }

    // MARK: - Binding

    @Test func twoZoomCopiesAreAmbiguous() {
        let (world, baseline) = Self.joined(muted: false)
        world.copies.append(HeadlessEnsure.Copy(pid: 602, started: 1100))
        world.alive.insert(602)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_copies" && world.pressed.isEmpty)
    }

    @Test func twoMeetingWindowsAreAmbiguous() {
        let (world, baseline) = Self.joined(muted: false)
        world.windows.append(Self.meeting(78, muted: false))
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && report.reason == "two_meetings" && world.pressed.isEmpty)
    }

    @Test func aBindTokenHoldsAcrossCallsAndCanNotBeForged() throws {
        let (world, baseline) = Self.joined(muted: false)
        Self.mutes(world)
        let first = Self.run(world, Self.args("muted", baseline: baseline)).1
        let bind = try #require(first.bind)
        let (code, report, _) = Self.run(world, Self.args("unmuted", bind: bind, key: String(repeating: "cd", count: 32)))
        #expect(code == 0 && report.ok && report.state_after == "unmuted")
        let forged = String(bind.dropLast()) + (bind.hasSuffix("0") ? "1" : "0")
        #expect(Self.run(world, Self.args("muted", bind: forged, key: String(repeating: "ef", count: 32))).1.reason == "binding_invalid")
    }

    @Test func aChangedWindowIDIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        let bind = Self.run(world, Self.args("unmuted", baseline: baseline)).1.bind
        world.windows = [Self.home, Self.meeting(91, muted: false)]
        let (code, report, _) = Self.run(world, Self.args("muted", bind: bind))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone" && world.pressed.isEmpty)
    }

    @Test func anotherWindowIdentityUnderTheSameIDIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        let bind = Self.run(world, Self.args("unmuted", baseline: baseline)).1.bind
        world.windows = world.windows.map { w in
            guard w.id == 77 else { return w }
            var other = w
            other.subrole = "AXDialog"
            return other
        }
        let (code, report, _) = Self.run(world, Self.args("muted", bind: bind))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_changed" && world.pressed.isEmpty)
    }

    @Test func aRestartedPidIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        let bind = Self.run(world, Self.args("unmuted", baseline: baseline)).1.bind
        world.copies = [HeadlessEnsure.Copy(pid: 501, started: 1500)]
        let (code, report, _) = Self.run(world, Self.args("muted", bind: bind))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "pid_changed" && world.pressed.isEmpty)
    }

    @Test func aWindowChangedBetweenBindAndPressIsNeverPressed() {
        let (world, baseline) = Self.joined(muted: false)
        // The window id is swapped after the first read, before the press is resolved.
        world.onWait = nil
        var reads = 0
        var hands = world.hands()
        let windows = hands.windows
        hands.windows = { copy in
            reads += 1
            if reads > 1 { world.windows = [Self.home, Self.meeting(92, muted: false)] }
            return windows(copy)
        }
        var printed = ""
        let code = HeadlessEnsure.run(Self.args("muted", baseline: baseline), hands: hands, stdin: { nil }, print: { printed += $0 })
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && world.pressed.isEmpty)
    }

    // MARK: - Meeting number

    @Test func aMatchingNumberIsVerifiedAndNeverEchoed() {
        let (world, baseline) = Self.joined(muted: false, numberShown: "812 3456 7890")
        Self.mutes(world)
        let (code, report, out) = Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number + "\n")
        #expect(code == 0 && report.binding == "verified number")
        #expect(!out.contains(Self.number) && !out.contains("812 3456") && !(report.bind ?? "").contains(Self.number))
    }

    @Test func aDifferentNumberIsMismatch() {
        let (world, baseline) = Self.joined(muted: false, numberShown: "999 0000 1111")
        let (code, report, out) = Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number)
        #expect(code == HeadlessEnsure.Exit.numberMismatch.rawValue && report.reason == "number_mismatch")
        #expect(!out.contains("999") && world.pressed.isEmpty)
    }

    @Test func aNumberAskedButNotShownIsMismatch() {
        let (world, baseline) = Self.joined(muted: false)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number)
        #expect(code == HeadlessEnsure.Exit.numberMismatch.rawValue && report.reason == "number_not_shown")
    }

    // MARK: - Leave and the deny list

    @Test func endMeetingForAllIsNeverPressed() {
        #expect(HeadlessEnsure.denied("End meeting for all"))
        #expect(HeadlessEnsure.denied("End Meeting for All"))
        #expect(HeadlessEnsure.denied("End for all"))
        #expect(!HeadlessEnsure.denied("Leave meeting"))
        #expect(!HeadlessEnsure.denied("Mute audio"))
        let (world, baseline) = Self.joined(muted: false)
        // The only leave-ish control is the host's end-for-all.
        world.windows = [Self.home, Self.window(77, ["Mute audio", "End meeting for all"])]
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code != 0 && !report.ok)
        #expect(!world.pressed.contains("End meeting for all"))
    }

    @Test func endMeetingForAllInTheConfirmStepIsNeverPressed() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "End meeting for all"]) : $0 }
        }
        let (code, _, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue)
        #expect(world.pressed == ["Leave"])
    }

    @Test func leftIsTwoStepAndNeedsAPositiveSignal() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "Leave meeting"]) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows = w.windows.filter { $0.id != 77 } }
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == 0 && report.ok && report.state_after == "left")
        #expect(world.pressed == ["Leave", "Leave meeting"])
        #expect(world.spent.count == 1)
    }

    @Test func leaveMeetingIsNotPressedAsAFirstStep() {
        let (world, baseline) = Self.joined(muted: false)
        world.windows = [Self.home, Self.window(77, ["Mute audio", "Leave meeting"])]
        let (code, _, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code != 0)
        #expect(world.pressed.isEmpty)
    }

    @Test func leftWithThePidDeadIsUnknownOutcome() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Leave"] = { w in w.windows = w.windows.filter { $0.pid != 501 }; w.alive = [] }
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.reason == "app_gone")
    }

    @Test func leftWhileAnotherMeetingWindowStaysIsUnknownOutcome() {
        let (world, baseline) = Self.joined(muted: false)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.filter { $0.id != 77 } + [Self.meeting(95, muted: false)]
        }
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && !report.ok)
    }

    @Test func alreadyLeftWithABindIsOkWithoutAPress() {
        let (world, baseline) = Self.joined(muted: false)
        let bind = Self.run(world, Self.args("unmuted", baseline: baseline)).1.bind
        world.windows = [Self.home]
        let (code, report, _) = Self.run(world, Self.args("left", bind: bind))
        #expect(code == 0 && report.ok && report.pressed == false && report.state_after == "left")
    }

    // MARK: - Output

    @Test func noWindowWordsLeave() {
        let (world, baseline) = Self.joined(muted: false)
        Self.mutes(world)
        let (_, _, out) = Self.run(world, Self.args("muted", baseline: baseline))
        for word in ["Mute audio", "Unmute audio", "Leave", "Start video"] { #expect(!out.contains(word)) }
    }
}
