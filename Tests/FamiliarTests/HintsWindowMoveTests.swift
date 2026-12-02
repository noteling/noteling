import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// Hints while the browser window moves or changes size: the marks are drawn where the window was, so they go at the
/// window's first move and come back with one look once it has held still; a read in between changes nothing; the
/// watch follows the scene's window and stops as the hints leave; with no watch, the heartbeat that sees the window
/// moved takes the marks off before it reads.
@Suite @MainActor
struct HintsWindowMoveTests {
    /// The main queue's time, by hand: work asked for later runs when the test moves the clock past it.
    @MainActor final class Later {
        var now: TimeInterval = 0
        private var queue: [(at: TimeInterval, work: DispatchWorkItem)] = []
        func add(_ delay: TimeInterval, _ work: DispatchWorkItem) { queue.append((now + delay, work)) }
        /// Moves the clock to `time`, running what came due on the way, in order.
        func advance(to time: TimeInterval) {
            while let next = queue.enumerated().filter({ $0.element.at <= time + 1e-9 }).min(by: { $0.element.at < $1.element.at }) {
                queue.remove(at: next.offset)
                now = next.element.at
                if !next.element.work.isCancelled { next.element.work.perform() }
            }
            now = time
        }
    }

    /// A window watch by hand: what was started, on which app, for which notifications, and stopped; the test posts.
    @MainActor final class Watch {
        struct Started { let bundleID: String; let names: [String]; let window: AXUIElement; var stopped = false }
        var started: [Started] = []
        /// Whether watch `i` was stopped; nil when there was no such watch (so a test fails rather than crashes).
        func stopped(_ i: Int) -> Bool? { started.indices.contains(i) ? started[i].stopped : nil }
        private var changed: [(String) -> Void] = []
        /// The window the next watch finds in front.
        var window = AXUIElementCreateApplication(1001)
        var live: WindowWatch {
            WindowWatch(name: "test") { [self] bundleID, names, changed in
                let index = started.count
                started.append(Started(bundleID: bundleID, names: names, window: window))
                self.changed.append(changed)
                let window = window
                return WindowWatch.Watching(window: { window }, stop: { [self] in started[index].stopped = true })
            }
        }
        /// The window posts this notification: told to the watch under way, if it listens for it.
        func post(_ name: String) {
            guard let last = started.indices.last, !started[last].stopped, started[last].names.contains(name) else { return }
            changed[last](name)
        }
    }

    /// Holds a read until let go.
    @MainActor final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var opened = false
        var isWaiting: Bool { waiting != nil }
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiting = $0 }
        }
        func open() { opened = true; waiting?.resume(); waiting = nil }
    }

    private let moved = kAXWindowMovedNotification as String
    private let resized = kAXWindowResizedNotification as String
    private let frame = NSRect(x: 100, y: 500, width: 120, height: 30)

    private func note(_ id: String) -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Portal", url: "https://portal.example.test/a")
        anchor.role = "AXButton"
        anchor.label = "Submit"
        return StickyNote(id: id, anchor: anchor, kind: "tip", text: "tip", by: "Yang", at: "2026-12-02", confirmed: "2026-12-02")
    }

    private func scene(_ url: String = "https://portal.example.test/a", bundleID: String = "com.google.Chrome") -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: bundleID, windowTitle: "Portal", url: url, focused: nil, timestamp: Date())
    }

    /// Hints on a page that always reads its one mark at `frame`, counting reads, on the clock and watch given.
    private func hints(_ later: Later, _ watch: Watch, reads: @escaping () -> Void = {}) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        let frame = frame
        hints.reader = { _, notes, _ in reads(); return .init(marks: notes.map { .init(note: $0, frame: frame) }) }
        hints.retryDelays = []
        hints.later = { later.add($0, $1) }
        hints.windowWatch = watch.live
        hints.front = { _ in (nil, nil, nil) }
        return hints
    }

    /// Marks up on the page, then the reads counted from there.
    private func shown(_ hints: HintsController) async {
        hints.arrive(scene(), notes: [note("a")])
        await hints.settle()
        #expect(hints.marks.count == 1)
    }

    // T1 and T3: the watch is on both notifications; a move takes the marks off at once and one look brings them back.
    @Test func aWindowMoveTakesTheMarksOffAndOneLookBringsThemBack() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        #expect(watch.started.count == 1)
        #expect(Set(watch.started.first?.names ?? []) == [moved, resized])
        reads = 0
        watch.post(moved)
        #expect(hints.marks.isEmpty)
        later.advance(to: HintsController.settle - 0.01)
        await hints.settle()
        #expect(reads == 0 && hints.marks.isEmpty)
        later.advance(to: HintsController.settle)
        await hints.settle()
        #expect(reads == 1)
        #expect(hints.marks.map(\.frame) == [frame])
    }

    // T2: a resize too, since the page lays itself out again.
    @Test func aWindowResizeTakesTheMarksOffToo() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        reads = 0
        watch.post(resized)
        #expect(hints.marks.isEmpty)
        later.advance(to: HintsController.settle)
        await hints.settle()
        #expect(reads == 1 && hints.marks.count == 1)
    }

    // T3: nothing posted, nothing changes.
    @Test func noMoveKeepsTheMarks() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        reads = 0
        later.advance(to: 5)
        await hints.settle()
        #expect(reads == 0 && hints.marks.count == 1)
    }

    // T4: a move with no marks up still gets its look, for marks that may now be on the page.
    @Test func aMoveWithNoMarksStillLooksOnceItHoldsStill() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        hints.reader = { _, _, _ in reads += 1; return .init(marks: []) }
        hints.arrive(scene(), notes: [note("a")])
        await hints.settle()
        reads = 0
        watch.post(moved)
        later.advance(to: HintsController.settle)
        await hints.settle()
        #expect(reads == 1)
    }

    // T5: leaving stops the watch; the window moving after that does nothing.
    @Test func leavingStopsTheWatch() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        hints.leave()
        #expect(watch.started.count == 1 && watch.stopped(0) == true)
        reads = 0
        watch.post(moved)
        later.advance(to: 5)
        await hints.settle()
        #expect(reads == 0)
    }

    // T6: another page watches its own app's window; the old watch stops.
    @Test func anotherPageWatchesItsOwnWindow() async {
        let later = Later(), watch = Watch()
        let hints = hints(later, watch)
        await shown(hints)
        hints.arrive(scene("https://shop.example.test/b", bundleID: "org.mozilla.firefox"), notes: [note("b")])
        await hints.settle()
        #expect(watch.started.count == 2)
        #expect(watch.stopped(0) == true && watch.stopped(1) == false)
        #expect(watch.started.last?.bundleID == "org.mozilla.firefox")
    }

    // T6b: the same page in another of the browser's windows: the heartbeat sees another window in front and watches it.
    @Test func anotherWindowInFrontIsWatchedInstead() async {
        let later = Later(), watch = Watch()
        let hints = hints(later, watch)
        await shown(hints)
        let other = AXUIElementCreateApplication(1002)
        hints.front = { _ in (self.frame, nil, other) }
        watch.window = other
        hints.beat()
        #expect(watch.started.count == 2)
        #expect(watch.stopped(0) == true && watch.stopped(1) == false)
        hints.beat()   // the same window still: watched once
        #expect(watch.started.count == 2)
    }

    // T7: no watch (or a browser that doesn't post): the heartbeat that sees the window moved takes the marks off before
    // it reads.
    @Test func withoutAWatchTheHeartbeatTakesTheMarksOffBeforeItReads() async {
        let later = Later(), watch = Watch()
        let hints = hints(later, watch)
        hints.windowWatch = .none
        await shown(hints)
        hints.front = { _ in (self.frame, nil, nil) }
        hints.beat()
        await hints.settle()
        #expect(hints.marks.count == 1)   // the first beat only notes where the window is
        hints.front = { _ in (self.frame.offsetBy(dx: 200, dy: 0), nil, nil) }
        hints.beat()
        #expect(hints.marks.isEmpty)
        await hints.settle()
        #expect(hints.marks.count == 1)
    }

    // T8: a move comes as a burst (Chrome animates it, a post about every 16 ms): the marks go once and one look comes,
    // a moment after the last post.
    @Test func aBurstOfMovesGetsOneLookAfterTheLast() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        reads = 0
        let step = 0.016
        for i in 0..<13 {
            later.advance(to: Double(i) * step)
            await hints.settle()
            watch.post(moved)
            #expect(hints.marks.isEmpty)
        }
        let last = 12 * step
        later.advance(to: last + HintsController.settle - 0.01)
        await hints.settle()
        #expect(reads == 0)
        later.advance(to: last + 2)
        await hints.settle()
        #expect(reads == 1)
        #expect(hints.marks.count == 1)
    }

    // T9: a long move, its posts further apart than the pause: no look until it stops.
    @Test func aLongMoveGetsNoLookUntilItStops() async {
        let later = Later(), watch = Watch()
        var reads = 0
        let hints = hints(later, watch) { reads += 1 }
        await shown(hints)
        reads = 0
        let step = HintsController.settle * 0.8
        for i in 0..<8 {
            later.advance(to: Double(i) * step)
            await hints.settle()
            watch.post(moved)
        }
        #expect(reads == 0)
        #expect(hints.marks.isEmpty)
        later.advance(to: 7 * step + HintsController.settle)
        await hints.settle()
        #expect(reads == 1 && hints.marks.count == 1)
    }

    // T10: a read during the move (a click, the heartbeat) doesn't bring the marks back where the window was passing.
    @Test func aReadWhileTheWindowMovesShowsNothing() async {
        let later = Later(), watch = Watch()
        let hints = hints(later, watch)
        await shown(hints)
        watch.post(moved)
        hints.read()
        await hints.settle()
        #expect(hints.marks.isEmpty)
        later.advance(to: HintsController.settle)
        await hints.settle()
        #expect(hints.marks.count == 1)
    }

    // T11: a read under way as the window starts moving saw the page where the window was: it is dropped, and only the
    // look after the move shows the marks.
    @Test func aReadUnderWayWhenTheWindowMovesIsDropped() async {
        let later = Later(), watch = Watch()
        let hints = hints(later, watch)
        await shown(hints)
        let gate = Gate()
        let there = frame.offsetBy(dx: 200, dy: 0)
        let here = frame
        var n = 0
        hints.reader = { _, notes, _ in
            n += 1
            if n == 1 {
                await gate.wait()
                return .init(marks: notes.map { .init(note: $0, frame: here) })   // where the window was
            }
            return .init(marks: notes.map { .init(note: $0, frame: there) })
        }
        var told = 0
        hints.onShown = { _ in told += 1 }
        hints.read()
        for _ in 0..<20 where !gate.isWaiting { await Task.yield() }
        #expect(gate.isWaiting)
        watch.post(moved)
        later.advance(to: HintsController.settle)
        gate.open()
        await hints.settle()
        for _ in 0..<20 { await Task.yield() }
        #expect(told == 1)
        #expect(hints.marks.map(\.frame) == [there])
    }
}
