import AppKit
import Foundation
import Testing
@testable import Familiar

/// #179 on a long real page (Walmart run3, 0.10.18): Chrome gives a thing outside the visible part of the page a top
/// on that part's edge, the bottom edge for what is further down, the top edge for what has scrolled above. Most of a
/// long page's things are out of view, so they don't move with a scroll, and the middle of how far things moved is 0.
@Suite @MainActor
struct ClampedFramesTests {
    typealias Lamp = ItemNameHintTests
    /// The page shows under an 80 pt toolbar: the visible part is 80...800 of the 800 pt window.
    static let pageArea = CGRect(x: 0, y: 80, width: 1_000, height: 720)

    /// A long page scrolled down by `by`: a header that stays put, then `count` things 100 pt apart from the page's top.
    /// Out of view as Chrome 158 gave it live (Walmart page B, 12-01): below the view, the top on the bottom edge and no
    /// height; above it, the top on the top edge and the height cut to what is still in view, at least 1.
    static func longPage(scrolled by: CGFloat = 0, count: Int = 40, clamp: Bool = true) -> PageSnapshot {
        func at(_ label: String, _ y: CGFloat) -> PageElement {
            var frame = CGRect(x: 500, y: y, width: 200, height: 40)
            if clamp, frame.minY > pageArea.maxY {
                frame = CGRect(x: frame.minX, y: pageArea.maxY, width: frame.width, height: 0)
            } else if clamp, frame.minY < pageArea.minY {
                frame = CGRect(x: frame.minX, y: pageArea.minY, width: frame.width, height: max(1, frame.maxY - pageArea.minY))
            }
            // PageWalk.element's rule: any size, and touching the visible part counts.
            let visible = frame.width > 0 && frame.height > 0 && !pageArea.intersection(frame).isNull
            return PageElement(kind: "thing", role: "AXButton", label: label, frame: frame, visible: visible, enabled: true, document: 0)
        }
        var elements = [at("Walmart home", 90)]
        elements += (0..<count).map { at("Thing \($0)", 100 + CGFloat($0) * 100 - by) }
        var page = Lamp.page(Lamp.urlB, elements)
        page.documents = [PageDocument(url: Lamp.urlB, frame: pageArea)]
        return page
    }

    @Test func aScrollOfALongClampedPageIsSeen() throws {
        let ref = try #require(PageReference.of(Self.longPage()))
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 300)) == 300)
        #expect(PageReference.moved(from: ref, to: Self.longPage(scrolled: 300)))
    }

    @Test func scrollingBackUpAClampedPageIsSeen() throws {
        // Reference taken scrolled down; most things now above the view sit on its top edge.
        let ref = try #require(PageReference.of(Self.longPage(scrolled: 2_000)))
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 1_700)) == -300)
    }

    @Test func aScrollPastEverythingInViewIsUnknownSoMoved() throws {
        // Nothing seen in view before is in view after: how far is unknown, which counts as moved.
        let ref = try #require(PageReference.of(Self.longPage()))
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 1_500)) == nil)
        #expect(PageReference.moved(from: ref, to: Self.longPage(scrolled: 1_500)))
    }

    @Test func aClampedPageThatDidNotMoveHasNotMoved() throws {
        let ref = try #require(PageReference.of(Self.longPage(scrolled: 600)))
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 600)) == 0)
    }

    @Test func theGuessIsLeftOutAfterAScrollOfALongClampedPage() throws {
        let ref = try #require(PageReference.of(Self.longPage()))
        let result = WandController.place([Lamp.titleNote(near: nil)], page: Self.longPage(scrolled: 300), primaryMaxY: 1_000, since: ref)
        #expect(result.placed.isEmpty && result.missing.map(\.id) == ["title"])
    }

    @Test func aPageWhoseOutOfViewThingsKeepTheirPlacesStillCounts() throws {
        // Pin: a browser that gives true places beyond the view (as the #185 fixtures) still has every thing counted.
        let ref = try #require(PageReference.of(Self.longPage(clamp: false)))
        #expect(ref.tops.count >= 40)
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 1_500, clamp: false)) == 1_500)
    }

    @Test func aShortPageWithNothingClampedIsMeasuredAsBefore() throws {
        // Pin: every thing in view, none on an edge, so every thing is counted and the move is the scroll.
        let short = Self.longPage(count: 6)
        let ref = try #require(PageReference.of(short))
        #expect(ref.tops.count == 7)
        #expect(PageReference.shift(from: ref, to: Self.longPage(scrolled: 50, count: 6)) == 50)
    }

    @Test func aThingJustInsideAnEdgeStillCounts() throws {
        // Pin: only a top on the edge itself is left out, not one 20 pt inside it.
        let things = [("Near top", Self.pageArea.minY + 20), ("Middle", 400), ("Near bottom", Self.pageArea.maxY - 20)]
        var page = Lamp.page(Lamp.urlB, things.map { Lamp.element("AXButton", $0.0, CGRect(x: 500, y: $0.1, width: 200, height: 10)) })
        page.documents = [PageDocument(url: Lamp.urlB, frame: Self.pageArea)]
        #expect(PageReference.tops(of: page).count == 3)
    }

    @Test func withoutTheDocumentsFrameEveryThingCountsAsToday() throws {
        // Pin: no frame for the page's document, so no edge is known: every thing named once counts, as in 0.10.18.
        var page = Self.longPage()
        page.documents = [PageDocument(url: Lamp.urlB, frame: nil)]
        #expect(PageReference.tops(of: page).count == 41)
        page.documents = []
        #expect(PageReference.tops(of: page).count == 41)
    }

    @Test func aNameUsedTwiceIsLeftOutEvenWhenOneCopyIsOnAnEdge() throws {
        // Quill's #191 review probe: "Add to cart" at the bottom edge and in view is named twice, so it isn't counted,
        // whichever copy comes first; the edge doesn't hide the second copy from the named-once rule.
        for order in [[0, 1], [1, 0]] {
            let copies: [(String, CGFloat)] = [("Add to cart", Self.pageArea.maxY), ("Add to cart", 300)]
            let things = order.map { copies[$0] } + [("A", 200), ("B", 400), ("C", 500)]
            var page = Lamp.page(Lamp.urlB, things.map { Lamp.element("AXButton", $0.0, CGRect(x: 500, y: $0.1, width: 200, height: 10)) })
            page.documents = [PageDocument(url: Lamp.urlB, frame: Self.pageArea)]
            let tops = PageReference.tops(of: page)
            #expect(tops[PageReference.name("AXButton", "Add to cart")] == nil)
            #expect(tops.count == 3)
        }
    }
}
