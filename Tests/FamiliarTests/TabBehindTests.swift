import CoreGraphics
import Testing
@testable import Familiar

/// A window picked for a task that is a tab behind another one (#462): the refusal says so, but only when that is certain.
struct TabBehindTests {
    typealias Tabbed = WindowMatch.Tabbed
    static let full = CGRect(x: 240, y: 355, width: 640, height: 452)
    static func win(_ title: String = "Doc A", _ frame: CGRect = full, onScreen: Bool = false) -> WindowMatch.Listed {
        .init(id: 11, bounds: frame, title: title, onScreen: onScreen)
    }
    static func row(_ behind: [String], front: String = "Doc B", _ frame: CGRect? = full) -> Tabbed {
        .init(frame: frame, tabs: behind.map { .init(title: $0, selected: false) } + [.init(title: front, selected: true)])
    }

    @Test func aTabThatIsntInFrontIsOne() {
        #expect(WindowMatch.isTabBehind(Self.win(), in: [Self.row(["Doc A"])]))
        #expect(WindowMatch.isTabBehind(Self.win(), in: [Self.row(["Doc C"], .zero), Self.row(["Doc C", "Doc A"])]), "the second window's third tab")
        #expect(WindowMatch.isTabBehind(Self.win("Untitled"), in: [Self.row(["Untitled"], front: "Untitled")]), "two documents with one name")
    }

    @Test func aWindowOnTheScreenIsNone() {
        #expect(!WindowMatch.isTabBehind(Self.win(onScreen: true), in: [Self.row(["Doc A"])]))
    }

    @Test func withoutATitleNothingIsSaid() {
        #expect(!WindowMatch.isTabBehind(Self.win(""), in: [Self.row([""])]))
    }

    @Test func anotherTitleOrTheTabInFrontIsNone() {
        #expect(!WindowMatch.isTabBehind(Self.win(), in: [Self.row(["Doc C"])]), "a window that closed in the meantime")
        #expect(!WindowMatch.isTabBehind(Self.win("Doc B"), in: [Self.row(["Doc A"])]), "named like the tab in front only")
        #expect(!WindowMatch.isTabBehind(Self.win(), in: []))
        #expect(!WindowMatch.isTabBehind(Self.win(), in: [.init(frame: Self.full, tabs: [])]), "a window without tabs")
    }

    @Test func itHasToBeInTheSamePlace() {
        #expect(WindowMatch.isTabBehind(Self.win("Doc A", Self.full.offsetBy(dx: 8, dy: 0)), in: [Self.row(["Doc A"])]))
        #expect(!WindowMatch.isTabBehind(Self.win("Doc A", Self.full.offsetBy(dx: 9, dy: 0)), in: [Self.row(["Doc A"])]))
        #expect(!WindowMatch.isTabBehind(Self.win(), in: [Self.row(["Doc A"], nil)]))
    }

    @Test func theMessageNamesTheTabAndWhatToDo() {
        #expect(TargetWindow.tabBehindMessage("Finder", title: "Doc A")
            == "“Doc A” in Finder is a tab behind another one, so I can't work in it. I haven't clicked or typed anything. Bring that tab to the front, then try again.")
        #expect(TargetWindow.tabBehindMessage("Finder", title: String(repeating: "x", count: 90)).contains("“" + String(repeating: "x", count: 60) + "”"))
    }
}
