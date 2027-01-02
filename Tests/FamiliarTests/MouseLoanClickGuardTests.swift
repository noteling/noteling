import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #357: while the human lends the mouse, clicks go through `performForeground`, which posts real mouse events at a
/// point. The background lane's press rules apply to what the click would press there, read just before the button
/// goes down; a refused click posts no button event. Fail closed: a point that can't be read is refused.
@Suite
@MainActor
struct MouseLoanClickGuardTests {
    typealias E = IrreversibleGuard.ElementInfo

    static let send = IrreversibleGuard.PointPress.control(E(role: "AXButton", title: "Send"), inSheet: false, inner: nil)
    static let close = IrreversibleGuard.PointPress.control(E(role: "AXButton", subrole: "AXCloseButton"), inSheet: false, inner: nil)
    static let quitItem = IrreversibleGuard.PointPress.control(E(role: "AXMenuItem", title: "Quit Notes"), inSheet: false, inner: nil)
    /// A web button whose name is only on its text child.
    static let unnamedSend = IrreversibleGuard.PointPress.control(E(role: "AXButton"), inSheet: false,
                                                                 inner: E(role: "AXStaticText", value: "Send"))
    static let sheetDefault = IrreversibleGuard.PointPress.control(E(role: "AXButton", title: "OK", isDefaultButton: true),
                                                                  inSheet: true, inner: nil)
    static let bold = IrreversibleGuard.PointPress.control(E(role: "AXButton", title: "Bold"), inSheet: false, inner: nil)

    static let clicks = ["left_click", "right_click", "middle_click", "double_click", "triple_click"]
    static let buttons: Set<CGEventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                            .otherMouseDown, .otherMouseUp]

    // MARK: refused on the loan, no button event

    @Test(arguments: clicks)
    func aClickOnSendIsRefusedWithNoButtonEvent(_ name: String) async {
        let fixture = Fixture(Self.send)
        let result = await fixture.control.perform(name, ["coordinate": [100, 100]])
        #expect(result.isError && result.refused)
        #expect((result.content as? String)?.hasPrefix("Not done:") == true)
        #expect((result.content as? String)?.contains("Send") == true)
        #expect(fixture.buttonEvents.isEmpty)
        #expect(fixture.control.refusedBy != nil)
    }

    @Test(arguments: [close, quitItem, unnamedSend, sheetDefault])
    func forbiddenAndAskingPressesAreRefused(_ at: IrreversibleGuard.PointPress) async {
        let fixture = Fixture(at)
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(result.isError)
        #expect(fixture.buttonEvents.isEmpty)
    }

    @Test
    func anUnreadablePointIsRefused() async {
        let fixture = Fixture(.unreadable)
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(result.isError)
        #expect((result.content as? String)?.contains(IrreversibleGuard.unreadablePointReason) == true)
        #expect(fixture.buttonEvents.isEmpty)
    }

    @Test
    func aDragThatStartsOnSendIsRefusedBeforeTheButtonGoesDown() async {
        let fixture = Fixture(Self.send)
        let result = await fixture.control.perform("left_click_drag", ["start_coordinate": [100, 100], "coordinate": [200, 200]])
        #expect(result.isError)
        #expect(fixture.buttonEvents.isEmpty)
    }

    @Test
    func aMouseDownOnSendIsRefused() async {
        let fixture = Fixture(Self.send)
        let result = await fixture.control.perform("left_mouse_down", [:])
        #expect(result.isError)
        #expect(fixture.buttonEvents.isEmpty)
    }

    @Test
    func thePointIsReadWhereTheClickLands() async {
        let fixture = Fixture(Self.bold)
        var asked: [CGPoint] = []
        fixture.control.readPointPress = { asked.append($0); return Self.bold }
        _ = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(asked.count == 1)
        #expect(fixture.downAt.count == 1 && asked.first == fixture.downAt.first)
    }

    // MARK: still allowed on the loan

    @Test(arguments: clicks)
    func aClickOnAnOrdinaryButtonStillGoes(_ name: String) async {
        let fixture = Fixture(Self.bold)
        let result = await fixture.control.perform(name, ["coordinate": [100, 100]])
        #expect(!result.isError)
        #expect(!fixture.buttonEvents.isEmpty)
    }

    @Test
    func aClickOnNothingPressableStillGoes() async {
        let fixture = Fixture(.nothing)
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(!result.isError)
        #expect(fixture.buttonEvents == [.leftMouseDown, .leftMouseUp])
    }

    // MARK: smooth mode (asksFirst off): as a background press, only the never-do rules refuse

    @Test
    func inSmoothModeASendClickGoesAsABackgroundPressWould() async {
        let fixture = Fixture(Self.send)
        fixture.control.asksFirst = false
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(!result.isError)
        #expect(fixture.buttonEvents == [.leftMouseDown, .leftMouseUp])
    }

    @Test(arguments: [close, quitItem, IrreversibleGuard.PointPress.unreadable])
    func inSmoothModeWindowControlsMenusAndUnreadablePointsStayRefused(_ at: IrreversibleGuard.PointPress) async {
        let fixture = Fixture(at)
        fixture.control.asksFirst = false
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(result.isError)
        #expect(fixture.buttonEvents.isEmpty)
    }

    @Test
    func aPackDeclaredLabelAsksAsInTheBackground() async {
        let fixture = Fixture(.control(E(role: "AXButton", title: "Archive all"), inSheet: false, inner: nil))
        fixture.ladder.declaredIrreversible = ["Archive all"]
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])
        #expect(result.isError)
        #expect(fixture.buttonEvents.isEmpty)
    }

    // MARK: scope: no loan, no gate (Quill (a))

    @Test
    func withoutTheLoanThePlainForegroundLaneIsUnchanged() async {
        let control = ComputerController()
        control.hudEnabled = false
        var read = 0
        control.readPointPress = { _ in read += 1; return Self.send }
        var posted: [CGEventType] = []
        control.dispatchEvent = { posted.append($0.type) }
        defer { control.end() }
        #expect(!control.grantActive)

        let result = await control.perform("left_click", ["coordinate": [100, 100]])

        #expect(!result.isError)
        #expect(posted.filter { Self.buttons.contains($0) } == [.leftMouseDown, .leftMouseUp])
        #expect(read == 0)
    }

    // MARK: pure seam

    @Test
    func pureSeamMatchesTheBackgroundPressRules() {
        #expect(IrreversibleGuard.foregroundClickRefusal(.nothing, asksFirst: true) == nil)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.bold, asksFirst: true) == nil)
        #expect(IrreversibleGuard.foregroundClickRefusal(.unreadable, asksFirst: true) == IrreversibleGuard.unreadablePointReason)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.close, asksFirst: true) == "window controls (AXCloseButton)")
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.quitItem, asksFirst: true) == "menus (AXMenuItem)")
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.send, asksFirst: true)?.contains("Send") == true)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.unnamedSend, asksFirst: true)?.contains("Send") == true)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.sheetDefault, asksFirst: true) != nil)
        // A default button outside a sheet doesn't ask in the background either.
        let plainDefault = IrreversibleGuard.PointPress.control(E(role: "AXButton", title: "OK", isDefaultButton: true),
                                                               inSheet: false, inner: nil)
        #expect(IrreversibleGuard.foregroundClickRefusal(plainDefault, asksFirst: true) == nil)
        // Smooth mode: confirm-class presses go, the never-do ones and an unreadable point don't.
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.send, asksFirst: false) == nil)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.sheetDefault, asksFirst: false) == nil)
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.close, asksFirst: false) == "window controls (AXCloseButton)")
        #expect(IrreversibleGuard.foregroundClickRefusal(.unreadable, asksFirst: false) == IrreversibleGuard.unreadablePointReason)
        // An inner label is checked too: a forbidden control is refused even when its text child is harmless.
        let closeWithText = IrreversibleGuard.PointPress.control(E(role: "AXButton", subrole: "AXCloseButton"), inSheet: false,
                                                                inner: E(role: "AXStaticText", value: "x"))
        #expect(IrreversibleGuard.foregroundClickRefusal(closeWithText, asksFirst: false) == "window controls (AXCloseButton)")
        #expect(IrreversibleGuard.foregroundClickRefusal(Self.bold, asksFirst: true, declared: ["Bold"])?.contains("Bold") == true)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let control: ComputerController
        var posted: [CGEventType] = []
        var downAt: [CGPoint] = []
        var buttonEvents: [CGEventType] { posted.filter { MouseLoanClickGuardTests.buttons.contains($0) } }

        init(_ at: IrreversibleGuard.PointPress) {
            let element = AXUIElementCreateApplication(-23458)
            let target = TargetWindow(pid: -23458, bundleID: "test.loan", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: true)
            control.loanFront = .taskInFront
            control.readForegroundFocus = { .none }
            control.readPointPress = { _ in at }
            control.dispatchEvent = { [unowned self] e in
                self.posted.append(e.type)
                if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type) { self.downAt.append(e.location) }
            }
        }
    }
}
