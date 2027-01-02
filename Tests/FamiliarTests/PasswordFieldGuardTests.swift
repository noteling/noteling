import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// Noteling never types into a password field. macOS marks one by its subrole; its role is that of any text field.
/// Every element here is read by `ActionLadder.elementInfo`, as in the app, so no test decides by hand what is secure.
@Suite
@MainActor
struct PasswordFieldGuardTests {
    private static func info(role: String?, subrole: String?, title: String = "Password", value: String? = "") -> IrreversibleGuard.ElementInfo {
        let said = [kAXRoleAttribute: role, kAXSubroleAttribute: subrole, kAXTitleAttribute: title, kAXValueAttribute: value]
        return ActionLadder.elementInfo(reading: { said[$0] ?? nil })
    }
    private static let password = info(role: "AXTextField", subrole: "AXSecureTextField")

    // MARK: reading

    @Test
    func aRealPasswordFieldIsRecognised() throws {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let cell = try #require(field.cell)
        let role = cell.accessibilityRole()?.rawValue, subrole = cell.accessibilitySubrole()?.rawValue
        #expect(role == "AXTextField" && subrole == "AXSecureTextField", "What macOS says about its own password field")
        #expect(IrreversibleGuard.classifyType(into: Self.info(role: role, subrole: subrole)).isForbidden)
    }

    @Test
    func anOrdinaryFieldIsNot() throws {
        let cell = try #require(NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24)).cell)
        let info = Self.info(role: cell.accessibilityRole()?.rawValue, subrole: cell.accessibilitySubrole()?.rawValue)
        #expect(info.role == "AXTextField")
        #expect(IrreversibleGuard.classifyType(into: info) == .safe)
        #expect(IrreversibleGuard.classifyType(into: Self.info(role: "AXTextField", subrole: "AXSearchField")) == .safe)
    }

    @Test
    func theRoleAloneStillCounts() {
        #expect(IrreversibleGuard.classifyType(into: Self.info(role: "AXSecureTextField", subrole: nil)).isForbidden)
    }

    // MARK: in the background

    @Test
    func typingIsRefusedWithNothingTyped() async {
        let f = Fixture(Self.password)
        let result = await f.ladder.run("type", ["text": "hunter2"])
        #expect(result.isError)
        #expect((result.content as? String)?.contains("a password field") == true)
        #expect(f.nothingTyped)
        #expect(f.refusals == 1)
    }

    @Test
    func aBatchStepIntoItIsRefusedWithNothingTyped() async {
        let f = Fixture(Self.password)
        _ = await f.ladder.doSteps([["type": "hunter2", "into": 1]])
        #expect(f.nothingTyped)
        #expect(f.refusals == 1)
        #expect(f.logged == ["bg: do_steps n=1 ran=1 end=refused at=type"])
        #expect(f.checked == 0, "Refused before the field even gets focus")
    }

    @Test
    func theSameStepsStillFillAnOrdinaryField() async {
        let f = Fixture(Self.info(role: "AXTextField", subrole: nil, title: "Name"))
        _ = await f.ladder.doSteps([["type": "Ada", "into": 1]])
        #expect(f.typed == ["Ada"])
        #expect(f.refusals == 0)
    }

    // MARK: with the mouse on loan

    @Test
    func typingOnTheLoanIsRefusedWithNothingPosted() async {
        let f = Fixture(Self.password), control = f.loaned()
        defer { control.end() }
        let result = await control.perform("type", ["text": "hunter2"])
        #expect(result.isError)
        #expect(f.events.isEmpty)
        #expect(control.refusedBy != nil)
    }

    // MARK: one key at a time

    @Test(arguments: ["h", "H", "shift+h", "2", "space", "minus", "option+e", "shift+option+k", "é"])
    func aKeyThatTypesIsRefused(_ combo: String) async {
        let f = Fixture(Self.password), control = f.loaned()
        defer { control.end() }
        #expect(await f.ladder.run("key", ["text": combo]).isError)
        #expect(f.nothingTyped)
        #expect(await control.perform("key", ["text": combo]).isError)
        #expect(await control.perform("hold_key", ["text": combo, "duration": 0]).isError)
        #expect(f.events.isEmpty)
    }

    @Test
    func pastingOnTheLoanIsRefused() async {
        let f = Fixture(Self.password), control = f.loaned()
        defer { control.end() }
        for combo in ["cmd+v", "cmd+shift+v", "shift+option+cmd+v"] { #expect(await control.perform("key", ["text": combo]).isError, "\(combo)") }
        #expect(f.events.isEmpty)
    }

    @Test(arguments: ["Tab", "shift+Tab", "Escape", "Left", "BackSpace", "ctrl+a"])
    func aKeyThatTypesNothingStillGoes(_ combo: String) async {
        let f = Fixture(Self.password), control = f.loaned()
        defer { control.end() }
        #expect(await !f.ladder.run("key", ["text": combo]).isError)
        #expect(f.keys == 1)
        #expect(await !control.perform("key", ["text": combo]).isError)
        #expect(await !control.perform("key", ["text": "cmd+a"]).isError)
    }

    @Test
    func aRepeatedKeyStopsWhenFocusMovesIntoAPasswordField() async {
        let name = Self.info(role: "AXTextField", subrole: nil, title: "Name"), f = Fixture(name)
        f.ladder.readTypingFocus = { [unowned f] in
            ActionLadder.TypingFocus(element: AXUIElementCreateApplication(-23470), info: f.keys == 0 ? name : Self.password, belongsToTarget: true)
        }
        #expect(await f.ladder.run("key", ["text": "h", "repeat": 3]).isError)
        #expect(f.keys == 1)
        #expect(f.refusals == 1)
    }

    /// Signing in is the person's own step, whatever the field holds and wherever it is.
    @Test(arguments: ["Return", "shift+Return", "cmd+Return", "KP_Enter"], ["", "•••••••"])
    func returnIsRefused(_ combo: String, value: String) async {
        for (role, subrole) in [("AXTextField", "AXSecureTextField"), ("AXSecureTextField", nil)] as [(String, String?)] {
            for dialog in [false, true] {
                let f = Fixture(Self.info(role: role, subrole: subrole, value: value), inDialog: dialog), control = f.loaned()
                defer { control.end() }
                let result = await f.ladder.run("key", ["text": combo])
                #expect(result.isError)
                #expect((result.content as? String)?.contains("a password field") == true, "Not taken for a message box")
                #expect(f.nothingTyped)
                #expect(await control.perform("key", ["text": combo]).isError)
                #expect(f.events.isEmpty)
            }
        }
    }

    @Test
    func anOrdinaryFieldStillTakesAllOfThem() async {
        let f = Fixture(Self.info(role: "AXTextField", subrole: nil, title: "Name")), control = f.loaned()
        defer { control.end() }
        #expect(await !f.ladder.run("type", ["text": "Ada"]).isError)
        #expect(f.typed == ["Ada"])
        let combos = ["h", "shift+h", "2", "space", "minus", "option+e", "Return"]
        for combo in combos { #expect(await !f.ladder.run("key", ["text": combo]).isError, "\(combo)") }
        #expect(f.keys == combos.count)
        #expect(await !control.perform("type", ["text": "Ada"]).isError)
        for combo in combos + ["cmd+v", "option+shift+cmd+v"] {
            let before = f.events.count
            #expect(await !control.perform("key", ["text": combo]).isError, "\(combo)")
            #expect(f.events.count > before, "\(combo)")
        }
        #expect(f.refusals == 0 && control.refusedBy == nil)
    }

    // MARK: the other places that ask

    @Test
    func aValueIsWithheldByRoleOrSubrole() {
        for (role, subrole) in [("AXTextField", "AXSecureTextField"), ("AXSecureTextField", nil)] as [(String, String?)] {
            #expect(AXElementInfo(role: role, subrole: subrole).isSecure)
            #expect(!ScreenText.safeValue("open sesame", role: role, subrole: subrole, names: ["Name"]))
            #expect(WatchRecorder.safeValue(AXElementInfo(role: role, value: "hunter2", subrole: subrole), bundle: nil) == nil)
        }
    }

    /// One focused field, id 1. Records instead of typing; nothing reaches a real app.
    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        private let field: IrreversibleGuard.ElementInfo, inDialog: Bool
        var typed: [String] = [], keys = 0, checked = 0, refusals = 0, logged: [String] = [], events: [CGEventType] = []
        var nothingTyped: Bool { typed.isEmpty && keys == 0 }

        init(_ field: IrreversibleGuard.ElementInfo, inDialog: Bool = false) {
            self.field = field
            self.inDialog = inDialog
            let element = AXUIElementCreateApplication(-23470)
            let target = TargetWindow(pid: -23470, bundleID: "test.password", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.setHitsForTesting([1: element])
            ladder.refreshWindow = { _ in true }
            ladder.readTypingFocus = { ActionLadder.TypingFocus(element: element, info: field, belongsToTarget: true, inSheetOrDialog: inDialog) }
            ladder.readPressInfo = { _ in field }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { _ in }
            ladder.verifyOverride = { [unowned self] _ in checked += 1; return .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.postTypedText = { [unowned self] _, text, _ in typed.append(text) }
            ladder.postKey = { [unowned self] _, _, _ in keys += 1 }
            ladder.onRefused = { [unowned self] _ in refusals += 1 }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }

        func loaned() -> ComputerController {
            let control = ComputerController(backgroundSession: ladder, mouseGranted: true)
            control.loanFront = .taskInFront
            control.hudEnabled = false
            control.readForegroundFocus = { [field, inDialog] in .field(field, inSheetOrDialog: inDialog) }
            control.readForegroundDefaultButton = { nil }
            control.dispatchEvent = { [unowned self] in events.append($0.type) }
            return control
        }
    }
}
