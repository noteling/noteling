import AppKit
import Foundation
import Testing
@testable import Familiar

/// A hint on "Add to cart" on a big shopping page whose read stopped at its budget before the button in view, with
/// hidden carousel copies for other items inside the read: the live page is asked what is under the hint's spot.
/// Geometry from three Walmart item pages read at top in a 1100x900 Chrome window (12-02): the button in view at
/// window-relative (843, 443) 215x41 on lamp B, (843, 425) 215x40 on lamp A and on the milk page.
@Suite @MainActor
struct TruncatedRescueTests {
    static let window = CGRect(x: 300, y: 120, width: 1100, height: 900)
    static let web = CGRect(x: 300, y: 207, width: 1100, height: 813)
    static let primaryMaxY: CGFloat = 1117
    static let urlA = "https://www.walmart.com/ip/Better-Homes-Gardens-13-in-Green-Velvet-Lamp/111"
    static let urlB = "https://www.walmart.com/ip/Home-Decor-Collection-18-in-Ribbed-Ceramic-Table-Lamp/222"
    static let nameA = "Add to cart - Better Homes & Gardens 13 in Green Velvet Lamp, with add-on services"
    static let nameB = "Add to cart - Home Decor Collection 18\"in Ribbed Ceramic Table Lamp, with add-on services"
    static let buttonA = CGRect(x: 1143, y: 545, width: 215, height: 40)
    static let buttonB = CGRect(x: 1143, y: 563, width: 215, height: 41)
    static let pattern = "www.walmart.com/ip/*/*"

    static func element(_ role: String, _ label: String?, _ frame: CGRect, visible: Bool = true) -> PageElement {
        PageElement(kind: PageWalk.kinds[role] ?? "thing", role: role, label: label, frame: frame, visible: visible, enabled: true, document: 0)
    }

    /// A hidden carousel copy of the button for another item, as Chrome lists one out of view.
    static func copy(_ item: String) -> PageElement {
        element("AXButton", "Add to cart - \(item)", CGRect(x: 1109, y: 1020, width: 0, height: 0), visible: false)
    }

    /// The item page as read: a few things near the top, and `extra`; read only in part unless `truncated` is false.
    static func page(_ url: String, truncated: Bool = true, loading: Bool = false, extra: [PageElement] = []) -> PageSnapshot {
        var page = PageSnapshot(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: "Walmart",
                                documents: [PageDocument(url: url, frame: web)],
                                elements: [element("AXLink", "Pickup", CGRect(x: 400, y: 300, width: 80, height: 20)),
                                           element("AXLink", "Delivery", CGRect(x: 500, y: 300, width: 80, height: 20)),
                                           element("AXCheckBox", "Upvote", CGRect(x: 400, y: 900, width: 20, height: 20))] + extra,
                                selectedText: nil, windowFrame: window, truncated: truncated, elapsed: 0.2)
        page.loading = loading
        return page
    }

    /// A hint on the button, kept as the pen keeps a named control: role, name and its place in the window.
    static func note(_ id: String = "atc", on url: String = urlB, name: String = nameB, button: CGRect = buttonB,
                     role: String = "AXButton", pagesLike: Bool, atTop: Bool? = true) -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Walmart", url: url)
        anchor.role = role
        anchor.label = name
        anchor.rect = NoteAnchor.fractions(of: NSRect(x: button.minX, y: primaryMaxY - button.maxY, width: button.width, height: button.height),
                                           in: NSRect(x: window.minX, y: primaryMaxY - window.maxY, width: window.width, height: window.height))
        if pagesLike { anchor.pattern = pattern }
        anchor.atTop = atTop
        return StickyNote(id: id, anchor: anchor, kind: "tip", text: "Check the protection plan", by: "David", at: "2026-12-02", confirmed: "2026-12-02")
    }

    /// The whole pass as the app runs it, with the live page's answer given by `hit`.
    static func run(_ notes: [StickyNote], page: PageSnapshot, since reference: PageReference? = nil,
                    hit: (String, CGPoint, String, CGRect) -> PageElement?) -> WandController.Placement {
        let placed = WandController.place(notes, page: page, primaryMaxY: primaryMaxY, since: reference)
        let candidates = WandController.rescueCandidates(placed, page: page)
        let hits = WandController.rescueHits(candidates, bundleID: "com.google.Chrome", hit: hit)
        return WandController.rescued(placed, candidates: candidates, hits: hits, page: page, primaryMaxY: primaryMaxY, since: reference)
    }

    struct Shape: Equatable {
        var placed: [String]
        var missing: [String]
        var below: [String]
    }

    /// What a placement is, to compare two: each placed hint with its frame and how it was placed, and the rest.
    static func shape(_ r: WandController.Placement) -> Shape {
        Shape(placed: r.placed.map { "\($0.note.id) \($0.frame) p\($0.predicted) f\($0.found)" },
              missing: r.missing.map(\.id), below: r.below.map(\.id))
    }

    static func appKit(_ f: CGRect) -> NSRect { NSRect(x: f.minX, y: primaryMaxY - f.maxY, width: f.width, height: f.height) }

    /// A reference for the page by which it moved since: none of its things found again, so how far is unknown.
    static func movedReference(_ url: String) -> PageReference {
        PageReference(key: PageKey.of(url)!, tops: ["AXLink\u{1F}Gone": 10], atTop: true)
    }

    // MARK: - The spot on another page of the kind

    @Test func theSpotOfAHintFromOnePageFallsOnTheOtherPagesButton() throws {
        let fromB = Self.note(pagesLike: true).anchor
        let pointOnA = try #require(WandController.rescuePoint(fromB, window: Self.window))
        #expect(Self.buttonA.contains(pointOnA))
        #expect(abs(pointOnA.y - 583.5) < 0.6)   // 463.5 in the window, inside A's 425-465
        let fromA = Self.note(on: Self.urlA, name: Self.nameA, button: Self.buttonA, pagesLike: true).anchor
        let pointOnB = try #require(WandController.rescuePoint(fromA, window: Self.window))
        #expect(Self.buttonB.contains(pointOnB))
        #expect(WandController.rescuePoint(fromB, window: nil) == nil)
    }

    // MARK: - Fail-first: rescued

    @Test func aPagesLikeHintTakenAsFurtherDownGoesOnTheButtonInView() {
        // T1: the read has only hidden copies for other items: today "further down the page".
        let page = Self.page(Self.urlA, extra: [Self.copy("Bananas"), Self.copy("Milk")])
        let note = Self.note(pagesLike: true)
        let before = WandController.place([note], page: page, primaryMaxY: Self.primaryMaxY)
        #expect(before.below.map(\.id) == ["atc"])
        let after = Self.run([note], page: page) { _, _, role, _ in Self.element(role, Self.nameA, Self.buttonA) }
        #expect(after.placed.map(\.note.id) == ["atc"])
        #expect(after.placed.first?.frame == Self.appKit(Self.buttonA))
        #expect(after.below.isEmpty && after.missing.isEmpty)
    }

    @Test func aHintForThisPageNotFoundGoesOnItsOwnButton() {
        // T2: own page, the button past the read: today not found.
        let page = Self.page(Self.urlB, extra: [Self.copy("Bananas")])
        let note = Self.note(pagesLike: false)
        #expect(WandController.place([note], page: page, primaryMaxY: Self.primaryMaxY).missing.map(\.id) == ["atc"])
        let after = Self.run([note], page: page) { _, _, role, _ in Self.element(role, Self.nameB, Self.buttonB) }
        #expect(after.placed.map(\.note.id) == ["atc"])
        #expect(after.placed.first?.frame == Self.appKit(Self.buttonB))
        #expect(after.placed.first?.predicted == false && after.placed.first?.found == true)
    }

    @Test func itsOwnNameIsTakenEvenOnAPageThatMoved() {
        // T3b: the hint's own name is its own control wherever the page has moved.
        let page = Self.page(Self.urlB)
        let after = Self.run([Self.note(pagesLike: false)], page: page, since: Self.movedReference(Self.urlB)) { _, _, role, _ in
            Self.element(role, Self.nameB, Self.buttonB)
        }
        #expect(after.placed.map(\.note.id) == ["atc"])
    }

    // MARK: - Pins: left as the read left it

    @Test func aLikeNameIsNotTakenOnAPageThatMoved() {
        // T3: after a scroll a carousel copy for another item can sit at the spot.
        let page = Self.page(Self.urlA, extra: [Self.copy("Bananas")])
        let note = Self.note(pagesLike: true)
        let after = Self.run([note], page: page, since: Self.movedReference(Self.urlA)) { _, _, role, _ in Self.element(role, Self.nameA, Self.buttonA) }
        #expect(after.below.map(\.id) == ["atc"] && after.placed.isEmpty)
        // Nor a hint kept partway down the page.
        let partway = Self.run([Self.note(pagesLike: true, atTop: false)], page: page) { _, _, role, _ in Self.element(role, Self.nameA, Self.buttonA) }
        #expect(partway.placed.isEmpty)
    }

    @Test func aLikeNameIsNotTakenForAHintWithNoMarkOnAPageThatArrivedScrolled() {
        // #224: a hint with no at-top mark goes as one kept at the top; on a page scrolled down (its own things on
        // the top edge), the spot isn't the hint's place.
        let edge = (0..<PageReference.fewest).map { Self.element("AXLink", "Gone \($0)", CGRect(x: 400, y: Self.web.minY, width: 80, height: 1)) }
        let scrolled = Self.page(Self.urlA, extra: [Self.copy("Bananas")] + edge)
        #expect(PageReference.atTop(scrolled) == false)
        let note = Self.note(pagesLike: true, atTop: nil)
        let after = Self.run([note], page: scrolled) { _, _, role, _ in Self.element(role, Self.nameA, Self.buttonA) }
        #expect(after.placed.isEmpty)
        // At its top: taken, as for a hint kept at the top.
        let top = Self.run([note], page: Self.page(Self.urlA, extra: [Self.copy("Bananas")])) { _, _, role, _ in Self.element(role, Self.nameA, Self.buttonA) }
        #expect(top.placed.map(\.note.id) == ["atc"])
    }

    @Test func aVisibleCopyForAnotherItemOnAMovedPageIsNotTaken() {
        // T13
        let page = Self.page(Self.urlA, extra: [Self.copy("Bananas")])
        let copy = Self.element("AXButton", "Add to cart - Great Value Whole Milk", Self.buttonA)
        let like = Self.run([Self.note(pagesLike: true)], page: page, since: Self.movedReference(Self.urlA)) { _, _, _, _ in copy }
        #expect(like.below.map(\.id) == ["atc"] && like.placed.isEmpty)
        let own = Self.run([Self.note(pagesLike: false)], page: Self.page(Self.urlB), since: Self.movedReference(Self.urlB)) { _, _, _, _ in copy }
        #expect(own.missing.map(\.id) == ["atc"] && own.placed.isEmpty)
        // A hint for this page never takes a like name, moved or not.
        let still = Self.run([Self.note(pagesLike: false)], page: Self.page(Self.urlB)) { _, _, _, _ in copy }
        #expect(still.missing.map(\.id) == ["atc"] && still.placed.isEmpty)
    }

    @Test func aControlOfAnotherRoleIsNotTaken() {
        // T4
        let page = Self.page(Self.urlB)
        let after = Self.run([Self.note(pagesLike: false)], page: page) { _, _, _, _ in Self.element("AXLink", Self.nameB, Self.buttonB) }
        #expect(after.missing.map(\.id) == ["atc"] && after.placed.isEmpty)
    }

    @Test func aNamelessControlOrOneOfAnotherNameIsNotTaken() {
        // T5
        let page = Self.page(Self.urlB)
        for label in [nil, "", "Add to list"] as [String?] {
            let after = Self.run([Self.note(pagesLike: true)], page: page) { _, _, role, _ in Self.element(role, label, Self.buttonB) }
            #expect(after.missing.map(\.id) == ["atc"] && after.placed.isEmpty, "label \(String(describing: label))")
        }
    }

    @Test func aPageReadWholeIsNeverLookedAt() {
        // T6: small or whole pages place as today, byte for byte.
        for page in [Self.page(Self.urlB, truncated: false), Self.page(Self.urlB, loading: true)] {
            var calls = 0
            let notes = [Self.note(pagesLike: true), Self.note("own", pagesLike: false)]
            let after = Self.run(notes, page: page) { _, _, role, _ in calls += 1; return Self.element(role, Self.nameB, Self.buttonB) }
            #expect(calls == 0)
            #expect(Self.shape(after) == Self.shape(WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)))
        }
    }

    @Test func aHintOnItsControlIsNeverLookedFor() {
        // T7: found in the read, the live page isn't asked, and what it would say changes nothing.
        let page = Self.page(Self.urlB, extra: [Self.element("AXButton", Self.nameB, Self.buttonB)])
        var calls = 0
        let after = Self.run([Self.note(pagesLike: true)], page: page) { _, _, role, _ in
            calls += 1; return Self.element(role, Self.nameB, CGRect(x: 1143, y: 700, width: 215, height: 41))
        }
        #expect(calls == 0)
        #expect(after.placed.first?.frame == Self.appKit(Self.buttonB))
    }

    @Test func hintsOnWordsAPriceOrATitleAreNeverLookedFor() {
        // T8: reading roles. The price hints of the five save/place pairs that went wrong in a full read (B→A, B→D,
        // C→A, C→B, C→D: a hint on a price, nameless, kept at the price's spot) and named words and titles: the live
        // page's text under the spot is never asked for, and what it would say changes nothing.
        let price = CGRect(x: 1143, y: 457, width: 105, height: 18)
        var notes: [StickyNote] = []
        for (n, (from, to)) in [("B", "A"), ("B", "D"), ("C", "A"), ("C", "B"), ("C", "D")].enumerated() {
            notes.append(Self.note("price\(n) \(from)→\(to)", on: Self.urlB, name: "", button: price, role: "AXStaticText", pagesLike: true))
            notes[n].anchor.label = nil
        }
        notes.append(Self.note("words", name: "Current price is $24.97", button: price, role: "AXStaticText", pagesLike: true))
        notes.append(Self.note("title", name: "Home Decor Collection Lamp", button: CGRect(x: 843, y: 457, width: 300, height: 30), role: "AXHeading", pagesLike: true))
        let page = Self.page(Self.urlA)
        var calls = 0
        let after = Self.run(notes, page: page) { _, _, role, _ in calls += 1; return Self.element(role, "Current price is $24.97", price) }
        #expect(calls == 0)
        #expect(Self.shape(after) == Self.shape(WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)))
        #expect(WandController.rescueCandidates(WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY), page: page).isEmpty)
    }

    @Test func aHiddenOrEmptyControlIsNotTaken() {
        // T9
        let page = Self.page(Self.urlB)
        for hit in [Self.element("AXButton", Self.nameB, Self.buttonB, visible: false),
                    Self.element("AXButton", Self.nameB, CGRect(x: 1143, y: 563, width: 0, height: 0)),
                    Self.element("AXButton", Self.nameB, CGRect(x: 100, y: 100, width: 215, height: 41))] {
            let after = Self.run([Self.note(pagesLike: false)], page: page) { _, _, _, _ in hit }
            #expect(after.missing.map(\.id) == ["atc"] && after.placed.isEmpty, "hit \(String(describing: hit.frame))")
        }
    }

    @Test func atMostThreeAreLookedFor() {
        // T10
        let page = Self.page(Self.urlB)
        let notes = (0..<4).map { Self.note("n\($0)", pagesLike: false) }
        var calls = 0
        let after = Self.run(notes, page: page) { _, _, role, _ in calls += 1; return Self.element(role, Self.nameB, Self.buttonB) }
        #expect(calls == 3)
        #expect(after.placed.map(\.note.id) == ["n0", "n1", "n2"] && after.missing.map(\.id) == ["n3"])
        // `rescued` itself takes no more than three, whatever it is given.
        let placed = WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)
        let at = CGPoint(x: Self.buttonB.midX, y: Self.buttonB.midY)
        let four = notes.map { WandController.RescueCandidate(id: $0.id, role: "AXButton", point: at, area: Self.web) }
        let hits = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, Self.element("AXButton", Self.nameB, Self.buttonB)) })
        #expect(WandController.rescued(placed, candidates: four, hits: hits, page: page, primaryMaxY: Self.primaryMaxY).placed.count == 3)
    }

    @Test func nothingAtTheSpotLeavesTheReadAsItWas() {
        // T11: with nothing found there, today's result, even with a like control for another item in view.
        let page = Self.page(Self.urlB, extra: [Self.element("AXButton", "Add to cart - Great Value Whole Milk", CGRect(x: 600, y: 700, width: 215, height: 40))])
        let notes = [Self.note(pagesLike: false), Self.note("like", pagesLike: true)]
        let today = WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)
        #expect(today.missing.map(\.id) == ["atc"])
        let after = Self.run(notes, page: page) { _, _, _, _ in nil }
        #expect(Self.shape(after) == Self.shape(today))
        let candidates = WandController.rescueCandidates(today, page: page)
        #expect(Self.shape(WandController.rescued(today, candidates: candidates, hits: [:], page: page, primaryMaxY: Self.primaryMaxY)) == Self.shape(today))
    }

    @Test func aWrongControlAtTheSpotLeavesTheReadAsItWas() {
        // T12
        let page = Self.page(Self.urlA, extra: [Self.copy("Bananas")])
        let notes = [Self.note(pagesLike: true), Self.note("own", on: Self.urlA, name: Self.nameA, button: Self.buttonA, pagesLike: false)]
        let today = WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)
        for hit in [Self.element("AXLink", Self.nameA, Self.buttonA), Self.element("AXButton", "Add to list", Self.buttonA)] {
            #expect(Self.shape(Self.run(notes, page: page) { _, _, _, _ in hit }) == Self.shape(today))
        }
    }

    @Test func aSpotOutsideThePageInViewIsNotLookedFor() {
        let page = Self.page(Self.urlB)
        var note = Self.note(pagesLike: false)
        note.anchor.rect = [0.1, 0.02, 0.1, 0.02]   // in the browser's own bar, above the page
        var calls = 0
        _ = Self.run([note], page: page) { _, _, _, _ in calls += 1; return nil }
        #expect(calls == 0)
    }

    // MARK: - A rescued mark is not a guess

    @Test func aRescuedMarkIsNotSnappedAgain() {
        // C4
        let page = Self.page(Self.urlB)
        let after = Self.run([Self.note(pagesLike: false)], page: page) { _, _, role, _ in Self.element(role, Self.nameB, Self.buttonB) }
        #expect(after.placed.first?.predicted == false)
        var asked = 0
        let snapped = WandController.snapped(after.placed, bundleID: "com.google.Chrome", primaryMaxY: Self.primaryMaxY) { _, _, _, _, _ in
            asked += 1; return CGRect(x: 0, y: 0, width: 50, height: 50)
        }
        #expect(asked == 0)
        #expect(snapped.first?.frame == Self.appKit(Self.buttonB))
    }

    // MARK: - The log

    @Test func theLogSaysRoleShapePlaceAndOutcomeOnly() throws {
        let page = Self.page(Self.urlB)
        let notes = [Self.note(pagesLike: false), Self.note("other", pagesLike: false)]
        let placed = WandController.place(notes, page: page, primaryMaxY: Self.primaryMaxY)
        let candidates = WandController.rescueCandidates(placed, page: page)
        let hits = ["atc": Self.element("AXButton", Self.nameB, Self.buttonB)]
        let result = WandController.rescued(placed, candidates: candidates, hits: hits, page: page, primaryMaxY: Self.primaryMaxY)
        let line = try #require(WandController.rescueLog(candidates, hits: hits, result: result))
        #expect(line == "hints: looked on the live page for 2: AXButton 215x41 at (1143,563) rescued; AXButton none at (1250,583) not")
        #expect(!line.contains("cart") && !line.contains("Lamp"))
        #expect(WandController.rescueLog([], hits: [:], result: result) == nil)
    }
}
