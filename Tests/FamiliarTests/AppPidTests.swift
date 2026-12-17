import AppKit
import Foundation
import Testing
@testable import Familiar

/// Issue #281: a headless `--app` command never picks one of two same-bundle copies by itself (it could be the user's
/// own), `--pid` names the copy, and every `--app` result says which pid it bound to.
@Suite @MainActor
struct AppPidTests {
    typealias C = RunningApp.Candidate
    static let me = ProcessInfo.processInfo.processIdentifier
    static let other: pid_t = 99_991
    static let key = HeadlessClickTests.key
    static let app = ["--app", "com.google.Chrome"]

    /// `candidates` nil: a stand-in that lists nothing, so the copy comes from `app` as before #281.
    static func hands(_ candidates: [C]?, told: HeadlessReadTests.Told = .init()) -> HeadlessClick.Hands {
        var browser = HeadlessReadTests.browser(told, pages: [HeadlessClickTests.shop()])
        if let candidates { browser.candidates = { _ in candidates } }
        browser.copy = { $0 == me ? NSRunningApplication.current : nil }
        return HeadlessClick.Hands(browser: browser, isFront: { _ in true }, spend: { _ in true },
                                   resolve: { _, _ in .pressing { Issue.record("pressed"); return false } })
    }

    static func object(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) ?? [:]
    }

    /// Every headless command that takes `--app`, as a prepare (nothing is spent or pressed).
    static let commands: [[String]] = [
        ["--find", "Add to cart", "--json"],
        ["--read-page", "--json"],
        ["--click", "Add to cart", "--prepare", "--json", "--token", key],
        ["--click-at", "20,20", "--prepare", "--json", "--token", key],
        ["--type", "milk", "--into", "Add to cart", "--prepare", "--json", "--token", key],
    ]

    static func run(_ args: [String], _ hands: HeadlessClick.Hands) -> (Int32, [String: Any], HeadlessReadTests.Told?) {
        var out: [String] = []
        let code: Int32
        switch args[0] {
        case "--click": code = HeadlessClick.run(args, hands: hands) { out.append($0) }
        case "--click-at": code = HeadlessClick.runAt(args, hands: hands) { out.append($0) }
        case "--type": code = HeadlessClick.runType(args, hands: hands) { out.append($0) }
        default: code = HeadlessRead.run(args, browser: hands.browser) { out.append($0) }
        }
        #expect(out.count == 1, "\(args[0]) printed \(out.count) lines")
        return (code, object(out.first ?? ""), nil)
    }

    @Test(arguments: commands)
    func twoCopiesAndNoPidRefuseWithTwelveAndThePids(args: [String]) {
        let told = HeadlessReadTests.Told()
        let (code, json, _) = Self.run(args + Self.app, Self.hands([C(pid: Self.other, policy: .regular), C(pid: Self.me, policy: .regular)], told: told))
        #expect(code == 12)
        #expect(json["reason"] as? String == "app_ambiguous")
        #expect(json["pids"] as? [Int] == [Int(min(Self.me, Self.other)), Int(max(Self.me, Self.other))])
        #expect(told.reads == 0 && told.windowReads == 0 && told.holds == 0, "nothing is read from either copy")
        #expect(told.settles == 1)
    }

    @Test(arguments: commands)
    func aPidPicksThatCopyAndIsReported(args: [String]) {
        let (code, json, _) = Self.run(args + Self.app + ["--pid", String(Self.me)],
                                       Self.hands([C(pid: Self.other, policy: .regular), C(pid: Self.me, policy: .regular)]))
        #expect(code != 12 && code != 2, "exit \(code)")
        #expect(json["pid"] as? Int == Int(Self.me))
    }

    @Test(arguments: commands)
    func oneCopyBehavesAsBeforePlusItsPid(args: [String]) {
        // "Before": nothing listed, so the copy comes from the old seam (`app`), as every test before #281 had it.
        let before = Self.run(args + Self.app, Self.hands(nil))
        let (code, json, _) = Self.run(args + Self.app, Self.hands([C(pid: Self.me, policy: .regular)]))
        #expect(code == before.0, "exit \(code), before \(before.0)")
        #expect(json["reason"] as? String == before.1["reason"] as? String)
        #expect(json["pid"] as? Int == Int(Self.me))
        #expect(json["pids"] == nil)
    }

    @Test(arguments: commands)
    func aPidOfAnotherAppIsAMismatch(args: [String]) {
        let (code, json, _) = Self.run(args + Self.app + ["--pid", "4242"], Self.hands([C(pid: Self.me, policy: .regular)]))
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(json["reason"] as? String == "pid_mismatch")
    }

    @Test(arguments: commands)
    func aBackgroundOnlyPidIsAMismatch(args: [String]) {
        let (code, json, _) = Self.run(args + Self.app + ["--pid", String(Self.other)],
                                       Self.hands([C(pid: Self.me, policy: .regular), C(pid: Self.other, policy: .prohibited)]))
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(json["reason"] as? String == "pid_mismatch")
    }

    /// Codex's seam reads the reason, never the exit code alone: exit 12 is also `--ensure audio`'s success and exit 2
    /// any usage mistake. So both refusals say ok:false, name their case and say nothing was pressed, on every command.
    @Test(arguments: commands)
    func bothRefusalsSayNotOkTheirReasonAndNothingPressed(args: [String]) {
        let ambiguous = Self.run(args + Self.app, Self.hands([C(pid: Self.other, policy: .regular), C(pid: Self.me, policy: .regular)])).1
        let mismatch = Self.run(args + Self.app + ["--pid", "4242"], Self.hands([C(pid: Self.me, policy: .regular)])).1
        let background = Self.run(args + Self.app + ["--pid", String(Self.other)],
                                  Self.hands([C(pid: Self.me, policy: .regular), C(pid: Self.other, policy: .prohibited)])).1
        for (json, reason) in [(ambiguous, "app_ambiguous"), (mismatch, "pid_mismatch"), (background, "pid_mismatch")] {
            #expect(json["ok"] as? Bool == false, "\(reason)")
            #expect(json["reason"] as? String == reason)
            #expect(json["pressed"] as? Bool == false, "\(reason) must say pressed:false")
        }
        #expect(ambiguous["pids"] as? [Int] == [Int(min(Self.me, Self.other)), Int(max(Self.me, Self.other))])
        #expect(mismatch["pids"] == nil && background["pids"] == nil)
    }

    @Test(arguments: commands)
    func aPidWithoutAppIsRefused(args: [String]) {
        let told = HeadlessReadTests.Told()
        let (code, json, _) = Self.run(args + ["--pid", String(Self.me)], Self.hands([C(pid: Self.me, policy: .regular)], told: told))
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(json["pid"] == nil)
        #expect(told.reads == 0)
    }

    @Test(arguments: [["--pid"], ["--pid", "abc"], ["--pid", "0"], ["--pid", "-5"]])
    func aPidThatIsNotAProcessIdIsAUsageMistake(extra: [String]) {
        let (code, json, _) = Self.run(["--find", "Add to cart", "--json"] + Self.app + extra, Self.hands([C(pid: Self.me, policy: .regular)]))
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(json["reason"] == nil, "a usage mistake, not a pid that was looked for")
    }

    /// Only background copies running: nothing a person could use, so nothing is read (never the old front choice).
    @Test(arguments: commands)
    func onlyBackgroundCopiesReadNothing(args: [String]) {
        let told = HeadlessReadTests.Told()
        let (code, json, _) = Self.run(args + Self.app, Self.hands([C(pid: Self.other, policy: .prohibited)], told: told))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(json["pid"] == nil)
        #expect(told.reads == 0 && told.holds == 0)
    }

    /// The copy `--pid` named quit between the listing and the read: nothing is read and no pid is claimed.
    @Test(arguments: commands)
    func aCopyThatQuitIsNotClaimed(args: [String]) {
        let (code, json, _) = Self.run(args + Self.app + ["--pid", String(Self.other)],
                                       Self.hands([C(pid: Self.me, policy: .regular), C(pid: Self.other, policy: .regular)]))
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(json["pid"] == nil)
    }

    /// The live browser lists every copy, so the refusal happens for real and not only in these stand-ins.
    @Test func theLiveBrowserListsCopies() {
        #expect(ReadPageCommand.Browser.live.candidates != nil)
    }

    /// Without `--app` the browser nearest the front is read as before, and no pid is claimed for it.
    @Test func noAppReadsTheFrontBrowserWithNoPid() {
        let (code, json, _) = Self.run(["--find", "Add to cart", "--json"], Self.hands([C(pid: Self.me, policy: .regular), C(pid: Self.other, policy: .regular)]))
        #expect(code == 0)
        #expect(json["pid"] == nil)
    }

    /// In a session each line resolves on its own and carries its pid.
    @Test func aSessionLineCarriesItsPidAndAnAmbiguousLineIsRefusedAlone() {
        var candidates = [C(pid: Self.me, policy: .regular)]
        var hands = Self.hands(nil)
        hands.browser.candidates = { _ in candidates }
        var out: [String] = []
        var lines = [["--find", "Add to cart", "--json"] + Self.app, ["--find", "Add to cart", "--json"] + Self.app]
            .map { HeadlessSessionTests.json($0) }
        _ = HeadlessSession.run(hands: hands, next: { _ in
            guard !lines.isEmpty else { return .eof }
            if lines.count == 1 { candidates.append(C(pid: Self.other, policy: .regular)) }
            return .line(lines.removeFirst())
        }, now: { 0 }, print: { out.append($0) }, note: { _ in })
        #expect(out.count >= 2)
        #expect(Self.object(out[0])["pid"] as? Int == Int(Self.me))
        #expect(Self.object(out[1])["exit"] as? Int == 12)
    }
}
