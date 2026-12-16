import AppKit
import Foundation
import Testing
@testable import Familiar

/// #287 (second cause, run 2 of #286): on a web page `<label for=x>Password</label><input id=x>` gives two exact hits
/// for "Password", the label's text and the field. `--type` keeps only the hits that are fields before it counts them,
/// so the natural `--into "Password"` (or "Email") finds the one field. Click and `--find` are unchanged.
@Suite @MainActor
struct TypeFieldFilterTests {
    typealias T = TypeIntoTests

    static func label(_ name: String, y: CGFloat = 200) -> PageElement { T.field("AXStaticText", name, y: y) }

    @Test func aLabelledFieldIsTheOneHit() {
        let page = T.window([Self.label("Email"), T.field("AXTextField", "Email", y: 340)])
        let r = T.prepare(page, "Email")
        #expect(r.ok && r.exit == 0 && r.hit_token != nil && r.guard == "safe")
        let (f, hit) = T.fire(page, "Email", expect: T.tokens(page, "Email"))
        #expect(f.ok && hit?.role == "AXTextField" && hit?.label == "Email")
    }

    @Test func aButtonOfTheSameNameDoesntStopTheField() {
        let page = T.window([T.field("AXButton", "Search", y: 200), T.field("AXTextField", "Search", y: 340)])
        let (f, hit) = T.fire(page, "Search", expect: T.tokens(page, "Search"))
        #expect(f.ok && hit?.role == "AXTextField")
    }

    @Test func twoFieldsOfTheSameNameAreStillNotUnique() {
        let page = T.window([Self.label("Note"), T.field("AXTextField", "Note", y: 340), T.field("AXTextArea", "Note", y: 370)])
        let r = T.prepare(page, "Note")
        #expect(!r.ok && r.exit == 8 && r.reason == "not_unique" && r.hit_token == nil)
    }

    @Test func aLabelAloneIsNotAField() {
        let r = T.prepare(T.window([Self.label("Note")]), "Note")
        #expect(!r.ok && r.exit == 8 && r.reason == "not_a_field")
        let two = T.prepare(T.window([Self.label("Note"), T.field("AXButton", "Note", y: 340)]), "Note")
        #expect(!two.ok && two.exit == 8 && two.reason == "not_a_field")
        // Mutant f03 (filter only when there are several hits): one hidden or disabled non-field is still not a field.
        let hidden = T.prepare(T.window([T.field("AXStaticText", "Note", visible: false, y: 340)]), "Note")
        #expect(hidden.exit == 8 && hidden.reason == "not_a_field")
        let off = T.prepare(T.window([T.field("AXButton", "Note", enabled: false, y: 340)]), "Note")
        #expect(off.exit == 8 && off.reason == "not_a_field")
    }

    @Test func aLabelledPasswordFieldIsStillForbidden() {
        let page = T.window([Self.label("Password", y: 290), T.password])
        let r = T.prepare(page, "Password")
        #expect(!r.ok && r.exit == 7 && r.reason == "guard_forbidden" && r.hit_token == nil)
    }

    @Test func theSurvivingFieldMustStillBeVisibleAndEnabled() {
        let hidden = T.window([Self.label("Note"), T.field("AXTextField", "Note", visible: false, y: 340)])
        #expect(T.prepare(hidden, "Note").reason == "not_visible")
        let off = T.window([Self.label("Note"), T.field("AXTextField", "Note", enabled: false, y: 340)])
        #expect(T.prepare(off, "Note").reason == "disabled")
    }

    @Test func aSecondFieldOfTheNameByFireTimeRefuses() {
        let before = T.window([Self.label("Note"), T.field("AXTextField", "Note", y: 340)])
        let tokens = T.tokens(before, "Note")
        #expect(!tokens.1.isEmpty)
        let after = T.window([Self.label("Note"), T.field("AXTextField", "Note", y: 340), T.field("AXTextField", "Note", y: 400)])
        let (r, hit) = T.fire(after, "Note", expect: tokens)
        #expect(!r.ok && hit == nil && r.hit_token == nil)
    }

    @Test func clickStillCountsTheLabel() {
        let page = T.window([Self.label("Email"), T.field("AXTextField", "Email", y: 340)])
        let click = HeadlessClick.decide(page, HeadlessClick.Ask(name: "Email", role: nil, key: T.key), front: true).0
        #expect(!click.ok && click.reason == "not_unique")
    }
}
