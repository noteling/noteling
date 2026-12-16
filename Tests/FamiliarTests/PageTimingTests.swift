import AppKit
import Foundation
import Testing
@testable import Familiar

/// 0.10.42: where a command-line page read's time goes. Vesper's page40 profile left ~1.67 s of the 2.4 s median inside
/// the hold but outside the final read, with nothing to say what it was. Now the command line logs each read attempt,
/// each real flag transition (apart from a nested or re-taken hold, which also return true), the on->off span and a
/// pre-settle mark, and `--type`'s `readback_ms` is measured, not polls x 50.
@Suite @MainActor
struct PageTimingTests {
    typealias R = ReadPageCommandTests
    static let pid: pid_t = 4244

    /// A clock that moves only when told: the fake flag, read and wait move it as the real ones take time.
    final class Clock { var t: TimeInterval = 1.0 }

    final class Fake {
        let clock: Clock
        var on: Set<pid_t> = []
        init(_ clock: Clock) { self.clock = clock }
        var flag: BrowserHolds.Flag {
            BrowserHolds.Flag(isOn: { self.on.contains($0) },
                              set: { pid, v in self.clock.t += 0.002; if v { self.on.insert(pid) } else { self.on.remove(pid) } })
        }
    }

    // MARK: - Which hold it was

    @Test func holdSaysWhichCaseItWas() {
        let clock = Clock(), fake = Fake(clock)
        let book = BrowserHolds(flag: fake.flag, offDelay: 60, now: { clock.t }, note: { _ in })
        #expect(book.take(Self.pid, name: "test") == .turnedOn)
        #expect(book.take(Self.pid, name: "test") == .nested)
        book.release(Self.pid); book.release(Self.pid)   // now going off, not yet off
        #expect(book.take(Self.pid, name: "test") == .reacquired)
        fake.on.insert(Self.pid + 1)
        #expect(book.take(Self.pid + 1, name: "other") == .foreign)
        book.settle()
    }

    @Test func onlyARealTransitionIsLoggedAsOneAndTheSpanRunsUntilOffReturns() {
        let clock = Clock(), fake = Fake(clock)
        var lines: [String] = []
        let book = BrowserHolds(flag: fake.flag, offDelay: 60, now: { clock.t }, note: { lines.append($0) })
        _ = book.hold(Self.pid, name: "test")
        _ = book.hold(Self.pid, name: "test")
        clock.t = 3.5
        book.settle()
        #expect(lines == ["hold pid=4244 took=on set_ms=2",
                          "hold pid=4244 took=nested",
                          "flag off pid=4244 set_ms=2 span_ms=2502"])
    }

    @Test func aBrowserAlreadyOnIsLoggedAsForeignAndNeverGetsAnOffLine() {
        let clock = Clock(), fake = Fake(clock)
        fake.on = [Self.pid]
        var lines: [String] = []
        let book = BrowserHolds(flag: fake.flag, offDelay: 60, now: { clock.t }, note: { lines.append($0) })
        #expect(book.hold(Self.pid, name: "test") == false)
        book.settle()
        #expect(lines == ["hold pid=4244 took=foreign"])
    }

    // MARK: - Each read attempt

    private func browser(_ clock: Clock, fresh: Bool, pages: [PageSnapshot?], lines: @escaping (String) -> Void) -> ReadPageCommand.Browser {
        var b = R.browser(R.Told(), fresh: fresh, pages: pages)
        let read = b.read
        b.read = { app in clock.t += 0.1; return read(app) }
        b.wait = { clock.t += $0 }
        b.now = { clock.t }
        b.note = lines
        return b
    }

    @Test func aFreshHoldLogsEveryAttemptAndTheTotal() {
        let clock = Clock()
        var lines: [String] = []
        var shop = R.shop; shop.walks = 3
        let b = browser(clock, fresh: true, pages: [R.empty, R.empty, shop], lines: { lines.append($0) })
        let held = ReadPageCommand.readHeld(NSRunningApplication.current, with: b)
        #expect(held.fresh && held.page?.elements.count == 2)
        #expect(lines == ["attempt n=1 fresh=true at_ms=0 read_ms=100 walks=1 elements=0",
                          "attempt n=2 fresh=true at_ms=600 read_ms=100 walks=1 elements=0",
                          "attempt n=3 fresh=true at_ms=1200 read_ms=100 walks=3 elements=2",
                          "read fresh=true attempts=3 total_ms=1300"])
    }

    @Test func aHeldAlreadyReadIsOneAttempt() {
        let clock = Clock()
        var lines: [String] = []
        let b = browser(clock, fresh: false, pages: [R.empty], lines: { lines.append($0) })
        _ = ReadPageCommand.readHeld(NSRunningApplication.current, with: b)
        #expect(lines == ["attempt n=1 fresh=false at_ms=0 read_ms=100 walks=1 elements=0",
                          "read fresh=false attempts=1 total_ms=100"])
    }

    @Test func noPageIsLoggedAsNone() {
        let clock = Clock()
        var lines: [String] = []
        let b = browser(clock, fresh: false, pages: [nil], lines: { lines.append($0) })
        _ = ReadPageCommand.readHeld(NSRunningApplication.current, with: b)
        #expect(lines.first == "attempt n=1 fresh=false at_ms=0 read_ms=100 page=none")
    }

    // MARK: - --type's read-back, measured

    @Test func readBackMsIsMeasuredTimeIncludingTheReadsThemselves() {
        let clock = Clock()
        var reads = 0
        let r = LiveType.settles("hello", read: { reads += 1; clock.t += 0.02; return reads < 4 ? "" : "hello" },
                                 wait: { clock.t += $0 }, now: { clock.t })
        // after the first read: 3 x (50 ms wait + 20 ms read)
        #expect(r == LiveType.ReadBack(matched: true, first: false, polls: 3, waitedMs: 210))
    }

    @Test func readBackThatNeverMatchesReportsTheWholeMeasuredWait() {
        let clock = Clock()
        let r = LiveType.settles("hello", read: { clock.t += 0.02; return "hell" }, wait: { clock.t += $0 }, now: { clock.t })
        #expect(!r.matched && r.polls == 20 && r.waitedMs == 1400)
    }
}
