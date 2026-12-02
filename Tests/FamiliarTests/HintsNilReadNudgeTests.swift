import AppKit
import Foundation
import Testing
@testable import Familiar

/// The just-launched flag loss, live (0.10.25, 12-02): a browser that missed being told someone listens gave no web
/// area at all, so the page read gave nothing (nil), not an empty page. #214 told the browser again only on an empty
/// page, so it never did; the visit stayed silent. Now a read that gives nothing in a held browser that waits to be
/// told is told again too, at the same spacing, and the visit's later reads carry on and show the marks.
@Suite @MainActor
struct HintsNilReadNudgeTests {
    typealias Log = BrowserHoldTests.Log
    typealias N = HintsNudgeTests
    typealias Lamp = ItemNameHintTests

    static let pid = BrowserHoldTests.pid

    private func scene(bundle: String = "com.google.Chrome") -> ScreenContext {
        ScreenContext(appName: "Browser", bundleID: bundle, windowTitle: "Walmart", url: Lamp.urlB, focused: nil, timestamp: Date())
    }

    private var notes: [StickyNote] { [Lamp.titleNote(near: nil)] }

    /// What the reader gives in turn, nil for a read that gave nothing (the last one again once they run out), and the clock.
    final class Pages {
        var pages: [PageSnapshot?]
        var t: TimeInterval = 0
        init(_ pages: [PageSnapshot?]) { self.pages = pages }
        func next() -> PageSnapshot? { pages.count > 1 ? pages.removeFirst() : pages[0] }
    }

    private func hints(_ log: Log, _ pages: Pages, gives pid: pid_t? = HintsNilReadNudgeTests.pid,
                       retries: [TimeInterval] = []) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = retries
        hints.browserHold = BrowserHold(name: "test",
                                        hold: { log.events.append("hold \($0)"); return pid },
                                        release: { log.events.append("release \($0)") },
                                        nudge: { log.events.append("nudge \($0)") })
        hints.now = { Date(timeIntervalSinceReferenceDate: pages.t) }
        hints.reader = { _, notes, reference in
            log.events.append("read")
            guard let page = pages.next() else { return nil }
            return HintsController.reading(notes, page: page, primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    private func again(_ hints: HintsController, at t: TimeInterval, _ pages: Pages) async {
        pages.t = t
        hints.touch()
        hints.read()
        await hints.settle()
    }

    private func nudges(_ log: Log) -> [String] { log.events.filter { $0.hasPrefix("nudge") } }

    // N1: nothing, nothing, then a tree, in a held Chrome: told again once (the second read is under 3 s later).
    @Test func aReadThatGivesNothingInAHeldChromeTellsItAgainOnce() async {
        let log = Log(), pages = Pages([nil, nil, N.tree()])
        let hints = hints(log, pages)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 1, pages)
        await again(hints, at: 3.5, pages)
        #expect(log.reads == 3)
        #expect(nudges(log) == ["nudge \(Self.pid)"])
        #expect(log.holds == 1)   // told again, not held again
        #expect(!hints.marks.isEmpty)
    }

    // N1b: Firefox waits to be told too.
    @Test func aReadThatGivesNothingInAHeldFirefoxTellsItAgain() async {
        let log = Log(), pages = Pages([nil])
        let hints = hints(log, pages)
        hints.arrive(scene(bundle: "org.mozilla.firefox"), notes: notes)
        await hints.settle()
        #expect(nudges(log) == ["nudge \(Self.pid)"])
    }

    // N2: a browser that doesn't wait to be told (Safari): nothing read there is not told again.
    @Test func aReadThatGivesNothingInSafariIsNeverToldAgain() async {
        let log = Log(), pages = Pages([nil])
        let hints = hints(log, pages)
        hints.arrive(scene(bundle: "com.apple.Safari"), notes: notes)
        await hints.settle()
        await again(hints, at: 5, pages)
        #expect(log.reads == 2)
        #expect(nudges(log).isEmpty)
    }

    // N3: nothing held (already on by someone else's say, or no such browser): nothing is told.
    @Test func aReadThatGivesNothingWithNoHoldIsNeverToldAgain() async {
        let log = Log(), pages = Pages([nil])
        let hints = hints(log, pages, gives: nil)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 5, pages)
        #expect(log.reads == 2)
        #expect(nudges(log).isEmpty)
    }

    // N4: the spacing holds for reads that give nothing: told at 0, not at 2.9, told again at 3.
    @Test func readsThatGiveNothingTellAgainAtMostEveryThreeSeconds() async {
        let log = Log(), pages = Pages([nil])
        let hints = hints(log, pages)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 2.9, pages)
        #expect(nudges(log).count == 1)
        await again(hints, at: 3, pages)
        #expect(nudges(log).count == 2)
    }

    // N5: recovery, untouched: a read that gives nothing tells the browser again and the visit still looks again by
    // itself; once the tree comes, two looks agree and the marks show. No touch of the page in between.
    @Test func afterAReadThatGivesNothingTheVisitLooksAgainAndShowsTheMarks() async {
        let log = Log(), pages = Pages([nil, N.tree(), N.tree()])
        let hints = hints(log, pages, retries: [0.02, 0.02, 0.02])
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        #expect(nudges(log) == ["nudge \(Self.pid)"])
        for _ in 0..<100 where hints.marks.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
            await hints.settle()
        }
        #expect(log.reads >= 3)
        #expect(!hints.marks.isEmpty)
        #expect(nudges(log).count == 1)   // the tree came: not told again
    }

    // N6: hints off: the one look that gives nothing never tells again.
    @Test func theOneLookWithHintsOffThatGivesNothingNeverTellsAgain() async {
        let log = Log(), pages = Pages([nil])
        let hints = hints(log, pages)
        hints.enabled = false
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        #expect(log.reads == 1)
        #expect(log.releases == 1)
        #expect(nudges(log).isEmpty)
    }
}
