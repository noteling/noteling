import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// A press on a control that is greyed out or no longer there isn't made, and the model reads why instead of being
/// sent for the real mouse. Nobody is asked about such a control, and the task can go on to fill in what is missing.
@Suite
@MainActor
struct GreyedOutPressTests {
    typealias E = IrreversibleGuard.ElementInfo
    typealias Reading = TargetWindow.PointReading

    private static let next = E(role: "AXButton", title: "Continue")
    private static let send = E(role: "AXButton", title: "Send")
    private static let order = E(role: "AXButton", title: "Submit order")
    private static func greyed(_ name: String) -> String {
        "Not pressed: “\(name)” is greyed out. Look for what is still missing on the page, such as a required field or a box to tick, then find it again."
    }
    private static let afterYes = " The user had approved this press, but it was not made; pressing it later needs a new approval."
    private static func gone(_ name: String) -> String {
        "Not pressed: “\(name)” is no longer there. The page may have changed. Look again and call find_on_screen before pressing anything."
    }

    // MARK: greyed out

    @Test
    func aGreyedOutButtonIsNotPressedAndTheModelReadsWhy() async {
        let f = Fixture(Self.next, .greyedOut)
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.presses == 0)
        #expect(f.text(result) == Self.greyed("Continue"))
        #expect(!result.isError)              // an error from a click would end every later computer action
        #expect(f.refusals.isEmpty)           // and a refusal would mark the task "Couldn't finish"
        #expect(f.worked == 0)
        #expect(f.logged == ["bg: not pressed state=greyed_out"])
    }

    /// #463: the made-up window has no picture. A press that can't be checked isn't one that did nothing: that answer
    /// offers the mouse, and with it a second press.
    @Test
    func aPressWithoutAPictureAfterwardsIsNotCalledIneffective() async {
        let f = Fixture(Self.next, .active)
        f.ladder.verifyOverride = nil
        let said = f.text(await f.ladder.clickElement(id: 1))
        #expect(f.presses == 1)
        #expect(said == "OK — pressed “Continue”; no change seen yet (no accessibility change; no picture to compare, so look before trying again). Screenshot to check.")
    }

    @Test
    func aControlWithoutANameIsStillSaidToBeGreyedOut() async {
        let f = Fixture(E(role: "AXButton"), .greyedOut)
        #expect(f.text(await f.ladder.clickElement(id: 1)).hasPrefix("Not pressed: the control is greyed out."))
    }

    @Test
    func aBatchStopsAtAGreyedOutButtonAndSaysWhy() async {
        let f = Fixture(Self.next, .greyedOut)
        let result = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.presses == 0)
        #expect(!result.isError)
        #expect(f.text(result) == "1. stopped: \(Self.greyed("Continue"))\n2. not run (press #1)\nlook")
        #expect(f.looks == 1)
    }

    /// With asking first on nobody is asked; with it off nothing is pressed either.
    @Test(arguments: [BackgroundActionApproval.Decision.approved, .notAsked])
    func aGreyedOutSendRaisesNoQuestion(answer: BackgroundActionApproval.Decision) async {
        let f = Fixture(Self.send, .greyedOut)
        f.answer = answer
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.asked.isEmpty)
        #expect(f.presses == 0)
        #expect(f.text(result) == Self.greyed("Send"))
    }

    @Test(arguments: ["space", "Return"])
    func aKeyOnAGreyedOutControlIsNotPosted(combo: String) async {
        for info in [Self.next, Self.send] {
            let f = Fixture(info, .greyedOut)
            let result = await f.ladder.run("key", ["text": combo])
            #expect(f.asked.isEmpty, "\(info.label)")
            #expect(f.keys.isEmpty, "\(info.label)")
            #expect(f.text(result) == Self.greyed(info.label))
            #expect(!result.isError, "\(info.label)")
        }
    }

    enum Way: CaseIterable { case press, key }

    /// Grey right after the yes, and grey in the last look before the press.
    @Test(arguments: Way.allCases, [true, false])
    func aSendThatGoesGreyAfterTheYesSaysSo(way: Way, atOnce: Bool) async {
        for answer in [BackgroundActionApproval.Decision.approved, .notAsked] {
            let f = Fixture(Self.send)
            f.answer = answer
            if atOnce { f.duringApproval = { $0.state = .greyedOut } } else { f.duringSnapshot = { $0.state = .greyedOut } }
            let result = await f.act(way)
            #expect(f.asked == ["Send"])
            #expect(f.presses == 0 && f.keys.isEmpty)
            #expect(f.text(result) == Self.greyed("Send") + (answer == .approved ? Self.afterYes : ""))
            #expect(!result.isError)
            #expect(f.logged.contains { $0.contains("at=\(atOnce ? "granted" : way == .press ? "press" : "key") check=disabled") })
        }
    }

    @Test(arguments: Way.allCases)
    func aHarmlessControlThatGoesGreyInTheLastLookIsNotPressed(way: Way) async {
        let f = Fixture(Self.next)
        f.duringSnapshot = { $0.state = .greyedOut }
        let result = await f.act(way)
        #expect(f.presses == 0 && f.keys.isEmpty)
        #expect(f.text(result) == Self.greyed("Continue"))
    }

    /// The first key used the control up: the rest did nothing before and still do.
    @Test
    func aRepeatedKeyGoesOnWhenItsControlTurnsGrey() async {
        let f = Fixture(Self.next)
        f.afterKey = { $0.state = .greyedOut }
        let result = await f.ladder.run("key", ["text": "space", "repeat": 3])
        #expect(f.keys == [49, 49, 49])
        #expect(!f.text(result).contains("Not pressed"))
    }

    // MARK: a short wait, then a fresh decision

    @Test(arguments: Way.allCases)
    func aButtonThatBecomesActiveInTimeIsPressedOnce(way: Way) async {
        let f = Fixture(Self.next, .greyedOut)
        f.whenActive { _ in }
        let result = await f.act(way)
        #expect(f.presses + f.keys.count == 1)
        #expect(f.text(result).hasPrefix("OK"))
    }

    /// Greyed out it was harmless; active it needs a yes. The question comes, and nothing is pressed before the answer.
    @Test(arguments: Way.allCases)
    func aButtonThatComesBackGuardedIsAskedAbout(way: Way) async {
        for answer in [BackgroundActionApproval.Decision.approved, .denied] {
            let f = Fixture(Self.next, .greyedOut)
            f.answer = answer
            f.whenActive { $0.info = Self.order }
            var doneBeforeAnswer = -1
            f.duringApproval = { doneBeforeAnswer = $0.presses + $0.keys.count }
            let result = await f.act(way)
            #expect(f.asked == ["Submit order"])
            #expect(doneBeforeAnswer == 0)
            #expect(f.presses + f.keys.count == (answer == .approved ? 1 : 0))
            #expect(f.text(result).contains(answer == .approved ? "approved pressing this exact control, “Submit order”" : "declined “Submit order”"))
        }
    }

    /// The same name, guarded only by its value: the read before the wait would have let it through.
    @Test
    func aButtonWhoseValueBecomesGuardedIsAskedAbout() async {
        let f = Fixture(Self.next, .greyedOut)
        f.answer = .denied
        f.whenActive { $0.info.value = "Submit" }
        _ = await f.ladder.clickElement(id: 1)
        #expect(f.asked.count == 1)
        #expect(f.presses == 0)
    }

    /// Nobody said yes to the new name, so it isn't pressed: with asking first off, and for a harmless new name.
    @Test(arguments: Way.allCases)
    func aButtonThatComesBackAsAnotherOneIsNotPressedWithoutAYes(way: Way) async {
        for now in [Self.order, E(role: "AXButton", title: "Skip")] {
            let f = Fixture(Self.next, .greyedOut)
            f.answer = .notAsked
            f.whenActive { $0.info = now }
            let result = await f.act(way)
            #expect(f.presses == 0 && f.keys.isEmpty, "\(now.label)")
            #expect(f.text(result) == "Not pressed: “Continue” was greyed out and then changed to “\(now.label)”. Look again and call find_on_screen before pressing anything.")
            #expect(!result.isError, "\(now.label)")
        }
    }

    @Test
    func aButtonThatComesBackForbiddenIsRefused() async {
        let f = Fixture(Self.next, .greyedOut)
        f.whenActive { $0.info = E(role: "AXButton", subrole: "AXCloseButton", title: "Continue") }
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.presses == 0)
        #expect(result.isError)
        #expect(f.refusals.count == 1)
    }

    @Test
    func aNarrowedRequestIsCheckedAgainAfterTheWait() async {
        for now in [Self.next, Self.order] {        // the second would raise a question if the request allowed it
            let f = Fixture(Self.next, .greyedOut)
            f.ladder.pressRefusal = { $0.value == "2" ? "not in this request" : nil }
            f.whenActive { $0.info = now; $0.info.value = "2" }
            let result = await f.ladder.clickElement(id: 1)
            #expect(f.asked.isEmpty, "\(now.label)")
            #expect(f.presses == 0, "\(now.label)")
            #expect(f.text(result) == "not in this request", "\(now.label)")
        }
    }

    @Test
    func aKeyIsNotPostedWhenFocusMovedDuringTheWait() async {
        let f = Fixture(Self.next, .greyedOut)
        f.whenActive { $0.focus = AXUIElementCreateApplication(-25409) }
        let result = await f.ladder.run("key", ["text": "space"])
        #expect(f.keys.isEmpty)
        #expect(f.text(result).hasPrefix("Not pressed: focus moved away from “Continue”"))
    }

    /// Active only after the last look of the wait: what was read before belongs to the greyed-out control, so the
    /// answer is still "greyed out", whatever it has become.
    @Test(arguments: Way.allCases)
    func aButtonThatBecomesActiveJustAfterTheWaitIsNotPressed(way: Way) async {
        for now in [Self.order, E(role: "AXButton", title: "Skip"), Self.next] {
            let f = Fixture(Self.next, .greyedOut)
            f.whenActive(atRead: 6) { $0.info = now }       // one look before the wait, four in it
            let result = await f.act(way)
            #expect(f.asked.isEmpty, "\(now.label)")
            #expect(f.presses == 0 && f.keys.isEmpty, "\(now.label)")
            #expect(f.text(result) == Self.greyed("Continue"), "\(now.label)")
            #expect(!result.isError, "\(now.label)")
        }
    }

    @Test(arguments: Way.allCases)
    func aControlThatGoesAwayDuringTheWaitIsSaidToBeGone(way: Way) async {
        let f = Fixture(Self.next, .greyedOut)
        f.whenActive { $0.state = .gone }
        let result = await f.act(way)
        #expect(f.presses == 0 && f.keys.isEmpty)
        #expect(f.text(result) == Self.gone("Continue"))
    }

    // MARK: changed in the last look

    private static func changed(_ from: String, _ to: String) -> String {
        "Not pressed: “\(from)” changed just before the press\(from == to ? "" : " and is now “\(to)”"). Look again and call find_on_screen before pressing anything."
    }

    /// Harmless when it was checked, guarded or forbidden once the picture before the press was taken.
    @Test
    func aControlThatNeedsAYesByTheLastLookIsNotPressed() async {
        for now in [Self.order, E(role: "AXButton", title: "Continue", value: "Submit"),
                    E(role: "AXButton", subrole: "AXCloseButton", title: "Close")] {
            for answer in [BackgroundActionApproval.Decision.approved, .notAsked] {
                let f = Fixture(Self.next)
                f.answer = answer
                f.duringSnapshot = { $0.info = now }
                let result = await f.ladder.clickElement(id: 1)
                #expect(f.asked.isEmpty, "\(now.label)")
                #expect(f.presses == 0, "\(now.label)")
                #expect(f.text(result) == Self.changed("Continue", now.label))
                #expect(!result.isError, "\(now.label)")
                #expect(f.refusals.isEmpty, "\(now.label)")
                #expect(f.logged == ["bg: not pressed state=changed"])
            }
        }
    }

    @Test
    func aBatchStopsAtAControlThatChangedInTheLastLook() async {
        let f = Fixture(Self.next)
        f.duringSnapshot = { $0.info = Self.order }
        let result = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.presses == 0)
        #expect(f.asked.isEmpty)
        #expect(!result.isError)
        #expect(f.text(result) == "1. stopped: \(Self.changed("Continue", "Submit order"))\n2. not run (press #1)\nlook")
    }

    /// It changes at the very look that says it can be pressed, so its name has to be read after that look.
    @Test(arguments: Way.allCases)
    func aControlThatChangesAtTheLastStateLookIsNotPressed(way: Way) async {
        let f = Fixture(Self.next)
        f.whenActive(atRead: 3) { $0.info = Self.order }    // before the guard, in the guard, before the press
        let result = await f.act(way)
        #expect(f.asked.isEmpty)
        #expect(f.presses == 0 && f.keys.isEmpty)
        #expect(f.text(result).contains("“Submit order”"))
        #expect(f.stateReads == 3)
    }

    /// A counter or a label that moves on, still harmless: pressed as before.
    @Test
    func aControlThatStaysHarmlessInTheLastLookIsPressed() async {
        let f = Fixture(Self.next)
        f.duringSnapshot = { $0.info = E(role: "AXButton", title: "Continue (2)") }
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.presses == 1)
        #expect(f.text(result) == "OK — pressed “Continue”")
    }

    @Test(arguments: Way.allCases)
    func aStopDuringTheWaitAsksAndPressesNothing(way: Way) async {
        let f = Fixture(Self.send, .greyedOut)
        f.whenActive { $0.stopped = true }
        let result = await f.act(way)
        #expect(f.asked.isEmpty)
        #expect(f.presses == 0 && f.keys.isEmpty)
        #expect(result.isError)
    }

    // MARK: what keeps its own refusal

    @Test
    func thingsNeverPressedKeepTheirRefusal() async {
        for info in [E(role: "AXButton", subrole: "AXCloseButton", title: "Close"),
                     E(role: "AXMenuItem", title: "Search by Id", inWebMenu: true, menuItemEnabled: false)] {
            let f = Fixture(info, .greyedOut)
            let result = await f.ladder.clickElement(id: 1)
            #expect(f.presses == 0, "\(info.label)")
            #expect(f.text(result).hasPrefix("Not done: "), "\(info.label): \(f.text(result))")
            #expect(result.isError, "\(info.label)")
            #expect(f.refusals.count == 1, "\(info.label)")
        }
    }

    /// Menu items have their own rule for greyed-out ones (#431), also when one turns grey in the last look.
    @Test
    func aWebMenuItemThatTurnsGreyKeepsItsRefusal() async {
        let f = Fixture(E(role: "AXMenuItem", title: "Search by Id", inWebMenu: true, menuItemEnabled: true))
        f.duringSnapshot = { $0.info.menuItemEnabled = false; $0.state = .greyedOut }
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.presses == 0)
        #expect(f.text(result).hasPrefix("Not pressed: the menu changed before “Search by Id”"))
    }

    // MARK: gone

    @Test
    func aControlThatIsGoneIsNamedAsItWasFound() async {
        let f = Fixture(Self.next)
        f.find()
        f.info = E()
        f.state = .gone
        let result = await f.ladder.clickElement(id: 1)
        #expect(f.presses == 0)
        #expect(f.text(result) == Self.gone("Continue"))
        #expect(!result.isError)
        #expect(f.logged.last == "bg: not pressed state=gone")
    }

    @Test
    func aBatchStopsAtAControlThatIsGone() async {
        let f = Fixture(Self.next)
        f.find()
        f.info = E()
        f.state = .gone
        let result = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.presses == 0)
        #expect(!result.isError)
        #expect(f.text(result) == "1. stopped: \(Self.gone("Continue"))\n2. not run (press #1)\nlook")
    }

    /// A guarded one keeps the refusal it has had since #409.
    @Test
    func aGuardedControlThatIsGoneInABatchKeepsItsRefusal() async {
        let f = Fixture(Self.send)
        f.find()
        f.info = E()
        f.state = .gone
        let result = await f.ladder.doSteps([["press": 1]])
        #expect(result.isError)
        #expect(f.presses == 0 && f.asked.isEmpty)
        #expect(f.text(result).contains("“Send” changed since find_on_screen returned it"))
    }

    // MARK: what the readings mean

    @Test
    func onlyAClearAnswerCountsAsGreyedOutOrGone() {
        func state(_ role: AXError, window: AXError = .success, enabled: Bool? = true) -> ActionLadder.ControlState {
            ActionLadder.controlState(role: role, windowRole: { window }, enabled: { enabled })
        }
        #expect(state(.success) == .active)
        #expect(state(.success, enabled: false) == .greyedOut)
        #expect(state(.success, enabled: nil) == .active)                       // can't be read: pressed as before
        #expect(state(.invalidUIElement, enabled: nil) == .gone)
        #expect(state(.cannotComplete, enabled: nil) == .active)                // a timeout is not "gone"
        #expect(state(.invalidUIElement, window: .invalidUIElement, enabled: nil) == .active)
        #expect(state(.invalidUIElement, window: .cannotComplete, enabled: nil) == .active)
    }

    @Test
    func findSaysWhichHitsAreGreyedOut() {
        func line(_ role: String, pressable: Bool, _ enabled: Bool?) -> String {
            ActionLadder.hitState(role: role, pressable: pressable, enabled: { enabled })
        }
        #expect(line("AXButton", pressable: true, true) == " pressable")
        #expect(line("AXButton", pressable: true, nil) == " pressable")
        #expect(line("AXButton", pressable: true, false) == " pressable greyed out")
        #expect(line("AXButton", pressable: false, false) == " greyed out")
        #expect(line("AXStaticText", pressable: false, false) == "")
    }

    // MARK: a click by coordinates

    /// What is under the point, innermost first.
    struct Node { var role: String; var name = ""; var pressable = false; var enabled: Bool? = true }
    private static let text = Node(role: "AXStaticText", name: "Continue")
    private static let row = Node(role: "AXGroup", name: "Row", pressable: true)

    /// A greyed-out button may or may not offer a press; without one a click would press what is around it, or go to
    /// the point itself.
    @Test(arguments: [true, false], [true, false])
    func aClickOnAGreyedOutButtonPressesNothing(offersPress: Bool, inPressableRow: Bool) async {
        let button = Node(role: "AXButton", name: "Continue", pressable: offersPress, enabled: false)
        for inside in [[], [Self.text]] {
            let f = Fixture(Self.next)
            f.under(inside + [button] + (inPressableRow ? [Self.row] : []))
            let result = await f.click()
            #expect(f.pressedNames.isEmpty)
            #expect(f.text(result) == Self.greyed("Continue"))
            #expect(!result.isError)
        }
    }

    @Test
    func aClickStillPressesTheNearestControl() async {
        let button = Node(role: "AXButton", name: "Continue", pressable: true)
        let cases: [([Node], [String])] = [
            ([Self.text, button, Self.row], ["Continue"]),
            ([Node(role: "AXStaticText", name: "Total", enabled: false), Self.row], ["Row"]),              // a grey label
            ([Node(role: "AXButton", name: "Icon", enabled: nil), Self.row], ["Row"]),                     // can't be read
            ([Node(role: "AXButton", name: "Icon"), Self.row], ["Row"]),
        ]
        for (nodes, pressed) in cases {
            let f = Fixture(Self.next)
            f.under(nodes)
            let result = await f.click()
            #expect(f.pressedNames == pressed)
            #expect(f.text(result) == "OK — pressed “\(pressed[0])”")
        }
    }

    @Test
    func aClickOnNothingPressableGoesOnAsBefore() async {
        let f = Fixture(Self.next)
        f.under([Self.text])
        #expect(f.text(await f.click()).hasPrefix("needs_foreground: nothing pressable"))
    }

    // MARK: a press that can't be checked (#463)

    private static let grey = [UInt8](repeating: 100, count: 192), other = [UInt8](repeating: 200, count: 192)
    private static let unchecked = "no change seen yet (no accessibility change; no picture to compare, so look before trying again). Screenshot to check."

    /// A click at a point with precise clicks on. `looks`: the picture before the press, then at 80, 200 and 400 ms;
    /// a click at the point itself reads on from there.
    private func clicked(pressable: Bool = true, _ looks: [[UInt8]?]) async -> (said: String, presses: Int, pointClicks: Int) {
        let f = Fixture(Self.next)
        f.under([Node(role: "AXButton", name: "Continue", pressable: pressable)])
        var left = looks, pointClicks = 0
        f.ladder.preciseClicks = true
        f.ladder.verifyOverride = nil
        f.ladder.capturePressState = nil
        f.ladder.postPointClick = { _ in pointClicks += 1 }
        f.ladder.takeSnapshot = {
            guard !left.isEmpty else { Issue.record("one look too many"); return AXSnapshot() }
            return AXSnapshot(cropGrey: left.removeFirst())
        }
        let said = f.text(await f.click())
        #expect(left.isEmpty)
        return (said, f.presses, pointClicks)
    }

    @Test
    func aPressWithoutAPictureIsNotFollowedByAClick() async {
        for looks in [[Self.grey, nil, nil, nil], [nil, Self.grey, Self.grey, Self.grey], [Self.grey, Self.grey, Self.grey, nil]] {
            let r = await clicked(looks)
            #expect(r.presses == 1 && r.pointClicks == 0)
            #expect(r.said == "OK — pressed “Continue”; \(Self.unchecked)")
        }
    }

    @Test
    func aLaterPictureStillConfirmsThePress() async {
        let r = await clicked([Self.grey, nil, Self.other])
        #expect(r.presses == 1 && r.pointClicks == 0)
        #expect(r.said == "OK — pressed “Continue”")
    }

    /// Seen to have done nothing: the click at the point follows, as before.
    @Test
    func aPressThatChangedNothingIsFollowedByAClick() async {
        let r = await clicked([Self.grey, Self.grey, nil, Self.grey, Self.grey, Self.other])
        #expect(r.presses == 1 && r.pointClicks == 1)
        #expect(r.said == "OK")
    }

    /// Calling it ineffective would offer the mouse, and with it a second click.
    @Test
    func aClickAtAPointWithoutAPictureIsNotCalledIneffective() async {
        let r = await clicked(pressable: false, [Self.grey, nil, nil, nil])
        #expect(r.presses == 0 && r.pointClicks == 1)
        #expect(r.said == "OK — clicked; \(Self.unchecked)")
    }

    /// Writing the field through Accessibility next would put the text there twice.
    @Test
    func textThatCannotBeCheckedIsNotTypedAgain() async {
        let f = Fixture(E(role: "AXTextField", title: "Name"))
        var typed: [String] = []
        f.ladder.verifyOverride = nil
        f.ladder.captureTypingState = nil
        f.ladder.takeSnapshot = { AXSnapshot() }
        f.ladder.postTypedText = { _, text, _ in typed.append(text) }
        let said = f.text(await f.ladder.run("type", ["text": "Ada"]))
        #expect(typed == ["Ada"])
        #expect(said == "OK — typed; not verified (value unreadable; no picture to compare, so look before trying again). Screenshot to check.")
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let element = AXUIElementCreateApplication(-25401)
        /// What has keyboard focus: the control itself unless a test moves it.
        var focus: AXUIElement
        var info: E
        var state: ActionLadder.ControlState
        var answer: BackgroundActionApproval.Decision = .approved
        var duringApproval: ((Fixture) -> Void)?
        var duringSnapshot: ((Fixture) -> Void)?
        var afterKey: ((Fixture) -> Void)?
        var stopped = false
        var asked: [String] = []
        var keys: [CGKeyCode] = []
        var pressedNames: [String] = []
        var presses: Int { pressedNames.count }
        var refusals: [String] = []
        var logged: [String] = []
        var worked = 0
        var looks = 0
        private(set) var stateReads = 0
        private var activeAt = 3
        private var onActive: ((Fixture) -> Void)?
        private var nodes: [(element: AXUIElement, node: Node)] = []

        init(_ info: E, _ state: ActionLadder.ControlState = .active) {
            self.info = info
            self.state = state
            focus = element
            let window = AXUIElementCreateApplication(-25400)
            let target = TargetWindow(pid: -25400, bundleID: "test.greyedout", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.setHitsForTesting([1: element])
            ladder.refreshWindow = { _ in true }
            ladder.isStopped = { [unowned self] in stopped }
            ladder.readControlState = { [unowned self] el in
                if let i = index(el) { return nodes[i].node.enabled == false ? .greyedOut : .active }
                stateReads += 1
                if let onActive, stateReads == activeAt { self.state = .active; onActive(self) }
                return self.state
            }
            ladder.readPressInfo = { [unowned self] el in
                if let i = index(el) { return E(role: nodes[i].node.role, title: nodes[i].node.name) }
                return self.info
            }
            ladder.readTypingFocus = { [unowned self] in ActionLadder.TypingFocus(element: focus, info: self.info, belongsToTarget: true) }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [unowned self] in
                asked.append($0)
                duringApproval?(self)
                return answer
            }
            ladder.makeMainForTyping = { _ in true }
            ladder.capturePressState = { [unowned self] _ in duringSnapshot?(self); return AXSnapshot() }
            ladder.captureTypingState = { [unowned self] _ in duringSnapshot?(self); return AXSnapshot() }
            ladder.performPress = { [unowned self] el in pressedNames.append(index(el).map { nodes[$0].node.name } ?? self.info.label) }
            ladder.postKey = { [unowned self] _, code, _ in keys.append(code); afterKey?(self) }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { [unowned self] in looks += 1; return .text("look") }
            ladder.onRefused = { [unowned self] in refusals.append($0.line) }
            ladder.onConfirmed = { [unowned self] in worked += 1 }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }

        private func index(_ el: AXUIElement) -> Int? { nodes.firstIndex { CFEqual($0.element, el) } }

        /// The control becomes active at this look at its state, and `change` happens with it. By default that is the
        /// second look of the wait.
        func whenActive(atRead read: Int = 3, _ change: @escaping (Fixture) -> Void) { activeAt = read; onActive = change }

        /// Finds the control as a task does, so its id carries what it was; the find's log line is dropped.
        func find() {
            ladder.matchOverride = { [unowned self] _, _ in [(element, "Button")] }
            _ = ladder.find("button")
            logged = []
        }

        func act(_ way: Way) async -> ToolResult {
            switch way {
            case .press: await ladder.clickElement(id: 1)
            case .key: await ladder.run("key", ["text": "space"])
            }
        }

        /// Puts these under the point, innermost first, each the parent of the one before.
        func under(_ list: [Node]) {
            nodes = list.enumerated().map { (AXUIElementCreateApplication(pid_t(-25410 - $0.offset)), $0.element) }
            func at(_ el: AXUIElement) -> Node? { index(el).map { nodes[$0].node } }
            ladder.pointReading = Reading(hit: { [unowned self] _ in nodes.first?.element }, pressable: { at($0)?.pressable ?? false },
                                          role: { at($0)?.role }, enabled: { at($0)?.enabled },
                                          parent: { [unowned self] el in
                                              guard let i = index(el), i + 1 < nodes.count else { return nil }
                                              return nodes[i + 1].element
                                          })
        }

        func click() async -> ToolResult { await ladder.run("left_click", ["coordinate": [100, 100]]) }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            return (result.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
