import ApplicationServices
import Testing
@testable import Familiar

/// A window picked for a task that is a tab behind another one (#462): the refusal says so, but only when that is certain.
struct TabBehindTests {
    typealias Tabbed = WindowMatch.Tabbed
    static let full = CGRect(x: 240, y: 355, width: 640, height: 452)
    static func win(_ title: String = "Doc A", _ frame: CGRect = full, onScreen: Bool = false, id: CGWindowID = 11) -> WindowMatch.Listed {
        .init(id: id, bounds: frame, title: title, onScreen: onScreen)
    }
    /// The app's other windows are `others`; Accessibility shows those in `shown`.
    static func behind(_ window: WindowMatch.Listed, _ tabbed: [Tabbed], others: [WindowMatch.Listed] = [], shown: Set<CGWindowID> = [12]) -> Bool {
        WindowMatch.isTabBehind(window, in: tabbed, among: [window, win("Doc B", onScreen: true, id: 12)] + others, shown: shown)
    }
    static func row(_ behind: [String], front: String = "Doc B", _ frame: CGRect? = full) -> Tabbed {
        .init(frame: frame, tabs: behind.map { .init(title: $0, selected: false) } + [.init(title: front, selected: true)])
    }

    @Test func aTabThatIsntInFrontIsOne() {
        #expect(Self.behind(Self.win(), [Self.row(["Doc A"])]))
        #expect(Self.behind(Self.win(), [Self.row(["Doc C"], .zero), Self.row(["Doc C", "Doc A"])]), "the second window's third tab")
        #expect(Self.behind(Self.win("Untitled"), [Self.row(["Untitled"], front: "Untitled")]), "two documents with one name")
    }

    @Test func aWindowOnTheScreenIsNone() {
        #expect(!Self.behind(Self.win(onScreen: true), [Self.row(["Doc A"])]))
    }

    @Test func withoutATitleNothingIsSaid() {
        #expect(!Self.behind(Self.win(""), [Self.row([""])]))
    }

    @Test func anotherTitleOrTheTabInFrontIsNone() {
        #expect(!Self.behind(Self.win(), [Self.row(["Doc C"])]), "a window that closed in the meantime")
        #expect(!Self.behind(Self.win("Doc B"), [Self.row(["Doc A"])]), "named like the tab in front only")
        #expect(!Self.behind(Self.win(), []))
        #expect(!Self.behind(Self.win(), [.init(frame: Self.full, tabs: [])]), "a window without tabs")
    }

    /// Measured on macOS 26: after a move the tab behind stays where it was, with the size of the one in front.
    @Test func theSizeCountsNotThePlace() {
        let size = { (dw: CGFloat, dh: CGFloat) in CGRect(x: 240, y: 355, width: 640 + dw, height: 452 + dh) }
        #expect(Self.behind(Self.win("Doc A", Self.full.offsetBy(dx: -40, dy: 400)), [Self.row(["Doc A"])]))
        #expect(Self.behind(Self.win("Doc A", size(8, 0)), [Self.row(["Doc A"])]))
        #expect(!Self.behind(Self.win("Doc A", size(9, 0)), [Self.row(["Doc A"])]))
        #expect(!Self.behind(Self.win("Doc A", size(0, -9)), [Self.row(["Doc A"])]))
        #expect(!Self.behind(Self.win(), [Self.row(["Doc A"], nil)]))
        #expect(!Self.behind(Self.win(), [Self.row(["Doc A"], .zero), Self.row(["Doc C"])]), "the size of one window, the tab of another")
    }

    /// An ordinary window with the size and title of a tab behind: on another Space it isn't an Accessibility window either.
    @Test func anotherWindowThatLooksLikeTheTabLeavesItOpen() {
        let away = Self.win(id: 13)
        #expect(!Self.behind(Self.win(), [Self.row(["Doc A"])], others: [away]), "one tab, two windows it could be")
        #expect(!Self.behind(away, [Self.row(["Doc A"])], others: [Self.win()]))
        #expect(!Self.behind(Self.win(), [Self.row(["Doc A"])], others: [Self.win("Doc A", .zero, id: 13)]), "whatever its size")
        #expect(Self.behind(Self.win(), [Self.row(["Doc A", "Doc A"])], others: [away]), "two tabs with one name")
        #expect(Self.behind(Self.win(), [Self.row(["Doc A"]), Self.row(["Doc A"], .zero)], others: [away]), "one tab in each of two windows")
    }

    @Test func aWindowAccessibilityShowsOrTheScreenShowsIsNoRival() {
        #expect(Self.behind(Self.win(), [Self.row(["Doc A"])], others: [Self.win(id: 13)], shown: [12, 13]), "a minimised window")
        #expect(Self.behind(Self.win(), [Self.row(["Doc A"])], others: [Self.win(onScreen: true, id: 13)]))
        #expect(Self.behind(Self.win(), [Self.row(["Doc A"])], others: [Self.win("Doc C", id: 13)]), "another title")
    }

    /// A made-up element: role, title, selected, children.
    final class El {
        let role: String?, title: String?, selected: Bool?, children: [El]
        init(_ role: String?, _ title: String? = nil, _ selected: Bool? = nil, _ children: [El] = []) {
            self.role = role; self.title = title; self.selected = selected; self.children = children
        }
    }
    static func tabs(_ children: El...) -> [String] {
        WindowMatch.TabReading<El>(children: { $0.children }, role: { $0.role }, title: { $0.title }, selected: { $0.selected })
            .tabs(on: El(kAXWindowRole, "Doc B", nil, children)).map { "\($0.title) \($0.selected)" }
    }

    @Test func theRowOfTabsIsRead() {
        let row = El(kAXTabGroupRole, nil, nil, [El(kAXRadioButtonRole, "Doc A", false), El(kAXRadioButtonRole, "Doc B", true), El(kAXButtonRole, "New tab", false)])
        #expect(Self.tabs(El(kAXGroupRole, "Doc C", false), row, El(kAXButtonRole, "Close")) == ["Doc A false", "Doc B true"])
        #expect(Self.tabs(El(kAXTabGroupRole, nil, nil, [El(kAXRadioButtonRole)])) == [" true"], "what a tab doesn't say never makes it one behind")
    }

    @Test func onlyTheWindowsOwnTabsCount() {
        #expect(Self.tabs(El(kAXRadioButtonRole, "Doc A", false)).isEmpty, "a radio button in the window")
        #expect(Self.tabs(El(kAXGroupRole, nil, nil, [El(kAXRadioButtonRole, "Doc A", false)])).isEmpty, "a set of radio buttons")
        #expect(Self.tabs(El(kAXGroupRole, nil, nil, [El(kAXTabGroupRole, nil, nil, [El(kAXRadioButtonRole, "Doc A", false)])])).isEmpty, "tabs inside the document")
    }

    @Test(arguments: [false, true]) func aPickedTabBehindIsNamedElseTheOldMessagesStay(unclear: Bool) {
        let why = { (tabbed: [Tabbed], others: [WindowMatch.Listed]) in TargetWindow.notFound(Self.win(), app: "Finder", unclear: unclear, tabbed: tabbed, among: [Self.win()] + others, shown: []).errorDescription }
        #expect(why([Self.row(["Doc A"])], []) == TargetWindow.tabBehindMessage("Finder", title: "Doc A"))
        let old = unclear ? TargetWindow.sameSizeMessage("Finder") : "Finder has no window I can work in."
        #expect(why([Self.row(["Doc C"])], []) == old)
        #expect(why([Self.row(["Doc A"])], [Self.win(id: 13)]) == old)
    }

    @Test func theMessageNamesTheTabAndWhatToDo() {
        #expect(TargetWindow.tabBehindMessage("Finder", title: "Doc A")
            == "“Doc A” in Finder is a tab behind another one, so I can't work in it. I haven't clicked or typed anything. Bring that tab to the front, then try again.")
        #expect(TargetWindow.tabBehindMessage("Finder", title: String(repeating: "x", count: 90)).contains("“" + String(repeating: "x", count: 60) + "”"))
    }
}
