import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--find NAME --role R` and `--click NAME --role R` as their callers say the role. The Synthetics tools
/// (screen_glance, the click tool) describe `role` as "e.g. button, link" and pass it on unchanged; the page reader
/// keeps the Accessibility role ("AXButton") and the kind ("button"). A plain HTML <button>Add to cart</button> in
/// Chrome reads as role AXButton, kind button.
@Suite @MainActor
struct FindRoleWordTests {
    static let cart = CGRect(x: 500, y: 400, width: 200, height: 44)

    static func page(_ elements: [PageElement]) -> PageSnapshot {
        PageSnapshot(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Shop",
                     documents: [PageDocument(url: "https://shop.example/ip/milk/1", frame: CGRect(x: 0, y: 0, width: 1_000, height: 800))],
                     elements: elements, selectedText: nil, windowFrame: CGRect(x: 0, y: 0, width: 1_000, height: 800),
                     truncated: false, elapsed: 0.01)
    }

    static func element(_ role: String, _ kind: String, _ label: String) -> PageElement {
        PageElement(kind: kind, role: role, label: label, frame: cart, visible: true, enabled: true, document: 0)
    }

    static let shop = page([element("AXButton", "button", "Add to cart"), element("AXLink", "link", "Add to cart")])

    /// A pop-up button and a text field with the same name: "button" is not "pop-up button".
    static let menus = page([element("AXPopUpButton", "pop-up button", "Size"), element("AXTextField", "text field", "Size")])

    @Test func findTakesTheRoleWordTheGlanceToolSuggests() {
        let found = HeadlessRead.find("Add to cart", role: "button", in: Self.shop)
        #expect(found.match == "exact" && found.count == 1 && found.hits.first?.role == "AXButton")
        let link = HeadlessRead.find("Add to cart", role: "link", in: Self.shop)
        #expect(link.match == "exact" && link.count == 1 && link.hits.first?.role == "AXLink")
    }

    @Test func theReportForARoleWordIsFoundNotNotFound() {
        let report = HeadlessRead.report(Self.shop, trusted: true, find: "Add to cart", role: "button")
        #expect(report.exit == HeadlessRead.Exit.ok.rawValue)
    }

    @Test func clickTakesTheRoleWordToo() {
        #expect(HeadlessClick.exact("Add to cart", role: "button", in: Self.shop).count == 1)
        #expect(HeadlessClick.exact("Add to cart", role: "link", in: Self.shop).first?.role == "AXLink")
    }

    /// Case, spaces and hyphens don't matter in a role word: "Button", "text field", "Text-Field", "textfield".
    @Test func aRoleWordIgnoresCaseSpacesAndHyphens() {
        #expect(HeadlessRead.find("Add to cart", role: "Button", in: Self.shop).count == 1)
        for word in ["text field", "Text-Field", "textfield", "TEXT FIELD"] {
            #expect(HeadlessRead.find("Size", role: word, in: Self.menus).hits.map(\.role) == ["AXTextField"], "\(word)")
            #expect(HeadlessClick.exact("Size", role: word, in: Self.menus).map(\.role) == ["AXTextField"], "\(word)")
        }
    }

    @Test func buttonIsNotAPopUpButton() {
        #expect(HeadlessRead.find("Size", role: "button", in: Self.menus).count == 0)
        #expect(HeadlessClick.exact("Size", role: "button", in: Self.menus).isEmpty)
        #expect(HeadlessRead.find("Size", role: "pop-up button", in: Self.menus).hits.map(\.role) == ["AXPopUpButton"])
        #expect(HeadlessClick.exact("Size", role: "popup button", in: Self.menus).map(\.role) == ["AXPopUpButton"])
    }

    // Pins: the Accessibility role keeps working (exactly, as before), and a role word still narrows.
    @Test func theAccessibilityRoleStillWorksAndAWordStillNarrows() {
        #expect(HeadlessRead.find("Add to cart", role: "AXButton", in: Self.shop).count == 1)
        #expect(HeadlessClick.exact("Add to cart", role: "AXButton", in: Self.shop).count == 1)
        #expect(HeadlessRead.find("Add to cart", role: "checkbox", in: Self.shop).count == 0)
        #expect(HeadlessClick.exact("Add to cart", role: "checkbox", in: Self.shop).isEmpty)
        #expect(HeadlessRead.find("Add to cart", role: nil, in: Self.shop).count == 2)
        #expect(HeadlessClick.exact("Add to cart", role: nil, in: Self.shop).count == 2)
    }

    // Pin: stored hints keep their exact-role rule; a hint kept with role "button" (never written so) still agrees
    // with nothing but "button".
    @Test func storedHintRoleRuleIsUnchanged() {
        #expect(!NoteAnchor(role: "button", label: "Add to cart").roleAgrees("AXButton"))
        #expect(NoteAnchor(role: "AXButton", label: "Add to cart").roleAgrees("AXButton"))
    }
}
