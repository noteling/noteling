import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// A press in Chrome that only gave the control focus used to count as done, and one that changed nothing got a second
/// click at the point, which on a slow page can submit twice. The readings here are those of the press probe.
@MainActor
struct FocusOnlyPressTests {
    private typealias E = IrreversibleGuard.ElementInfo
    private static let quiet = AXSnapshot(value: nil, focused: false, appFocusedElementID: "AXWebArea", windowTitle: "Form", windowCount: 1,
                                          cropGrey: [UInt8](repeating: 100, count: 192), windowGrey: [UInt8](repeating: 100, count: 2560), textDigest: 1)
    private static func focused(_ change: (inout AXSnapshot) -> Void = { _ in }) -> AXSnapshot {
        var s = quiet
        s.focused = true; s.appFocusedElementID = "AXButton “Next”"
        change(&s)
        return s
    }
    private static let onlyFocus = "Only the focus moved to “Next”; I saw nothing else change. Take a screenshot before pressing it again."
    private static let nothing = "Pressed “Next”; I saw nothing change. Take a screenshot before pressing it again. If that shows no change either, call ask_for_the_mouse with a one-line reason."

    // MARK: the looks

    private static func verify(_ looks: [AXSnapshot], from before: AXSnapshot = quiet, unclear: Bool = true) async -> (Verdict, Int) {
        var n = 0
        let v = await ActionVerifier.verify(before: before, expecting: .anyChange, pollMs: [0, 0, 0], focusAloneIsUnclear: unclear) {
            n += 1
            return looks[min(n, looks.count) - 1]
        }
        return (v, n)
    }
    private static let unclear = Verdict.unverifiable("only the focus moved; nothing else changed")

    @Test func focusAloneAtEveryLookIsUnclear() async {
        let (v, looks) = await Self.verify([Self.focused()])
        #expect(v == Self.unclear && looks == 3)
        let late = await Self.verify([Self.quiet, Self.focused()])
        #expect(late.0 == Self.unclear && late.1 == 3, "focus that came late, and nothing after it")
    }

    @Test func aRealChangeAfterTheFocusCounts() async {
        let (v, looks) = await Self.verify([Self.focused(), Self.focused { $0.textDigest = 2 }])
        #expect(looks == 2)
        guard case .confirmed(let why) = v else { Issue.record("\(v)"); return }
        #expect(why.contains("the window's text changed"))
    }

    @Test func anotherChangeEndsTheLookingAsBefore() async {
        for change: (inout AXSnapshot) -> Void in [{ $0.textDigest = 2 }, { $0.windowTitle = "Done" }, { $0.windowCount = 2 }, { $0.value = "1" }, { $0.selectedRange = [1, 0] }] {
            let (v, looks) = await Self.verify([Self.focused(change)])
            #expect(looks == 1)
            guard case .confirmed = v else { Issue.record("\(v)"); return }
        }
        // The page moved the focus on to another field: that is something it did.
        var elsewhere = Self.quiet
        elsewhere.appFocusedElementID = "AXTextField “Code”"
        #expect(await Self.verify([elsewhere]).1 == 1)
    }

    @Test(arguments: [true, false])
    func fourIsStillTheSamePictureAndFiveIsNot(inTheCrop: Bool) async {
        func moved(by n: UInt8) -> AXSnapshot { Self.focused { if inTheCrop { $0.cropGrey![7] += n } else { $0.windowGrey![7] -= n } } }
        #expect(await Self.verify([moved(by: 4)]).0 == Self.unclear)
        let (v, looks) = await Self.verify([moved(by: 5)])
        #expect(looks == 1)
        guard case .confirmed = v else { Issue.record("\(v)"); return }
        let second = await Self.verify([Self.focused(), moved(by: 5)])
        #expect(second.1 == 2 && second.0 != Self.unclear)
        // A picture that moved before the focus came: the page was doing something.
        var early = moved(by: 5); early.focused = false; early.appFocusedElementID = Self.quiet.appFocusedElementID
        #expect(await Self.verify([early, Self.focused()]).0 != Self.unclear)
    }

    private static let blind: @Sendable (inout AXSnapshot) -> Void = { $0.cropGrey = nil; $0.windowGrey = nil }
    private static let drops: [@Sendable (inout AXSnapshot) -> Void] = [{ $0.cropGrey = nil }, { $0.windowGrey = nil }, blind]
    private static let unseen = Verdict.unverifiable("only the focus moved; there was no picture to check for anything else")

    /// Before or after the press, one picture or both (#468): what is missing can't show that nothing else happened.
    @Test func focusAloneWithoutAPictureCouldNotBeChecked() async {
        for drop in Self.drops {
            var before = Self.quiet
            drop(&before)
            for (b, a) in [(before, Self.focused()), (Self.quiet, Self.focused(drop)), (before, Self.focused(drop))] {
                let (v, looks) = await Self.verify([a], from: b)
                #expect(v == Self.unseen && looks == 3)
            }
        }
    }

    @Test func aPictureOrAChangeThatComesLaterStillDecides() async {
        for drop in Self.drops {
            let first = Self.focused(drop)
            // The picture came out at the last look, and shows the same as before the press.
            let seen = await Self.verify([first, first, Self.focused()])
            #expect(seen.0 == Self.unclear && seen.1 == 3)
            // A change the snapshot reads without a picture.
            let text = await Self.verify([first, Self.focused { drop(&$0); $0.textDigest = 2 }])
            #expect(text.1 == 2)
            if case .confirmed = text.0 {} else { Issue.record("\(text.0)") }
            // A picture that moved.
            let moved = await Self.verify([first, Self.focused { $0.windowGrey = [UInt8](repeating: 200, count: 2560) }])
            #expect(moved.1 == 2)
            if case .confirmed = moved.0 {} else { Issue.record("\(moved.0)") }
        }
    }

    /// The one picture there is moved: that is something the page did, as before.
    @Test func theOtherPictureCanStillShowAChange() async {
        for change: (inout AXSnapshot) -> Void in [{ $0.cropGrey = nil; $0.windowGrey![7] -= 5 }, { $0.windowGrey = nil; $0.cropGrey![7] += 5 }] {
            let (v, looks) = await Self.verify([Self.focused(change)])
            #expect(looks == 1)
            if case .confirmed = v {} else { Issue.record("\(v)") }
        }
    }

    @Test func focusThatWentAwayAgainWithoutAPictureCouldNotBeChecked() async {
        for drop in Self.drops {
            var gone = Self.quiet
            drop(&gone)
            #expect(await Self.verify([Self.focused(drop), gone]).0 == Self.unseen)
        }
    }

    @Test func nobodyElseGetsThatEither() async {
        let (v, looks) = await Self.verify([Self.focused(Self.blind)], unclear: false)
        #expect(looks == 1)
        if case .confirmed = v {} else { Issue.record("\(v)") }
    }

    @Test func focusThatWentAwayAgainStaysAsBefore() async {
        guard case .confirmed = await Self.verify([Self.focused(), Self.quiet]).0 else { Issue.record("not confirmed"); return }
    }

    /// `--background-click` and every other caller don't ask for it.
    @Test func nobodyElseGetsIt() async {
        let (v, looks) = await Self.verify([Self.focused()], unclear: false)
        #expect(looks == 1)
        guard case .confirmed = v else { Issue.record("\(v)"); return }
        #expect(await ActionVerifier.verify(before: Self.quiet, expecting: .anyChange, pollMs: [0]) { Self.focused() } == v)
    }

    // MARK: a press

    @Test func aPressThatOnlyMovedTheFocusSaysSo() async {
        let f = Fixture(after: Self.focused())
        let r = await f.ladder.clickElement(id: 1)
        #expect(f.text(r) == Self.onlyFocus && !r.isError)
        #expect(f.presses == 1 && f.confirmed == 0)
        f.info.title = nil
        #expect(f.text(await f.ladder.clickElement(id: 1)).hasPrefix("Only the focus moved to the control;"))
    }

    @Test func aBatchStopsThere() async {
        let f = Fixture(after: Self.focused())
        let r = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.presses == 1)
        #expect(f.text(r).hasPrefix("1. stopped: not verified (only the focus moved; nothing else changed); look before going on\n2. not run"))
    }

    @Test(arguments: ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"])
    func aTextFieldThatTookTheFocusIsDone(_ role: String) async {
        let f = Fixture(after: Self.focused())
        f.info = .init(role: role, title: "Name")
        let r = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.text(r).hasPrefix("1. done (press #1)\n2. done (press #1)"))
    }

    /// #484: a web page's number field is done when it has the focus; a stepper with the same role isn't.
    @Test(arguments: [true, false])
    func aNumberFieldThatTookTheFocusIsDone(webField: Bool) async {
        let f = Fixture(after: Self.focused())
        f.info = .init(role: "AXIncrementor", title: "Minimum", isWebNumberField: webField)
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.text(result).hasPrefix("OK — pressed") == webField)
        #expect(f.presses == 1)
    }

    @Test(arguments: [true, false])
    func aGuardedPressKeepsItsOwnText(asked: Bool) async {
        for after in [Self.focused(), Self.quiet] {
            let f = Fixture(after: after)
            f.info.title = "Place order"
            f.answer = asked ? .approved : .notAsked
            let r = await f.ladder.clickElement(id: 1)
            #expect(f.presses == 1)
            #expect(f.text(r).contains("do not press again") && !f.text(r).contains("before pressing it again"))
        }
    }

    @Test func otherAppsStayAsTheyWere() async {
        for (toolkit, degraded) in [(TargetWindow.Toolkit.webKit, false), (.appKit, false), (.unknown, false), (.electron, false), (.chromium, true)] {
            let f = Fixture(after: Self.focused(), toolkit, degraded: degraded)
            let r = await f.ladder.clickElement(id: 1)
            #expect(!f.text(r).contains("Only the focus"), "\(toolkit)")
            #expect(f.text(r).hasPrefix("OK — pressed “Next”"), "\(toolkit)")
            let still = Fixture(after: Self.quiet, toolkit, degraded: degraded)
            // Chrome keeps to one press also when its page couldn't be read at the start (#487).
            let pressed = still.text(await still.ladder.clickElement(id: 1))
            #expect(toolkit == .chromium ? pressed == Self.nothing : pressed.hasPrefix("needs_foreground: “Next” did not react"), "\(toolkit)")
            let clicked = still.text(await still.click())
            #expect(toolkit == .chromium ? clicked == Self.nothing : clicked.hasPrefix("needs_foreground: nothing pressable at"), "\(toolkit)")
        }
    }

    // MARK: no second click at the point

    /// The slow Next of the probe: the first press only moves the focus, the second changes nothing.
    @Test func aSlowNextPressedTwiceIsPressedTwiceAndNeverClickedAsWell() async {
        let f = Fixture(after: Self.focused())
        #expect(f.text(await f.click()) == Self.onlyFocus)
        f.before = Self.focused()
        #expect(f.text(await f.click()) == Self.nothing)
        #expect(f.presses == 2 && f.pointClicks == 0)
    }

    /// Without a picture (#463) nobody can say that nothing changed: not that text, and no click at the point either.
    @Test func withoutAPictureThePressIsUncheckedAndNotRepeated() async {
        var blind = Self.quiet
        blind.cropGrey = nil; blind.windowGrey = nil
        let f = Fixture(after: blind)
        #expect(f.text(await f.click()) == "OK — pressed “Next”; no change seen yet (no accessibility change; no picture to compare, so look before trying again). Screenshot to check.")
        #expect(f.presses == 1 && f.pointClicks == 0 && f.confirmed == 0)
    }

    /// The focus came but no picture did (#468): it says so, a batch stops, and nothing is clicked a second time.
    @Test(arguments: ["AXButton", "AXRow"])
    func focusWithoutAPictureIsNotCalledDone(_ role: String) async {
        let says = "Pressed “Next” and the focus moved to it, but there was no picture to check for anything else. Take a screenshot before pressing it again."
        let f = Fixture(after: Self.focused(Self.blind))
        f.info = .init(role: role, title: "Next")
        let r = await f.click()
        #expect(f.text(r) == says && !r.isError)
        #expect(f.text(await f.ladder.clickElement(id: 1)) == says)
        #expect(f.presses == 2 && f.pointClicks == 0 && f.confirmed == 0)
        let batch = f.text(await f.ladder.doSteps([["press": 1], ["press": 1]]))
        #expect(f.presses == 3)
        #expect(batch.hasPrefix("1. stopped: not verified (only the focus moved; there was no picture to check for anything else); look before going on\n2. not run"))
    }

    @Test func aTextFieldOrAnotherAppWithoutAPictureStaysAsBefore() async {
        let field = Fixture(after: Self.focused(Self.blind))
        field.info = .init(role: "AXTextField", title: "Name")
        #expect(field.text(await field.ladder.doSteps([["press": 1], ["press": 1]])).hasPrefix("1. done (press #1)\n2. done (press #1)"))
        let safari = Fixture(after: Self.focused(Self.blind), .webKit)
        #expect(safari.text(await safari.ladder.clickElement(id: 1)) == "OK — pressed “Next”")
    }

    @Test func aGuardedPressWithoutAPictureKeepsItsOwnText() async {
        let f = Fixture(after: Self.focused(Self.blind))
        f.info.title = "Place order"
        let text = f.text(await f.ladder.clickElement(id: 1))
        #expect(f.presses == 1 && f.confirmed == 0)
        #expect(text.contains("not fully verified (only the focus moved; there was no picture") && text.contains("do not press again"))
    }

    @Test func clickElementSaysTheSame() async {
        let f = Fixture(after: Self.quiet)
        let r = await f.ladder.clickElement(id: 1)
        #expect(f.text(r) == Self.nothing && !r.isError)
    }

    /// A row, a picture or a canvas: where exactly the click lands may matter there.
    @Test(arguments: ["AXRow", "AXGroup", "AXImage", "AXCanvas"])
    func otherControlsStillGetThePointClick(_ role: String) async {
        let f = Fixture(after: Self.quiet)
        f.info = .init(role: role, title: "Row")
        _ = await f.click()
        #expect(f.presses == 1 && f.pointClicks == 1)
        #expect(f.text(await f.ladder.clickElement(id: 1)).hasPrefix("needs_foreground: “Row” did not react"))
    }

    @Test func doubleAndModifiedClicksStayPointClicks() async {
        let f = Fixture(after: Self.quiet)
        _ = await f.ladder.run("double_click", ["coordinate": [100, 100]])
        _ = await f.ladder.run("triple_click", ["coordinate": [100, 100]])
        _ = await f.ladder.run("left_click", ["coordinate": [100, 100], "text": "shift"])
        #expect(f.presses == 0 && f.pointClicks == 3)
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var info = E(role: "AXButton", title: "Next")
        var before = FocusOnlyPressTests.quiet
        var answer: BackgroundActionApproval.Decision = .approved
        var presses = 0, pointClicks = 0, confirmed = 0

        init(after: AXSnapshot, _ toolkit: TargetWindow.Toolkit = .chromium, degraded: Bool = false) {
            let element = AXUIElementCreateApplication(-44101), window = AXUIElementCreateApplication(-44100)
            var target = TargetWindow(pid: -44100, bundleID: "test.focusonly", appName: "Fixture", cgWindowID: 0, axApp: window, axWindow: window,
                                      toolkit: toolkit, backingScale: 1, scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Form")
            target.axDegraded = degraded
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.setHitsForTesting([1: element])
            ladder.refreshWindow = { _ in true }
            ladder.readControlState = { _ in .active }
            ladder.readPressInfo = { [unowned self] _ in info }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [unowned self] _ in answer }
            ladder.capturePressState = { [unowned self] _ in before }
            ladder.takeSnapshot = { after }
            ladder.performPress = { [unowned self] _ in presses += 1 }
            ladder.postPointClick = { [unowned self] _ in pointClicks += 1 }
            ladder.onConfirmed = { [unowned self] in confirmed += 1 }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.logBatch = { _ in }
            ladder.pointReading = .init(hit: { _ in element }, pressable: { _ in true }, role: { [unowned self] _ in info.role }, enabled: { _ in true }, parent: { _ in nil })
            ladder.preciseClicks = toolkit == .chromium && !degraded
        }

        func click() async -> ToolResult { await ladder.run("left_click", ["coordinate": [100, 100]]) }
        func text(_ r: ToolResult) -> String {
            if let s = r.content as? String { return s }
            return (r.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
