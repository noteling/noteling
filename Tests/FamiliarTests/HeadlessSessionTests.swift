import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--session` (0.10.45, #301): one browser hold across find, prepare and fire in one process. A real BrowserHolds over
/// a stand-in flag counts every time the browser is told, so "one hold" is what is checked, not what is assumed.
@Suite @MainActor
struct HeadlessSessionTests {
    static let pid: pid_t = 4401
    static let key = HeadlessClickTests.key
    static let find = #"["--find","Add to cart","--json"]"#

    /// A browser seam over a real hold book: `sets` is every flag change, in order.
    @MainActor final class Rig {
        let clock = PageTimingTests.Clock()
        var on: Set<pid_t> = []
        var sets: [Bool] = []
        var settles = 0, reads = 0, waits = 0, pressed = 0
        var pages: [PageSnapshot?]
        var notes: [String] = []
        /// When set, tokens are spent in this real record (the file every process shares), not just allowed.
        var spendFile: URL?
        lazy var book = BrowserHolds(
            flag: BrowserHolds.Flag(isOn: { self.on.contains($0) },
                                    set: { pid, v in self.sets.append(v); if v { self.on.insert(pid) } else { self.on.remove(pid) } }),
            offDelay: 60, now: { self.clock.t }, note: { _ in })

        init(pages: [PageSnapshot?], foreign: Bool = false) {
            self.pages = pages
            if foreign { on = [HeadlessSessionTests.pid] }
        }

        var browser: HeadlessRead.Browser {
            HeadlessRead.Browser(
                trusted: { true },
                app: { _ in NSRunningApplication.current },
                hold: { _ in MainActor.assumeIsolated { self.book.hold(HeadlessSessionTests.pid, name: "test") } },
                nudge: { _ in },
                read: { _ in self.reads += 1; return self.pages[min(self.reads - 1, self.pages.count - 1)] },
                settle: { MainActor.assumeIsolated { self.settles += 1; self.book.settle() } },
                wait: { _ in self.waits += 1 })
        }

        var hands: HeadlessClick.Hands {
            HeadlessClick.Hands(browser: browser, isFront: { _ in true },
                                spend: { key in self.spendFile.map { UsedTokens.spend(key, at: $0) } ?? true },
                                resolve: { _, _ in .pressing { self.pressed += 1; return true } })
        }

        /// Runs a session over `lines`, then EOF (or `tail` in its place). Returns the exit, stdout lines, and waits asked.
        func run(_ lines: [String], tail: HeadlessSession.Next = .eof,
                 limits: HeadlessSession.Limits = .fixed) -> (Int32, [String], [TimeInterval]) {
            var queue = lines.map(HeadlessSession.Next.line) + [tail]
            var asked: [TimeInterval] = []
            var out: [String] = []
            let code = HeadlessSession.run(hands: hands, limits: limits, next: { wait in
                asked.append(wait)
                return queue.isEmpty ? .eof : queue.removeFirst()
            }, now: { self.clock.t }, print: { out.append($0) }, note: { self.notes.append($0) })
            return (code, out, asked)
        }
    }

    static func json(_ args: [String]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: args), encoding: .utf8)!
    }

    static func exit(of line: String) -> Int? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["exit"] as? Int
    }

    // MARK: - 1. One hold across find, prepare and fire

    @Test func findPrepareFireTurnTheBrowserOnOnceAndOffOnce() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let tokens = (HeadlessClickTests.prepare(HeadlessClickTests.shop()).page_token!,
                      HeadlessClickTests.prepare(HeadlessClickTests.shop()).hit_token!)
        let (code, out, _) = rig.run([
            Self.find,
            Self.json(["--click", "Add to cart", "--prepare", "--json", "--token", Self.key]),
            Self.json(["--click", "Add to cart", "--fire", "--json", "--token", Self.key,
                       "--expect", tokens.0 + "," + tokens.1, "--named-approval", "Add to cart", "--require-front"]),
        ])
        #expect(code == 0)
        #expect(out.count == 3)
        #expect(out.map(Self.exit) == [0, 0, 0])
        #expect(rig.sets == [true, false], "flag changes: \(rig.sets)")
        #expect(rig.settles == 1)
        #expect(rig.pressed == 1)
        #expect(rig.on.isEmpty)
    }

    // MARK: - 2. A browser someone else turned on stays on

    @Test func aForeignHoldIsNeverTurnedOff() {
        let rig = Rig(pages: [HeadlessClickTests.shop()], foreign: true)
        let (code, out, _) = rig.run([Self.find, Self.find])
        #expect(code == 0 && out.count == 2)
        #expect(rig.sets.isEmpty, "flag changes: \(rig.sets)")
        #expect(rig.on == [Self.pid])
    }

    // MARK: - 3. Every way out settles once; exits

    @Test func eofExitsZeroAndSettlesOnce() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([Self.find])
        #expect(code == 0 && out.count == 1 && rig.settles == 1 && rig.sets == [true, false])
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=eof commands=1") }, "\(rig.notes)")
    }

    @Test func anEmptySessionStillSettlesOnceAndExitsZero() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([])
        #expect(code == 0 && out.isEmpty && rig.settles == 1 && rig.sets.isEmpty)
    }

    @Test func aBadLineFailsOnlyItselfAndTheProcessStillExitsZero() {
        let rig = Rig(pages: [HeadlessClickTests.shop(), HeadlessReadTests.empty])
        let (code, out, _) = rig.run(["not json", Self.find, #"["--find","Checkout","--json"]"#, "[]", #"[1,2]"#])
        #expect(code == 0)
        #expect(out.count == 5)
        #expect(out.map(Self.exit) == [2, 0, 1, 2, 2])
        #expect(rig.settles == 1)
    }

    @Test func aLineWithANonStringElementIsRefusedEvenIfTheStringsAloneWouldRun() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([#"["--find","Add to cart","--json",3]"#])
        #expect(code == 0)
        #expect(out.map(Self.exit) == [2])
        #expect(rig.reads == 0, "the mixed line read nothing")
    }

    @Test func ensureIsRefusedForItsStdinEvenBesideASessionCommand() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([Self.json(["--ensure", "audio", "--find", "Add to cart", "--json"])])
        #expect(code == 0)
        #expect(out.map(Self.exit) == [2])
        #expect(out.first?.contains("--ensure") == true, "\(out)")
        #expect(rig.reads == 0, "the refused line read nothing")
    }

    @Test func idleEndsWithTheBoundExitAndSettlesOnce() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, asked) = rig.run([Self.find], tail: .timeout)
        #expect(code == HeadlessSession.boundExit)
        #expect(out.count == 1, "stdout keeps one line per command, no trailer")
        #expect(rig.settles == 1 && rig.sets == [true, false])
        #expect(asked.allSatisfy { $0 <= 30 && $0 > 0 })
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=idle") }, "\(rig.notes)")
    }

    @Test func theTotalBoundEndsTheSessionWithoutRunningALateLine() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        var out: [String] = []
        var asked: [TimeInterval] = []
        let code = HeadlessSession.run(hands: rig.hands, limits: .init(idle: 30, total: 1.0, commands: 50), next: { wait in
            asked.append(wait)
            rig.clock.t += 0.6
            return .line(Self.find)
        }, now: { rig.clock.t }, print: { out.append($0) }, note: { rig.notes.append($0) })
        #expect(code == HeadlessSession.boundExit)
        #expect(out.count == 1)
        #expect(rig.settles == 1)
        #expect(asked.first == 1.0, "the first wait is capped by what is left of the total")
        #expect(asked.count == 2 && asked[1] < 1.0)
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=total") }, "\(rig.notes)")
    }

    @Test func aWaitThatRunsPastTheTotalEndsWithReasonTotalNotIdle() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        var out: [String] = []
        var first = true
        let code = HeadlessSession.run(hands: rig.hands, limits: .init(idle: 30, total: 1.0, commands: 50), next: { wait in
            if first { first = false; return .line(Self.find) }
            rig.clock.t += wait
            return .timeout
        }, now: { rig.clock.t }, print: { out.append($0) }, note: { rig.notes.append($0) })
        #expect(code == HeadlessSession.boundExit && out.count == 1 && rig.settles == 1)
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=total") }, "\(rig.notes)")
        #expect(!rig.notes.contains { $0.hasPrefix("session end reason=idle") }, "\(rig.notes)")
    }

    @Test func theCommandBoundEndsOnTheLineAfterTheLast() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([Self.find, Self.find, Self.find], limits: .init(idle: 30, total: 120, commands: 2))
        #expect(code == HeadlessSession.boundExit && out.count == 2 && rig.settles == 1 && rig.reads == 2)
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=count") }, "\(rig.notes)")
        let exact = Rig(pages: [HeadlessClickTests.shop()])
        let (code2, out2, _) = exact.run([Self.find, Self.find], limits: .init(idle: 30, total: 120, commands: 2))
        #expect(code2 == 0 && out2.count == 2, "exactly the limit, then EOF, is a normal end")
    }

    @Test func aSignalEndSettlesOnceWithTheBoundExit() {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        _ = rig.browser.hold(NSRunningApplication.current)
        let code = HeadlessSession.end("signal", commands: 3, browser: rig.browser, note: { rig.notes.append($0) })
        #expect(code == HeadlessSession.boundExit)
        #expect(rig.settles == 1 && rig.sets == [true, false])
        #expect(rig.notes.contains { $0.hasPrefix("session end reason=signal commands=3") }, "\(rig.notes)")
    }

    @Test func theBoundExitIsOneNoOtherExitUses() {
        let used: [Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]
        #expect(!used.contains(HeadlessSession.boundExit))
        #expect(HeadlessSession.Limits.fixed.idle == 30 && HeadlessSession.Limits.fixed.total == 120
                && HeadlessSession.Limits.fixed.commands == 50)
    }

    // MARK: - 4. Retries under a hold

    @Test func anEmptyReadUnderAnOwnedNestedHoldStillGetsTimeToBuild() {
        let rig = Rig(pages: [HeadlessClickTests.shop(), HeadlessReadTests.empty, HeadlessReadTests.empty, HeadlessClickTests.shop()])
        let (code, out, _) = rig.run([Self.find, Self.find])
        #expect(code == 0 && out.map(Self.exit) == [0, 0])
        #expect(rig.waits == 2 && rig.reads == 4)
        #expect(rig.sets == [true, false])
    }

    @Test func aForeignHoldIsStillReadOnce() {
        let rig = Rig(pages: [HeadlessClickTests.shop(), HeadlessReadTests.empty, HeadlessClickTests.shop()], foreign: true)
        let (code, out, _) = rig.run([Self.find, Self.find])
        #expect(code == 0 && out.map(Self.exit) == [0, 1])
        #expect(rig.waits == 0 && rig.reads == 2)
    }

    // MARK: - 5. Each line is the single call's JSON, byte for byte

    @Test(arguments: [
        ["--find", "Add to cart", "--json"],
        ["--find", "Checkout", "--json"],
        ["--read-page", "--json"],
        ["--click", "Add to cart", "--prepare", "--json", "--token", HeadlessClickTests.key],
        ["--click", "--prepare", "--json", "--token", HeadlessClickTests.key],
    ])
    func eachLineIsWhatTheSingleCallPrints(args: [String]) {
        let single = Rig(pages: [HeadlessClickTests.shop()])
        var alone: [String] = []
        let code: Int32 = args.contains("--click")
            ? HeadlessClick.run(args, hands: single.hands) { alone.append($0) }
            : HeadlessRead.run(args, browser: single.browser) { alone.append($0) }
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (sessionCode, out, _) = rig.run([Self.json(args)])
        #expect(sessionCode == 0)
        #expect(out == alone)
        #expect(out.first.flatMap(Self.exit).map(Int32.init) == code)
    }

    // MARK: - F1. stdin is the command channel

    @Test(arguments: [
        ["--ensure", "muted", "--profile", "zoom", "--json"],
        ["--session"],
        ["--find", "Add to cart", "--json", "--number-stdin"],
        ["--type", "--text-stdin", "--role", "text field", "--json", "--token", HeadlessClickTests.key, "--prepare"],
        ["--read-page"],
        ["--selftest"],
    ])
    func whatCouldReadStdinOrIsNotASessionCommandIsRefusedOnItsLine(args: [String]) {
        let rig = Rig(pages: [HeadlessClickTests.shop()])
        let (code, out, asked) = rig.run([Self.json(args), Self.find])
        #expect(code == 0)
        #expect(out.count == 2)
        #expect(out.map(Self.exit) == [2, 0])
        #expect(rig.reads == 1, "the refused line read nothing")
        #expect(asked.count == 3, "stdin is read only by the session: two lines, then EOF")
    }

    // MARK: - Tokens stay page-derived: a session's prepare and a one-shot's are the same token, spent in one record
    static func tokens(_ line: String) -> (String, String)? {
        guard let r = try? JSONDecoder().decode(HeadlessClick.Report.self, from: Data(line.utf8)),
              let p = r.page_token, let h = r.hit_token else { return nil }
        return (p, h)
    }

    static func fire(_ t: (String, String)) -> [String] {
        ["--click", "Add to cart", "--fire", "--json", "--token", key, "--expect", t.0 + "," + t.1,
         "--named-approval", "Add to cart", "--require-front"]
    }

    static func used() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("click-used-\(UUID().uuidString)/click-used.json")
    }

    @Test func aTokenPreparedInASessionFiresInAOneShotAndOnlyOnce() throws {
        let file = Self.used()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let session = Rig(pages: [HeadlessClickTests.shop()])
        session.spendFile = file
        let (_, prepared, _) = session.run([Self.json(HeadlessClickTests.prepareArgs)])
        let t = try #require(Self.tokens(prepared[0]))
        var alone: [String] = []
        let oneShot = Rig(pages: [HeadlessClickTests.shop()])
        oneShot.spendFile = file
        let prep = try #require(Self.tokens({ var o: [String] = []
            _ = HeadlessClick.run(HeadlessClickTests.prepareArgs, hands: oneShot.hands) { o.append($0) }; return o[0] }()))
        #expect(prep == t, "the same page gives the same tokens in or out of a session")
        #expect(HeadlessClick.run(Self.fire(t), hands: oneShot.hands) { alone.append($0) } == 0)
        #expect(oneShot.pressed == 1)
        let (_, again, _) = session.run([Self.json(Self.fire(t))])
        #expect(again.map(Self.exit) == [6] && again[0].contains("token_used"), "\(again)")
        #expect(session.pressed == 0)
    }

    @Test func aTokenPreparedInAOneShotFiresInASessionAndOnlyOnce() throws {
        let file = Self.used()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let oneShot = Rig(pages: [HeadlessClickTests.shop()])
        oneShot.spendFile = file
        var o: [String] = []
        #expect(HeadlessClick.run(HeadlessClickTests.prepareArgs, hands: oneShot.hands) { o.append($0) } == 0)
        let t = try #require(Self.tokens(o[0]))
        let session = Rig(pages: [HeadlessClickTests.shop()])
        session.spendFile = file
        let (code, out, _) = session.run([Self.json(Self.fire(t)), Self.json(Self.fire(t))])
        #expect(code == 0 && out.map(Self.exit) == [0, 6], "\(out)")
        #expect(session.pressed == 1, "a second fire in the same session is refused as used")
        var late: [String] = []
        #expect(HeadlessClick.run(Self.fire(t), hands: oneShot.hands) { late.append($0) } == 6)
        #expect(oneShot.pressed == 0 && late[0].contains("token_used"))
    }

    // MARK: - Framing: one whole JSON object per line, nothing partial on a cut
    @Test func everyStdoutLineOfAMixedSessionIsOneJSONObject() {
        let rig = Rig(pages: [HeadlessClickTests.shop(), HeadlessReadTests.empty])
        let lines = ["not json", Self.find, Self.json(["--ensure", "audio"]), "[]", #"["--find","Checkout","--json"]"#,
                     Self.json(["--read-page"]), Self.json(["--session"])]
        let (code, out, _) = rig.run(lines)
        #expect(code == 0)
        #expect(out.count == lines.count, "one stdout item per stdin line, in order")
        for item in out {
            #expect(!item.contains("\n"), "\(item)")
            #expect((try? JSONSerialization.jsonObject(with: Data(item.utf8))) is [String: Any], "\(item)")
        }
        #expect(out.map(Self.exit) == [2, 0, 2, 2, 1, 2, 2])
    }

    @Test nonisolated func outWritesEachLineWholeWithItsNewlineAndNothingAfterClose() {
        let box = Chunks()
        let out = HeadlessSession.Out(write: { box.add($0) })
        out.say(#"{"ok":true}"#)
        out.say(#"{"ok":false}"#)
        out.close()
        out.say(#"{"late":true}"#)
        #expect(box.all == [Data("{\"ok\":true}\n".utf8), Data("{\"ok\":false}\n".utf8)])
    }

    @Test nonisolated func closeWaitsForALineBeingWrittenSoACutNeverSplitsIt() {
        let box = Chunks()
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), closed = DispatchSemaphore(value: 0)
        let out = HeadlessSession.Out(write: { data in
            box.mark("begin"); started.signal(); release.wait(); box.add(data); box.mark("end")
        })
        Thread.detachNewThread { out.say(#"{"ok":true}"#) }
        started.wait()
        Thread.detachNewThread { out.close(); box.mark("closed"); closed.signal() }
        #expect(closed.wait(timeout: .now() + 0.2) == .timedOut, "close must wait for the line in flight")
        release.signal()
        #expect(closed.wait(timeout: .now() + 5) == .success)
        #expect(box.marks == ["begin", "end", "closed"])
        #expect(box.all == [Data("{\"ok\":true}\n".utf8)])
    }

    final class Chunks: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [Data] = [], events: [String] = []
        func add(_ d: Data) { lock.lock(); chunks.append(d); lock.unlock() }
        func mark(_ m: String) { lock.lock(); events.append(m); lock.unlock() }
        var all: [Data] { lock.lock(); defer { lock.unlock() }; return chunks }
        var marks: [String] { lock.lock(); defer { lock.unlock() }; return events }
    }
}
