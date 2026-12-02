import AppKit
import Foundation
import Testing
@testable import Familiar

/// Limit 7: a hint guessed at its spot in the window was drawn there on a fresh visit even when the page came already
/// scrolled (Back, a link to a place on it, a scroll while it loaded), or when the hint was kept partway down the page
/// and the visit came at the top. The pen now keeps whether the page was at its top with such a hint, and a fresh
/// visit guesses only when both the hint and the page now say "at the top". The rest of #179/#190 is as before.
@Suite @MainActor
struct ArrivedScrolledTests {
    typealias Clamped = ClampedFramesTests
    typealias Lamp = ItemNameHintTests

    /// The long page of `ClampedFramesTests` (Chrome's clamped frames), scrolled by `by`.
    static func page(scrolled by: CGFloat = 0, clamp: Bool = true) -> PageSnapshot { Clamped.longPage(scrolled: by, clamp: clamp) }

    /// A hint on a picture with no name on page B, kept at a spot, with what the pen knew of the page's top.
    static func spotNote(atTop: Bool?) -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Walmart", url: Lamp.urlB)
        anchor.role = "AXImage"
        anchor.label = nil
        anchor.rect = [0.1, 0.5, 0.2, 0.1]
        anchor.atTop = atTop
        return StickyNote(id: "picture", anchor: anchor, kind: "tip", text: "Zoom in first", by: "David", at: "2026-12-02", confirmed: "2026-12-02")
    }

    static func guessed(_ note: StickyNote, on page: PageSnapshot, since reference: PageReference? = nil) -> Bool {
        let result = WandController.place([note], page: page, primaryMaxY: 1_000, since: reference)
        return result.placed.contains { $0.note.id == note.id && $0.predicted }
    }

    /// A page with `count` named things at the top edge of the view (Clamped.pageArea), and nothing else scrolled.
    static func edgePage(named count: Int, unnamed: Int = 0, inAFrame: Int = 0, onBottom: Int = 0, document: Bool = true) -> PageSnapshot {
        let edge = Clamped.pageArea.minY
        func thing(_ label: String?, _ y: CGFloat, height: CGFloat = 40, doc: Int = 0) -> PageElement {
            PageElement(kind: "thing", role: "AXButton", label: label, frame: CGRect(x: 500, y: y, width: 200, height: height),
                        visible: true, enabled: true, document: doc)
        }
        var elements = [thing("Walmart home", 90)]
        elements += (0..<count).map { thing("Gone \($0)", edge, height: 1) }
        elements += (0..<unnamed).map { _ in thing(nil, edge, height: 1) }
        elements += (0..<inAFrame).map { thing("Ad \($0)", edge, height: 1, doc: 1) }
        elements += (0..<onBottom).map { thing("Below \($0)", Clamped.pageArea.maxY, height: 1) }
        elements += (0..<6).map { thing("Thing \($0)", 200 + CGFloat($0) * 100) }
        var page = Lamp.page(Lamp.urlB, elements)
        page.documents = document ? [PageDocument(url: Lamp.urlB, frame: Clamped.pageArea)] : []
        return page
    }

    // MARK: - Is the page at its top

    @Test func aPageAtItsTopIsAtItsTop() {
        #expect(PageReference.atTop(Self.page()) == true)
    }

    @Test func aPageScrolledDownIsNotAtItsTop() {
        // Things scrolled above the view sit on its top edge (Chrome).
        #expect(PageReference.atTop(Self.page(scrolled: 600)) == false)
    }

    @Test func thingsAboveTheViewCountAsWell() {
        // A browser that gives what scrolled away its real place above the view.
        #expect(PageReference.atTop(Self.page(scrolled: 600, clamp: false)) == false)
    }

    @Test func twoNamedThingsOnTheEdgeAreNotAScroll() {
        #expect(PageReference.atTop(Self.edgePage(named: 2)) == true)
        #expect(PageReference.atTop(Self.edgePage(named: 3)) == false)
    }

    @Test func unnamedThingsOnTheEdgeDontCount() {
        #expect(PageReference.atTop(Self.edgePage(named: 0, unnamed: 9)) == true)
    }

    @Test func thingsOfAFrameInsideThePageDontCount() {
        #expect(PageReference.atTop(Self.edgePage(named: 0, inAFrame: 5)) == true)
    }

    @Test func thingsOnTheBottomEdgeDontCount() {
        // Chrome puts what is further down on the bottom edge: a long page at its top has many there.
        #expect(PageReference.atTop(Self.edgePage(named: 0, onBottom: 30)) == true)
    }

    @Test func thingsWithNoSizeDontCount() {
        // Hidden things a page lists at the corner of the screen with no size are nowhere in view.
        var page = Self.edgePage(named: 0)
        page.elements += (0..<5).map {
            PageElement(kind: "thing", role: "AXButton", label: "Hidden \($0)", frame: .zero, visible: false, enabled: true, document: 0)
        }
        #expect(PageReference.atTop(page) == true)
    }

    @Test func withoutTheDocumentsFrameWhereItsTopIsIsUnknown() {
        #expect(PageReference.atTop(Self.edgePage(named: 5, document: false)) == nil)
        var page = Self.page(scrolled: 600)
        page.windowFrame = nil
        #expect(PageReference.atTop(page) == nil)
    }

    @Test func aReferenceKnowsWhetherItsPageWasAtItsTop() throws {
        #expect(try #require(PageReference.of(Self.page())).atTop == true)
        #expect(try #require(PageReference.of(Self.page(scrolled: 600))).atTop == false)
    }

    // MARK: - A fresh visit

    @Test func aGuessKeptAtTheTopIsLeftOutWhenThePageArrivesScrolled() {
        #expect(!Self.guessed(Self.spotNote(atTop: true), on: Self.page(scrolled: 600)))
        #expect(WandController.place([Self.spotNote(atTop: true)], page: Self.page(scrolled: 600), primaryMaxY: 1_000).missing.map(\.id) == ["picture"])
    }

    @Test func aGuessKeptPartwayDownIsLeftOutWhenThePageArrivesAtTheTop() {
        #expect(!Self.guessed(Self.spotNote(atTop: false), on: Self.page()))
    }

    @Test func aGuessKeptPartwayDownIsLeftOutWhenThePageArrivesThereToo() {
        // The loss, accepted: where the page was when the hint was kept isn't known beyond "not at its top".
        #expect(!Self.guessed(Self.spotNote(atTop: false), on: Self.page(scrolled: 600)))
    }

    @Test func aGuessKeptAtTheTopIsDrawnWhenThePageArrivesAtTheTop() {
        #expect(Self.guessed(Self.spotNote(atTop: true), on: Self.page()))
    }

    @Test func anOlderHintIsGuessedAsOneKeptAtTheTop() throws {
        // Kept before the pen knew, or its look didn't say (#224): as a hint kept at the top. Drawn on a page at its
        // top, left out on one that arrived scrolled; with a reference at the top, the move rule.
        #expect(Self.guessed(Self.spotNote(atTop: nil), on: Self.page()))
        #expect(!Self.guessed(Self.spotNote(atTop: nil), on: Self.page(scrolled: 600)))
        let ref = try #require(PageReference.of(Self.page()))
        #expect(Self.guessed(Self.spotNote(atTop: nil), on: Self.page(scrolled: 4), since: ref))
        #expect(!Self.guessed(Self.spotNote(atTop: nil), on: Self.page(scrolled: 300), since: ref))
    }

    @Test func noMarkAndAMarkAtTheTopAreOneRule() {
        // #224 C1: a hint with no mark goes exactly as one kept at the top, in every case the rule tells apart.
        let key = PageKey.of(Lamp.urlB)!
        let references: [PageReference?] = [nil, PageReference(key: key, tops: [:], atTop: true),
                                            PageReference(key: key, tops: [:], atTop: false), PageReference(key: key, tops: [:], atTop: nil)]
        for reference in references {
            for now in [true, false, nil] as [Bool?] {
                for moved in [true, false] {
                    let none = PageReference.guessHolds(kept: nil, now: { now }, reference: reference, moved: { moved })
                    let top = PageReference.guessHolds(kept: true, now: { now }, reference: reference, moved: { moved })
                    #expect(none == top, "reference \(String(describing: reference?.atTop)) now \(String(describing: now)) moved \(moved)")
                }
            }
        }
    }

    @Test func withoutTheDocumentsFrameTheGuessIsDrawnAsToday() {
        var page = Self.page(scrolled: 600)
        page.documents = []
        #expect(Self.guessed(Self.spotNote(atTop: true), on: page))
        #expect(Self.guessed(Self.spotNote(atTop: nil), on: page))
    }

    @Test func aNamedHintFoundOnItsControlIsUntouched() {
        var anchor = Self.spotNote(atTop: false).anchor
        anchor.role = "AXButton"
        anchor.label = "Walmart home"
        let note = StickyNote(id: "home", anchor: anchor, kind: "tip", text: "Back to the start", by: "David", at: "2026-12-02", confirmed: "2026-12-02")
        let result = WandController.place([note], page: Self.page(scrolled: 600), primaryMaxY: 1_000)
        #expect(result.placed.map(\.note.id) == ["home"] && result.placed.first?.predicted == false)
    }

    // MARK: - With the page's reference

    @Test func aReferenceAtTheTopKeepsTheMovedRule() throws {
        let ref = try #require(PageReference.of(Self.page()))
        #expect(Self.guessed(Self.spotNote(atTop: true), on: Self.page(scrolled: 4), since: ref))
        #expect(!Self.guessed(Self.spotNote(atTop: true), on: Self.page(scrolled: 300), since: ref))
    }

    @Test func aReferenceAtTheTopKeepsTheMovedRuleWhenThePageIsAtItsTopNow() throws {
        // The reference says the page was at its top; it moved since, so the spot isn't where it was, whatever the
        // page's top reads now.
        var ref = try #require(PageReference.of(Self.page(scrolled: 300)))
        ref.atTop = true
        #expect(!Self.guessed(Self.spotNote(atTop: true), on: Self.page(), since: ref))
    }

    @Test func aReferenceWithItsTopUnknownKeepsTheMovedRule() throws {
        // No frame for the page's document: where its top is isn't known, and the reference's move rule holds.
        func bare(_ by: CGFloat) -> PageSnapshot { var p = Self.page(scrolled: by, clamp: false); p.documents = [PageDocument(url: Lamp.urlB, frame: nil)]; return p }
        let ref = try #require(PageReference.of(bare(0)))
        #expect(ref.atTop == nil)
        #expect(!Self.guessed(Self.spotNote(atTop: true), on: bare(300), since: ref))
        #expect(Self.guessed(Self.spotNote(atTop: true), on: bare(0), since: ref))
    }

    @Test func aPageThatArrivedScrolledStaysWithoutTheGuessOnceSteady() throws {
        // Its reference was taken scrolled: not moved since, and still not the hint's place.
        let ref = try #require(PageReference.of(Self.page(scrolled: 600)))
        #expect(!Self.guessed(Self.spotNote(atTop: true), on: Self.page(scrolled: 600), since: ref))
        // A hint with no mark too (#224): not moved since, but not at its top.
        #expect(!Self.guessed(Self.spotNote(atTop: nil), on: Self.page(scrolled: 600), since: ref))
    }

    @Test func scrollingUpToTheTopOfAPageThatArrivedScrolledBringsTheGuess() throws {
        let ref = try #require(PageReference.of(Self.page(scrolled: 600)))
        #expect(Self.guessed(Self.spotNote(atTop: true), on: Self.page(), since: ref))
    }

    @Test func aHintKeptPartwayDownIsNotGuessedWithAReferenceEither() throws {
        let ref = try #require(PageReference.of(Self.page(scrolled: 600)))
        #expect(!Self.guessed(Self.spotNote(atTop: false), on: Self.page(scrolled: 600), since: ref))
    }

    // MARK: - Hints shown by themselves

    private func scene() -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Walmart", url: Lamp.urlB, focused: nil, timestamp: Date())
    }

    @Test func aPageScrolledWhileItSettlesLeavesTheGuessOut() async throws {
        // The first look at the top, then the page is scrolled (by itself or the person) before its marks hold still:
        // every look while it settles has no reference, and the page's top says.
        var given: [PageReference?] = []
        let order: [CGFloat] = [0, 600, 600]
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = [0.02, 0.02, 0.02]
        var reads = 0
        hints.reader = { _, notes, reference in
            reads += 1
            given.append(reference)
            return HintsController.reading(notes, page: Self.page(scrolled: order[min(reads, order.count) - 1]), primaryMaxY: 1_000, since: reference).0
        }
        hints.arrive(scene(), notes: [Self.spotNote(atTop: true)])
        for _ in 0..<100 where given.count < 3 { try await Task.sleep(nanoseconds: 20_000_000) }
        await hints.settle()
        #expect(given.prefix(2).allSatisfy { $0 == nil })
        #expect(hints.marks.isEmpty)
        // Steady now, scrolled: its reference says so, and the guess stays out.
        #expect(hints.reference?.atTop == false)
        hints.touch(); hints.read(); await hints.settle()
        #expect(hints.marks.isEmpty)
    }

    // MARK: - Kept by the pen

    /// The pen's look at Chrome's window, in AppKit coordinates: the window 1000x800 at the origin, the page under an
    /// 80 pt toolbar (its top at 720), `scrolled` named things clamped onto the page's top edge.
    static func scan(scrolled named: Int, page: Bool = true, complete: Bool = true, toolbar: Int = 0) -> AXScan.Result {
        var r = AXScan.Result(bundleID: "com.google.Chrome", windowFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800))
        r.page = page ? NSRect(x: 0, y: 0, width: 1_000, height: 720) : nil
        r.complete = complete
        r.items = (0..<named).map { AXScan.Item(role: "AXLink", label: "Gone \($0)", frame: NSRect(x: 100, y: 719, width: 200, height: 1), document: 0) }
        r.items += (0..<toolbar).map { AXScan.Item(role: "AXButton", label: "Tool \($0)", frame: NSRect(x: 100 + $0 * 30, y: 730, width: 20, height: 20), document: nil) }
        r.items += (0..<5).map { AXScan.Item(role: "AXLink", label: "Thing \($0)", frame: NSRect(x: 100, y: 600 - $0 * 60, width: 200, height: 30), document: 0) }
        return r
    }

    @Test func thePensLookSaysWhetherThePageWasAtItsTop() {
        #expect(Self.scan(scrolled: 0).atTop == true)
        #expect(Self.scan(scrolled: 2).atTop == true)
        #expect(Self.scan(scrolled: 3).atTop == false)
        // The browser's own buttons above the page are not the page's.
        #expect(Self.scan(scrolled: 0, toolbar: 8).atTop == true)
        // A frame inside the page, unnamed things: not counted.
        var r = Self.scan(scrolled: 0)
        r.items += (0..<4).map { AXScan.Item(role: "AXLink", label: "Ad \($0)", frame: NSRect(x: 100, y: 719, width: 200, height: 1), document: 1) }
        r.items += (0..<4).map { _ in AXScan.Item(role: "AXGroup", label: nil, frame: NSRect(x: 100, y: 719, width: 200, height: 1), document: 0) }
        #expect(r.atTop == true)
    }

    /// Chrome's window as the pen's walk meets it (top-left coordinates, primary screen 1000 tall): its toolbar, the
    /// page's web area under it with `scrolled` named links clamped onto its top edge, and a frame inside the page.
    static func chrome(scrolled named: Int, inAFrame: Int = 0) -> FakeNode {
        func link(_ label: String, y: CGFloat, height: CGFloat = 30) -> FakeNode { FakeNode("AXLink", ["AXTitle": label], frame: CGRect(x: 100, y: y, width: 200, height: height)) }
        let ad = FakeNode("AXWebArea", [:], frame: CGRect(x: 600, y: 300, width: 300, height: 200),
                          (0..<inAFrame).map { _ in link("Ad", y: 280, height: 1) })
        let page = FakeNode("AXWebArea", [:], frame: CGRect(x: 0, y: 280, width: 1_000, height: 720),
                            (0..<named).map { link("Gone \($0)", y: 280, height: 1) } + (0..<5).map { link("Thing \($0)", y: 400 + CGFloat($0) * 60) } + [ad])
        let toolbar = FakeNode("AXToolbar", [:], frame: CGRect(x: 0, y: 200, width: 1_000, height: 80),
                               (0..<6).map { FakeNode("AXButton", ["AXTitle": "Tool \($0)"], frame: CGRect(x: 10 + CGFloat($0) * 30, y: 279, width: 20, height: 2)) })
        return FakeNode("AXWindow", [:], frame: CGRect(x: 0, y: 200, width: 1_000, height: 800), [toolbar, FakeNode("AXScrollArea", [:], [page])])
    }

    static func walked(_ window: FakeNode, maxNodes: Int = 2_500) -> AXScan.Result {
        var r = AXScan.Result(bundleID: "com.google.Chrome", windowFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800))
        AXScan.walk(window, primaryMaxY: 1_000, maxNodes: maxNodes, into: &r)
        return r
    }

    @Test func theWalkFindsThePagesOwnDocument() {
        let r = Self.walked(Self.chrome(scrolled: 0, inAFrame: 4))
        #expect(r.page == NSRect(x: 0, y: 0, width: 1_000, height: 720))
        #expect(r.complete)
        #expect(r.items.filter { $0.label == "Ad" }.allSatisfy { ($0.document ?? 0) > 0 })
        #expect(r.items.filter { $0.label?.hasPrefix("Tool") == true }.allSatisfy { $0.document == nil })
        #expect(r.atTop == true)
        #expect(Self.walked(Self.chrome(scrolled: 3)).atTop == false)
    }

    @Test func aWalkCutShortSaysSo() {
        // Window, toolbar, its 6 buttons, scroll area, web area: the 11th and 12th nodes are the first 2 on the edge.
        let r = Self.walked(Self.chrome(scrolled: 9), maxNodes: 12)
        #expect(!r.complete)
        #expect(r.atTop == nil)
        // One more node, the 3rd on the edge: scrolled, whatever wasn't walked (#224).
        let three = Self.walked(Self.chrome(scrolled: 9), maxNodes: 13)
        #expect(!three.complete)
        #expect(three.atTop == false)
        // Cut short with none on the edge: still unknown, never "at the top".
        #expect(Self.walked(Self.chrome(scrolled: 0), maxNodes: 12).atTop == nil)
        // Exactly enough nodes: the whole window was looked at.
        #expect(Self.walked(Self.chrome(scrolled: 9), maxNodes: 1 + 1 + 6 + 1 + 1 + 9 + 5 + 1).complete)
    }

    @Test func aLookCutShortOrWithNoPageDoesntSay() {
        #expect(Self.scan(scrolled: 0, complete: false).atTop == nil)
        #expect(Self.scan(scrolled: 5, page: false).atTop == nil)
        var none = Self.scan(scrolled: 5)
        none.windowFrame = nil
        #expect(none.atTop == nil)
        var cutNone = Self.scan(scrolled: 5, complete: false)
        cutNone.windowFrame = nil
        #expect(cutNone.atTop == nil)
        #expect(Self.scan(scrolled: 5, page: false, complete: false).atTop == nil)
    }

    @Test func aLookCutShortThatFoundEnoughOnTheEdgeSaysScrolled() {
        // #224: big pages stop the look at its cap; enough of the page's own named things on its top edge is proof
        // that it was scrolled, whatever the rest holds. Fewer is not proof of the top.
        let enough = PageReference.fewest
        #expect(Self.scan(scrolled: enough - 1, complete: false).atTop == nil)
        #expect(Self.scan(scrolled: enough, complete: false).atTop == false)
        #expect(Self.scan(scrolled: 9, complete: false).atTop == false)
        // The browser's own buttons, a frame's things, unnamed things: not counted, cut short or not.
        var r = Self.scan(scrolled: enough - 1, complete: false, toolbar: 8)
        r.items += (0..<4).map { AXScan.Item(role: "AXLink", label: "Ad \($0)", frame: NSRect(x: 100, y: 719, width: 200, height: 1), document: 1) }
        r.items += (0..<4).map { _ in AXScan.Item(role: "AXGroup", label: nil, frame: NSRect(x: 100, y: 719, width: 200, height: 1), document: 0) }
        #expect(r.atTop == nil)
    }

    /// The pen over page B, its look at the window a fixture.
    private func pen(_ look: AXScan.Result, url: String? = Lamp.urlB, bundle: String = "com.google.Chrome") -> WandController {
        let pen = WandController()
        pen.sceneProvider = { ScreenContext(appName: "Chrome", bundleID: bundle, windowTitle: "Walmart", url: url, focused: nil, timestamp: Date()) }
        pen.scanWindow = { look }
        pen.takeScene()
        return pen
    }

    private func circle(bundle: String = "com.google.Chrome") -> WandTarget {
        WandTarget(screenPoint: NSPoint(x: 150, y: 400), windowOwner: "Chrome", windowTitle: "Walmart", ownerBundleID: bundle,
                   windowFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800), region: NSRect(x: 100, y: 350, width: 100, height: 100))
    }

    @Test func aCircledSpotKeepsWhetherThePageWasAtItsTop() throws {
        #expect(try #require(pen(Self.scan(scrolled: 0)).anchor(for: circle())).atTop == true)
        #expect(try #require(pen(Self.scan(scrolled: 9)).anchor(for: circle())).atTop == false)
        #expect(try #require(pen(Self.scan(scrolled: 9, complete: false)).anchor(for: circle())).atTop == false)
        #expect(try #require(pen(Self.scan(scrolled: 0, complete: false)).anchor(for: circle())).atTop == nil)
    }

    @Test func aHintKeptWhenTheLookWasCutShortIsNotGuessedOnAScrolledPage() throws {
        // #224: kept on a big page scrolled down: the look stopped at its cap but found the page scrolled.
        let scrolled = try #require(pen(Self.scan(scrolled: 9, complete: false)).anchor(for: circle()))
        #expect(scrolled.atTop == false)
        let note = StickyNote(id: "picture", anchor: scrolled, kind: "tip", text: "t", by: "David", at: "2026-12-02", confirmed: "2026-12-02")
        #expect(!Self.guessed(note, on: Self.page(scrolled: 600)))
        // Kept on a big page at its top, the look cut short with nothing on the edge: no mark, so as kept at the top.
        let top = try #require(pen(Self.scan(scrolled: 0, complete: false)).anchor(for: circle()))
        #expect(top.atTop == nil)
        let unmarked = StickyNote(id: "picture", anchor: top, kind: "tip", text: "t", by: "David", at: "2026-12-02", confirmed: "2026-12-02")
        #expect(!Self.guessed(unmarked, on: Self.page(scrolled: 600)))
        #expect(Self.guessed(unmarked, on: Self.page()))
    }

    @Test func aHintKeptAfterAScrollUnderThePenSaysScrolled() throws {
        // The pen looked at the page at its top; it was scrolled before the hint was kept.
        let p = pen(Self.scan(scrolled: 0))
        #expect(try #require(p.anchor(for: circle())).atTop == true)
        p.scanWindow = { Self.scan(scrolled: 9) }
        #expect(try #require(p.anchor(for: circle())).atTop == false)
        var target = circle()
        target.region = nil
        target.element = AXElementInfo(role: "AXImage", title: nil, value: nil, frame: NSRect(x: 100, y: 350, width: 100, height: 100), domID: nil)
        #expect(try #require(p.anchor(for: target)).atTop == false)
        p.scanWindow = { Self.scan(scrolled: 0) }
        #expect(try #require(p.anchor(for: target)).atTop == true)
    }

    @Test func aNamelessControlKeepsItToo() throws {
        let info = AXElementInfo(role: "AXImage", title: nil, value: nil, frame: NSRect(x: 100, y: 350, width: 100, height: 100), domID: nil)
        var target = circle()
        target.region = nil
        target.element = info
        #expect(try #require(pen(Self.scan(scrolled: 9)).anchor(for: target)).atTop == false)
    }

    @Test func aNamedControlOrAnAppsWindowDoesntLook() throws {
        var looked = 0
        let p = pen(Self.scan(scrolled: 9))
        p.scanWindow = { looked += 1; return Self.scan(scrolled: 9) }
        var target = circle()
        target.region = nil
        target.element = AXElementInfo(role: "AXButton", title: "Add to cart", value: nil, frame: NSRect(x: 100, y: 350, width: 100, height: 30), domID: nil)
        #expect(try #require(p.anchor(for: target)).atTop == nil)
        #expect(looked == 0)
        // A window in an app that isn't a browser: no page, nothing to keep.
        let app = pen(Self.scan(scrolled: 9), url: nil, bundle: "com.apple.TextEdit")
        #expect(try #require(app.anchor(for: circle(bundle: "com.apple.TextEdit"))).atTop == nil)
    }

    // MARK: - Kept in the file

    @Test func anOlderHintWithoutTheMarkReadsAsUnknownAndANewOneKeepsIt() throws {
        let old = #"{"id":"a","anchor":{"host":"www.walmart.com","path":"/ip/x/1","rect":[0.1,0.5,0.2,0.1]},"kind":"tip","text":"t","by":"D","at":"2026-11-01","confirmed":"2026-11-01"}"#
        let decoded = try JSONDecoder().decode(StickyNote.self, from: Data(old.utf8))
        #expect(decoded.anchor.atTop == nil)
        let kept = Self.spotNote(atTop: false)
        #expect(try JSONDecoder().decode(StickyNote.self, from: JSONEncoder().encode(kept)) == kept)
    }
}
