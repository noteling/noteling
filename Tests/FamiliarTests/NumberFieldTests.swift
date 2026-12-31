import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #484: typing into a web page's number field in the background.
@Suite
@MainActor
struct NumberFieldTests {
    // MARK: which control it is

    /// The control is 1, an editable area around it 2.
    private func isField(_ role: String? = "AXIncrementor", page: Bool = true, editable: Int?) -> Bool {
        NumberField.isWebField(1, role: role, editable: { _ in editable }, inPage: { page })
    }

    @Test
    func onlyAnIncrementorOnAPageThatIsItselfEditableIsAWebNumberField() {
        #expect(isField(editable: 1))
        #expect(!isField(page: false, editable: 1))
        #expect(!isField("AXSlider", editable: 1))
        #expect(!isField(nil, editable: 1))
    }

    @Test
    func aDatePartOrAPagesOwnControlIsNotAField() {
        #expect(!isField(editable: nil))
    }

    @Test
    func aPagesOwnControlInsideAnEditableAreaIsNotAField() {
        #expect(!isField(editable: 2))
    }

    @Test
    func aPageIsLookedForInTheParentsUntilOneCantBeRead() {
        func inPage(_ roles: [String?]) -> Bool {
            NumberField.isInPage(0, role: { roles[$0] }, parent: { $0 + 1 < roles.count ? $0 + 1 : nil })
        }
        #expect(inPage(["AXIncrementor", "AXGroup", "AXWebArea", "AXWindow"]))
        #expect(!inPage(["AXIncrementor", "AXGroup", "AXWindow"]))
        #expect(!inPage(["AXIncrementor", nil, "AXWebArea"]))
        #expect(!NumberField.isInPage(0, role: { _ in "AXGroup" }, parent: { $0 + 1 }))   // ends
    }

    // MARK: numbers

    @Test(arguments: ["6", "6.0", "-3", ".5", "0", "2.5e3", "1E-2", "007"])
    func aNumberIsRead(text: String) { #expect(NumberField.number(text) != nil) }

    @Test(arguments: ["", "6\n", "\n6", "6\r", " 6", "6 ", "6\t", "1,000", "2,5", "6 km", "5.", "+5", "--5", "1.2.3", "six", "6abc", "٦", "e5", "NaN", "0x10",
                      "1234567890123456789012345678901"])
    func anythingElseIsNot(text: String) { #expect(NumberField.number(text) == nil) }

    @Test
    func numbersAreComparedByValue() {
        #expect(NumberField.same("6", "6.0"))
        #expect(NumberField.same("0.5", ".5"))
        #expect(NumberField.same("2500", "2.5e3"))
        #expect(!NumberField.same("2.56", "6"))
        #expect(!NumberField.same("66", "6"))
        #expect(!NumberField.same("-6", "6"))
        #expect(!NumberField.same("", ""))
        #expect(!NumberField.same("six", "six"))
    }

    @Test
    func theVerdictComparesTheWholeNumber() {
        func verdict(_ value: String?, trustAX: Bool = true) -> Verdict {
            ActionVerifier.verdict(before: AXSnapshot(value: "2.5"), after: AXSnapshot(value: value), expecting: .numberIs("6"), trustAX: trustAX)
        }
        func isConfirmed(_ v: Verdict) -> Bool { if case .confirmed = v { true } else { false } }
        #expect(isConfirmed(verdict("6")))
        #expect(isConfirmed(verdict("6.0")))
        #expect(!isConfirmed(verdict("6", trustAX: false)))
        for wrong in ["2.56", "62.5", "66", "2.5", "", nil] { #expect(!isConfirmed(verdict(wrong)), "\(wrong ?? "nil")") }
    }

    // MARK: typing into the field with focus

    @Test
    func anEmptyFieldGetsTheNumberAndIsReadBack() async {
        let f = Fixture(value: "")

        let result = await f.type("6")

        #expect(f.posted == ["6"])
        #expect(f.selections.isEmpty)
        #expect(f.value == "6")
        #expect(f.said(result).contains("now holds “6”"))
    }

    @Test
    func aNumberAlreadyThereIsReplacedNotAddedTo() async {
        let f = Fixture(value: "2.5")

        let result = await f.type("6")

        #expect(f.selections == ["2.5"])
        #expect(f.posted == ["6"])
        #expect(f.value == "6")
        #expect(f.said(result).contains("2.5"))       // the model is told what was there
    }

    @Test
    func nothingIsTypedWhenTheOldNumberCantBeSelected() async {
        let f = Fixture(value: "2.5")
        f.selectable = false

        let result = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty)
        #expect(f.value == "2.5")
        #expect(f.said(result).contains("2.5"))
        #expect(f.said(result).contains("BackSpace"))
        #expect(!f.said(result).contains("mouse"))
        #expect(!result.isError)
    }

    @Test
    func theSameNumberIsntTypedAgain() async {
        let f = Fixture(value: "6.0")

        let result = await f.type("6")

        #expect(f.posted.isEmpty && f.selections.isEmpty)
        #expect(f.said(result).contains("already holds “6.0”"))
    }

    @Test
    func aFieldThatCantBeReadBeforeGetsNothing() async {
        let f = Fixture(value: nil)

        let result = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty)
        #expect(!f.said(result).contains("mouse"))
        #expect(!result.isError)
    }

    @Test(arguments: ["6\n", "6\n7", "\n", "6\t", "1,000", "six", "", "6 km"])
    func anythingButANumberIsRefusedBeforeAKey(text: String) async {
        let f = Fixture(value: "")

        let result = await f.type(text)

        #expect(f.posted.isEmpty && f.written.isEmpty && f.selections.isEmpty)
        #expect(f.said(result).contains("only a number"))
        #expect(!f.said(result).contains("mouse"))
        #expect(!result.isError)
    }

    @Test(arguments: ["2.56", "66", "", nil])
    func aWrongOrUnreadableResultIsNotConfirmedAndNotTriedAgain(after: String?) async {
        let f = Fixture(value: "")
        f.becomes = { _ in after }

        let result = await f.type("6")

        #expect(f.posted == ["6"])                    // once
        #expect(f.written.isEmpty)                    // and no second way
        #expect(f.said(result).contains("Not confirmed"))
        #expect(!f.said(result).contains("mouse"))
    }

    @Test
    func whenKeysCantBeSentTheWholeNumberIsWrittenOnce() async {
        let f = Fixture(value: "2.5")
        f.ladder.makeMainForTyping = { _ in false }

        let result = await f.type("6")

        #expect(f.posted.isEmpty)
        #expect(f.written == ["6"])                   // never "2.56"
        #expect(f.said(result).contains("now holds “6”"))
    }

    @Test
    func focusThatMovesWhileTheOldNumberIsSelectedGetsNoKeys() async {
        let f = Fixture(value: "2.5")
        f.ladder.selectWholeValue = { _, _ in f.ladder.readTypingFocus = { nil }; return true }

        _ = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty)
    }

    @Test
    func stopWhileTheOldNumberIsSelectedGetsNoKeys() async {
        let f = Fixture(value: "2.5")
        f.ladder.selectWholeValue = { _, _ in f.stopped = true; return true }

        let result = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty)
        #expect(result.isError)
    }

    @Test
    func aFieldThatTurnsIntoAStepperGetsNoKeys() async {
        let f = Fixture(value: "")
        f.ladder.captureTypingState = { _ in f.info.isWebNumberField = false; return AXSnapshot(value: "") }

        _ = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty)
    }

    @Test
    func aStepperStaysRefusedAndTheArrowKeysAreNamed() async {
        let f = Fixture(value: "3")
        f.info.isWebNumberField = false

        let result = await f.type("6")

        #expect(f.posted.isEmpty && f.written.isEmpty && f.selections.isEmpty)
        #expect(f.said(result).contains("arrow"))
        #expect(!f.said(result).contains("mouse"))
        #expect(!result.isError)
    }

    // MARK: by element, in do_steps

    @Test
    func aTypeStepFillsTheFieldAndTheBatchGoesOn() async {
        let f = Fixture(value: "")

        let result = await f.ladder.doSteps([["type": "6", "into": 1], ["press": 2]])

        #expect(f.posted == ["6"])
        #expect(f.pressed == 1)
        #expect(!f.said(result).contains("stopped"))
    }

    @Test
    func aTypeStepSaysWhatItReplaced() async {
        let f = Fixture(value: "2.5")

        let result = await f.ladder.doSteps([["type": "6", "into": 1], ["press": 2]])

        #expect(f.value == "6")
        #expect(f.pressed == 1)
        #expect(f.said(result).contains("2.5"))
    }

    @Test
    func aTypeStepWithTheWrongResultStopsTheBatch() async {
        let f = Fixture(value: "")
        f.becomes = { _ in "2.56" }

        let result = await f.ladder.doSteps([["type": "6", "into": 1], ["press": 2]])

        #expect(f.pressed == 0)
        #expect(f.said(result).contains("not verified"))
        #expect(f.logged == ["bg: do_steps n=2 ran=1 end=stop:not_verified at=type"])
    }

    @Test
    func aTypeStepIntoAStepperStopsAndNamesTheArrowKeys() async {
        let f = Fixture(value: "3")
        f.info.isWebNumberField = false

        let result = await f.ladder.doSteps([["type": "6", "into": 1], ["press": 2]])

        #expect(f.posted.isEmpty && f.pressed == 0)
        #expect(f.said(result).contains("arrow"))
        #expect(f.logged == ["bg: do_steps n=2 ran=1 end=stop:not_text at=type"])
    }

    // MARK: a click into the field

    @Test(arguments: [true, false])
    func aClickGivesAWebNumberFieldTheFocusAndPressesAStepper(webField: Bool) async {
        let f = Fixture(value: "")
        f.info.isWebNumberField = webField

        let result = await f.ladder.run("left_click", ["coordinate": [100, 100]])

        #expect(f.said(result).contains("keyboard focus") == webField)
        #expect(f.pressed == (webField ? 0 : 1))
    }

    /// A number field that behaves: typed text replaces a selection, else it is added at the end.
    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var value: String?
        var info = IrreversibleGuard.ElementInfo(role: "AXIncrementor", title: "Minimum", isWebNumberField: true)
        var selectable = true
        var becomes: ((String) -> String?)?
        var posted: [String] = [], written: [String] = [], selections: [String] = [], logged: [String] = []
        var pressed = 0
        var stopped = false
        private var allSelected = false

        init(value: String?) {
            self.value = value
            let window = AXUIElementCreateApplication(-23456), field = AXUIElementCreateApplication(-30001), button = AXUIElementCreateApplication(-30002)
            let target = TargetWindow(pid: -23456, bundleID: "test.number", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .chromium, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            ladder.setHitsForTesting([1: field, 2: button])
            ladder.readPressInfo = { [unowned self] el in CFEqual(el, field) ? info : IrreversibleGuard.ElementInfo(role: "AXButton", title: "Next") }
            ladder.readTypingFocus = { [unowned self] in ActionLadder.TypingFocus(element: field, info: info, belongsToTarget: true) }
            ladder.pointReading = .init(hit: { _ in field }, pressable: { _ in true }, role: { [unowned self] _ in info.role }, enabled: { _ in true }, parent: { _ in nil })
            ladder.makeMainForTyping = { _ in true }
            ladder.clearOverride = { true }
            ladder.takeSnapshot = { [unowned self] in AXSnapshot(value: self.value, focused: true, windowCount: pressed) }
            ladder.captureTypingState = { [unowned self] _ in AXSnapshot(value: self.value, focused: true) }
            ladder.capturePressState = { [unowned self] _ in AXSnapshot(value: self.value, focused: true, windowCount: pressed) }
            ladder.selectWholeValue = { [unowned self] _, held in selections.append(held); allSelected = selectable; return selectable }
            ladder.postTypedText = { [unowned self] _, text, _ in
                posted.append(text)
                self.value = becomes.map { $0(text) } ?? (allSelected ? text : (self.value ?? "") + text)
            }
            ladder.writeWholeValue = { [unowned self] _, text in written.append(text); self.value = text }
            ladder.performPress = { [unowned self] _ in pressed += 1 }
            ladder.approvalBindingOverride = { _ in true }
            ladder.isStopped = { [unowned self] in stopped }
            ladder.finalLook = { .text("look") }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }

        func type(_ text: String) async -> ToolResult { await ladder.run("type", ["text": text]) }

        func said(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
