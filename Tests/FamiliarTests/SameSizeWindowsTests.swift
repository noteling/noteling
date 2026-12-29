import CoreGraphics
import Testing
@testable import Familiar

/// Two windows of one app with the same size and place (#458). Measured in a test app: A in front gave A's element with B's number.
struct SameSizeWindowsTests {
    static let full = CGRect(x: 0, y: 34, width: 1710, height: 1073)
    static func shifted(_ dx: CGFloat) -> CGRect { full.offsetBy(dx: dx, dy: 0) }
    static func win(_ id: CGWindowID, _ dx: CGFloat = 0, _ title: String = "Untitled", onScreen: Bool = true) -> WindowMatch.Listed {
        .init(id: id, bounds: shifted(dx), title: title, onScreen: onScreen)
    }
    static let a = win(11), b = win(12)
    static func at(_ number: CGWindowID?, _ title: String = "Untitled", _ frame: CGRect? = full) -> WindowMatch.Candidate {
        .init(number: number, frame: frame, title: title)
    }
    static func pick(_ id: CGWindowID, _ title: String, _ candidates: [WindowMatch.Candidate], _ listed: [WindowMatch.Listed] = [a, b],
                     bounds: CGRect = full) -> WindowMatch.Found<Int> {
        WindowMatch.index(of: id, bounds: bounds, title: title, in: candidates, among: listed)
    }

    // MARK: the window in front

    @Test(arguments: [[a, b], [b, a]])
    func inFrontTheWindowsOwnNumberCounts(listed: [WindowMatch.Listed]) {
        #expect(WindowMatch.number(known: 11, frame: Self.full, among: listed, inFront: true) == .window(11))
        #expect(WindowMatch.number(known: 12, frame: Self.full, among: listed, inFront: true) == .window(12))
    }

    @Test func aNumberThatIsntOneOfTheAppsWindowsIsNoAnswer() {
        #expect(WindowMatch.number(known: 99, frame: Self.full, among: [Self.a], inFront: true) == .window(11))
        #expect(WindowMatch.number(known: 99, frame: Self.full, among: [Self.a, Self.b], inFront: true) == .unclear)
        #expect(WindowMatch.number(known: 99, frame: Self.full, among: [], inFront: true) == .none)
    }

    @Test(arguments: [0, 0.5, 8] as [CGFloat])
    func withoutANumberTwoThatFitAboutAsWellAreNotGuessed(off: CGFloat) {
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.a, Self.win(12, off)], inFront: true) == .unclear)
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.win(12, 300 + off), Self.win(11, 300)], inFront: true) == .unclear)
    }

    @Test func withoutANumberTheNearestOneCountsAsBefore() {
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.win(12, 9), Self.a], inFront: true) == .window(11))
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.win(12, 300)], inFront: true) == .window(12))
    }

    /// The tabs behind the one in front share its frame, but only the one in front is on screen.
    @Test func withoutANumberTheTabInFrontCounts() {
        let tabs = [Self.win(13, onScreen: false), Self.win(11), Self.win(12, onScreen: false)]
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: tabs, inFront: true) == .window(11))
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: tabs + [Self.win(14)], inFront: true) == .unclear)
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [tabs[0], tabs[2]], inFront: true) == .unclear)
    }

    // MARK: under a sheet

    @Test(arguments: [[a, b], [b, a]])
    func underASheetTheWindowsOwnNumberCounts(listed: [WindowMatch.Listed]) {
        let sheet = WindowMatch.Listed(id: 13, bounds: CGRect(x: 700, y: 60, width: 300, height: 148))
        for id: CGWindowID in [11, 12] {
            #expect(WindowMatch.number(known: id, frame: Self.full, among: listed + [sheet], except: [13], within: 8) == .window(id))
        }
        #expect(WindowMatch.number(known: 13, frame: Self.full, among: listed + [sheet], except: [13], within: 8) == .none)
    }

    /// A task in the background can't go by what is on screen: the window it works in may be the one that isn't.
    @Test func underASheetTheListEndsWhenTwoFit() {
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.a, Self.b], within: 8) == .unclear)
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.a, Self.win(12, onScreen: false)], within: 8) == .unclear)
    }

    @Test func theLimitAndTheWindowsAlreadyTaken() {
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.win(12, 8)], within: 8) == .window(12))
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.win(12, 9)], within: 8) == .none)
        #expect(WindowMatch.number(known: nil, frame: Self.full, among: [Self.a, Self.b], except: [11], within: 8) == .window(12))
    }

    // MARK: picked by its number

    @Test(arguments: ["Untitled", "", "Other"])
    func pickingAWindowTakesTheOneWithThatNumber(title: String) {
        let both = [Self.at(12), Self.at(11)]
        #expect(Self.pick(11, title, both) == .window(1))
        #expect(Self.pick(12, title, both) == .window(0))
    }

    @Test func aWindowWithAnotherNumberIsAnotherWindow() {
        let sheet = CGRect(x: 700, y: 60, width: 300, height: 148)
        #expect(Self.pick(13, "", [Self.at(11), Self.at(13, "", sheet)], bounds: sheet) == .window(1))
        #expect(Self.pick(13, "Untitled", [Self.at(11), Self.at(12)]) == .none)
        #expect(Self.pick(13, "", [Self.at(11), Self.at(nil)], [Self.a, Self.win(13)]) == .window(1))
    }

    /// Only the tab in front may be in the app's list of windows. Picking one behind it must not take the one in front.
    @Test func aTabBehindIsNeverTheOneInFront() {
        #expect(Self.pick(12, "Untitled", [Self.at(11)]) == .none)
        #expect(Self.pick(12, "Untitled", [Self.at(nil)]) == .unclear)
        #expect(Self.pick(12, "", [Self.at(nil)], [Self.win(11, 0, ""), Self.win(12, 0, "")]) == .unclear)
        #expect(Self.pick(12, "Behind", [Self.at(nil, "Front")], [Self.win(11, 0, "Front"), Self.win(12, 0, "Behind")]) == .unclear)
        #expect(Self.pick(11, "Front", [Self.at(nil, "Front")], [Self.win(11, 0, "Front"), Self.win(12, 0, "Behind")]) == .window(0))
    }

    /// The only one without a number stands where another window is, not the picked one.
    @Test func aWindowThatFitsAnotherBetterIsNotTaken() {
        #expect(Self.pick(12, "", [Self.at(nil, "")], [Self.win(11, 0, ""), Self.win(12, 300, "")], bounds: Self.shifted(300)) == .unclear)
    }

    @Test func withoutNumbersTheFrameThenTheTitle() {
        let titled = [Self.win(11, 0, "A"), Self.win(12, 0, "B")]
        #expect(Self.pick(12, "", [Self.at(nil, "A", Self.shifted(40)), Self.at(nil, "B")], [Self.win(11, 40, "A"), Self.win(12, 0, "B")]) == .window(1))
        #expect(Self.pick(12, "B", [Self.at(nil, "A"), Self.at(nil, "B")], titled) == .window(1))
        #expect(Self.pick(11, "A", [Self.at(nil, "B"), Self.at(nil, "A", Self.shifted(8))], titled) == .window(1))
        #expect(Self.pick(11, "A", [Self.at(nil, "A", Self.shifted(9)), Self.at(nil, "B")], [Self.win(11)]) == .window(1))
    }

    @Test func twoThatCantBeToldApartAreNotGuessed() {
        for title in ["Untitled", "", "Other"] {
            #expect(Self.pick(11, title, [Self.at(nil), Self.at(nil)]) == .unclear)
            #expect(Self.pick(11, title, [Self.at(nil), Self.at(nil, "Untitled", Self.shifted(8))], [Self.a]) == .unclear)
        }
    }

    @Test func theRefusalSaysWhyInPlainWords() {
        let said = TargetWindow.sameSizeMessage("Pages")
        #expect(said.hasPrefix("Pages has two windows that look the same") && said.contains("can't tell which one"))
    }

    // MARK: what is under a point

    /// An app's elements by name: each with its parent, its role and what it says its window is.
    struct Tree {
        var parent: [String: String] = ["button": "group", "group": "A", "A": "app", "B": "app", "field": "B"]
        var role: [String: String] = ["button": "AXButton", "group": "AXGroup", "A": "AXWindow", "B": "AXWindow", "field": "AXTextField", "app": "AXApplication"]
        var window: [String: String] = ["button": "A", "group": "A", "field": "B"]
        func has(_ element: String, in target: String) -> Bool {
            WindowMatch.ElementReading(window: { window[$0] }, parent: { parent[$0] }, role: { role[$0] }, same: { $0 == $1 }).contains(element, in: target)
        }
    }

    /// Measured: A picked, B in front of it in the same place, and a press meant for A's button pressed B's.
    @Test func aControlInTheWindowInFrontIsNotThisWindows() {
        let app = Tree()
        #expect(app.has("button", in: "A") && app.has("field", in: "B") && app.has("A", in: "A"))
        #expect(!app.has("field", in: "A") && !app.has("button", in: "B") && !app.has("B", in: "A"))
        var silent = app; silent.window = [:]
        #expect(silent.has("button", in: "A") && !silent.has("field", in: "A"))
        var odd = app; odd.role["B"] = "AXUnknown"
        #expect(!odd.has("field", in: "A"))
    }

    /// For a control in a sheet, `AXWindow` is the window behind the sheet.
    @Test func aSheetIsPartOfItsWindowOnly() {
        var app = Tree()
        for (sheet, ok, on) in [("sheetA", "okA", "A"), ("sheetB", "okB", "B")] {
            app.parent[sheet] = on; app.parent[ok] = sheet; app.role[sheet] = "AXSheet"; app.role[ok] = "AXButton"; app.window[ok] = on; app.window[sheet] = on
        }
        #expect(app.has("okA", in: "sheetA") && app.has("okA", in: "A"))
        #expect(!app.has("okB", in: "sheetA") && !app.has("okB", in: "A") && !app.has("button", in: "sheetA"))
    }

    /// A menu hangs on the app and says no window. A path that can't be read to its end proves nothing.
    @Test func aMenuIsInNoWindowAndABrokenPathIsNotTrusted() {
        var app = Tree()
        app.parent["item"] = "menu"; app.parent["menu"] = "app"; app.role["item"] = "AXMenuItem"; app.role["menu"] = "AXMenu"
        #expect(app.has("item", in: "A") && app.has("app", in: "A"))
        app.parent["menu"] = nil
        #expect(!app.has("item", in: "A"))
        app.parent["menu"] = "item"
        #expect(!app.has("item", in: "A"))
        app.parent["group"] = nil
        #expect(app.has("button", in: "A"))   // it says which window it is in
    }
}
