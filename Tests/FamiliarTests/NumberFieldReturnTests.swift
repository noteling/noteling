import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #484: Return in a web page's number field can send the form, so it is refused as in a text field, in the background
/// and on the mouse loan, with a message of its own. A Mac stepper stays as it was.
@Suite
@MainActor
struct NumberFieldReturnTests {
    typealias G = IrreversibleGuard

    nonisolated private static func field(_ value: String? = "6", web: Bool = true) -> G.ElementInfo {
        G.ElementInfo(role: "AXIncrementor", title: "Minimum", value: value, isWebNumberField: web)
    }

    private static let message = "Not done: Return in a number field with a value was not pressed, because it can send the form. To send the form, press the page's own button instead."

    // MARK: the rule

    @Test(arguments: ["Return", "enter", "kp_enter", "cmd+return", "ctrl+return", "option+return"])
    func aReturnThatCanSendIsRefusedInAFilledNumberField(combo: String) {
        #expect(G.classifyKey(combo, focused: Self.field(), inSheetOrDialog: false) == .forbidden(G.numberFieldReturnReason))
        #expect(G.classifyKey(combo, focused: Self.field(nil), inSheetOrDialog: false) == .forbidden(G.numberFieldReturnReason))
    }

    @Test
    func anEmptyFieldADialogAStepperAndOtherKeysAreUnchanged() {
        #expect(G.classifyKey("Return", focused: Self.field(""), inSheetOrDialog: false) == .safe)
        #expect(G.classifyKey("Return", focused: Self.field(), inSheetOrDialog: true) == .safe)
        #expect(G.classifyKey("Return", focused: Self.field(web: false), inSheetOrDialog: false) == .safe)
        for combo in ["shift+return", "tab", "up", "6", "backspace", "space"] {
            #expect(G.classifyKey(combo, focused: Self.field(), inSheetOrDialog: false) == .safe, "\(combo)")
        }
    }

    @Test
    func theMessageNamesThePagesOwnButtonOnly() {
        #expect(G.composerReturnMessage(G.numberFieldReturnReason) == Self.message)
        #expect(G.foregroundRefusalMessage(G.numberFieldReturnReason) == Self.message)
    }

    @Test
    func aFieldCalledAddressIsStillANumberField() {
        var field = Self.field()
        field.title = "Address"
        #expect(G.classifyKey("Return", focused: field, inSheetOrDialog: false) == .forbidden(G.numberFieldReturnReason))
    }

    // MARK: in the background

    @Test(arguments: ["Return", "cmd+return"], ["6", nil])
    func inTheBackgroundNoKeyIsSent(combo: String, value: String?) async {
        let f = Fixture(Self.field(value))
        let result = await f.ladder.run("key", ["text": combo])
        #expect(result.isError)
        #expect(result.content as? String == Self.message)
        #expect(f.posted.isEmpty)
    }

    @Test
    func inTheBackgroundAStepperStillGetsItsReturn() async {
        let f = Fixture(Self.field(web: false))
        _ = await f.ladder.run("key", ["text": "Return"])
        #expect(f.posted == ["36"])
    }

    @Test
    func aKeyStepIsRefusedToo() async {
        let f = Fixture(Self.field())
        let result = await f.ladder.doSteps([["key": "Return"]])
        #expect(f.said(result).contains("press the page's own button"))
        #expect(f.posted.isEmpty)
    }

    // MARK: on the mouse loan

    @Test(arguments: ["Return", "cmd+Return", "KP_Enter", "\n"])
    func onTheLoanNoKeyIsSent(combo: String) async {
        let f = Fixture(Self.field())
        let result = await f.loan.perform("key", ["text": combo])
        #expect(result.isError && result.refused)
        #expect(result.content as? String == Self.message)
        #expect(f.events.isEmpty)
    }

    @Test
    func onTheLoanANumberTypedWithANewLineIsRefused() async {
        let f = Fixture(Self.field(""))
        let result = await f.loan.perform("type", ["text": "6\n"])
        #expect(result.isError)
        #expect(result.content as? String == Self.message)
        #expect(f.events.isEmpty)
    }

    @Test
    func onTheLoanAStepperStillGetsItsReturn() async {
        let f = Fixture(Self.field(web: false))
        let result = await f.loan.perform("key", ["text": "Return"])
        #expect(!result.isError)
        #expect(!f.events.isEmpty)
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder, loan: ComputerController
        var posted: [String] = [], events: [CGEventType] = []

        init(_ info: G.ElementInfo) {
            let element = AXUIElementCreateApplication(-23458)
            let target = TargetWindow(pid: -23458, bundleID: "test.numberreturn", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .chromium, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            loan = ComputerController(backgroundSession: ladder, mouseGranted: true)
            loan.loanFront = .taskInFront
            ladder.refreshWindow = { _ in true }
            ladder.readTypingFocus = { ActionLadder.TypingFocus(element: element, info: info, belongsToTarget: true) }
            ladder.readPressInfo = { _ in info }
            ladder.makeMainForTyping = { _ in true }
            ladder.clearOverride = { true }
            ladder.takeSnapshot = { AXSnapshot(value: info.value, focused: true) }
            ladder.finalLook = { .text("look") }
            ladder.postKey = { [unowned self] _, code, _ in posted.append("\(code)") }
            loan.readForegroundFocus = { .field(info, inSheetOrDialog: false) }
            loan.readForegroundDefaultButton = { nil }   // never the app in front on this Mac (#457)
            loan.dispatchEvent = { [unowned self] in events.append($0.type) }
        }

        func said(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
