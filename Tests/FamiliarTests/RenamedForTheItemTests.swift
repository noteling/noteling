import AppKit
import Foundation
import Testing
@testable import Familiar

/// A hint whose control gained or lost the item's own name ("Add to cart" then, "Add to cart - <this item>" now), when it
/// would be missing: on the one control of its role named so, the words that differ being most of the item's name by the
/// page's address and none of them a word that commits. On pages like this, a bullet or a slash before each page's own
/// item. Names and pages are made up.
@Suite @MainActor
struct RenamedForTheItemTests {
    typealias Lamp = ItemNameHintTests
    typealias V = ItemNameInViewTests
    typealias C = ChangingCountsTests

    nonisolated static func u(_ slug: String) -> String { "https://shop.example/ip/\(slug)/1234567" }
    nonisolated static let lamp = u("Green-Velvet-Table-Lamp"), chair = u("Solid-Oak-Dining-Chair")
    nonisolated static let lampName = "Green Velvet Table Lamp", chairName = "Solid Oak Dining Chair"
    /// The two Walmart lamps' addresses (`ItemNameHintTests`), for the arguments.
    nonisolated static let walmartA = "https://www.walmart.com/ip/Better-Homes-Gardens-13-in-Green-Velvet-Pleated-Shade-Portable-Table-Lamp/20087608457"
    nonisolated static let walmartB = "https://www.walmart.com/ip/Home-Decor-Collection-18-in-Ribbed-Ceramic-Table-Lamp-with-Ivory-Pleated-Shade/5395422942"
    static let spot = C.spot, elsewhere = C.elsewhere, away = C.away

    static func control(_ label: String, _ frame: CGRect? = elsewhere, role: String = "AXButton", visible: Bool = true) -> PageElement {
        C.button(label, frame, role: role, visible: visible)
    }

    /// A hint kept on page `url`, for this page or (kind) for pages like it.
    static func hint(_ label: String, on url: String = lamp, kind: Bool = false, role: String = "AXButton") -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Walmart", url: url)
        anchor.role = role
        anchor.label = label
        anchor.rect = [0.6, 0.375, 0.2, 0.05]
        if kind { anchor.pattern = PagePattern.of(anchor.page!).description }
        return StickyNote(id: "renamed", anchor: anchor, kind: "tip", text: "t", by: "x", at: "2026-11-30", confirmed: "2026-11-30")
    }

    static func on(_ url: String, _ elements: [PageElement]) -> PageSnapshot { Lamp.page(url, elements) }

    static func renamed(_ note: StickyNote, on page: PageSnapshot) -> Bool {
        WandController.place([note], page: page, primaryMaxY: PenSavePathTests.Pen.top).placed.first?.renamed == true
    }

    // MARK: on the hint's own page

    /// The first-character check only saves reading: with or without it, the same names start alike.
    @Test func lookingAtTheFirstCharacterChangesNothing() {
        func without(_ label: String, _ hint: String) -> Bool {
            guard let head = NoteAnchor.norm(String(label.prefix(40))) else { return false }
            if head.count < 10 { return NoteAnchor.norm(label).map { $0.prefix(10) == hint.prefix(10) } ?? false }
            return head.prefix(10) == hint.prefix(10)
        }
        let labels = ["Add to cart", "add to cart - lamp", "  Add to cart", "\tAdd\nto  cart", "\u{00A0}Add to cart", "ADD TO CART",
                      "Add", "", "   ", String(repeating: " ", count: 45) + "Add to cart", "İstanbul tours today", "Σave for later",
                      "Éclairs and more", "e\u{0301}clairs and more", "• Add to cart", "Save for later", "Add to cartography"]
        let hints = ["add to cart", "add", "save for later", "i̇stanbul tours", "σave for later", "éclairs and more", "• add to cart", "x"]
        for label in labels { for hint in hints {
            #expect(NoteAnchor.startsAlike(label, hint) == without(label, hint), "\(label.debugDescription) / \(hint)")
        } }
    }

    @Test(arguments: ["AXButton", "AXLink"], [("Add to cart", "Add to cart - \(lampName)"), ("Add to cart", "Add to cart • \(lampName)"),
                                             ("Add to cart", "Add to cart \(lampName)"), ("Add to cart - \(lampName)", "Add to cart"),
                                             ("Add to list", "Add to list: \(lampName)")])
    func onItsOwnPageTheItemsNameMayComeOrGo(_ role: String, _ names: (String, String)) {
        for kind in [false, true] {
            let note = Self.hint(names.0, kind: kind, role: role), page = Self.on(Self.lamp, [Self.control(names.1, role: role)])
            #expect(V.landing(note, on: page) == .on(Self.elsewhere), "\(names) kind \(kind)")
            // For pages like this a dash or a colon was enough before: the name is like the hint's.
            if !kind { #expect(Self.renamed(note, on: page)) }
        }
    }

    /// The real page's long title, "&" and all, and the item's control among the like items' and a cart's.
    @Test func amongOthersItIsTheItemsOwn() {
        let walmart = Self.hint("Add to cart", on: Lamp.urlA)
        #expect(V.landing(walmart, on: Self.on(Lamp.urlA, [Self.control("Add to cart - \(Lamp.titleA)")])) == .on(Self.elsewhere))
        let note = Self.hint("Add to cart")
        let carousel = Self.control("Add to cart - Table Lamp", Self.spot)
        #expect(V.landing(note, on: Self.on(Self.lamp, [carousel, Self.control("Add to cart - \(Self.lampName)")])) == .on(Self.elsewhere))
        let list = Self.hint("Add to list")
        let both = [Self.control("Add to cart - \(Self.lampName)", Self.spot), Self.control("Add to list - \(Self.lampName)")]
        #expect(V.landing(list, on: Self.on(Self.lamp, both)) == .on(Self.elsewhere))
        let remove = [Self.control("Remove \(Self.lampName)", Self.spot), Self.control("Add to cart - \(Self.lampName)")]
        #expect(V.landing(note, on: Self.on(Self.lamp, remove)) == .on(Self.elsewhere))
    }

    @Test func scrolledAwayItIsFurtherDown() {
        #expect(V.landing(Self.hint("Add to cart"), on: Self.on(Self.lamp, [Self.control("Add to cart - \(Self.lampName)", Self.away, visible: false)])) == .below)
    }

    /// Its own name anywhere on the page, in view or not: there, or further down, never on the renamed one.
    @Test func itsOwnNameOnThePageRulesItOut() {
        let note = Self.hint("Add to cart"), renamed = Self.control("Add to cart - \(Self.lampName)")
        #expect(V.landing(note, on: Self.on(Self.lamp, [Self.control("Add to cart", Self.spot), renamed])) == .on(Self.spot))
        #expect(V.landing(note, on: Self.on(Self.lamp, [Self.control("Add to cart", Self.away, visible: false), renamed])) == .below)
        #expect(V.landing(note, on: Self.on(Self.lamp, [Self.control("Add to cart", nil), renamed])) == .missing)
    }

    @Test func twoSuchControlsAreNone() {
        let note = Self.hint("Add to cart")
        let one = Self.control("Add to cart - \(Self.lampName)"), two = Self.control("Add to cart • \(Self.lampName)", Self.spot)
        #expect(V.landing(note, on: Self.on(Self.lamp, [one, two])) == .missing)
        #expect(V.landing(note, on: Self.on(Self.lamp, [one, Self.control("Add to cart \(Self.lampName)", Self.away, visible: false)])) == .missing)
        // Another role is not such a control, nor is the text inside the button.
        #expect(V.landing(note, on: Self.on(Self.lamp, [one, Self.control("Add to cart • \(Self.lampName)", Self.spot, role: "AXLink")])) == .on(Self.elsewhere))
        #expect(V.landing(note, on: Self.on(Self.lamp, [Self.control("Add to cart - \(Self.lampName)", role: "AXLink")])) == .missing)
        #expect(V.landing(Self.hint("Add to cart", role: "AXStaticText"), on: Self.on(Self.lamp, [one])) == .missing)
    }

    /// A page read in part, or still loading, may have the other one: none.
    @Test func aPageReadInPartHasNone() {
        let note = Self.hint("Add to cart")
        var page = Self.on(Self.lamp, [Self.control("Add to cart - \(Self.lampName)")])
        page.truncated = true
        #expect(V.landing(note, on: page) == .missing)
        page.truncated = false
        page.loading = true
        #expect(V.landing(note, on: page) == .missing)
    }

    /// The words that differ aren't most of this item's name by its address, or the names share less than ten
    /// characters of whole words.
    @Test(arguments: [("Write a review for lamp", "Write a review for chair"), ("Write a review for lamp", "Write a review for velvet lamp"),
                      ("Write a review for lamp", "Write a review for lamp shade"), ("Write a review", "Write a review for \(lampName)"),
                      ("Add to cart", "Add to cart - \(chairName)"), ("Add to cart", "Add to cart - \(lampName), Set of 2"),
                      ("Add to cart", "Add to list - \(lampName)"), ("View all orders", "View all orders today"),
                      ("Delete this item", "Delete this item now"), ("Remove", "Remove \(lampName)"), ("Add to cart", "Add to cart - Table Lamp")])
    func otherWordsStayMissing(_ names: (String, String)) {
        #expect(V.landing(Self.hint(names.0), on: Self.on(Self.lamp, [Self.control(names.1)])) == .missing, "\(names)")
    }

    /// Most of the item's name is 60% of the address's words of three letters or more: six of the lamp's ten are, five
    /// aren't. A word of three letters counts ("Big Red Toy" is three of five), one of two letters doesn't.
    @Test func mostOfTheItemsNameIsSixOfTen() {
        let six = "Add to cart - Green Velvet Pleated Shade Portable Lamp", five = "Add to cart - Green Velvet Pleated Shade Lamp"
        #expect(V.landing(Self.hint("Add to cart", on: Self.walmartA), on: Self.on(Self.walmartA, [Self.control(six)])) == .on(Self.elsewhere))
        #expect(V.landing(Self.hint("Add to cart", on: Self.walmartA), on: Self.on(Self.walmartA, [Self.control(five)])) == .missing)
        let toy = Self.u("Big-Red-Toy-Box-Wagon")
        #expect(V.landing(Self.hint("Add to cart", on: toy), on: Self.on(toy, [Self.control("Add to cart - Big Red Toy")])) == .on(Self.elsewhere))
        #expect(V.landing(Self.hint("Add to cart", on: toy), on: Self.on(toy, [Self.control("Add to cart - Big Red")])) == .missing)
        // Ten characters shared before the change, nine not.
        let tenth = Self.u("Lamp-Velvet-Green-Table")
        #expect(V.landing(Self.hint("Add a lamp", on: tenth), on: Self.on(tenth, [Self.control("Add a lamp Velvet Green Table")])) == .on(Self.elsewhere))
        #expect(V.landing(Self.hint("Add a lam", on: tenth), on: Self.on(tenth, [Self.control("Add a lam Lamp Velvet Green Table")])) == .missing)
        // Nine characters of whole words, though both names start with the same ten.
        #expect(V.landing(Self.hint("Add a lam Lamp", on: tenth), on: Self.on(tenth, [Self.control("Add a lam Velvet Green Table Lamp")])) == .missing)
    }

    /// An address that is itself an action: the words that differ would make the control one that commits.
    @Test func wordsThatCommitAreNeverTheItemsName() {
        let account = Self.u("how-to-delete-your-account-forever")
        for there in ["Account settings - how to delete your account forever", "Account settings - delete your account forever"] {
            #expect(V.landing(Self.hint("Account settings", on: account), on: Self.on(account, [Self.control(there)])) == .missing, "\(there)")
            #expect(V.landing(Self.hint(there, on: account), on: Self.on(account, [Self.control("Account settings")])) == .missing, "\(there) gone")
        }
        // The same shape with a word that doesn't commit is found: it is the word that rules it out.
        let change = Self.u("how-to-change-your-account-forever")
        #expect(V.landing(Self.hint("Account settings", on: change), on: Self.on(change, [Self.control("Account settings - change your account forever")])) == .on(Self.elsewhere))
        // Accepted: an item whose own name has such a word stays missing on its own page.
        let book = Self.u("Leather-Bound-Recipe-Book-Large")
        #expect(V.landing(Self.hint("Add to cart", on: book), on: Self.on(book, [Self.control("Add to cart - Leather Bound Recipe Book Large")])) == .missing)
    }

    // MARK: on another page of the kind

    @Test(arguments: ["AXButton", "AXLink"], ["•", "·", "/"])
    func onPagesLikeThisABulletOrASlashSetsTheItemApart(_ role: String, _ mark: String) {
        let note = Self.hint("Add to cart \(mark) \(Self.lampName)", kind: true, role: role)
        let page = Self.on(Self.chair, [Self.control("Remove \(Self.chairName)", Self.spot, role: role), Self.control("Add to cart \(mark) \(Self.chairName)", role: role)])
        #expect(V.landing(note, on: page) == .on(Self.elsewhere), "\(mark)")
        #expect(Self.renamed(note, on: page))
        // Scrolled away: further down.
        #expect(V.landing(note, on: Self.on(Self.chair, [Self.control("Add to cart \(mark) \(Self.chairName)", Self.away, role: role, visible: false)])) == .below)
        // One like the hint's further down: further down, not on the bulleted one.
        let like = Self.control("Add to cart \(mark) \(Self.lampName) - Large", Self.away, role: role, visible: false)
        #expect(V.landing(note, on: Self.on(Self.chair, [like, Self.control("Add to cart \(mark) \(Self.chairName)", role: role)])) == .below)
        // Only on pages of the kind: a hint for its own page alone is on its own control or none.
        #expect(V.landing(Self.hint("Add to cart \(mark) \(Self.lampName)", role: role), on: page) == .missing)
    }

    /// What follows the bullet is a value, a word of the item, or not this page's item.
    @Test(arguments: [("Sort by price / low to high", "Sort by price / high to low", lamp, chair),
                      ("Sort by price • low to high", "Sort by price • high to low", lamp, chair),
                      ("Sort by price · low to high", "Sort by price · high to low", lamp, chair),
                      ("Pickup or delivery / pickup", "Pickup or delivery / delivery", lamp, chair),
                      ("Filter by brand • Google", "Filter by brand • Apple", u("Google-Pixel-8-Phone-Case"), u("Apple-iPhone-15-Phone-Case")),
                      ("Add to cart • lamp", "Add to cart • chair", lamp, chair),
                      ("Add to cart • \(lampName)", "Add to cart • \(lampName)", lamp, chair),
                      ("Add to cart • \(lampName)", "Remove from cart • \(chairName)", lamp, chair),
                      ("Add to cart • \(lampName)", "Add to cart - \(chairName)", lamp, chair),
                      ("Add to cart • \(lampName)", "Add to cart • Oak Chair", lamp, chair),
                      ("Add to cart • lamp", "Add to cart • \(chairName)", lamp, chair),
                      ("Add to cart \(lampName)", "Add to cart \(chairName)", lamp, chair),
                      ("Add to cart \(lampName)", "Add to cart • \(chairName)", lamp, chair),
                      ("Add to cart • \(lampName)", "Add to cart \(chairName)", lamp, chair),
                      ("Add to cart • lamp", "Add to cart • chair", walmartA, walmartB)])
    func otherBulletsStayMissing(_ c: (String, String, String, String)) {
        let landing = V.landing(Self.hint(c.0, on: c.2, kind: true), on: Self.on(c.3, [Self.control(c.1)]))
        #expect(landing == .missing || (c.0 == c.1 && landing == .on(Self.elsewhere)), "\(c.0) → \(c.1)")
    }

    // MARK: the pen

    /// Pointed at, the control has the hint the page's reading put there, for its own: right-click changes it in place.
    @Test func thePenHasTheHintOnItsRenamedControl() {
        let note = Self.hint("Add to cart", on: Lamp.urlA), now = Self.control("Add to cart - \(Lamp.titleA)", Self.spot)
        let c = C.pen(note, read: Lamp.page(Lamp.urlA, [now])).controller
        #expect(c.notes(on: C.target(now)).map(\.id) == [note.id])
        #expect(c.ownNote(on: C.target(now))?.id == note.id)
        #expect(c.ownNote(on: C.target(now, at: Self.spot.offsetBy(dx: 3, dy: 0))) == nil)
        // Another role at the same place, or before the reading is back: a new hint.
        #expect(c.ownNote(on: C.target(Self.control("Add to cart - \(Lamp.titleA)", Self.spot, role: "AXLink"))) == nil)
        #expect(C.pen(note, read: nil).controller.ownNote(on: C.target(now)) == nil)
        #expect(!WandController.belongs(note, to: AXElementInfo(role: "AXButton", title: "Add to cart - \(Lamp.titleA)")))
    }
}
