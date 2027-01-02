import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #493: on the mouse loan an Open or Save panel gets a sheet's checks, whether it hangs on a window or is a window of
/// its own. In a sheet on the panel ("Replace the file?") everything but Cancel asks first.
@Suite
@MainActor
struct FilePanelOnLoanTests {
    typealias E = IrreversibleGuard.ElementInfo
    /// The shapes of run r1: on a window, a window of its own, and one that blocks the whole app.
    enum Kind: CaseIterable, Sendable { case sheet, window, modal }
    static let posts: [(String, String)] = [("key", "Return"), ("key", "KP_Enter"), ("type", "a\n"), ("hold_key", "Return")]

    // MARK: the panel's own button

    @Test(arguments: Kind.allCases, ["Save", "Open", "Sichern", ""])
    func thePanelsDefaultButtonIsNotClickedWithoutAsking(_ kind: Kind, _ title: String) async {
        let f = Fixture(kind, panelButton: title)
        let r = await f.click("panel-default")
        #expect(r.isError && r.refused && f.sent.isEmpty)
        #expect(f.text(r).contains(title.isEmpty ? "the default button" : title))
    }

    @Test(arguments: Kind.allCases, posts)
    func returnInTheNameFieldDoesNotPressIt(_ kind: Kind, _ step: (String, String)) async {
        let f = Fixture(kind)
        f.focus("panel-name", E(role: "AXTextField", value: "report"))
        let r = await f.control.perform(step.0, ["text": step.1, "duration": 0])
        #expect(r.isError && r.refused && f.sent.isEmpty)
        #expect(f.text(r).contains("Save"), "the reason is the button, not a message box")
    }

    @Test(arguments: Kind.allCases, [("key", "space"), ("key", "Return"), ("type", " ")])
    func spaceOnTheFocusedButtonDoesNotPressIt(_ kind: Kind, _ step: (String, String)) async {
        let f = Fixture(kind)
        f.focus("panel-default", E(role: "AXButton", title: "Save"))
        let r = await f.control.perform(step.0, ["text": step.1])
        #expect(r.isError && f.sent.isEmpty)
    }

    @Test(arguments: Kind.allCases)
    func theRestOfThePanelStillWorks(_ kind: Kind) async {
        let f = Fixture(kind)
        for control in ["panel-cancel", "panel-other"] {
            f.sent = []
            let r = await f.click(control)
            #expect(!r.isError && f.sent == [.leftMouseDown, .leftMouseUp], "\(control)")
        }
        f.focus("panel-name", E(role: "AXTextField", value: ""))
        f.sent = []
        #expect(await !f.control.perform("type", ["text": "my report"]).isError && !f.sent.isEmpty)
    }

    @Test(arguments: Kind.allCases)
    func withAskingOffTheButtonAndOneReturnGoAhead(_ kind: Kind) async {
        let f = Fixture(kind)
        f.control.asksFirst = false
        #expect(await !f.click("panel-default").isError && f.sent == [.leftMouseDown, .leftMouseUp])
        f.sent = []
        f.focus("panel-name", E(role: "AXTextField", value: "report"))
        #expect(await !f.control.perform("key", ["text": "Return"]).isError && !f.sent.isEmpty)
    }

    // MARK: a button that turns on, or gets the keyboard, while the text is typed

    /// Nothing is selected in the file list, so Open is off. The typed name selects the file, and Open is on.
    @Test(arguments: Kind.allCases, [("report\n", 6), ("a\nreport\n", 1)])
    func aReturnAfterATypedNameDoesNotOpenTheFile(_ kind: Kind, _ step: (String, Int)) async {
        let f = Fixture(kind, panelButton: "Open")
        f.focus("panel-list", E(role: "AXOutline"))
        let open = f.control.readForegroundDefaultButton
        f.control.readForegroundDefaultButton = { [unowned f] in f.sent.isEmpty ? nil : open() }
        let r = await f.control.perform("type", ["text": step.0])
        #expect(f.sent.filter { $0 == .keyDown }.count == step.1)
        #expect(f.text(r).hasPrefix("Stopped: only the first \(step.1) of \(step.0.count) characters were typed. ") && f.text(r).contains("“Open” needs the user's approval"))
    }

    /// The Tab, or the line break, moves the keyboard from the file list to the panel's button.
    @Test(arguments: Kind.allCases, ["a\t b", "a\n b"])
    func aSpaceOnAButtonTheTextMovedToDoesNotPressIt(_ kind: Kind, _ text: String) async {
        let f = Fixture(kind)
        f.focus("panel-list", E(role: "AXOutline"))
        f.control.readForegroundDefaultButton = { nil }
        let list = f.control.readForegroundFocus
        f.focus("panel-default", E(role: "AXButton", title: "Save"))
        f.control.readForegroundDefaultButton = { nil }
        let button = f.control.readForegroundFocus
        f.control.readForegroundFocus = { [unowned f] in f.sent.filter { $0 == .keyDown }.count < 2 ? list() : button() }
        let r = await f.control.perform("type", ["text": text])
        #expect(f.sent.filter { $0 == .keyDown }.count == 2 && f.text(r).hasPrefix("Stopped: only the first 2 of 4 characters were typed. Not done: "))
    }

    /// Nothing in the panel would be pressed: the text goes out whole.
    @Test(arguments: ["a b c", "a\tb c", "a\nb c\n"])
    func textWithSpacesAndLineBreaksStillGoes(_ text: String) async {
        let f = Fixture(.sheet)
        f.focus("panel-list", E(role: "AXOutline"))
        f.control.readForegroundDefaultButton = { nil }
        let r = await f.control.perform("type", ["text": text])
        #expect(f.text(r) == "OK" && f.sent.filter { $0 == .keyDown }.count == text.count)
    }

    // MARK: a sheet on the panel

    /// Which button is the default there isn't known, so both.
    @Test(arguments: Kind.allCases, ["top-replace", "top-cancel", "none"])
    func replaceIsNotClickedWithoutAskingButCancelIs(_ kind: Kind, _ preset: String) async {
        let f = Fixture(kind, topDefault: preset)
        for control in ["top-replace", "top-other"] {
            let r = await f.click(control)
            #expect(r.isError && r.refused && f.sent.isEmpty, "\(control)")
        }
        #expect(await !f.click("top-cancel").isError && f.sent == [.leftMouseDown, .leftMouseUp])
    }

    @Test(arguments: Kind.allCases, [("key", "space"), ("key", "Return"), ("type", " ")])
    func aKeyOnReplaceDoesNotPressItAndOnCancelDoes(_ kind: Kind, _ step: (String, String)) async {
        let f = Fixture(kind, topDefault: "top-cancel")
        f.focus("top-replace", E(role: "AXButton", title: "Replace"))
        #expect(await f.control.perform(step.0, ["text": step.1]).isError && f.sent.isEmpty)
        f.focus("top-cancel", E(role: "AXButton", title: "Cancel"))
        #expect(await !f.control.perform(step.0, ["text": step.1]).isError && !f.sent.isEmpty)
    }

    @Test(arguments: Kind.allCases)
    func returnDoesNotPressReplaceWhenItIsTheDefault(_ kind: Kind) async {
        let f = Fixture(kind, topDefault: "top-replace")
        f.focus("top-cancel", E(role: "AXButton", title: "Cancel"))
        let r = await f.control.perform("key", ["text": "Return"])
        #expect(r.isError && f.sent.isEmpty && f.text(r).contains("Replace"))
    }

    @Test(arguments: Kind.allCases)
    func aCancelButtonThatCantBeReadAsks(_ kind: Kind) async {
        let f = Fixture(kind, cancelReadable: false)
        #expect(await f.click("top-cancel").isError && f.sent.isEmpty, "its name alone doesn't make it Cancel")
    }

    @Test(arguments: Kind.allCases)
    func withAskingOffReplaceGoesAheadOnce(_ kind: Kind) async {
        let f = Fixture(kind, topDefault: "top-replace")
        f.control.asksFirst = false
        #expect(await !f.click("top-replace").isError && f.sent == [.leftMouseDown, .leftMouseUp])
        f.sent = []
        f.focus("top-replace", E(role: "AXButton", title: "Replace"))
        #expect(await f.control.perform("hold_key", ["text": "Return", "duration": 0]).isError && f.sent.isEmpty)
    }

    // MARK: opening the selected file

    /// A file's row: nothing there can be pressed, so the button checks see nothing.
    @Test(arguments: Kind.allCases, ["double_click", "triple_click"])
    func aDoubleClickOnAFileIsNotSent(_ kind: Kind, _ name: String) async {
        let f = Fixture(kind)
        for place in ["panel-row", "panel-name", "panel", "top-row", "second-row", "silent"] {
            let r = await f.click(place, name)
            #expect(f.sent.isEmpty && !r.isError, "\(place)")
            #expect(f.text(r).hasPrefix("Not done: in an Open or Save panel") && f.text(r).contains("Single clicks still work"), "\(place)")
        }
        for place in ["main-row", "plain-row"] {
            f.sent = []
            #expect(await f.text(f.click(place, name)) == "OK" && f.sent.count == (name == "double_click" ? 4 : 6), "\(place)")
        }
    }

    @Test(arguments: Kind.allCases)
    func aSingleClickOnAFileIsSent(_ kind: Kind) async {
        let f = Fixture(kind)
        for name in ["left_click", "right_click"] {
            f.sent = []
            #expect(await f.text(f.click("panel-row", name)) == "OK" && f.sent.count == 2)
        }
    }

    @Test func aPanelTheFirstClickBroughtUpGetsNoSecond() async {
        let f = Fixture(.sheet)
        f.pointedAfterAClick = "panel-row"
        let r = await f.click("main-row", "double_click")
        #expect(f.sent == [.leftMouseDown, .leftMouseUp] && f.text(r).hasPrefix("Stopped after 1 of 2 clicks: in an Open or Save panel"))
    }

    @Test(arguments: Kind.allCases, [("key", "cmd+Down"), ("key", "Command+O"), ("key", "cmd+shift+o"), ("hold_key", "cmd+down")])
    func theKeysThatOpenItAreNotSent(_ kind: Kind, _ step: (String, String)) async {
        let f = Fixture(kind)
        for place in ["panel", "top", "silent"] {
            f.keysIn = place
            let r = await f.control.perform(step.0, ["text": step.1, "duration": 0])
            #expect(f.sent.isEmpty && !r.isError && f.text(r).hasPrefix("Not done: in an Open or Save panel"), "\(place)")
        }
        f.keysIn = "main"
        #expect(await f.text(f.control.perform(step.0, ["text": step.1, "duration": 0])) == "OK" && !f.sent.isEmpty)
    }

    @Test(arguments: ["Down", "cmd+a", "cmd+Up", "o"])
    func otherKeysStillMoveAndSelect(_ combo: String) async {
        let f = Fixture(.sheet)
        f.keysIn = "panel"
        #expect(await f.text(f.control.perform("key", ["text": combo])) == "OK" && !f.sent.isEmpty)
    }

    @Test func withAskingOffDoubleClickAndKeysGoAhead() async {
        let f = Fixture(.window)
        f.control.asksFirst = false
        #expect(await f.text(f.click("panel-row", "double_click")) == "OK" && f.sent.count == 4)
        f.sent = []
        f.keysIn = "panel"
        #expect(await f.text(f.control.perform("key", ["text": "cmd+Down"])) == "OK" && !f.sent.isEmpty)
    }

    // MARK: everything else stays

    @Test func anOrdinarySheetAndWindowAreReadAsBefore() {
        let r = Fixture.reading(.sheet, topDefault: "none", cancelReadable: true)
        #expect(r.filePanel(around: "main-ok") == nil && r.filePanel(around: "plain-ok") == nil && r.filePanel(around: "lost-ok") == nil)
        #expect(!r.onLoan(E(), of: "main-ok").inSheet && r.onLoan(E(), of: "plain-ok").inSheet)
        #expect(r.filePanel(around: "panel-name") == .inside && r.filePanel(around: "top-cancel") == .cancelOnTop)
        #expect(r.filePanel(around: "second-ok") == .onTop, "a sheet on the sheet on the panel")
    }

    // MARK: fixture

    /// Controls are named "place-control". `plain` is an ordinary sheet on the main window, `top` a sheet on the panel,
    /// `second` one on that, `lost` a sheet that doesn't say what it is on.
    @MainActor
    private final class Fixture {
        let control: ComputerController, ladder: ActionLadder
        let reading: SheetReading<String>
        let titles: [String: String]
        /// Buttons and keys; moving the pointer presses nothing.
        var sent: [CGEventType] = []
        private var pointed = ""
        var pointedAfterAClick: String?
        var keysIn = "main"

        nonisolated static func reading(_ kind: Kind, topDefault: String, cancelReadable: Bool) -> SheetReading<String> {
            let parents = ["panel": kind == .sheet ? "main" : "app", "top": "panel", "second": "top", "plain": "main", "main": "app"]
            return SheetReading(element: { el, attribute in
                let place = String(el.split(separator: "-")[0])
                switch attribute {
                case "AXTopLevelUIElement": return el == place ? nil : place
                case "AXParent": return el == place ? parents[el] : place
                case "AXDefaultButton": return el == "panel" ? "panel-default" : el == "top" && topDefault != "none" ? topDefault : nil
                case "AXCancelButton": return el == "panel" ? "panel-cancel" : el == "top" && cancelReadable ? "top-cancel" : nil
                default: return nil
                }
            }, string: { el, attribute in
                switch attribute {
                case "AXRole": return el == "silent" ? nil : el.contains("-") ? "AXCell" : el == "main" || el == "panel" && kind != .sheet ? "AXWindow" : el == "app" ? "AXApplication" : "AXSheet"
                case "AXSubrole": return el == "panel" && kind == .modal ? "AXDialog" : nil
                case "AXIdentifier": return el == "panel" ? "save-panel" : nil
                default: return nil
                }
            }, same: ==)
        }

        init(_ kind: Kind, panelButton: String = "Save", topDefault: String = "none", cancelReadable: Bool = true) {
            reading = Self.reading(kind, topDefault: topDefault, cancelReadable: cancelReadable)
            titles = ["panel-default": panelButton, "panel-cancel": "Cancel", "panel-other": "New Folder",
                      "top-replace": "Replace", "top-cancel": "Cancel", "top-other": ""]
            let el = AXUIElementCreateApplication(-23602)
            ladder = ActionLadder(target: TargetWindow(pid: -23602, bundleID: "test.filepanel", appName: "Fixture", cgWindowID: 14, axApp: el, axWindow: el,
                                                       toolkit: .appKit, backingScale: 1, scWindow: nil,
                                                       frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture"), maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: true)
            control.hudEnabled = false
            control.asksFirst = true
            control.loanFront = .taskInFront
            control.loanFront.panelAtPoint = { [unowned self] _ in reading.inFilePanel(sent.isEmpty ? pointed : pointedAfterAClick ?? pointed) }
            control.loanFront.panelAtKeys = { [unowned self] in reading.inFilePanel(keysIn) }
            control.cursorNow = { .zero }
            control.readForegroundFocus = { .none }
            control.readForegroundDefaultButton = { nil }
            control.readPointPress = { [unowned self] _ in press(pointed) }
            control.dispatchEvent = { [unowned self] in if $0.type != .mouseMoved { sent.append($0.type) } }
        }

        private func press(_ el: String) -> IrreversibleGuard.PointPress {
            if el.hasSuffix("-row") || !el.contains("-") { return .nothing }
            let (info, inSheet) = reading.onLoan(E(role: "AXButton", title: titles[el], isDefaultButton: reading.isDefaultButton(el)), of: el)
            return .control(info, inSheet: inSheet, inner: nil)
        }

        func click(_ el: String, _ name: String = "left_click") async -> ToolResult {
            pointed = el
            return await control.perform(name, ["coordinate": [100, 100]])
        }

        /// The keyboard on this control, and its window's default button, as the loan reads them.
        func focus(_ el: String, _ info: E) {
            var info = info
            info.isDefaultButton = reading.isDefaultButton(el)   // as `elementInfo` does
            let place = String(el.split(separator: "-")[0]), (read, inSheet) = reading.onLoan(info, of: el)
            let dialog = inSheet || reading.inSheetOrDialog(el), button = reading.element(place, "AXDefaultButton").map(press)
            control.readForegroundFocus = { .field(read, inSheetOrDialog: dialog, inSheet: inSheet) }
            control.readForegroundDefaultButton = { button }
        }

        func text(_ r: ToolResult) -> String { r.content as? String ?? "" }
    }
}
