import AppKit
import Foundation
import Testing
@testable import Familiar

/// The just-launched flag loss (12-02): Chrome may miss the one "someone listens" Noteling sends as it holds it, and
/// then builds no tree for the page. Hints held it once and never told it again, so the page stayed dark for the
/// whole visit. Now a read that finds no tree in a held browser tells it again, at most every 3 s.
@Suite @MainActor
struct HintsNudgeTests {
    typealias Lamp = ItemNameHintTests
    typealias S = ScrolledGuessTests
    typealias Log = BrowserHoldTests.Log

    static let pid = BrowserHoldTests.pid

    /// A page that built no tree: no element at all.
    static func treeless(bundle: String = "com.google.Chrome") -> PageSnapshot {
        var page = Lamp.page(Lamp.urlB, [])
        page.bundleID = bundle
        return page
    }

    static func tree() -> PageSnapshot {
        var page = S.pageB()
        page.documents = [PageDocument(url: Lamp.urlB, frame: Lamp.window)]
        return page
    }

    private func scene(bundle: String = "com.google.Chrome") -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: bundle, windowTitle: "Walmart", url: Lamp.urlB, focused: nil, timestamp: Date())
    }

    private var notes: [StickyNote] { [Lamp.titleNote(near: nil)] }

    /// What the reader gives in turn (the last one again once they run out), and the clock.
    final class Page {
        var pages: [PageSnapshot]
        var t: TimeInterval = 0
        init(_ pages: [PageSnapshot]) { self.pages = pages }
        func next() -> PageSnapshot { pages.count > 1 ? pages.removeFirst() : pages[0] }
    }

    private func hints(_ log: Log, _ page: Page, gives pid: pid_t? = HintsNudgeTests.pid) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = []
        hints.browserHold = BrowserHold(name: "test",
                                        hold: { log.events.append("hold \($0)"); return pid },
                                        release: { log.events.append("release \($0)") },
                                        nudge: { log.events.append("nudge \($0)") })
        hints.now = { Date(timeIntervalSinceReferenceDate: page.t) }
        hints.reader = { _, notes, reference in
            log.events.append("read")
            return HintsController.reading(notes, page: page.next(), primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    private func again(_ hints: HintsController, at t: TimeInterval, _ page: Page) async {
        page.t = t
        hints.touch()
        hints.read()
        await hints.settle()
    }

    private func nudges(_ log: Log) -> [String] { log.events.filter { $0.hasPrefix("nudge") } }

    // T1: no tree, no tree, then a tree: the held browser is told again once (the second read is under 3 s later).
    @Test func aHeldBrowserWithNoTreeIsToldAgainOnce() async {
        let log = Log(), page = Page([Self.treeless(), Self.treeless(), Self.tree()])
        let hints = hints(log, page)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 1, page)
        await again(hints, at: 3.5, page)
        #expect(log.reads == 3)
        #expect(nudges(log) == ["nudge \(Self.pid)"])
        #expect(log.holds == 1)   // told again, not held again
        #expect(!hints.marks.isEmpty)
    }

    /// T1b: the spacing: told at 0, not at 2.9, told again at 3.
    @Test func toldAgainAtMostEveryThreeSeconds() async {
        let log = Log(), page = Page([Self.treeless()])
        let hints = hints(log, page)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 2.9, page)
        #expect(nudges(log).count == 1)
        await again(hints, at: 3, page)
        #expect(nudges(log).count == 2)
    }

    // T2: a page with its tree: never told again.
    @Test func aPageWithItsTreeIsNeverToldAgain() async {
        let log = Log(), page = Page([Self.tree()])
        let hints = hints(log, page)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 5, page)
        #expect(log.reads == 2)
        #expect(nudges(log).isEmpty)
    }

    // T3: nothing held (already on by someone else, or no such browser): nothing is told.
    @Test func aBrowserNotHeldIsNeverToldAgain() async {
        let log = Log(), page = Page([Self.treeless()])
        let hints = hints(log, page, gives: nil)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        await again(hints, at: 5, page)
        #expect(log.reads == 2)
        #expect(nudges(log).isEmpty)
    }

    // T4: a browser that doesn't wait to be told (Safari): an empty page there is just empty.
    @Test func safarisEmptyPageIsNotTreeless() async {
        let log = Log(), page = Page([Self.treeless(bundle: "com.apple.Safari")])
        let hints = hints(log, page)
        hints.arrive(scene(bundle: "com.apple.Safari"), notes: notes)
        await hints.settle()
        await again(hints, at: 5, page)
        #expect(log.reads == 2)
        #expect(nudges(log).isEmpty)
    }

    @Test func theReadingSaysTreelessOnlyForABrowserThatWaitsAndAnEmptyPage() {
        #expect(HintsController.reading(notes, page: Self.treeless(), primaryMaxY: 1_000).0.treeless)
        #expect(HintsController.reading(notes, page: Self.treeless(bundle: "org.mozilla.firefox"), primaryMaxY: 1_000).0.treeless)
        #expect(!HintsController.reading(notes, page: Self.treeless(bundle: "com.apple.Safari"), primaryMaxY: 1_000).0.treeless)
        #expect(!HintsController.reading(notes, page: Self.tree(), primaryMaxY: 1_000).0.treeless)
    }

    // T5: hints off: the one look for the glance holds, reads once, lets go; it never tells again.
    @Test func theOneLookWithHintsOffNeverTellsAgain() async {
        let log = Log(), page = Page([Self.treeless()])
        let hints = hints(log, page)
        hints.enabled = false
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        #expect(log.reads == 1)
        #expect(log.releases == 1)
        #expect(nudges(log).isEmpty)
    }

    @Test func byDefaultNothingIsToldAgain() {
        // The default seam reaches no browser; this only has to not crash and not be the live one.
        BrowserHold.none.nudge(Self.pid)
        #expect(BrowserHold.none.name == "none")
    }
}

/// T6: told again only a browser held here: never one already on by someone else's say, one going off, or one never held.
@Suite @MainActor
struct BrowserHoldsNudgeTests {
    typealias Fake = BrowserHoldsTests.Fake
    static let pid = BrowserHoldsTests.pid

    @Test func aHeldBrowserIsToldOnAgain() {
        let fake = Fake()
        let book = BrowserHolds(flag: fake.flag, offDelay: 60)
        #expect(book.hold(Self.pid, name: "test"))
        book.nudge(Self.pid)
        #expect(fake.sets == ["\(Self.pid) true", "\(Self.pid) true"])
    }

    @Test func aBrowserNeverHeldOrAlreadyOnIsNotTold() {
        let fake = Fake(); fake.on = [Self.pid]
        let book = BrowserHolds(flag: fake.flag, offDelay: 60)
        #expect(book.hold(Self.pid, name: "test") == false)
        book.nudge(Self.pid)
        book.nudge(Self.pid + 1)
        #expect(fake.sets.isEmpty)
    }

    @Test func aBrowserGoingOffIsNotTold() {
        let fake = Fake()
        let book = BrowserHolds(flag: fake.flag, offDelay: 60)
        #expect(book.hold(Self.pid, name: "test"))
        book.release(Self.pid)
        book.nudge(Self.pid)
        #expect(fake.sets == ["\(Self.pid) true"])
        book.settle()
    }
}
