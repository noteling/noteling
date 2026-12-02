import AppKit
import Foundation
import Testing
@testable import Familiar

/// #179: a hint placed only by where its control was in the window (a title or picture hint on another item's page
/// with no title found, or a hint on a nameless control) is a spot in the window, not on the page. Once the page has
/// moved since its hints last showed steady, the guess is left out instead of being drawn on whatever now sits there.
@Suite @MainActor
struct ScrolledGuessTests {
    typealias Lamp = ItemNameHintTests

    /// Page B with no title the hint could go on, scrolled down by `by`: its button, a link, and three headings
    /// further down, each named once; what is inside the window is visible.
    static func pageB(scrolled by: CGFloat = 0, loading: Bool = false, extra: [PageElement] = []) -> PageSnapshot {
        func at(_ role: String, _ label: String, _ y: CGFloat, width: CGFloat = 200, document: Int = 0) -> PageElement {
            let frame = CGRect(x: 500, y: y - by, width: width, height: 40)
            return PageElement(kind: "thing", role: role, label: label, frame: frame,
                               visible: frame.maxY > 0 && frame.minY < Lamp.window.height, enabled: true, document: document)
        }
        var page = Lamp.page(Lamp.urlB, [
            at("AXLink", "Pickup", 300),
            at("AXButton", "Add to cart", 400),
            at("AXHeading", "Specifications", 900, width: 400),
            at("AXHeading", "About this item", 1_200, width: 400),
            at("AXHeading", "Reviews", 1_500, width: 400),
        ] + extra)
        page.loading = loading
        return page
    }

    static let keyB = PageKey.of(Lamp.urlB)!

    /// A hint on a picture with no name, kept at a spot in the window.
    static func namelessNote() -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Walmart", url: Lamp.urlB)
        anchor.role = "AXImage"
        anchor.label = nil
        anchor.rect = [0.1, 0.5, 0.2, 0.1]
        return StickyNote(id: "picture", anchor: anchor, kind: "tip", text: "Zoom in first", by: "David", at: "2026-11-16", confirmed: "2026-11-16")
    }

    static func reference(_ page: PageSnapshot) -> PageReference {
        PageReference(key: PageKey.of(page.url!)!, tops: PageReference.tops(of: page), atTop: PageReference.atTop(page))
    }

    // MARK: - How far the page moved

    @Test func theShiftIsHowFarThePageScrolled() throws {
        let ref = try #require(PageReference.of(Self.pageB()))
        #expect(ref.key == Self.keyB && ref.tops.count == 5)
        #expect(PageReference.shift(from: ref, to: Self.pageB(scrolled: 600)) == 600)
        #expect(PageReference.shift(from: ref, to: Self.pageB(scrolled: -120)) == -120)
        #expect(PageReference.shift(from: ref, to: Self.pageB()) == 0)
    }

    @Test func aHeaderThatStaysPutDoesNotCount() throws {
        // A sticky header named once: at the top of the window before and after the scroll.
        let header = PageElement(kind: "thing", role: "AXLink", label: "Walmart home", frame: CGRect(x: 0, y: 10, width: 100, height: 30),
                                 visible: true, enabled: true, document: 0)
        let ref = try #require(PageReference.of(Self.pageB(extra: [header])))
        #expect(PageReference.shift(from: ref, to: Self.pageB(scrolled: 600, extra: [header])) == 600)
    }

    @Test func tooFewThingsFoundAgainIsUnknown() throws {
        // Only two of the page's things are named once; three "Add to list" and the things of a frame don't count.
        func page(_ by: CGFloat) -> PageSnapshot {
            func at(_ label: String, _ y: CGFloat, document: Int = 0) -> PageElement {
                PageElement(kind: "thing", role: "AXButton", label: label, frame: CGRect(x: 10, y: y - by, width: 80, height: 30),
                            visible: true, enabled: true, document: document)
            }
            return Lamp.page(Lamp.urlB, [at("Add to list", 100), at("Add to list", 200), at("Add to list", 300),
                                          at("Pickup", 400), at("Delivery", 500),
                                          at("Ad one", 600, document: 1), at("Ad two", 700, document: 1), at("Ad three", 800, document: 1)])
        }
        #expect(PageReference.tops(of: page(0)) == [PageReference.name("AXButton", "Pickup"): 400, PageReference.name("AXButton", "Delivery"): 500])
        #expect(PageReference.of(page(0)) == nil)
        // A reference of five, of which two are found again: unknown.
        let ref = Self.reference(Self.pageB())
        let renamed = Lamp.page(Lamp.urlB, Self.pageB(scrolled: 600).elements.enumerated().map { i, e in
            var e = e
            if i >= 2 { e.label = "Other \(i)" }
            return e
        })
        #expect(PageReference.shift(from: ref, to: renamed) == nil)
    }

    // MARK: - Placing the guess

    @Test func aGuessIsLeftOutOnceThePageMoved() {
        let ref = Self.reference(Self.pageB())
        for note in [Lamp.titleNote(near: nil), Self.namelessNote()] {
            let result = WandController.place([note], page: Self.pageB(scrolled: 600), primaryMaxY: 1_000, since: ref)
            #expect(result.placed.isEmpty && result.below.isEmpty, "\(note.id)")
            #expect(result.missing.map(\.id) == [note.id], "\(note.id)")
            // Up as well as down.
            let up = WandController.place([note], page: Self.pageB(scrolled: -300), primaryMaxY: 1_000, since: ref)
            #expect(up.placed.isEmpty && up.missing.map(\.id) == [note.id], "\(note.id)")
        }
    }

    @Test func aGuessOnAPageThatHasNotMovedIsPlacedAsBefore() {
        let ref = Self.reference(Self.pageB())
        for by: CGFloat in [0, 5, -8] {
            let page = Self.pageB(scrolled: by)
            let result = WandController.place([Lamp.titleNote(near: nil)], page: page, primaryMaxY: 1_000, since: ref)
            #expect(result.missing.isEmpty && result.placed.first?.predicted == true, "\(by)")
            #expect(result.placed.first?.frame == NSRect(x: 500, y: 1_000 - 200, width: 400, height: 40), "\(by)")
        }
    }

    @Test func marksFoundOnTheirControlOrBesideANeighbourDoNotChange() {
        let ref = Self.reference(Self.pageB())
        var cart = Lamp.titleNote(near: nil)
        cart.id = "cart"
        cart.anchor.role = "AXButton"
        cart.anchor.label = "Add to cart"
        let near = NoteNear(role: "AXButton", label: "Add to cart", dx: 0, dy: 240, width: 400, height: 40)
        let beside = Lamp.titleNote(near: near)
        let scrolled = Self.pageB(scrolled: 300)
        let without = WandController.place([cart, beside], page: scrolled, primaryMaxY: 1_000)
        let with = WandController.place([cart, beside], page: scrolled, primaryMaxY: 1_000, since: ref)
        #expect(with.placed.map(\.note.id) == ["cart", "title"])
        #expect(with.placed.map(\.frame) == without.placed.map(\.frame))
        #expect(with.placed.map(\.predicted) == [false, true])
        #expect(with.placed.last?.frame == NSRect(x: 500, y: 1_000 - (400 - 300 + 240 + 40), width: 400, height: 40))
    }

    @Test func aGuessIsLeftOutWhenHowFarThePageMovedIsUnknown() {
        let ref = Self.reference(Self.pageB())
        let renamed = Lamp.page(Lamp.urlB, Self.pageB().elements.enumerated().map { i, e in
            var e = e
            if i >= 2 { e.label = "Other \(i)" }
            return e
        })
        let result = WandController.place([Lamp.titleNote(near: nil)], page: renamed, primaryMaxY: 1_000, since: ref)
        #expect(result.placed.isEmpty && result.missing.map(\.id) == ["title"])
    }

    /// Page B with its browser window dragged down the screen by `dy`: the window and everything on the page move
    /// together, as Accessibility gives them in screen coordinates.
    static func dragged(_ page: PageSnapshot, by dy: CGFloat) -> PageSnapshot {
        var page = page
        page.windowFrame = page.windowFrame?.offsetBy(dx: 0, dy: dy)
        page.documents = page.documents.map { var d = $0; d.frame = d.frame?.offsetBy(dx: 0, dy: dy); return d }
        page.elements = page.elements.map { var e = $0; e.frame = e.frame?.offsetBy(dx: 0, dy: dy); return e }
        return page
    }

    @Test func aDraggedWindowIsNotAMovedPage() {
        // Quill's review of #185: dragging the window is not scrolling, and the spot kept in the window still holds.
        let ref = Self.reference(Self.pageB())
        let page = Self.dragged(Self.pageB(), by: 200)
        #expect(PageReference.shift(from: ref, to: page) == 0)
        let without = WandController.place([Lamp.titleNote(near: nil)], page: page, primaryMaxY: 1_000)
        let result = WandController.place([Lamp.titleNote(near: nil)], page: page, primaryMaxY: 1_000, since: ref)
        #expect(result.missing.isEmpty && result.placed.first?.predicted == true)
        #expect(result.placed.map(\.frame) == without.placed.map(\.frame))
    }

    @Test func aDraggedAndScrolledWindowIsAMovedPage() {
        let ref = Self.reference(Self.pageB())
        let page = Self.dragged(Self.pageB(scrolled: 600), by: 200)
        #expect(PageReference.shift(from: ref, to: page) == 600)
        let result = WandController.place([Lamp.titleNote(near: nil)], page: page, primaryMaxY: 1_000, since: ref)
        #expect(result.placed.isEmpty && result.missing.map(\.id) == ["title"])
    }

    @Test func aPageWithNoWindowHasNoReferenceAndAnUnknownShift() {
        var page = Self.pageB()
        page.windowFrame = nil
        #expect(PageReference.of(page) == nil)
        #expect(PageReference.shift(from: Self.reference(Self.pageB()), to: page) == nil)
    }

    // MARK: - The pen

    /// The pen raised with hints off, or on a page the hints weren't on: no reference, today's guess.
    @Test func thePenWithNoReferencePlacesTheGuessAsBefore() {
        let scrolled = Self.pageB(scrolled: 600)
        let none = WandController.place([Lamp.titleNote(near: nil)], page: scrolled, primaryMaxY: 1_000, since: nil)
        #expect(none.missing.isEmpty && none.placed.first?.predicted == true)
        #expect(none.placed.first?.frame == NSRect(x: 500, y: 1_000 - 200, width: 400, height: 40))
        // The hints' reference is for another page: it counts as none.
        var other = Self.reference(Self.pageB())
        other.key = PageKey.of(Lamp.urlA)!
        let elsewhere = WandController.place([Lamp.titleNote(near: nil)], page: scrolled, primaryMaxY: 1_000, since: other)
        #expect(elsewhere.missing.isEmpty && elsewhere.placed.first?.frame == none.placed.first?.frame)
    }

    /// The pen raised after a scroll on a page whose hints showed steady: the guess is not on the screen.
    @Test func thePenWithTheHintsReferenceLeavesTheGuessOut() {
        let pen = WandController()
        let ref = Self.reference(Self.pageB())
        pen.pageReference = { ref }
        let result = WandController.place([Lamp.titleNote(near: nil)], page: Self.pageB(scrolled: 600), primaryMaxY: 1_000,
                                          since: pen.pageReference?())
        #expect(result.placed.isEmpty && result.missing.map(\.id) == ["title"])
        // At the window's edge, as any hint not on the screen is.
        let edge = WandController.atEdge(result.missing, of: NSRect(x: 0, y: 200, width: 1_000, height: 800))
        #expect(edge.first?.note.text.hasPrefix("Not on your screen: ") == true)
    }

    // MARK: - Hints shown by themselves

    private func scene() -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Walmart", url: Lamp.urlB, focused: nil, timestamp: Date())
    }

    /// Hints reading the pages in turn, as the app reads them; each read's reference handed in is kept.
    private func hints(_ pages: @escaping (Int) -> PageSnapshot, given: @escaping (PageReference?) -> Void) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = []
        var reads = 0
        hints.reader = { _, notes, reference in
            reads += 1
            given(reference)
            return HintsController.reading(notes, page: pages(reads), primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    @Test func theReferenceIsThePageWhenItsMarksShowedAndScrollingBackBringsTheGuessBack() async {
        var given: [PageReference?] = []
        let order: [CGFloat] = [0, 600, 0, 4]
        let hints = hints({ Self.pageB(scrolled: order[min($0, order.count) - 1]) }, given: { given.append($0) })
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
        #expect(hints.reference == Self.reference(Self.pageB()))
        // Scrolled down: read again with the first read's reference, not its own; the guess is gone.
        hints.touch(); hints.read(); await hints.settle()
        #expect(given.count == 2 && given[1] == Self.reference(Self.pageB()))
        #expect(hints.marks.isEmpty)
        #expect(hints.reference == Self.reference(Self.pageB()))
        // Scrolled back: the guess is back, and stays through a nudge of a few points.
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
        #expect(given.first == .some(nil))
    }

    @Test func leavingOrThePageMovingOnDropsTheReference() async {
        let hints = hints({ _ in Self.pageB() }, given: { _ in })
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        #expect(hints.reference != nil)
        hints.leave()
        #expect(hints.reference == nil)
        // The page in front moved on under the marks.
        var moved = false
        let onward = HintsController()
        onward.shows = false
        onward.retryDelays = []
        onward.reader = { _, notes, reference in
            defer { moved = true }
            var page = Self.pageB()
            if moved { page.documents[0].url = Lamp.urlA }
            return HintsController.reading(notes, page: page, primaryMaxY: 1_000, since: reference).0
        }
        onward.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await onward.settle()
        #expect(onward.reference != nil)
        onward.touch(); onward.read(); await onward.settle()
        #expect(!onward.isShowing && onward.reference == nil)
    }

    @Test func aPageLoadingAgainTakesItsReferenceAfresh() async {
        // A reload where the page had finished: a new document, laid out anew; its reference is its own.
        var given: [PageReference?] = []
        let pages = [Self.pageB(), Self.pageB(scrolled: 600, loading: true), Self.pageB(scrolled: 600)]
        let hints = hints({ pages[min($0, pages.count) - 1] }, given: { given.append($0) })
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.reference == Self.reference(Self.pageB(scrolled: 600)))
        hints.touch(); hints.read(); await hints.settle()
        #expect(given.last == Self.reference(Self.pageB(scrolled: 600)))
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    @Test func aPageReloadedWithTooFewThingsNamedOnceHasNoReference() async {
        // The reload's page names too few things once to tell a move by: no reference, the guess as before.
        let bare = Lamp.page(Lamp.urlB, [Self.pageB().elements[1]])
        var loadingBare = bare
        loadingBare.loading = true
        let pages = [Self.pageB(), loadingBare, bare]
        let hints = hints({ pages[min($0, pages.count) - 1] }, given: { _ in })
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        await hints.settle()
        #expect(hints.reference != nil)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.reference == nil)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["title"])
    }

    @Test func whileAFreshPageSettlesItsReadsAreGivenNoReference() async throws {
        // A page still laying itself out moves under its marks by itself: no move is told until they show steady.
        var given: [PageReference?] = []
        let order: [CGFloat] = [0, 600, 600]
        let hints = hints({ Self.pageB(scrolled: order[min($0, order.count) - 1]) }, given: { given.append($0) })
        hints.retryDelays = [0.02, 0.02, 0.02]
        hints.arrive(scene(), notes: [Lamp.titleNote(near: nil)])
        for _ in 0..<100 where given.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        await hints.settle()
        #expect(given.count >= 2)
        #expect(given.prefix(2).allSatisfy { $0 == nil })
        #expect(hints.marks.map(\.note.id) == ["title"])
        #expect(hints.reference == Self.reference(Self.pageB(scrolled: 600)))
    }
}
