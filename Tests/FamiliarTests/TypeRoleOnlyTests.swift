import AppKit
import Foundation
import Testing
@testable import Familiar

/// #287 (#278 PR 3): `--type TEXT --role R` with no `--into` targets the one editable field of role R, only when the
/// whole window has exactly one and it has no name (TextEdit's document body). Made-up windows; nothing is typed.
@Suite @MainActor
struct TypeRoleOnlyTests {
    typealias T = TypeIntoTests
    static let key = T.key

    /// TextEdit's body: an AXTextArea with no title, description or placeholder.
    static let body = PageElement(kind: "text area", role: "AXTextArea", label: nil, value: nil,
                                  frame: CGRect(x: 20, y: 80, width: 600, height: 400), visible: true, enabled: true,
                                  document: 0)

    static func ask(_ role: String? = "AXTextArea", fire: Bool = false, expect: (String, String)? = nil,
                    named: String? = nil, submit: Bool = false) -> HeadlessClick.Ask {
        var a = HeadlessClick.Ask(name: "", role: role, key: key, fire: fire, expect: expect, namedApproval: named)
        a.text = "hello"
        a.submit = submit
        return a
    }

    static func window(_ fields: [PageElement] = [body]) -> PageSnapshot { T.window(fields, title: "Untitled") }

    static func prepare(_ page: PageSnapshot? = nil, role: String? = "AXTextArea") -> HeadlessClick.Report {
        HeadlessClick.decideType(page ?? window(), ask(role), front: true).0
    }

    static func tokens(_ page: PageSnapshot? = nil) -> (String, String) {
        let r = prepare(page)
        return (r.page_token ?? "", r.hit_token ?? "")
    }

    /// Mutant r11 (94c9272): even past askType, an empty name with no role (or a blank one) is never role-only, so it
    /// can't take every element of the window as its candidates.
    @Test(arguments: [nil, "", "  "] as [String?])
    func anEmptyNameWithoutARoleFindsNothing(role: String?) {
        let page = Self.window([Self.body])
        #expect(!HeadlessClick.roleOnly(Self.ask(role)))
        let r = HeadlessClick.decideType(page, Self.ask(role), front: true)
        #expect(!r.0.ok && r.0.exit == 1 && r.0.reason == "not_found" && r.0.hit_token == nil && r.1 == nil)
    }

    // MARK: - Arguments (bound 1)

    @Test func roleWithoutIntoIsRead() throws {
        let a = try HeadlessClick.askType(["--type", "x", "--role", "AXTextArea", "--json", "--token", Self.key,
                                           "--prepare"]).get()
        #expect(a.name == "" && a.role == "AXTextArea" && a.text == "x")
    }

    @Test(arguments: [
        ["--type", "x", "--json", "--token", TypeIntoTests.key, "--prepare"],
        ["--type", "x", "--into", "", "--role", "AXTextArea", "--json", "--token", TypeIntoTests.key, "--prepare"],
        ["--type", "x", "--into", "  ", "--role", "AXTextArea", "--json", "--token", TypeIntoTests.key, "--prepare"],
        ["--type", "x", "--role", "", "--json", "--token", TypeIntoTests.key, "--prepare"],
        ["--type", "x", "--role", " ", "--json", "--token", TypeIntoTests.key, "--prepare"],
    ])
    func noIntoNeedsARoleAndABlankIntoIsStillRefused(args: [String]) {
        if case .success = HeadlessClick.askType(args) { Issue.record("accepted \(args)") }
    }

    // MARK: - Prepare (bounds 2, 3)

    @Test func theOneUnnamedFieldOfTheRoleGivesTokens() {
        let r = Self.prepare()
        #expect(r.ok && r.exit == 0 && r.reason == nil && r.guard == "safe")
        #expect(HeadlessClick.isToken(r.page_token) && HeadlessClick.isToken(r.hit_token))
        #expect(r.find?.count == 1 && r.find?.role == "AXTextArea")
    }

    @Test func aKindWordWorksAsTheRole() {
        #expect(Self.prepare(role: "text area").ok)
    }

    @Test func twoFieldsOfTheRoleAreNotUniqueAndSayHowMany() {
        var other = Self.body
        other.frame = CGRect(x: 20, y: 500, width: 600, height: 100)
        let r = Self.prepare(Self.window([Self.body, other]))
        #expect(!r.ok && r.exit == 8 && r.reason == "not_unique" && r.find?.count == 2 && r.hit_token == nil)
    }

    @Test func aSecondFieldOffScreenStillCounts() {
        var hidden = Self.body
        hidden.visible = false
        hidden.frame = CGRect(x: 20, y: 2000, width: 600, height: 100)
        let r = Self.prepare(Self.window([Self.body, hidden]))
        #expect(!r.ok && r.exit == 8 && r.reason == "not_unique" && r.find?.count == 2)
    }

    @Test func aNamedSecondFieldStillCounts() {
        let named = T.field("AXTextArea", "Notes", y: 520)
        let r = Self.prepare(Self.window([Self.body, named]))
        #expect(!r.ok && r.exit == 8 && r.reason == "not_unique" && r.find?.count == 2)
    }

    @Test func noFieldOfTheRoleIsNotFound() {
        let r = Self.prepare(Self.window([T.field("AXTextField", "Subject", y: 40)]))
        #expect(!r.ok && r.exit == 1 && r.reason == "not_found" && r.find?.count == 0 && r.hit_token == nil)
    }

    @Test func aReadThatStoppedShortCantProveThereIsOnlyOne() {
        var page = Self.window()
        page.truncated = true
        let r = Self.prepare(page)
        #expect(!r.ok && r.exit == 5 && r.hit_token == nil)
    }

    @Test func aNamedSingleFieldIsRefusedAndPointsToInto() {
        let r = Self.prepare(Self.window([T.field("AXTextArea", "Message")]))
        #expect(!r.ok && r.exit == 8 && r.reason == "named_field" && r.hit_token == nil)
        #expect(r.error?.contains("--into") == true)
    }

    @Test func nonFieldsOfOtherRolesDoNotCount() {
        // The native window's buttons and menu items carry no name here, yet only fields of the role count.
        let r = Self.prepare(Self.window([Self.body, T.field("AXButton", "", y: 40)]))
        #expect(r.ok && r.find?.count == 1)
    }

    @Test func aRoleThatIsNotAFieldIsNotAField() {
        var button = Self.body
        button.role = "AXButton"; button.kind = "button"
        let r = Self.prepare(Self.window([button]), role: "AXButton")
        #expect(!r.ok && r.exit == 8 && r.reason == "not_a_field" && r.hit_token == nil)
    }

    // MARK: - Guards unchanged (bound 5)

    @Test func anUnnamedSecureFieldIsStillForbidden() {
        let secure = PageElement(kind: "password field", role: "AXTextField", label: nil, value: nil,
                                 frame: CGRect(x: 20, y: 80, width: 200, height: 24), visible: true, enabled: true,
                                 document: 0, subrole: "AXSecureTextField")
        let r = HeadlessClick.decideType(Self.window([secure]), Self.ask("AXTextField"), front: true).0
        #expect(!r.ok && r.exit == 7 && r.reason == "guard_forbidden" && r.hit_token == nil)
    }

    @Test func submitStillNeedsTheFieldsNameSoAnUnnamedFieldIsNeverSubmitted() {
        let (r, hit) = HeadlessClick.decideType(Self.window(), Self.ask(fire: true, expect: Self.tokens(), named: "",
                                                                         submit: true), front: true)
        #expect(r.exit == 7 && r.reason == "guard_confirm" && hit == nil)
    }

    // MARK: - Fire (bound 4)

    @Test func fireWithTheTokensMayType() {
        let (r, hit) = HeadlessClick.decideType(Self.window(), Self.ask(fire: true, expect: Self.tokens()), front: true)
        #expect(r.ok && r.exit == 0 && hit == Self.body)
    }

    @Test func aSecondFieldAppearingBeforeFireIsPageChanged() {
        let before = Self.tokens()
        var other = Self.body
        other.frame = CGRect(x: 20, y: 500, width: 600, height: 100)
        let (r, hit) = HeadlessClick.decideType(Self.window([Self.body, other]), Self.ask(fire: true, expect: before),
                                                front: true)
        #expect(r.exit == 6 && hit == nil)
    }

    @Test func theFieldGainingANameBeforeFireIsPageChanged() {
        let before = Self.tokens()
        var named = Self.body
        named.label = "Body"
        let (r, hit) = HeadlessClick.decideType(Self.window([named]), Self.ask(fire: true, expect: before), front: true)
        #expect(r.exit == 6 && hit == nil)
    }

    @Test func aNamedTypesTokensNeverFireARoleOnlyType() {
        // A named --type on a field with the same role, value and frame: its hit token is not the role-only one.
        let named = HeadlessClick.decideType(Self.window([T.field("AXTextArea", "Message")]), T.ask("Message"), front: true).0
        #expect(named.hit_token != nil && named.hit_token != Self.tokens().1)
    }

    @Test func theFieldsWhereAboutsAtFireMustStillBeUnnamed() {
        // LiveType.pick compares the live element's name to the hit's: an empty hit name matches only an unnamed field.
        let seen = LiveType.Seen(role: "AXTextArea", subrole: nil, title: "Notes", description: nil, placeholder: nil,
                                 enabled: true, settable: true)
        #expect(LiveType.pick([seen], for: Self.body) == nil)
        var bare = seen
        bare.title = nil
        #expect(LiveType.pick([bare], for: Self.body) == 0)
    }
}
