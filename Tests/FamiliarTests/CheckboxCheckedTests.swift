import AppKit
import Foundation
import Testing
@testable import Familiar

/// #288: a checkbox's ticked state. The reader keeps it as `checked` (AXValue 1 true, 0 false; mixed, unreadable or any
/// other role nil, never false), `--find` reports it, a named click's hit token covers it, so a box that flipped
/// between `--prepare` and `--fire` is never pressed, and the fire report reads it back after the press.
@Suite @MainActor
struct CheckboxCheckedTests {
    static let key = HeadlessClickTests.key
    static let at = CGRect(x: 10, y: 10, width: 16, height: 16)

    static func read(_ role: String, _ attributes: [String: Any]) -> PageElement? {
        PageWalk.element(FakeNode(role, attributes, frame: at), role: role, document: 0, visibleArea: nil)
    }

    static func box(_ checked: Bool?, name: String = "Remember me") -> PageElement {
        var e = HeadlessReadTests.element("AXCheckBox", name, at, kind: "checkbox")
        e.checked = checked
        return e
    }

    static func page(_ e: PageElement) -> PageSnapshot { HeadlessReadTests.page("https://forms.example/settings", [e]) }

    // MARK: - Reading

    @Test func aCheckboxsValueIsItsCheckedState() {
        #expect(Self.read("AXCheckBox", ["AXTitle": "Remember me", "AXValue": 1])?.checked == true)
        #expect(Self.read("AXCheckBox", ["AXTitle": "Remember me", "AXValue": 0])?.checked == false)
        #expect(Self.read("AXCheckBox", ["AXTitle": "Dark mode", "AXSubrole": "AXSwitch", "AXValue": 1])?.checked == true)
        #expect(Self.read("AXCheckBox", ["AXTitle": "Dark mode", "AXSubrole": "AXSwitch", "AXValue": 0])?.checked == false)
    }

    @Test func mixedUnreadableOrAnotherRoleIsUnknownNeverFalse() {
        #expect(Self.read("AXCheckBox", ["AXTitle": "Select all", "AXValue": 2])?.checked == nil)
        #expect(Self.read("AXCheckBox", ["AXTitle": "Select all"])?.checked == nil)
        #expect(Self.read("AXCheckBox", ["AXTitle": "Select all", "AXValue": -1])?.checked == nil)
        #expect(Self.read("AXButton", ["AXTitle": "Save", "AXValue": 1])?.checked == nil)
        #expect(Self.read("AXRadioButton", ["AXTitle": "Small", "AXValue": 1])?.checked == nil)
        #expect(Self.read("AXTextField", ["AXTitle": "Count", "AXValue": "1"])?.checked == nil)
    }

    @Test func findReportsItAndLeavesItOutWhenUnknown() throws {
        let found = HeadlessRead.find("Remember me", role: nil, in: Self.page(Self.box(true)))
        #expect(found.hits.first?.checked == true)
        let off = HeadlessRead.find("Remember me", role: nil, in: Self.page(Self.box(false)))
        #expect(off.hits.first?.checked == false)
        let button = HeadlessClick.decide(HeadlessClickTests.shop(), HeadlessClick.Ask(name: "Add to cart", role: nil, key: Self.key),
                                          front: true).0
        #expect(button.find?.hits.first?.checked == nil && !HeadlessClick.json(button).contains("checked"))
        let r = HeadlessClick.decide(Self.page(Self.box(false)), HeadlessClick.Ask(name: "Remember me", role: nil, key: Self.key),
                                     front: true).0
        #expect(HeadlessClick.json(r).contains("\"checked\":false"))
    }

    // MARK: - The hit token

    @Test func theTokenDiffersWhenOnlyTheStateDiffers() {
        let on = HeadlessClick.hitToken(Self.box(true), key: Self.key)
        let off = HeadlessClick.hitToken(Self.box(false), key: Self.key)
        let unknown = HeadlessClick.hitToken(Self.box(nil), key: Self.key)
        #expect(on != off && on != unknown && off != unknown)
    }

    @Test func everyOtherControlsTokenIsAsBefore() {
        let e = HeadlessClickTests.cart
        let before = HeadlessClick.mac(Self.key, ["hit", e.role, e.kind, NoteAnchor.norm(e.label) ?? "", "", "",
                                                  HeadlessClick.guardWord(e, inSheet: false).word].joined(separator: "|"))
        #expect(HeadlessClick.hitToken(e, key: Self.key) == before)
        #expect(HeadlessClick.hitToken(Self.box(nil), key: Self.key)
                == HeadlessClick.mac(Self.key, ["hit", "AXCheckBox", "checkbox", NoteAnchor.norm("Remember me") ?? "", "", "",
                                                HeadlessClick.guardWord(Self.box(nil), inSheet: false).word].joined(separator: "|")))
    }

    @Test func aBoxThatFlippedSincePrepareIsNotPressed() {
        let prepared = HeadlessClick.decide(Self.page(Self.box(false)), HeadlessClick.Ask(name: "Remember me", role: nil, key: Self.key),
                                            front: true).0
        let expect = (prepared.page_token ?? "", prepared.hit_token ?? "")
        #expect(prepared.ok && !expect.1.isEmpty)
        let (r, hit) = HeadlessClick.decide(Self.page(Self.box(true)),
                                            HeadlessClick.Ask(name: "Remember me", role: nil, key: Self.key, fire: true,
                                                              expect: expect, namedApproval: "Remember me"), front: true)
        #expect(!r.ok && r.exit == 6 && r.reason == "control_changed" && hit == nil)
        let (same, sameHit) = HeadlessClick.decide(Self.page(Self.box(false)),
                                                   HeadlessClick.Ask(name: "Remember me", role: nil, key: Self.key, fire: true,
                                                                     expect: expect, namedApproval: "Remember me"), front: true)
        #expect(same.ok && sameHit != nil)
    }

    // MARK: - After the press

    final class Pressed { var count = 0 }

    func fire(before: PageElement, after: PageElement?) -> (Int32, HeadlessClick.Report, Int) {
        let told = HeadlessReadTests.Told()
        let pressed = Pressed()
        let r = HeadlessClick.decide(Self.page(before), HeadlessClick.Ask(name: before.label ?? "", role: nil, key: Self.key),
                                     front: true).0
        let pages: [PageSnapshot?] = [Self.page(before), after.map(Self.page) ?? HeadlessReadTests.page("https://forms.example/settings", [])]
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: pages),
                                        isFront: { _ in true }, spend: { _ in true },
                                        resolve: { _, _ in .pressing { pressed.count += 1; return true } })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", before.label ?? "", "--fire", "--json", "--token", Self.key,
                                      "--expect", (r.page_token ?? "") + "," + (r.hit_token ?? ""),
                                      "--named-approval", before.label ?? ""], hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, pressed.count)
    }

    @Test func theFireReportReadsTheStateBackAfterThePress() {
        let (code, report, pressed) = fire(before: Self.box(false), after: Self.box(true))
        #expect(code == 0 && pressed == 1 && report.pressed == true && report.checked == true && report.changed == true)
        let stuck = fire(before: Self.box(false), after: Self.box(false))
        #expect(stuck.0 == 0 && stuck.1.checked == false && stuck.1.changed == false)
    }

    @Test func noReadBackWhenTheBoxIsGoneOrUnknown() {
        let gone = fire(before: Self.box(false), after: nil)
        #expect(gone.0 == 0 && gone.1.pressed == true && gone.1.checked == nil)
        let mixed = fire(before: Self.box(false), after: Self.box(nil))
        #expect(mixed.1.checked == nil)
        var twin = Self.box(true)
        twin.frame = CGRect(x: 10, y: 60, width: 16, height: 16)
        let told = HeadlessReadTests.Told()
        let r = HeadlessClick.decide(Self.page(Self.box(false)), HeadlessClick.Ask(name: "Remember me", role: nil, key: Self.key),
                                     front: true).0
        var after = Self.page(Self.box(true))
        after.elements.append(twin)
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: [Self.page(Self.box(false)), after]),
                                        isFront: { _ in true }, spend: { _ in true }, resolve: { _, _ in .pressing { true } })
        var out: [String] = []
        _ = HeadlessClick.run(["--click", "Remember me", "--fire", "--json", "--token", Self.key,
                               "--expect", (r.page_token ?? "") + "," + (r.hit_token ?? ""), "--named-approval", "Remember me"],
                              hands: hands) { out.append($0) }
        let two = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        #expect(two.pressed == true && two.checked == nil)
    }
}
