import AppKit
import Foundation
import Testing
@testable import Familiar

/// #219: `--find` exits 0 when a name is in the read, hidden copies included, and says how many hits are on screen
/// in a top-level `visible` count next to `count`. Made-up pages, so no browser is needed.
@Suite @MainActor
struct FindVisibleCountTests {
    static let shown = CGRect(x: 500, y: 400, width: 200, height: 44)
    static let hidden = CGRect(x: 500, y: 2_400, width: 200, height: 0)

    static func button(_ label: String, _ frame: CGRect, visible: Bool) -> PageElement {
        HeadlessReadTests.element("AXButton", label, frame, visible: visible)
    }

    static func shop(_ elements: [PageElement]) -> PageSnapshot {
        HeadlessReadTests.page("https://shop.example/ip/milk/1", elements)
    }

    /// Only hidden copies (a carousel's "Add to cart" buttons, h = 0): still exit 0, but `visible` is 0.
    @Test func hiddenOnlyHitsExitZeroWithNoneVisible() {
        let page = Self.shop([Self.button("Add to cart", Self.hidden, visible: false),
                              Self.button("Add to cart", Self.hidden, visible: false)])
        let report = HeadlessRead.report(page, trusted: true, find: "Add to cart", role: "AXButton")
        let found = report.find
        #expect(report.exit == 0)
        #expect(report.ok)
        #expect(found?.count == 2)
        #expect(found?.visible == 0)
    }

    @Test func countsOnlyTheHitsOnScreen() {
        let page = Self.shop([Self.button("Add to cart", Self.hidden, visible: false),
                              Self.button("Add to cart", Self.shown, visible: true),
                              Self.button("Add to cart", Self.hidden, visible: false)])
        let found = HeadlessRead.find("Add to cart", role: "AXButton", in: page)
        let perHit = found.hits.filter(\.visible).count
        #expect(found.count == 3)
        #expect(found.visible == 1)
        #expect(found.visible == perHit)
    }

    @Test func allOnScreen() {
        let page = Self.shop([Self.button("Add to cart", Self.shown, visible: true),
                              Self.button("Add to cart", CGRect(x: 10, y: 10, width: 80, height: 30), visible: true)])
        let found = HeadlessRead.find("Add to cart", role: nil, in: page)
        #expect(found.count == 2)
        #expect(found.visible == 2)
    }

    /// Alike hits count the same way: on-screen alike hits only.
    @Test func alikeHitsAreCountedToo() {
        let page = Self.shop([Self.button("Add to cart – Bananas", Self.shown, visible: true),
                              Self.button("Add to cart – Milk", Self.hidden, visible: false)])
        let found = HeadlessRead.find("Add to cart", role: "AXButton", in: page)
        #expect(found.match == "alike")
        #expect(found.visible == 1)
    }

    @Test func noHitNoneVisibleAndExitUnchanged() {
        let page = Self.shop([Self.button("Add to list", Self.shown, visible: true)])
        let report = HeadlessRead.report(page, trusted: true, find: "Add to cart")
        #expect(report.exit == 1)
        #expect(report.find?.visible == 0)
    }

    /// The JSON carries `visible` as a top-level Int in `find`, beside `count` and `unique`.
    @Test func jsonHasATopLevelVisibleInt() throws {
        let page = Self.shop([Self.button("Add to cart", Self.hidden, visible: false),
                              Self.button("Add to cart", Self.shown, visible: true)])
        let out = HeadlessRead.json(HeadlessRead.report(page, trusted: true, find: "Add to cart"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let find = try #require(object["find"] as? [String: Any])
        let visible = try #require(find["visible"] as? Int)
        let count = try #require(find["count"] as? Int)
        #expect(visible == 1)
        #expect(count == 2)
    }

    /// `--click` reports the same count: with an exact hit it carries `find` as is; with only alike hits it drops the
    /// hits (page words) but keeps the counts, `visible` included.
    @Test func clickKeepsTheVisibleCount() {
        let exact = HeadlessClickTests.prepare(Self.shop([Self.button("Add to cart", Self.shown, visible: true),
                                                          Self.button("Add to cart", Self.hidden, visible: false)]))
        #expect(exact.find?.visible == 1)
        let alike = HeadlessClickTests.prepare(Self.shop([Self.button("Add to cart – Bananas", Self.shown, visible: true),
                                                          Self.button("Add to cart – Milk", Self.hidden, visible: false)]))
        #expect(alike.find?.match == "alike")
        #expect(alike.find?.hits.isEmpty == true)
        #expect(alike.find?.count == 2)
        #expect(alike.find?.visible == 1)
    }
}
