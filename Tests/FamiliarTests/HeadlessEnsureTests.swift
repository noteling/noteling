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
        /// Where each call reads Noteling's key; a key-file test points this at `EnsureKey.hex(at:)`.
        var keyRead: () -> String = { HeadlessEnsureTests.secret }
        /// This world's own data folder for the binding file (separate calls share it, as processes share Config.dir).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ensure-world-\(UUID().uuidString)")
        var store: URL { dir.appendingPathComponent("ensure-bindings.json") }
        /// Called on each `alive` check (a lock probe uses it).
        var onAlive: (() -> Void)? = nil
        /// Seconds since a person last touched the Mac; nil when unreadable. Idle for a long time by default.
        var idle: TimeInterval? = 1e9
        /// The meeting helper processes the copy has running; nil when unreadable.
        var helpers: Int? = nil
        /// The copy's windows off layer 0 (#367: Zoom's Leave confirm popover in r7 f4), which `windows` never lists.
        var panels: [HeadlessEnsure.Window] = []
        /// #367: the copy's AX windows the `left` scan couldn't match to exactly one window-server window or read.
        var unknown = 0
        /// #367: the helper count follows the copy's meeting windows (2 while one shows, 0 once none does), as Zoom's
        /// aomhost/CptHost go with the meeting; overrides `helpers`. For tests whose subject isn't the helper gate.
        var helpersFollowMeetings = false
        /// #410: the Meeting menu's video item says the camera is on; nil when there isn't exactly one.
        var videoItem: Bool? = nil
        /// The app profile the hands carry.
        var profile = HeadlessEnsure.Profile.zoom

        deinit { try? FileManager.default.removeItem(at: dir) }

        func hands() -> HeadlessEnsure.Hands {
            HeadlessEnsure.Hands(
                trusted: { true },
                copies: { self.copies },
                alive: { self.onAlive?(); return self.alive.contains($0.pid) },
                windows: { copy in self.windows.filter { $0.pid == copy.pid } },
                press: { copy, windowID, element in
                    guard (self.windows + self.panels).contains(where: { $0.id == windowID && $0.pid == copy.pid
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
                secret: { self.keyRead() },
                store: store,
                now: { self.clock },
                wait: { seconds in
                    self.clock = self.clock.addingTimeInterval(seconds)
                    self.onWait?(self)
                },
                idle: { self.idle },
                helpers: { copy in
                    guard self.helpersFollowMeetings else { return self.helpers }
                    return (self.windows + self.panels).contains { $0.pid == copy.pid && HeadlessEnsure.isMeeting($0) } ? 2 : 0
                },
                close: { copy, windowID in
                    guard self.windows.contains(where: { $0.id == windowID && $0.pid == copy.pid && $0.closable }) else { return nil }
                    return {
                        self.pressed.append("close")
                        self.onPress["close"]?(self)
                        return true
                    }
                },
                scan: { copy in
                    HeadlessEnsure.LeftScan(windows: (self.windows + self.panels).filter { $0.pid == copy.pid }, unknown: self.unknown)
                },
                // #368: every other path sees the same any-layer view (layer 0 and off it, plus the unknown count).
                anyLayer: { copy in
                    HeadlessEnsure.LeftScan(windows: (self.windows + self.panels).filter { $0.pid == copy.pid }, unknown: self.unknown)
                },
                videoItem: { _ in self.videoItem },
                profile: profile)
        }
    }

    static func run(_ world: World, _ args: [String], stdin: String? = nil) -> (Int32, HeadlessEnsure.Report, String) {
        var printed = ""
        let code = HeadlessEnsure.run(args, hands: world.hands(), stdin: { stdin }, print: { printed += $0 })
        let report = try! JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(printed.utf8))
        return (code, report, printed)
    }

    static func args(_ state: String, baseline: String? = nil, numberStdin: Bool = false, key: String = key) -> [String] {
        var a = ["--ensure", state, "--profile", "zoom", "--json", "--token", key]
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

    @Test func thereIsNoBindFlag() {
        let (world, baseline) = Self.joined(muted: false)
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline) + ["--bind", baseline])
        #expect(code == HeadlessRead.Exit.usage.rawValue && report.error?.contains("--baseline") == true)
        #expect(world.pressed.isEmpty && world.spent.isEmpty)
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

    @Test func noBaselineIsRefused() {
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
        #expect(report.binding == "token-only" && report.baseline == nil)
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
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in world.clock = world.clock.addingTimeInterval(1.5); return windows(copy) }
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
        _ = Self.run(world, Self.args("muted", baseline: baseline))
        world.windows = world.windows.map { $0.id == 77 ? Self.meeting(muted: false) : $0 }
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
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

    @Test func theBaselineHoldsAcrossCallsAndCanNotBeForged() throws {
        let (world, baseline) = Self.joined(muted: false)
        Self.mutes(world)
        #expect(Self.run(world, Self.args("muted", baseline: baseline)).0 == 0)
        let (code, report, _) = Self.run(world, Self.args("unmuted", baseline: baseline, key: String(repeating: "cd", count: 32)))
        #expect(code == 0 && report.ok && report.state_after == "unmuted")
        let forged = String(baseline.dropLast()) + (baseline.hasSuffix("0") ? "1" : "0")
        let (fcode, freport, _) = Self.run(world, Self.args("muted", baseline: forged, key: String(repeating: "ef", count: 32)))
        #expect(fcode == HeadlessEnsure.Exit.ambiguous.rawValue && freport.reason == "no_baseline")
        #expect(world.pressed == ["Mute audio", "Unmute audio"])
    }

    @Test func aChangedWindowIDIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = [Self.home, Self.meeting(91, muted: false)]
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone" && world.pressed.isEmpty)
    }

    @Test func anotherWindowIdentityUnderTheSameIDIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = world.windows.map { w in
            guard w.id == 77 else { return w }
            var other = w
            other.subrole = "AXDialog"
            return other
        }
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_changed" && world.pressed.isEmpty)
    }

    @Test func aRestartedPidIsBindingLost() {
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.copies = [HeadlessEnsure.Copy(pid: 501, started: 1500)]
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "pid_changed" && world.pressed.isEmpty)
    }

    @Test func aWindowChangedBetweenBindAndPressIsNeverPressed() {
        let (world, baseline) = Self.joined(muted: false)
        // The window id is swapped after the first read, before the press is resolved.
        world.onWait = nil
        var reads = 0
        var hands = world.hands()
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in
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
        #expect(!out.contains(Self.number) && !out.contains("812 3456"))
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
        world.helpersFollowMeetings = true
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
        world.helpersFollowMeetings = true
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = [Self.home]
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == 0 && report.ok && report.pressed == false && report.state_after == "left")
        // That left is confirmed, so B is spent for good: left again is binding_left too, not a second ok.
        let again = Self.run(world, Self.args("left", baseline: baseline, key: String(repeating: "9a", count: 32)))
        #expect(again.0 == HeadlessEnsure.Exit.bindingLost.rawValue && again.1.reason == "binding_left")
        #expect(world.pressed.isEmpty)
    }

    @Test func aBoundWindowStillThereButUnrecognizedIsNotLeft() {
        // #298 r7: the meeting window stayed open but the recognizer saw no mark on it. "Left" means the bound window
        // is gone (Quill 12-16), so this says not_recognized, presses nothing and keeps the binding for a later call.
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = [Self.home, Self.window(77, ["Participants", "Chat", "Share Screen"])]
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code != 0 && report.ok == false && report.state_after != "left")
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "not_recognized" && report.seen != nil)
        #expect(world.pressed.isEmpty)
        // Not marked left: once the marks are readable again, the same B still binds.
        world.windows = [Self.home, Self.meeting(muted: false)]
        let after = Self.run(world, Self.args("unmuted", baseline: baseline, key: String(repeating: "9b", count: 32)))
        #expect(after.0 == 0 && after.1.ok && after.1.reason == nil)
    }

    @Test func muteOnABoundWindowThatLostItsMarksIsNotRecognizedToo() {
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = [Self.home, Self.window(77, ["Participants", "Chat"])]
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "not_recognized" && report.seen != nil)
        #expect(world.pressed.isEmpty)
    }

    @Test func aBoundWindowWithoutMarksBesideAnotherMeetingIsStillWindowGone() {
        // Another meeting window is there: that is no recognizer miss on ours, so it stays the binding refusal (11).
        let (world, baseline) = Self.joined(muted: false)
        _ = Self.run(world, Self.args("unmuted", baseline: baseline))
        world.windows = [Self.home, Self.window(77, ["Participants", "Chat"]), Self.meeting(78, muted: false)]
        let (code, report, _) = Self.run(world, Self.args("left", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone")
        #expect(world.pressed.isEmpty)
    }

    // MARK: - Output

    @Test func noWindowWordsLeave() {
        let (world, baseline) = Self.joined(muted: false)
        Self.mutes(world)
        let (_, _, out) = Self.run(world, Self.args("muted", baseline: baseline))
        for word in ["Mute audio", "Unmute audio", "Leave", "Start video"] { #expect(!out.contains(word)) }
    }

    // MARK: - Across calls (Codex seam, Quill message-d54b182e)

    /// Baseline, then muted, unmuted, muted and left as four separate calls (separate processes in real use: nothing
    /// is shared between them but the world, the spent-token file and what the caller passes back).
    @Test func theWholeSequenceRunsAsSeparateCalls() throws {
        let (world, baseline) = Self.joined(muted: false)
        world.helpersFollowMeetings = true
        Self.mutes(world)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "Leave meeting"]) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows = w.windows.filter { $0.id != 77 } }
        let keys = ["a1", "b2", "c3", "d4"].map { String(repeating: $0, count: 32) }
        let first = Self.run(world, Self.args("muted", baseline: baseline, key: keys[0]))
        #expect(first.0 == 0 && first.1.state_after == "muted")
        world.clock = world.clock.addingTimeInterval(HeadlessEnsure.baselineFresh * 3)   // later calls don't need a fresh baseline
        let second = Self.run(world, Self.args("unmuted", baseline: baseline, key: keys[1]))
        #expect(second.0 == 0 && second.1.state_after == "unmuted")
        let third = Self.run(world, Self.args("muted", baseline: baseline, key: keys[2]))
        #expect(third.0 == 0 && third.1.state_after == "muted")
        let fourth = Self.run(world, Self.args("left", baseline: baseline, key: keys[3]))
        #expect(fourth.0 == 0 && fourth.1.state_after == "left")
        for call in [first, second, third, fourth] { #expect(call.1.baseline == nil && !call.2.contains(baseline)) }
        #expect(world.pressed == ["Mute audio", "Unmute audio", "Mute audio", "Leave", "Leave meeting"])
        #expect(world.spent == Set(keys))
    }

    @Test func aStaleTokenAfterLeftIsBindingLost() throws {
        let (world, baseline) = Self.joined(muted: false)
        world.helpersFollowMeetings = true
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "Leave meeting"]) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows = w.windows.filter { $0.id != 77 } }
        #expect(Self.run(world, Self.args("left", baseline: baseline)).0 == 0)
        // A new meeting opens soon after, still inside B's 180 s, in the same copy; the old token must not reach it.
        world.windows.append(Self.meeting(80, muted: false))
        for (i, state) in ["muted", "unmuted", "left"].enumerated() {
            let key = String(repeating: "7" + String(i), count: 32)
            let (code, report, _) = Self.run(world, Self.args(state, baseline: baseline, key: key))
            #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "binding_left")
        }
        #expect(world.pressed == ["Leave", "Leave meeting"])
    }

    // MARK: - Privacy: the meeting number and the token (Quill message-d54b182e)

    /// Runs `body` with fd 2 sent to a temp file and returns what was written there.
    static func stderr(_ body: () -> Void) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ensure-stderr-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        fflush(Darwin.stderr)
        let saved = dup(2), fd = open(url.path, O_WRONLY)
        dup2(fd, 2); close(fd)
        body()
        fflush(Darwin.stderr)
        dup2(saved, 2); close(saved)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// One call with stdout and stderr captured, and the spent-token file real (in `dir`).
    static func captured(_ world: World, _ args: [String], stdin: String?, dir: URL) -> (code: Int32, out: String, err: String) {
        var hands = world.hands()
        hands.spend = { UsedTokens.spend($0, at: dir.appendingPathComponent("click-used.json")) }
        var out = "", code: Int32 = -1
        let err = stderr { code = HeadlessEnsure.run(args, hands: hands, stdin: { stdin }, print: { out += $0 }) }
        return (code, out, err)
    }

    /// Each exit path, with the number on stdin wherever a call reads it. A scenario sets up the world after the
    /// baseline and returns the call's args.
    static let number2 = "93456789012", shown2 = "934 5678 9012", other = "955 0000 1111"
    static var paths: [(String, (World, String) -> [String])] {
        let s: (String) -> [String] = { args($0, numberStdin: true) }
        func with(_ state: String, _ b: String) -> [String] { args(state, baseline: b, numberStdin: true) }
        return [
            ("0 muted", { w, b in mutes(w); return with("muted", b) }),
            ("0 already", { w, b in with("unmuted", b) }),
            ("2 usage", { _, _ in args("muted") + ["--number", number2] }),
            ("3 no app", { w, b in w.copies = []; return with("muted", b) }),
            ("6 token used", { w, b in with("muted", b) }),   // run twice: the first spends the token (13), the second is 6
            ("11 window gone", { w, b in
                _ = run(w, args("unmuted", baseline: b))
                w.windows = [home, meeting(91, muted: false, numberShown: shown2)]
                return with("muted", b) }),
            ("11 left", { w, b in
                _ = run(w, args("unmuted", baseline: b))
                w.windows = [home]
                _ = run(w, args("left", baseline: b, key: String(repeating: "4c", count: 32)))
                w.windows = [home, meeting(91, muted: false, numberShown: shown2)]
                return with("muted", b) }),
            ("11 corrupt", { w, b in
                _ = run(w, args("unmuted", baseline: b))
                try? Data("{}".utf8).write(to: w.store)
                return with("muted", b) }),
            ("12 no baseline", { _, _ in s("muted") }),
            ("12 stale", { w, b in w.clock = w.clock.addingTimeInterval(HeadlessEnsure.baselineFresh + 1); return with("muted", b) }),
            ("12 two meetings", { w, b in w.windows.append(meeting(78, muted: false, numberShown: shown2)); return with("muted", b) }),
            ("13 no readback", { w, b in with("muted", b) }),
            ("13 app gone", { w, b in w.onPress["Leave"] = { $0.windows = []; $0.alive = [] }; return with("left", b) }),
            ("14 mismatch", { w, b in w.windows = w.windows.map { $0.id == 77 ? meeting(muted: false, numberShown: other) : $0 }; return with("muted", b) }),
            ("14 not shown", { w, b in w.windows = w.windows.map { $0.id == 77 ? meeting(muted: false) : $0 }; return with("muted", b) }),
        ]
    }

    /// Every exit reason with `--number-stdin`: neither the number nor T reaches stdout, stderr or a file (Codex's
    /// no-leak need, Quill review r1 F2).
    @Test func neitherTheNumberNorTLeavesOnAnyExitPath() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ensure-priv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var codes: Set<Int32> = []
        for (name, setUp) in Self.paths {
            let (world, baseline) = Self.joined(muted: false, numberShown: Self.shown2)
            let args = setUp(world, baseline)
            let dir = dir.appendingPathComponent(String(codes.count) + "-" + String(name.prefix(2)))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if name == "6 token used" { _ = Self.captured(world, args, stdin: Self.number2, dir: dir) }
            let r = Self.captured(world, args, stdin: Self.number2 + "\n", dir: dir)
            codes.insert(r.code)
            // The binding file and its lock, in the world's own data folder: no number, no T, no B.
            for file in (try? FileManager.default.contentsOfDirectory(atPath: world.dir.path)) ?? [] {
                let bytes = (try? String(contentsOf: world.dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
                for secret in [Self.number2, "9012", Self.other, Self.key, baseline] + args.filter(HeadlessClick.isToken) {
                    #expect(!bytes.contains(secret), "\(name): \(file) holds a secret")
                }
            }
            // The bound window's pid / start / id (Quill 12-18): all three or none, only this world's numbers, and
            // present on every exit that came after the bind.
            let rep = try JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(r.out.utf8))
            let trio = [rep.pid == nil, rep.pid_started == nil, rep.window_id == nil]
            #expect(Set(trio).count == 1, "\(name): partial bound-window fields")
            if rep.pid != nil { #expect(rep.pid == 501 && rep.pid_started == 1_000_000 && rep.window_id == 77, "\(name)") }
            let afterBind = ["0 muted", "0 already", "6 token used", "13 no readback", "13 app gone"]
            #expect((rep.pid != nil) == afterBind.contains(name), "\(name): bound-window fields \(rep.pid == nil ? "missing" : "present")")
            let t = try #require(args.firstIndex(of: "--token").map { args[$0 + 1] })
            for text in [r.out, r.err] {
                #expect(!text.contains(t), "\(name): T leaked")
                for secret in [Self.number2, Self.shown2, "934 5678", "9012", Self.other, "955"] {
                    #expect(!text.contains(secret), "\(name): \(secret) leaked")
                }
            }
        }
        #expect(codes == [0, 2, 3, 6, 11, 12, 13, 14])
        let files = FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String] ?? []
        for file in files where !file.hasSuffix(".lock") {
            var isDir: ObjCBool = false
            let url = dir.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let bytes = try String(contentsOf: url, encoding: .utf8)
            #expect(!bytes.contains(Self.number2) && !bytes.contains("9012") && !bytes.contains(Self.key))
        }
    }

    /// The unified log: `ensure` writes none, so nothing there can carry the number or the token.
    /// Every file `ensure` lives in since the split (each read with `try`, so a missing or renamed one fails).
    static let ensureFiles = ["HeadlessEnsure.swift", "HeadlessEnsure+Model.swift", "HeadlessEnsure+Pure.swift",
                              "HeadlessEnsure+Arguments.swift", "HeadlessEnsure+Recovery.swift", "HeadlessEnsure+Menu.swift",
                              "EnsureBindings.swift", "LiveZoom.swift"]

    @Test func ensureWritesNoLog() throws {
        let dir = #filePath.replacingOccurrences(of: "Tests/FamiliarTests/HeadlessEnsureTests.swift",
                                                 with: "Sources/Familiar/App/Commands/")
        for file in Self.ensureFiles {
            let src = try String(contentsOfFile: dir + file, encoding: .utf8)
            for call in ["Logger(", "os_log", "NSLog", "standardError", "stderr", "Timing.", "debugPrint", "dump("] {
                #expect(!src.contains(call), "\(file) uses \(call)")
            }
        }
        let prefixed = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasPrefix("HeadlessEnsure") }
        #expect(Set(prefixed) == Set(Self.ensureFiles.filter { $0.hasPrefix("HeadlessEnsure") }))
    }

    // MARK: - The key file (Quill review r1 F1): what carries a binding between separate processes

    static func keyDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ensure-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func theKeyFileIsMadeOwnerOnlyAndReadsBackTheSame() throws {
        let dir = try Self.keyDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ensure-key")
        let first = try #require(EnsureKey.hex(at: file))
        #expect(HeadlessClick.isToken(first))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(EnsureKey.hex(at: file) == first)
        #expect(try String(contentsOf: file, encoding: .utf8) == first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["ensure-key"])   // no tmp left behind
    }

    @Test func anInvalidKeyFileIsNoKeyAndIsNotOverwritten() throws {
        let dir = try Self.keyDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ensure-key")
        for bytes in ["not a key", "", String(repeating: "zz", count: 32), String(repeating: "ab", count: 31)] {
            try Data(bytes.utf8).write(to: file)
            #expect(EnsureKey.hex(at: file) == nil)
            let (world, baseline) = Self.joined(muted: false)
            world.keyRead = { EnsureKey.hex(at: file) ?? "" }
            for args in [["--ensure", "baseline", "--profile", "zoom", "--json"], Self.args("muted", baseline: baseline)] {
                let (code, report, _) = Self.run(world, args)
                #expect(code == HeadlessRead.Exit.usage.rawValue && report.reason == "no_key")
            }
            #expect(world.pressed.isEmpty && world.spent.isEmpty)
            #expect(try Data(contentsOf: file) == Data(bytes.utf8), "the invalid file is left as it was")
        }
    }

    /// Baseline, muted, unmuted and left as separate calls, each reading the key fresh from the one file. Swapping the
    /// file's key between calls breaks the binding, so the file (not a shared in-memory secret) is what carries it.
    @Test func eachCallReadsTheKeyFreshFromTheFile() throws {
        let dir = try Self.keyDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ensure-key")
        let world = World()
        world.helpersFollowMeetings = true
        var reads = 0
        world.keyRead = { reads += 1; return EnsureKey.hex(at: file) ?? "" }
        Self.mutes(world)
        world.onPress["Leave"] = { w in
            w.windows = w.windows.map { $0.id == 77 ? Self.window(77, ["Mute audio", "Leave meeting"]) : $0 }
        }
        world.onPress["Leave meeting"] = { w in w.windows = w.windows.filter { $0.id != 77 } }

        let base = Self.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(base.0 == 0 && reads == 1)
        let baseline = try #require(base.1.baseline)
        world.windows.append(Self.meeting(muted: false))
        world.clock = world.clock.addingTimeInterval(5)
        let keys = ["c1", "c2", "c3", "c4"].map { String(repeating: $0, count: 32) }
        let muted = Self.run(world, Self.args("muted", baseline: baseline, key: keys[0]))
        #expect(muted.0 == 0 && muted.1.state_after == "muted" && reads == 2)

        // Another key in the file: the bind made under the old one doesn't verify, and nothing is pressed.
        let real = try Data(contentsOf: file)
        try Data(String(repeating: "0f", count: 32).utf8).write(to: file)
        let swapped = Self.run(world, Self.args("unmuted", baseline: baseline, key: keys[1]))
        #expect(swapped.0 == HeadlessEnsure.Exit.bindingLost.rawValue && swapped.1.reason == "binding_invalid" && reads == 3)
        try real.write(to: file)

        let unmuted = Self.run(world, Self.args("unmuted", baseline: baseline, key: keys[2]))
        #expect(unmuted.0 == 0 && unmuted.1.state_after == "unmuted" && reads == 4)
        let left = Self.run(world, Self.args("left", baseline: baseline, key: keys[3]))
        #expect(left.0 == 0 && left.1.state_after == "left" && reads == 5)
        #expect(world.pressed == ["Mute audio", "Unmute audio", "Leave", "Leave meeting"])
    }

    // MARK: - One token, kept by Noteling (Quill's ruling on question-f6b665c4, review r2)

    /// The token is printed once, on stdout, by the baseline call; no later call, stderr or file carries it.
    @Test func onlyTheBaselineCallPrintsAToken() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ensure-tok-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let world = World()
        let base = Self.captured(world, ["--ensure", "baseline", "--profile", "zoom", "--json"], stdin: nil, dir: dir)
        let token = try #require(try JSONDecoder().decode(HeadlessEnsure.Report.self, from: Data(base.out.utf8)).baseline)
        #expect(base.out.components(separatedBy: token).count == 2 && !base.err.contains(token))
        world.windows.append(Self.meeting(muted: false))
        world.clock = world.clock.addingTimeInterval(5)
        Self.mutes(world)
        for (i, state) in ["muted", "unmuted"].enumerated() {
            let call = Self.captured(world, Self.args(state, baseline: token, key: String(repeating: "6" + String(i), count: 32)),
                                     stdin: nil, dir: dir)
            #expect(call.code == 0)
            #expect(!call.out.contains(token) && !call.err.contains(token))
            #expect(!call.out.contains("\"bind\"") && !call.out.contains("\"baseline\""), "a later call prints no token of its own")
        }
        for folder in [dir, world.dir] {
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let bytes = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
                #expect(!bytes.contains(token), "\(file) holds B")
            }
        }
    }

    @Test func theBindingFileIsOwnerOnlyAndHoldsNeitherBNorTheNumber() throws {
        let (world, baseline) = Self.joined(muted: false, numberShown: Self.shown2)
        Self.mutes(world)
        #expect(Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number2).0 == 0)
        let mode = try FileManager.default.attributesOfItem(atPath: world.store.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let bytes = try String(contentsOf: world.store, encoding: .utf8)
        for secret in [baseline, Self.number2, "9012", Self.key, Self.secret] { #expect(!bytes.contains(secret)) }
        guard case .records(let records) = EnsureBindings.read(world.store, secret: Self.secret) else {
            Issue.record("the file doesn't verify"); return
        }
        let record = try #require(records[EnsureBindings.slot(baseline, secret: Self.secret)])
        #expect(record.pid == 501 && record.window == 77 && record.left == nil)
        #expect(record.number == EnsureBindings.numberMac(Self.number2, secret: Self.secret))
        // Written whole through a temp file: nothing but the file, its lock and the act lock is left in the folder.
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.dir.path))
                == ["ensure-bindings.json", "ensure-bindings.json.lock", "ensure-bindings.json.act-lock"])
        let act = world.store.appendingPathExtension("act-lock")
        let actMode = try FileManager.default.attributesOfItem(atPath: act.path)[.posixPermissions] as? NSNumber
        let actBytes = try Data(contentsOf: act)
        #expect(actMode?.intValue == 0o600 && actBytes.isEmpty)
    }

    /// Between two calls the file is damaged or removed: the later call is binding lost, presses nothing, and leaves
    /// the file as it found it (never repaired, never rebound).
    @Test func aCorruptOrMissingBindingFileBetweenCallsIsBindingLost() throws {
        let damage: [(String, (URL) throws -> Void)] = [
            ("garbage", { try Data("not json".utf8).write(to: $0) }),
            ("empty", { try Data().write(to: $0) }),
            ("no mac", { try Data("{\"v\":1,\"records\":{}}".utf8).write(to: $0) }),
            ("edited", { url in
                var text = try String(contentsOf: url, encoding: .utf8)
                text = text.replacingOccurrences(of: "\"window\":77", with: "\"window\":78")
                try Data(text.utf8).write(to: url) }),
            ("other key", { url in
                _ = EnsureBindings.write([:], to: url, secret: String(repeating: "0f", count: 32)) }),
            ("removed", { try FileManager.default.removeItem(at: $0) }),
        ]
        for (name, harm) in damage {
            let (world, baseline) = Self.joined(muted: false)
            Self.mutes(world)
            #expect(Self.run(world, Self.args("muted", baseline: baseline)).0 == 0, "\(name)")
            try harm(world.store)
            let before = try? Data(contentsOf: world.store)
            let (code, report, _) = Self.run(world, Self.args("unmuted", baseline: baseline, key: String(repeating: "5d", count: 32)))
            #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue, "\(name)")
            #expect(report.reason == (name == "removed" ? "binding_missing" : "binding_invalid"), "\(name)")
            #expect(world.pressed == ["Mute audio"], "\(name): pressed after the damage")
            #expect((try? Data(contentsOf: world.store)) == before, "\(name): the file was changed")
        }
    }

    @Test func aDamagedFileRefusesANewBaseline() throws {
        let world = World()
        try FileManager.default.createDirectory(at: world.dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: world.store)
        let (code, report, _) = Self.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == HeadlessRead.Exit.usage.rawValue && report.reason == "no_store" && report.baseline == nil)
        #expect(try Data(contentsOf: world.store) == Data("x".utf8))
    }

    /// Once B is bound, a second new meeting window, even inside B's 180 s, is never bound in its place.
    @Test func aBoundBaselineIsNeverRebound() {
        let (world, baseline) = Self.joined(muted: false)
        #expect(Self.run(world, Self.args("unmuted", baseline: baseline)).0 == 0)
        world.windows = [Self.home, Self.meeting(78, muted: false)]
        let (code, report, _) = Self.run(world, Self.args("muted", baseline: baseline))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone" && world.pressed.isEmpty)
    }

    /// The first bind is decided and written while the file's lock is held, so a second call can't decide in between.
    @Test func theFirstBindIsMadeUnderTheLock() {
        let (world, baseline) = Self.joined(muted: true)
        var heldDuringBind: [Bool] = []
        world.onAlive = {
            let fd = open(world.store.appendingPathExtension("lock").path, O_RDWR | O_CREAT, 0o600)
            defer { close(fd) }
            let free = flock(fd, LOCK_EX | LOCK_NB) == 0
            if free { flock(fd, LOCK_UN) }
            heldDuringBind.append(!free)
        }
        #expect(Self.run(world, Self.args("muted", baseline: baseline)).0 == 0)
        #expect(heldDuringBind.first == true)
        // And after the call the lock is free again.
        let fd = open(world.store.appendingPathExtension("lock").path, O_RDWR)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
    }

    /// The first call verified the number; a later call checks it against the record, even where Zoom no longer shows it.
    @Test func aVerifiedNumberIsCheckedAgainstTheRecordLater() {
        let (world, baseline) = Self.joined(muted: false, numberShown: Self.shown2)
        Self.mutes(world)
        #expect(Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number2).0 == 0)
        world.windows = [Self.home, Self.meeting(muted: true)]   // the Meeting ID text is gone
        let wrong = Self.run(world, Self.args("unmuted", baseline: baseline, numberStdin: true, key: String(repeating: "3e", count: 32)),
                             stdin: Self.number)
        #expect(wrong.0 == HeadlessEnsure.Exit.numberMismatch.rawValue && wrong.1.reason == "number_mismatch")
        let right = Self.run(world, Self.args("unmuted", baseline: baseline, numberStdin: true, key: String(repeating: "3f", count: 32)),
                             stdin: Self.number2)
        #expect(right.0 == 0 && right.1.binding == "verified number")
        #expect(world.pressed == ["Mute audio", "Unmute audio"])
    }

    /// A mismatched number on the first call binds nothing: B stays unbound for a right first call.
    @Test func aMismatchedFirstCallBindsNothing() {
        let (world, baseline) = Self.joined(muted: false, numberShown: Self.shown2)
        #expect(Self.run(world, Self.args("muted", baseline: baseline, numberStdin: true), stdin: Self.number).0
                == HeadlessEnsure.Exit.numberMismatch.rawValue)
        guard case .records(let records) = EnsureBindings.read(world.store, secret: Self.secret) else { Issue.record("unread"); return }
        #expect(records[EnsureBindings.slot(baseline, secret: Self.secret)]?.pid == nil)
    }

    @Test func tombstonesOutliveTheBaselineWindowAndBoundRecordsOutliveTime() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        func at(_ age: TimeInterval) -> Int64 { Int64((now.timeIntervalSince1970 - age) * 1000) }
        let records: [String: EnsureBindings.Record] = [
            "left-fresh": .init(at: at(HeadlessEnsure.baselineFresh + 1), pid: 1, started: "1000", window: 7, identity: "i", left: true),
            "left-old": .init(at: at(EnsureBindings.keep + 1), pid: 1, started: "1000", window: 7, identity: "i", left: true),
            "unbound-fresh": .init(at: at(HeadlessEnsure.baselineFresh + 1)),
            "unbound-old": .init(at: at(EnsureBindings.keep + 1)),
            "bound-old-alive": .init(at: at(EnsureBindings.keep * 5), pid: 2, started: "2000", window: 8, identity: "i"),
            "bound-old-dead": .init(at: at(EnsureBindings.keep * 5), pid: 3, started: "3000", window: 9, identity: "i"),
        ]
        #expect(EnsureBindings.keep > HeadlessEnsure.baselineFresh)
        let kept = EnsureBindings.pruned(records, now: now, alive: { $0.pid == 2 && HeadlessEnsure.ms($0.started) == "2000" })
        #expect(Set(kept.keys) == ["left-fresh", "unbound-fresh", "bound-old-alive"])
    }
}
