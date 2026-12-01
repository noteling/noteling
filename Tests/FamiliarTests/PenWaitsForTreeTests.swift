import AppKit
import Foundation
import Testing
@testable import Familiar

/// l20r4 (12-01): on 0.10.20 the pen, raised in Chrome with hints off, placed none of the page's notes. It held the
/// browser and read the page at once, before Chrome had built the tree (about 2 s on an untouched page). Now the pen
/// reads again on the same hold until the page has a tree, for up to about 3 s, then places what it has, once.
/// A stand-in reader and clock; nothing here reaches a real browser.
@Suite @MainActor
struct PenWaitsForTreeTests {
    typealias R = ReadPageCommandTests

    /// Answers `pages` in turn (the last one again once they run out), on a clock that moves only when slept.
    final class Browser: @unchecked Sendable {
        let pages: [PageSnapshot?]
        var reads = 0, slept: TimeInterval = 0
        let start = Date(timeIntervalSince1970: 1_000)
        init(_ pages: [PageSnapshot?]) { self.pages = pages }
        func read() -> PageSnapshot? {
            reads += 1
            if reads > 200 { return R.shop }   // a reader that never stops would hang the suite: stop it, and fail by count
            return pages[min(reads - 1, pages.count - 1)]
        }
        func now() -> Date { start.addingTimeInterval(slept) }
        func sleep(_ t: TimeInterval) { slept += t }
    }

    private func untilTree(_ b: Browser, wait: TimeInterval = 3, every: TimeInterval = 0.25) -> PageSnapshot? {
        WandController.untilTree(wait: wait, every: every, now: b.now, sleep: b.sleep, read: b.read)
    }

    @Test func emptyThenEmptyThenATreeGivesTheTree() {
        let b = Browser([R.empty, R.empty, R.shop])
        let page = untilTree(b)
        #expect(page?.elements.count == 2)
        #expect(b.reads == 3)
    }

    @Test func noWindowYetCountsAsNoTree() {
        let b = Browser([nil, R.shop])
        #expect(untilTree(b)?.elements.count == 2)
        #expect(b.reads == 2)
    }

    /// The notes are placed by the tree read after the wait: the pen's own placing finds the button.
    @Test func theTreeReadAfterTheWaitPlacesTheNotes() throws {
        let b = Browser([R.empty, R.empty, R.shop])
        let page = try #require(untilTree(b))
        let note = StickyNote(id: "n1", anchor: NoteAnchor(host: "shop.example", role: "AXButton", label: "Add to cart"), kind: "tip",
                              text: "Pick a size first", by: "Test", at: "2026-12-01", confirmed: "2026-12-01")
        let result = WandController.place([note], page: page, primaryMaxY: 900)
        #expect(result.placed.map(\.note.id) == ["n1"])
        #expect(result.missing.isEmpty)
    }

    /// An empty page for the whole wait: the pen gives up after about 3 s and places what it has, once.
    @Test func emptyForTheWholeWaitGivesUpAtTheCap() {
        let b = Browser([R.empty])
        let page = untilTree(b)
        #expect(page?.elements.isEmpty == true)
        #expect(b.reads == 13)   // at 0, 0.25, … 3.0
        #expect(b.slept <= 3)
    }

    @Test func aTreeAtOnceIsReadOnce() {
        let b = Browser([R.shop])
        #expect(untilTree(b)?.elements.count == 2)
        #expect(b.reads == 1)
        #expect(b.slept == 0)
    }

    // MARK: - The pen's own read

    private func pen(_ b: Browser) -> WandController {
        let pen = WandController()
        pen.readPage = { _ in b.read() }
        pen.treeWait = 0.3
        pen.treeRetry = 0.01
        return pen
    }

    @Test func thePenReadsChromeAgainUntilItHasATree() async {
        let b = Browser([R.empty, R.empty, R.shop]), pen = pen(b)
        let page = await pen.pageForStickers("com.google.Chrome")
        #expect(page?.elements.count == 2)
        #expect(b.reads == 3)
    }

    @Test func thePenReadsFirefoxAgainUntilItHasATree() async {
        let b = Browser([R.empty, R.shop]), pen = pen(b)
        #expect(await pen.pageForStickers("org.mozilla.firefox")?.elements.count == 2)
        #expect(b.reads == 2)
    }

    /// Safari builds its tree without being told: an empty page there is the page, read once.
    @Test func thePenReadsSafariOnce() async {
        let b = Browser([R.empty, R.shop]), pen = pen(b)
        #expect(await pen.pageForStickers("com.apple.Safari")?.elements.isEmpty == true)
        #expect(b.reads == 1)
    }

    @Test func thePenWaitsAboutThreeSecondsByDefault() {
        let pen = WandController()
        #expect(pen.treeWait == 3)
        #expect(pen.treeRetry > 0 && pen.treeRetry <= 0.5)
    }
}
