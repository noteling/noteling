import AppKit
import Foundation
import Testing
@testable import Familiar

/// Walmart run2 C4 (12-01): PageReader.read(_:) read each element's frame during the walk but the window's frame only
/// after it. A window moved while the walk ran gave a read whose elements were where the window was and whose window
/// was where it is now: PageReference.tops then shifted by the window's move, and a guess on a page that didn't
/// scroll was left out, then came back on the next read. The read now takes the window's frame before and after the
/// walk, walks once more if they differ, and flags a read the window moved through both times; Hints changes nothing
/// on a flagged read.
@Suite @MainActor
struct WindowMovedDuringReadTests {
    typealias Lamp = ItemNameHintTests
    typealias S = ScrolledGuessTests

    /// The read that straddles a window move by `dy`: the window where it is now, everything on the page where it was,
    /// and flagged, as PageReader flags it.
    static func straddled(_ page: PageSnapshot, by dy: CGFloat) -> PageSnapshot {
        var page = page
        page.windowFrame = page.windowFrame?.offsetBy(dx: 0, dy: dy)
        page.windowMoved = true
        return page
    }

    private func scene() -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Walmart", url: Lamp.urlB, focused: nil, timestamp: Date())
    }

    private final class Count { var reads = 0; var placed = 0; var flagNow = false }

    private func hints(retries: [TimeInterval] = [], _ count: Count = Count(), _ pages: @escaping (Int) -> PageSnapshot) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = retries
        hints.onPlaced = { _, _ in count.placed += 1 }
        hints.reader = { _, notes, reference in
            count.reads += 1
            return HintsController.reading(notes, page: pages(count.reads), primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    // MARK: - Hints

    /// Pin: the straddled read's shift is the window's move, though the page didn't scroll; why it must not be used.
    @Test func aStraddledReadLooksLikeAScroll() {
        let ref = S.reference(S.pageB())
        #expect(PageReference.shift(from: ref, to: Self.straddled(S.pageB(), by: 120)) == 120)
    }

    /// C4 as seen live: shown steady, then one read straddles a window move, then the window holds still.
    /// The guess must stay through the straddled read (no change), not drop and come back.
    @Test func aReadDuringAWindowMoveDoesNotDropTheGuess() async {
        let order: [PageSnapshot] = [S.pageB(), Self.straddled(S.pageB(), by: 120), S.dragged(S.pageB(), by: 120)]
        let hints = hints { order[min($0, order.count) - 1] }
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])   // eedd338: [] (left out)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    /// While a fresh page settles each look's reference is taken and the last look's is kept: if that last look (the
    /// looks ran out) straddled a window move, every later still read would look moved and the guess would stay out
    /// until the page is left or reloaded. A straddled look must not become the reference.
    @Test func aStraddledLookWhileSettlingIsNotKeptAsTheReference() async {
        let order: [PageSnapshot] = [S.pageB(), Self.straddled(S.pageB(), by: 120), S.dragged(S.pageB(), by: 120)]
        let hints = hints(retries: [0]) { order[min($0, order.count) - 1] }   // one more look, then they run out on the straddled one
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        for _ in 0..<20 { await hints.settle(); try? await Task.sleep(nanoseconds: 20_000_000) }
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.reference.map { PageReference.shift(from: $0, to: S.dragged(S.pageB(), by: 120)) } == 0)
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    /// The steady page's reference isn't replaced by a flagged read either, when there is none yet to keep.
    @Test func aFlaggedReadIsNeverTheReference() async {
        let order: [PageSnapshot] = [Self.straddled(S.pageB(), by: 120), S.pageB()]
        let hints = hints { order[min($0, order.count) - 1] }
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        #expect(hints.reference == nil)
        #expect(hints.marks.isEmpty)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.reference.map { PageReference.shift(from: $0, to: S.pageB()) } == 0)
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    /// The bound: marks already shown stay shown, unchanged, however many reads in a row are flagged; and nothing is
    /// reported for them. The first still read places them again as usual.
    @Test func marksShownStayUnchangedWhileEveryReadIsFlagged() async {
        let count = Count()
        let flagged = Self.straddled(S.pageB(scrolled: 600), by: 120)
        let hints = hints(count) { $0 == 1 ? S.pageB() : $0 <= 4 ? flagged : S.dragged(S.pageB(), by: 120) }
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        let shown = hints.marks
        let placed = count.placed
        #expect(shown.map(\.note.id) == ["title"])
        for _ in 0..<3 {
            hints.touch(); hints.read(); await hints.settle()
            #expect(hints.marks == shown)
        }
        #expect(count.placed == placed)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
        #expect(hints.marks != shown)   // the window moved 120 pt: the mark follows it
    }

    /// A flagged read is read again soon, while the retries last, and not beyond them.
    @Test func aFlaggedReadIsReadAgainWhileRetriesLast() async {
        let count = Count()
        let hints = hints(retries: [0, 0], count) { _ in count.flagNow ? Self.straddled(S.pageB(), by: 120) : S.pageB() }
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        for _ in 0..<10 { await hints.settle(); try? await Task.sleep(nanoseconds: 50_000_000) }
        #expect(hints.marks.map(\.note.id) == ["title"])
        let settled = count.reads
        count.flagNow = true
        hints.touch(); hints.read()
        for _ in 0..<30 { await hints.settle(); try? await Task.sleep(nanoseconds: 50_000_000) }
        #expect(count.reads == settled + 1 + 2)   // the read asked for, then one per retry
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    // MARK: - The walk

    private final class Frames {
        var frames: [CGRect?]
        var asked = 0
        init(_ frames: [CGRect?]) { self.frames = frames }
        func next() -> CGRect? { defer { asked += 1 }; return frames[min(asked, frames.count - 1)] }
    }

    private static let a = CGRect(x: 0, y: 25, width: 1_200, height: 900)
    private static let b = a.offsetBy(dx: 0, dy: 120)
    private static let c = a.offsetBy(dx: 0, dy: 240)
    private static let d = a.offsetBy(dx: 0, dy: 360)

    private func walk(_ frames: Frames) -> (held: PageWalk.Held, viewports: [CGRect?]) {
        var viewports: [CGRect?] = []
        let held = PageWalk.whileStill(frame: frames.next) { viewport in
            viewports.append(viewport)
            return PageWalk.Result(documents: [], elements: [], tabs: [], truncated: false)
        }
        return (held, viewports)
    }

    @Test func aStillWindowIsWalkedOnce() {
        let (held, viewports) = walk(Frames([Self.a, Self.a]))
        #expect(viewports == [Self.a])
        #expect(held.windowFrame == Self.a && !held.windowMoved)
    }

    @Test func aWindowMovedDuringTheWalkIsWalkedAgain() {
        let (held, viewports) = walk(Frames([Self.a, Self.b, Self.b]))
        #expect(viewports == [Self.a, Self.b])
        #expect(held.windowFrame == Self.b && !held.windowMoved)
    }

    @Test func aWindowMovingThroughBothWalksIsFlagged() {
        let (held, viewports) = walk(Frames([Self.a, Self.b, Self.c, Self.d]))
        #expect(viewports == [Self.a, Self.b])
        #expect(held.windowFrame == Self.c && held.windowMoved)
    }
}
