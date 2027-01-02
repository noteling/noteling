import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #354: while the human lends the mouse, keys and typing go through `performForeground`, which posts real events.
/// The same guards as the background lane apply there, and they refuse before any event is posted.
@Suite
@MainActor
struct MouseLoanKeyGuardTests {
    private static let filledComposer = IrreversibleGuard.ForegroundFocus.field(
        IrreversibleGuard.ElementInfo(role: "AXTextArea", value: "draft"), inSheetOrDialog: false)
    private static let emptyComposer = IrreversibleGuard.ForegroundFocus.field(
        IrreversibleGuard.ElementInfo(role: "AXTextArea", value: ""), inSheetOrDialog: false)
    private static let searchField = IrreversibleGuard.ForegroundFocus.field(
        IrreversibleGuard.ElementInfo(role: "AXSearchField", value: "shoes"), inSheetOrDialog: false)

    // MARK: refused on the loan, nothing posted

    @Test(arguments: ["cmd+q", "cmd+w", "Command+Shift+W", "cmd+h"])
    func forbiddenCombosAreRefusedWithNothingPosted(_ combo: String) async {
        let fixture = Fixture(focus: .none)
        let result = await fixture.control.perform("key", ["text": combo])
        #expect(result.isError)
        #expect((result.content as? String)?.hasPrefix("Not done:") == true)
        #expect((result.content as? String)?.contains("Noteling never does that on its own, even with the mouse") == true)
        #expect(fixture.posted.isEmpty)
        #expect(fixture.control.refusedBy?.contains("never does on its own") == true)
    }

    @Test(arguments: ["Return", "cmd+Return", "ctrl+enter", "KP_Enter"])
    func sendingReturnInAFilledComposerIsRefusedWithNothingPosted(_ combo: String) async {
        let fixture = Fixture(focus: Self.filledComposer)
        let result = await fixture.control.perform("key", ["text": combo])
        #expect(result.isError && result.refused)
        #expect(result.content as? String == IrreversibleGuard.composerReturnMessage(IrreversibleGuard.composerReturnReason))
        #expect(fixture.posted.isEmpty)
        #expect(fixture.control.refusedBy != nil)
    }

    @Test
    func unreadableFocusCountsAsAFilledComposer() async {
        let fixture = Fixture(focus: .unreadable)
        let result = await fixture.control.perform("key", ["text": "Return"])
        #expect(result.isError)
        #expect(fixture.posted.isEmpty)
    }

    @Test
    func heldReturnInAFilledComposerIsRefusedBeforeTheKeyGoesDown() async {
        let fixture = Fixture(focus: Self.filledComposer)
        let result = await fixture.control.perform("hold_key", ["text": "Return", "duration": 0])
        #expect(result.isError)
        #expect(fixture.posted.isEmpty)
    }

    @Test
    func heldCmdQIsRefused() async {
        let fixture = Fixture(focus: .none)
        let result = await fixture.control.perform("hold_key", ["text": "cmd+q", "duration": 0])
        #expect(result.isError)
        #expect(fixture.posted.isEmpty)
    }

    @Test
    func typedNewlineAfterTextIsRefusedWithNothingPosted() async {
        let fixture = Fixture(focus: Self.emptyComposer)
        let result = await fixture.control.perform("type", ["text": "hi\n"])
        #expect(result.isError)
        #expect(fixture.posted.isEmpty, "Not even the h and i: the whole text is refused before typing")
    }

    @Test
    func typingIntoAPasswordFieldIsRefused() async {
        let secure = IrreversibleGuard.ForegroundFocus.field(
            IrreversibleGuard.ElementInfo(role: "AXSecureTextField", isSecure: true), inSheetOrDialog: false)
        let fixture = Fixture(focus: secure)
        let result = await fixture.control.perform("type", ["text": "hunter2"])
        #expect(result.isError)
        #expect(fixture.posted.isEmpty)
    }

    @Test
    func everyRepeatIsCheckedBecauseFocusCanMove() async {
        let fixture = Fixture(focus: Self.emptyComposer)
        var reads = 0
        fixture.control.readForegroundFocus = {
            reads += 1
            return reads == 1 ? Self.emptyComposer : Self.filledComposer
        }
        let result = await fixture.control.perform("key", ["text": "Return", "repeat": 3])
        #expect(result.isError)
        #expect(fixture.posted == [.keyDown, .keyUp], "The first Return went into the empty box; the second was refused")
        #expect(reads == 2)
    }

    // MARK: still allowed on the loan

    @Test
    func shiftReturnInAFilledComposerStillGoes() async {
        let fixture = Fixture(focus: Self.filledComposer)
        let result = await fixture.control.perform("key", ["text": "shift+Return"])
        #expect(!result.isError)
        #expect(fixture.posted == [.keyDown, .keyUp])
    }

    @Test
    func returnInASearchFieldStillGoes() async {
        let fixture = Fixture(focus: Self.searchField)
        let result = await fixture.control.perform("key", ["text": "Return"])
        #expect(!result.isError)
        #expect(fixture.posted == [.keyDown, .keyUp])
    }

    @Test
    func returnWithNoFocusedFieldStillGoes() async {
        let fixture = Fixture(focus: .none)
        let result = await fixture.control.perform("key", ["text": "Return"])
        #expect(!result.isError)
        #expect(fixture.posted == [.keyDown, .keyUp])
    }

    @Test
    func plainTextInAFilledComposerStillTypes() async {
        let fixture = Fixture(focus: Self.filledComposer)
        let result = await fixture.control.perform("type", ["text": "ok"])
        #expect(!result.isError)
        #expect(fixture.posted == [.keyDown, .keyUp, .keyDown, .keyUp])
    }

    // MARK: scope: no loan, no gate (Quill (a))

    @Test(arguments: ["cmd+w", "Return"])
    func withoutTheLoanThePlainForegroundLaneIsUnchanged(_ combo: String) async {
        let control = ComputerController()
        control.hudEnabled = false
        control.readForegroundFocus = { Self.filledComposer }
        var posted: [CGEventType] = []
        control.dispatchEvent = { posted.append($0.type) }
        defer { control.end() }
        #expect(!control.grantActive)

        let result = await control.perform("key", ["text": combo])

        #expect(!result.isError)
        #expect(posted == [.keyDown, .keyUp])
    }

    // MARK: pure seams

    @Test
    func pureSeamsMatchTheBackgroundRules() {
        #expect(IrreversibleGuard.foregroundKeyRefusal("cmd+m", focus: .none) == "cmd+m minimizes the window")
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: Self.emptyComposer) == nil)
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: .unreadable) == IrreversibleGuard.composerReturnReason)
        #expect(IrreversibleGuard.foregroundTypeRefusal("a\nb", focus: .none) == nil)
        #expect(IrreversibleGuard.foregroundTypeRefusal("\n", focus: Self.emptyComposer) == nil)
        #expect(IrreversibleGuard.foregroundTypeRefusal("\n", focus: .unreadable) == IrreversibleGuard.composerReturnReason)
        let bar = IrreversibleGuard.ForegroundFocus.field(
            IrreversibleGuard.ElementInfo(role: "AXTextField", description: "Address and search bar", value: "x"), inSheetOrDialog: false)
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: bar) == IrreversibleGuard.addressBarReturnReason)
        let sheet = IrreversibleGuard.ForegroundFocus.field(IrreversibleGuard.ElementInfo(role: "AXTextField", value: "x"), inSheetOrDialog: true)
        #expect(IrreversibleGuard.foregroundKeyRefusal("Return", focus: sheet) == nil)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let control: ComputerController
        var posted: [CGEventType] = []

        init(focus: IrreversibleGuard.ForegroundFocus) {
            let element = AXUIElementCreateApplication(-23457)
            let target = TargetWindow(pid: -23457, bundleID: "test.loan", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: true)
            control.loanFront = .taskInFront
            control.readForegroundFocus = { focus }
            control.readForegroundDefaultButton = { nil }   // never the app in front on this Mac (#457)
            control.dispatchEvent = { [unowned self] in self.posted.append($0.type) }
        }
    }
}
