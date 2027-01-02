import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #487: another window covered Chrome. The click had ticked the box, but picture and Accessibility looked the same, so
/// Noteling called it a failure, pressed again and unticked it. The windows, texts and times are those of that run.
@MainActor
struct UnseenPressTests {
    // MARK: is it hidden

    private typealias W = WindowCover.Listed
    private static let display = [CGRect(x: 0, y: 0, width: 1710, height: 1107)]
    private static let page: CGWindowID = 77408
    private static func w(_ id: CGWindowID, _ layer: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int, alpha: Double = 1, own: Bool = false) -> W {
        W(id: id, layer: layer, alpha: alpha, bounds: CGRect(x: x, y: y, width: w, height: h), ownSeeThrough: own)
    }
    /// The run's window list, front to back, with `cover` in place of the window that lay over the page.
    private static func list(_ cover: [W]) -> [W] {
        [w(403, 2147483630, 442, 477, 28, 40), w(77443, 1000, 0, 20, 1180, 940, alpha: 0), w(642, 25, 1197, 0, 38, 34), w(403, 24, 0, 0, 1710, 34),
         w(77383, 22, 1300, 34, 410, 597), w(729, 21, 0, 0, 1710, 1107), w(641, 20, 0, 0, 1710, 1107), w(77443, 3, 1252, 168, 320, 84)]
            + cover + [w(page, 0, 40, 60, 1100, 860), w(77383, 0, 0, 0, 1710, 1107)]
    }
    private static func hides(_ cover: [W], displays: [CGRect] = display) -> Bool { WindowCover.hides(page, in: list(cover), displays: displays) }

    @Test func theRunsCoverHidesThePageAndItsMovedCoverDoesnt() {
        #expect(Self.hides([Self.w(77396, 0, 0, 34, 1710, 999)]))
        #expect(!Self.hides([Self.w(77396, 0, 1390, 921, 300, 88)]))
        #expect(!Self.hides([]), "the Dock and Notification Center list a window over the whole display")
    }

    @Test func severalWindowsCanCoverItTogether() {
        let left = Self.w(1, 0, 0, 0, 600, 1107), right = Self.w(2, 3, 600, 0, 900, 1107)
        #expect(Self.hides([left, right]))
        #expect(!Self.hides([left]) && !Self.hides([right]))
        #expect(!Self.hides([left, Self.w(2, 0, 601, 0, 900, 1107)]), "a strip one point wide is left")
        #expect(!Self.hides([Self.w(1, 0, 40, 61, 1100, 859)]))
    }

    @Test func aSeeThroughWindowDoesntCount() {
        for alpha in [0, 0.04, 0.5] { #expect(!Self.hides([Self.w(1, 3, 0, 0, 1710, 1107, alpha: alpha)])) }
        #expect(!Self.hides([Self.w(1, 3, 0, 0, 1710, 1107, own: true)]))
        #expect(Self.hides([Self.w(1, 3, 0, 0, 1710, 1107)]), "opaque on the same layer")
    }

    @Test func aWindowBehindDoesntCountAndOneNotOnScreenIsHidden() {
        #expect(!WindowCover.hides(Self.page, in: [Self.w(Self.page, 0, 40, 60, 1100, 860), Self.w(1, 0, 0, 0, 1710, 1107)], displays: Self.display))
        #expect(WindowCover.hides(Self.page, in: [Self.w(1, 0, 0, 0, 100, 100)], displays: Self.display))
    }

    @Test func whatHangsOverTheDisplaysEdgeIsNotSeen() {
        let list = [Self.w(1, 0, 1000, 0, 710, 1107), Self.w(Self.page, 0, 1200, 60, 1100, 860)]
        #expect(WindowCover.hides(Self.page, in: list, displays: Self.display))
        #expect(!WindowCover.hides(Self.page, in: list, displays: Self.display + [CGRect(x: 1710, y: 0, width: 1000, height: 1107)]))
        #expect(WindowCover.hides(Self.page, in: [Self.w(Self.page, 0, 1710, 60, 1100, 860)], displays: Self.display), "all of it")
    }

    // MARK: the looks

    private static func snap(hidden: Bool = false, grey: UInt8 = 100, _ change: (inout AXSnapshot) -> Void = { _ in }) -> AXSnapshot {
        var s = AXSnapshot(focused: false, appFocusedElementID: "AXWebArea", windowTitle: "Form", windowCount: 1,
                           cropGrey: [UInt8](repeating: grey, count: 192), windowGrey: [UInt8](repeating: grey, count: 2560), textDigest: 1)
        s.hidden = hidden
        change(&s)
        return s
    }
    private static func verdict(_ a: AXSnapshot, _ b: AXSnapshot, _ e: ActionVerifier.Expectation = .anyChange, trustAX: Bool = true) -> Verdict {
        ActionVerifier.verdict(before: a, after: b, expecting: e, trustAX: trustAX)
    }

    @Test func theSamePictureOfAHiddenWindowProvesNothing() {
        #expect(ActionVerifier.isUnseen(Self.verdict(Self.snap(hidden: true), Self.snap(hidden: true))))
        #expect(ActionVerifier.isUnseen(Self.verdict(Self.snap(), Self.snap(hidden: true))))
        // Covered before, seen after: no picture to compare it with.
        guard case .unverifiable = Self.verdict(Self.snap(hidden: true), Self.snap()) else { Issue.record("not unverifiable"); return }
        #expect(Self.verdict(Self.snap(), Self.snap()) == .noEffect("nothing changed: accessibility state and the screen around the point are the same"))
    }

    @Test func aDifferenceCountsOnlyAfterAPictureThatWasCurrent() {
        if case .confirmed = Self.verdict(Self.snap(), Self.snap(hidden: true, grey: 200)) {} else { Issue.record("seen, then changed") }
        if case .unverifiable = Self.verdict(Self.snap(hidden: true), Self.snap(grey: 200)) {} else { Issue.record("it may only have caught up") }
        if case .unverifiable = Self.verdict(Self.snap(hidden: true), Self.snap(hidden: true, grey: 200)) {} else { Issue.record("the same") }
    }

    @Test func aValueThatReadsOldIsNotAFailureThere() {
        let an = { (s: inout AXSnapshot) in s.value = "An" }
        for e in [ActionVerifier.Expectation.valueContains("Anna"), .numberIs("6"), .focusOn] {
            #expect(ActionVerifier.isUnseen(Self.verdict(Self.snap(hidden: true), Self.snap(hidden: true, an), e)), "\(e)")
            guard case .noEffect = Self.verdict(Self.snap(), Self.snap(an), e) else { Issue.record("\(e)"); return }
        }
    }

    @Test func aHiddenWindowIsReadForLongerAndASeenOneIsnt() async {
        func looks(hidden: Bool, rightAt: Int) async -> (Verdict, Int) {
            var n = 0
            let v = await ActionVerifier.verify(before: Self.snap(hidden: hidden), expecting: .valueContains("Anna"), pollMs: [0, 0, 0], hiddenMs: [0, 0, 0, 0]) {
                n += 1
                return Self.snap(hidden: hidden) { $0.value = n >= rightAt ? "Anna" : "An" }
            }
            return (v, n)
        }
        let late = await looks(hidden: true, rightAt: 6)
        #expect(late.1 == 6)
        if case .confirmed = late.0 {} else { Issue.record("\(late.0)") }
        #expect(await looks(hidden: true, rightAt: 99).1 == 7)
        #expect(await looks(hidden: false, rightAt: 6).1 == 3)
    }

    // MARK: the run again

    @Test(arguments: [true, false])
    func theClickIsNotCalledAFailure(coverFromTheRun: Bool) async {
        let p = Page()
        if coverFromTheRun { p.cover = { Self.hides([Self.w(77396, 0, 0, 34, 1710, 999)]) } }
        let said = await p.click()
        #expect(said.hasPrefix("Clicked once at [152, 347]. The result can't be seen: the window is covered or off screen"))
        #expect(!said.contains("nothing pressable") && !said.contains("needs the real mouse") && !said.contains("needs_foreground"))
        #expect(p.pointClicks == 1 && p.presses == 0 && p.boxIsTicked)
    }

    @Test func thenFindSaysItIsTickedAndThePressIsHeldOnce() async {
        let p = Page()
        _ = await p.click()
        p.pageIsReadable = true
        #expect(await p.find().contains("pressable, ticked"))
        let held = await p.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(p.text(held).hasPrefix("1. stopped: Not pressed yet: this was pressed before and the result couldn't be seen. It is ticked now."))
        #expect(p.boxIsTicked && p.presses == 0)
        _ = await p.ladder.clickElement(id: 1)
        #expect(p.presses == 1 && !p.boxIsTicked, "asking again goes through")
    }

    @Test func aSecondClickAtThePointIsHeldOnceToo() async {
        let p = Page()
        _ = await p.click()
        #expect(await p.click().hasPrefix("Not pressed yet"))
        #expect(p.pointClicks == 1)
        _ = await p.click()
        #expect(p.pointClicks == 2)
        #expect(await p.click().hasPrefix("Not pressed yet"), "that one wasn't seen either")
    }

    @Test func anotherSpotAPageOrAScrollIsNotHeld() async {
        let other = Page()
        _ = await other.click()
        _ = await other.click([600, 600])
        #expect(other.pointClicks == 2)
        let scrolled = Page()
        _ = await scrolled.click()
        _ = await scrolled.ladder.run("scroll", ["coordinate": [152, 347]])
        _ = await scrolled.click()
        #expect(scrolled.pointClicks == 2)
        let seen = Page(hidden: false)
        _ = await seen.click(); _ = await seen.click()
        #expect(seen.pointClicks == 2)
    }

    /// Nothing is pressed while the box reads old, and nobody is told that it isn't ticked.
    @Test func aTickThatReadsOldAtFirst() async {
        let p = Page()
        _ = await p.click()
        p.pageIsReadable = true
        p.oldReads = 2
        let said = await p.find()
        #expect(said.contains("pressable, ticked") && !said.contains("old"))
    }

    @Test func aTickThatStaysOldIsNotStatedAsFact() async {
        let p = Page()
        _ = await p.click()
        p.pageIsReadable = true
        p.oldReads = .max
        let said = await p.find()
        #expect(said.contains("reads not ticked, but that may be old") && said.contains("Don't press it again to make sure"))
        let held = p.text(await p.ladder.clickElement(id: 1))
        #expect(held.contains("It reads not ticked, but that may be old") && !held.contains("It is not ticked"))
        #expect(p.presses == 0)
    }

    /// A click on a label can tick a box somewhere else, so there is a warning, but not the one for a box that was pressed.
    @Test func aBoxThatWasntPressedMayBePressed() async {
        let p = Page()
        _ = await p.click()
        p.pageIsReadable = true; p.oldReads = .max
        let said = await p.find("Accept terms")
        #expect(said.contains("pressable, not ticked, unless an earlier click or key changed it") && said.contains("Otherwise you can."))
        #expect(!said.contains("may be old") && !said.contains("Don't press it again"))
        let both = p.text(await p.ladder.findSettled(queries: ["Brazil", "Accept terms"]))
        #expect(both.contains("reads not ticked, but that may be old") && both.contains("Don't press it again to make sure") && both.contains("Otherwise you can."))
        #expect(!p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Not pressed yet"))
        #expect(p.otherIsTicked && p.presses == 1)
    }

    @Test func aKeyNobodySawWarnsTheSameWay() async {
        let p = Page()
        _ = await p.ladder.run("key", ["text": "Tab"])
        p.pageIsReadable = true
        #expect(await p.find().contains("not ticked, unless an earlier click or key changed it"))
    }

    @Test func aLaterFindDoesntWaitAgain() async throws {
        let p = Page()
        _ = await p.click()
        p.pageIsReadable = true; p.oldReads = .max
        p.stateReads = 0
        _ = await p.find()
        #expect(p.stateReads > 1, "the first one waits")
        try await Task.sleep(nanoseconds: 450_000_000)
        for name in ["Brazil", "Accept terms"] {
            p.stateReads = 0
            _ = await p.find(name)
            #expect(p.stateReads == 1, "\(name)")
        }
    }

    /// Without a readable page at the click, nobody knows after the scroll which box it was.
    @Test(arguments: [false, true])
    func afterAScrollAnOldReadingIsStillNoFact(readable: Bool) async {
        let p = Page()
        p.pageIsReadable = readable; p.oldReads = .max
        _ = await p.click()
        #expect(p.boxIsTicked)
        p.pageIsReadable = true
        await p.scroll()
        #expect(await p.find().contains(readable ? "reads not ticked, but that may be old" : "not ticked, unless an earlier click or key changed it"))
    }

    @Test(arguments: [false, true])
    func afterAScrollTheSameBoxIsHeldOnce(atThePoint: Bool) async {
        let p = Page(degraded: false)
        p.pageIsReadable = true; p.oldReads = .max
        _ = await p.find()
        _ = await p.ladder.clickElement(id: 1)
        #expect(p.presses == 1)
        await p.scroll()
        func again() async -> String { atThePoint ? await p.click([152, 632]) : p.text(await p.ladder.clickElement(id: 1)) }
        #expect(await again().hasPrefix("Not pressed yet"))
        #expect(p.presses == 1 && p.pointClicks == 0)
        #expect(await p.find().contains("reads not ticked, but that may be old"), "being held doesn't make it a fact")
        let second = await again()
        #expect(!second.hasPrefix("Not pressed yet") && p.presses == 2)
    }

    /// With a modifier key the click goes to the point, not to the control. A real control is remembered, a group isn't.
    @Test(arguments: ["AXCheckBox", "AXGroup"])
    func aClickAtAPointRemembersTheControl(_ role: String) async {
        let p = Page()
        p.pageIsReadable = true; p.oldReads = .max; p.boxRole = role
        _ = await p.find()
        _ = await p.ladder.run("left_click", ["coordinate": [152, 347], "text": "cmd"])
        #expect(p.pointClicks == 1 && p.presses == 0)
        await p.scroll()
        #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Not pressed yet") == (role == "AXCheckBox"))
    }

    @Test func aBoxNobodyTouchedIsSimplyNotTicked() async {
        for hidden in [true, false] {
            let p = Page(hidden: hidden)
            p.pageIsReadable = true
            let said = await p.find()
            #expect(said.contains("pressable, not ticked") && !said.contains("old") && !said.contains("unless"))
        }
    }

    /// Both warnings are gone once the page can be seen, and on another page in the same window.
    @Test(arguments: [true, false])
    func theWarningsEndWithTheCoverOrThePage(uncovered: Bool) async {
        let p = Page()
        var covered = true
        p.cover = { covered }
        p.pageIsReadable = true; p.oldReads = .max
        _ = await p.click()
        #expect(await p.find().contains("may be old"))
        #expect(await p.find("Accept terms").contains("unless an earlier"))
        if uncovered { covered = false } else { p.ladder.target = Page.target(title: "Next page") }
        for name in ["Brazil", "Accept terms"] {
            let said = await p.find(name)
            #expect(said.contains("pressable, not ticked") && !said.contains("old") && !said.contains("unless"), "\(name)")
        }
    }

    /// Ticked before the press, and still read as ticked after it: that is no news either.
    @Test func whatReadsAsBeforeThePressMayBeOld() async {
        let p = Page(degraded: false)
        p.pageIsReadable = true; p.boxIsTicked = true
        _ = await p.find()
        p.oldReads = .max
        #expect(p.text(await p.ladder.clickElement(id: 1)).contains("The result can't be seen"))
        #expect(await p.find().contains("reads ticked, but that may be old"))
    }

    @Test func aPressOnABoxSaysWhatItIsNow() async {
        for hidden in [true, false] {
            let p = Page(hidden: hidden, degraded: false)
            p.pageIsReadable = true
            _ = await p.find()
            #expect(p.text(await p.ladder.clickElement(id: 1)) == "OK — pressed “Brazil”; it is now ticked")
            #expect(p.text(await p.ladder.doSteps([["press": 1]])).hasPrefix("1. done (press #1), now not ticked"))
        }
    }

    /// Focus came, the value didn't change: after "no tree" that used to be a change.
    @Test(arguments: [true, false])
    func focusOnAHiddenBoxIsNoAnswer(degraded: Bool) async {
        let p = Page(degraded: degraded)
        p.pageIsReadable = true; p.oldReads = .max; p.focusComes = true
        _ = await p.find()
        #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Pressed “Brazil” once. The result can't be seen"))
    }

    // MARK: a button or a dropdown

    /// Chrome's buttons have a value too, and pressing one normally leaves it as it was: that says nothing about the press.
    private static let answers: [(name: String, change: @Sendable (inout AXSnapshot, Int) -> Void)] = [
        ("title", { $0.windowTitle = "Latest Earthquakes \($1)" }), ("text", { $0.textDigest = 1 + $1 }), ("window", { $0.windowCount = 1 + $1 })]

    @Test(arguments: ["AXButton", "AXLink"], [0, 1, 2])
    func aButtonWhosePageAnsweredIsDone(_ role: String, _ n: Int) async {
        let p = Page(degraded: false)
        p.control = (role, ""); p.pageDoes = Self.answers[n].change
        _ = await p.find()
        let batch = p.text(await p.ladder.doSteps([["press": 1], ["press": 1]]))
        #expect(batch.hasPrefix("1. done (press #1)\n2. done (press #1)"), "\(Self.answers[n].name): \(batch)")
        #expect(p.text(await p.ladder.clickElement(id: 1)) == "OK — pressed “Brazil”")
        #expect(p.presses == 3 && p.looks == 6, "one look before and one after each press")
    }

    /// The changes are those the run logged for “Fruit”.
    @Test func aDropdownThatOpensItsListIsDone() async {
        let p = Page(degraded: false)
        p.control = ("AXPopUpButton", "Apple")
        p.pageDoes = { s, n in
            s.focused = n == 0
            if n > 0 { s.appFocusedElementID = "AXMenuItem @88,721 53x5"; s.textDigest = 2 }
        }
        _ = await p.find()
        #expect(p.text(await p.ladder.clickElement(id: 1)) == "OK — pressed “Brazil”")
        #expect(p.presses == 1 && p.looks == 2)
    }

    @Test(arguments: [("AXButton", ""), ("AXPopUpButton", "Apple")])
    func focusAloneIsNoAnswerForThemEither(_ role: String, _ value: String) async {
        let p = Page(degraded: false)
        p.control = (role, value)
        p.pageDoes = { s, n in if n > 0 { s.focused = true; s.appFocusedElementID = "\(role) “Brazil”" } }
        _ = await p.find()
        #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Pressed “Brazil” once. The result can't be seen"))
        #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Not pressed yet"))
        #expect(p.presses == 1)
    }

    /// A box is different: its value is the answer, so text that changed somewhere else isn't.
    @Test(arguments: ["AXCheckBox", "AXRadioButton", "AXSwitch"])
    func aBoxThatReadsTheSameIsUnseenThoughTextChanged(_ role: String) async {
        let p = Page(degraded: false)
        p.control = (role, "0"); p.pageDoes = { s, n in s.textDigest = 1 + n }
        _ = await p.find()
        #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Pressed “Brazil” once. The result can't be seen"))
        #expect(p.text(await p.ladder.doSteps([["press": 1]])).hasPrefix("1. stopped: Not pressed yet"))
        #expect(p.presses == 1)
    }

    // MARK: the mouse on loan

    @Test(arguments: ["left_click", "double_click", "left_mouse_down"])
    func aClickWithTheMouseOnLoanIsHeldOnceToo(_ name: String) async {
        let p = Page()
        _ = await p.click()
        let control = ComputerController(backgroundSession: p.ladder, mouseGranted: true)
        control.loanFront = .taskInFront
        control.readForegroundFocus = { .none }
        control.readPointPress = { _ in .control(.init(role: "AXCheckBox", title: "Brazil"), inSheet: false, inner: nil) }
        var downs = 0
        control.dispatchEvent = { if $0.type == .leftMouseDown { downs += 1 } }
        control.cursorNow = { CGPoint(x: 147, y: 303) }
        #expect(p.text(await control.perform(name, ["coordinate": [152, 347]])).hasPrefix("Not pressed yet"))
        #expect(downs == 0)
        #expect(!p.text(await control.perform(name, ["coordinate": [152, 347]])).hasPrefix("Not pressed yet"))
        #expect(downs == (name == "double_click" ? 2 : 1))
    }

    // MARK: keys

    @Test(arguments: ["Tab", "p"])
    func aKeyWhoseResultCantBeSeenEndsTheBatch(_ key: String) async {
        let p = Page()
        p.fieldRole = "AXPopUpButton"
        let said = p.text(await p.ladder.run("key", ["text": key]))
        if key == "Tab" {
            #expect(said.hasPrefix("Pressed Tab once. The result can't be seen") && !said.contains("no visible change"))
            let batch = p.text(await p.ladder.doSteps([["key": "Tab"], ["key": "Tab"]]))
            #expect(batch.hasPrefix("1. stopped: not verified") && batch.contains("2. not run") && p.keys == 2)
        } else {
            #expect(!said.contains("no visible change"))
        }
    }

    @Test func onAPageThatCanBeSeenTheBatchStillGoesOn() async {
        let p = Page(hidden: false)
        let batch = p.text(await p.ladder.doSteps([["key": "End"], ["key": "End"]]))
        #expect(batch.hasPrefix("1. key End changed nothing, carried on\n2. key End changed nothing, carried on"))
    }

    // MARK: typing

    @Test func aNameThatReadsShortAtFirstIsNotWrittenAgain() async {
        let p = Page()
        p.fieldReads = ["", "An", "An", "An", "An", "Anna"]
        #expect(!(await p.type("Anna")).contains("Typed once"))
        #expect(p.typed == ["Anna"] && p.written.isEmpty)
    }

    @Test func norOneThatStaysShort() async {
        let p = Page()
        p.fieldReads = ["", "An"]
        let said = await p.type("Anna")
        #expect(said.hasPrefix("Typed once;") && said.contains("may be old") && said.contains("Don't type it again yet"))
        #expect(p.typed == ["Anna"] && p.written.isEmpty)
    }

    @Test func onAPageThatCanBeSeenItIsStillWrittenAgain() async {
        let p = Page(hidden: false)
        p.fieldReads = ["", "An"]
        _ = await p.type("Anna")
        #expect(p.typed == ["Anna"] && p.written == ["Anna"])
    }

    /// Without keys the field is written whole: from what it holds now, not from what it read as at the start.
    @Test func aWholeWriteKeepsWhatCameInMeanwhile() async {
        let p = Page(shared: true)
        p.fieldReads = ["Anna"]
        _ = await p.type(" Smith")
        #expect(p.typed.isEmpty && p.written == ["Anna Smith"])
    }

    // MARK: a page that can be seen

    @Test(arguments: [TargetWindow.Toolkit.chromium, .electron])
    func aClickThatDoesNothingAsksForALookAndKeepsTheMouse(_ toolkit: TargetWindow.Toolkit) async {
        let p = Page(hidden: false, toolkit: toolkit)
        let said = await p.click()
        #expect(said.hasPrefix("Clicked once at [152, 347]; nothing changed within 0.4 s. Take a screenshot before clicking again."))
        #expect(said.contains("ask_for_the_mouse") && !said.contains("nothing pressable"))
    }

    @Test(arguments: [true, false])
    func aPressIsNeverFollowedByAClickAtThePoint(hidden: Bool) async {
        let p = Page(hidden: hidden)
        p.pageIsReadable = true; p.oldReads = .max
        let said = await p.click()
        #expect(p.presses == 1 && p.pointClicks == 0)
        #expect(said.contains("ask_for_the_mouse") == !hidden)
    }

    @Test func aScrollNobodyCouldSeeIsntRepeated() async {
        let p = Page()
        let said = p.text(await p.ladder.run("scroll", ["coordinate": [152, 347]]))
        #expect(said.hasPrefix("Scrolled once;") && said.contains("Don't scroll again"))
        #expect(p.scrolls == 1)
    }

    // MARK: states

    @Test func whatIsReadAsAState() {
        func read(_ role: String, _ value: String?, subrole: String? = nil, name: String = "Fruit") -> Shown? {
            Shown.read(role: role, subrole: { subrole }, names: { [name] }, value: { value })
        }
        #expect(read("AXCheckBox", "1") == .ticked && read("AXCheckBox", "0") == .notTicked && read("AXCheckBox", "2") == .partlyTicked)
        #expect(read("AXRadioButton", "1") == .ticked && read("AXCheckBox", nil) == nil && read("AXCheckBox", "on") == nil)
        #expect(read("AXRadioButton", "1", subrole: "AXTabButton") == nil)
        #expect(read("AXPopUpButton", "Pear") == .text("Pear") && read("AXPopUpButton", "") == nil)
        #expect(read("AXPopUpButton", "4111 1111 1111 1111") == nil && read("AXButton", "1") == nil && read("AXTextField", "1") == nil)
    }

    // MARK: the page found after all

    private static let noTree = "stop:not_verified at=type"

    /// Two finds without a hit, then one with hits. In the run the next batch still stopped at its second step.
    @Test(arguments: [["Brazil", "Name"], ["Name"]])
    func aFindWithHitsInThePageLetsTheBatchGoOn(_ queries: [String]) async {
        let p = Page(hidden: false)
        var logged: [String] = []
        p.ladder.logBatch = { logged.append($0) }
        p.tickShows = true; p.focusComes = true; p.fieldReads = ["", "Anna"]
        for _ in 0..<2 { _ = await p.ladder.findSettled(queries: queries) }
        #expect(p.ladder.target.pageUnreadable)
        p.pageIsReadable = true
        _ = await p.ladder.findSettled(queries: queries)
        #expect(!p.ladder.target.pageUnreadable)
        _ = await p.click()
        let batch = p.text(await p.ladder.doSteps([["type": "Anna", "into": queries.count]]))
        #expect(batch.hasPrefix("1. done"), "\(batch)")
        #expect(p.typed == ["Anna"])
        #expect(logged.filter { $0.contains("page found after all") }.count == 1)
    }

    @Test func pressAndTypeInOneBatchAsInTheRun() async {
        let p = Page(hidden: false)
        p.tickShows = true; p.focusComes = true; p.fieldReads = ["", "Anna"]
        p.pageIsReadable = true
        _ = await p.ladder.findSettled(queries: ["Brazil", "Name"])
        let batch = p.text(await p.ladder.doSteps([["press": 1], ["type": "Anna", "into": 2]]))
        #expect(batch.hasPrefix("1. done (press #1), now ticked\n2. done"), "\(batch)")
    }

    /// The toolbar's hits aren't in the page; neither is a find without any.
    @Test(arguments: [true, false])
    func aFindWithoutAHitInThePageChangesNothing(hits: Bool) async {
        let p = Page(hidden: false)
        var logged: [String] = []
        p.ladder.logBatch = { logged.append($0) }
        p.pageIsReadable = hits; p.onPage = !hits; p.focusComes = true
        for queries in [["Name"], ["Brazil", "Name"]] { _ = await p.ladder.findSettled(queries: queries) }
        #expect(p.ladder.target.pageUnreadable)
        guard hits else { return }
        _ = await p.click()
        _ = await p.ladder.doSteps([["type": "Anna", "into": 1]])
        #expect(logged.last?.hasSuffix(Self.noTree) == true && p.typed.isEmpty)
    }

    @Test func onlyChromesPageIsTakenBack() async {
        let p = Page(hidden: false, toolkit: .electron)
        p.pageIsReadable = true
        _ = await p.find()
        #expect(p.ladder.target.pageUnreadable)
    }

    /// Accessibility counts again, but on a covered page it can be old: an unchanged box is still no answer, and the
    /// second press still waits for a second request.
    @Test(arguments: [true, false])
    func onACoveredPageTheRulesStayAfterIt(clickedBefore: Bool) async {
        let p = Page()
        if clickedBefore { #expect(await p.click().contains("The result can't be seen")) }
        p.pageIsReadable = true; p.oldReads = .max
        #expect(await p.find().contains("reads not ticked, but that may be old") == clickedBefore)
        #expect(!p.ladder.target.pageUnreadable)
        if !clickedBefore {
            #expect(p.text(await p.ladder.clickElement(id: 1)).hasPrefix("Pressed “Brazil” once. The result can't be seen"))
            #expect(await p.find().contains("reads not ticked, but that may be old"))
        }
        let sent = p.presses + p.pointClicks
        #expect(sent == 1 && p.boxIsTicked)
        let held = p.text(await p.ladder.doSteps([["press": 1]]))
        #expect(held.hasPrefix("1. stopped: Not pressed yet") && held.contains("It reads not ticked, but that may be old"), "\(held)")
        #expect(p.presses + p.pointClicks == sent && p.boxIsTicked, "held back")
        _ = await p.ladder.clickElement(id: 1)
        #expect(p.presses + p.pointClicks == sent + 1, "once")
    }

    @Test func aChangeReadOnACoveredPageCountsAfterIt() async {
        let p = Page()
        p.pageIsReadable = true
        _ = await p.find()
        #expect(p.text(await p.ladder.doSteps([["press": 1]])).hasPrefix("1. done (press #1), now ticked"))
    }

    /// Window A is taken back, then B, then A again: each has to be found for itself.
    @Test func anotherWindowOfTheAppDoesntGetIt() async {
        let p = Page(hidden: false)
        let control = ComputerController(backgroundSession: p.ladder, mouseGranted: false)
        control.warmUpBlocks = TargetWindow.WarmUpBlocks()
        func go(_ window: CGWindowID) { _ = control.switchWarmUp(p.ladder, to: Page.target(window: window)); p.ladder.windowPlacementChanged() }
        p.pageIsReadable = true; p.focusComes = true; p.fieldReads = ["", "Anna"]
        _ = await p.click()
        _ = await p.find()
        #expect(!p.ladder.target.pageUnreadable)
        go(2)
        #expect(p.ladder.target.pageUnreadable, "B")
        p.onPage = false
        _ = await p.find("Name")
        #expect(p.text(await p.ladder.doSteps([["type": "Anna", "into": 2]])).hasPrefix("1. stopped: not verified"))
        go(77408)
        #expect(p.ladder.target.pageUnreadable, "A, built anew")
        p.onPage = true
        _ = await p.find()
        #expect(!p.ladder.target.pageUnreadable)
        go(2)
        #expect(p.ladder.target.pageUnreadable, "B again")
        _ = await p.find()
        #expect(!p.ladder.target.pageUnreadable, "B found for itself")
    }

    /// The find goes on before the warm-up ends, and has hits; the warm-up then says that there is no page.
    @Test(arguments: [true, false])
    func aWarmUpThatEndsLaterDoesntUndoIt(found: Bool) async {
        let p = Page(hidden: false, degraded: false)
        let control = ComputerController(backgroundSession: p.ladder, mouseGranted: false)
        control.warmUpBlocks = TargetWindow.WarmUpBlocks()
        control.warmUpWaitCap = 0
        var goOn: CheckedContinuation<Void, Never>?
        control.probeWarmUp = { _ in
            await withCheckedContinuation { goOn = $0 }
            return (TargetWindow.AXWarmUp(), true)
        }
        control.startWarmUp(p.ladder)
        while goOn == nil { await Task.yield() }
        p.pageIsReadable = found
        _ = await control.find(["queries": ["Brazil", "Name"]])
        goOn?.resume()
        while control.warmUpInFlight { await Task.yield() }
        #expect(p.ladder.target.axDegraded)
        #expect(p.ladder.target.pageUnreadable == !found)
    }

    /// Only a find looks for the page, in what it found anyway, and no longer once it has it.
    @Test func itCostsNoSearchOfItsOwn() async {
        let p = Page(hidden: false)
        p.pageIsReadable = true; p.control = ("AXButton", "")
        _ = await p.click(); _ = await p.ladder.run("key", ["text": "Tab"])
        #expect(p.searches == 0 && p.pageChecks == 0)
        _ = await p.ladder.findSettled(queries: ["Brazil", "Accept terms", "Name"])
        _ = await p.find()
        #expect(p.searches == 4 && p.pageChecks == 1)
        _ = await p.ladder.clickElement(id: 1); _ = await p.click()
        #expect(p.searches == 4 && p.pageChecks == 1)
    }

    // MARK: fixture

    /// The trial page: a box “Brazil” of 14 points at the place the click of the run hit.
    @MainActor
    private final class Page {
        let ladder: ActionLadder
        var cover: () -> Bool
        var boxIsTicked = false
        var pageIsReadable = false
        /// How many more reads still show what the box was before the last press.
        var oldReads = 0
        var focusComes = false
        /// The tick is seen in the picture, as in the run's two tries with the cover taken away.
        var tickShows = false
        /// Whether what a find hits is in the page, and how often that was asked; how often the window was searched.
        var onPage = true
        var pageChecks = 0, searches = 0
        /// “Accept terms”, a second box far from the first.
        var otherIsTicked = false
        var boxRole = "AXCheckBox"
        /// Another control in the place of the box; its value never changes.
        var control: (role: String, value: String)? { didSet { pageIsReadable = true } }
        /// What the page shows after that many presses.
        var pageDoes: (inout AXSnapshot, Int) -> Void = { _, _ in }
        var looks = 0
        /// How often a control's state was read.
        var stateReads = 0
        var fieldRole = "AXTextField"
        var fieldReads = [""]
        var presses = 0, pointClicks = 0, keys = 0, scrolls = 0
        var typed: [String] = [], written: [String] = []
        private var boxWas: Bool?, focused = false
        private var box = CGRect(x: 140, y: 296, width: 14, height: 14)

        init(hidden: Bool = true, toolkit: TargetWindow.Toolkit = .chromium, degraded: Bool = true, shared: Bool = false) {
            cover = { hidden }
            let element = AXUIElementCreateApplication(-48701), other = AXUIElementCreateApplication(-48702), name = AXUIElementCreateApplication(-48703)
            var target = Self.target(toolkit: toolkit)
            target.axDegraded = degraded
            target.sharedWithHuman = shared
            ladder = ActionLadder(target: target, maxLongEdge: 1568)
            ladder.hiddenPollMs = [410, 420, 430, 440]
            ladder.windowIsHidden = { [unowned self] in cover() }
            ladder.refreshWindow = { _ in true }
            ladder.preciseClicks = true
            ladder.readControlState = { _ in .active }
            ladder.readFrame = { [unowned self] in !pageIsReadable ? nil : CFEqual($0, other) ? CGRect(x: 140, y: 700, width: 14, height: 14) : box }
            ladder.pointReading = .init(hit: { [unowned self] at in pageIsReadable && box.contains(at) ? element : nil }, pressable: { _ in true },
                                        role: { [unowned self] _ in boxRole }, enabled: { _ in true }, parent: { _ in nil })
            ladder.isOnPage = { [unowned self] _ in pageChecks += 1; return onPage }
            ladder.readPressInfo = { [unowned self] in CFEqual($0, name) ? .init(role: "AXTextField", title: "Name") : .init(role: control?.role ?? "AXCheckBox", title: "Brazil") }
            ladder.matchOverride = { [unowned self] query, _ in
                searches += 1
                return !pageIsReadable ? [] : query == "Name" ? [(name, "TextField “Name”")] : query == "Brazil" ? [(element, "CheckBox “Brazil” pressable")]
                    : query == "Accept terms" ? [(other, "CheckBox “Accept terms” pressable")] : []
            }
            ladder.readShown = { [unowned self] in
                if CFEqual($0, name) { return nil }
                stateReads += 1
                if let control { return Shown.read(role: control.role, subrole: { nil }, names: { ["Brazil"] }, value: { control.value }) }
                return !pageIsReadable ? nil : (CFEqual($0, other) ? otherIsTicked : reads()) ? .ticked : .notTicked
            }
            ladder.takeSnapshot = { [unowned self] in look() }
            ladder.performPress = { [unowned self] in presses += 1; if CFEqual($0, other) { otherIsTicked.toggle() } else { toggle() } }
            ladder.postPointClick = { [unowned self] at in pointClicks += 1; if box.contains(at) { toggle() } }
            ladder.postKey = { [unowned self] _, _, _ in keys += 1 }
            ladder.postScroll = { [unowned self] _ in scrolls += 1 }
            ladder.clearOverride = { true }
            ladder.makeMainForTyping = { _ in true }
            ladder.readTypingFocus = { [unowned self] in
                .init(element: element, info: .init(role: fieldRole, title: "Name", value: ""), belongsToTarget: true)
            }
            ladder.captureTypingState = { [unowned self] _ in
                var s = look()
                s.value = fieldReads[0]
                return s
            }
            ladder.postTypedText = { [unowned self] _, text, _ in typed.append(text); typing = true }
            ladder.writeWholeValue = { [unowned self] _, text in written.append(text); typing = true }
            ladder.finalLook = { .text("look") }
            ladder.logBatch = { _ in }
        }

        static func target(toolkit: TargetWindow.Toolkit = .chromium, title: String = "Trial", window id: CGWindowID = 77408) -> TargetWindow {
            let window = AXUIElementCreateApplication(-48700)
            return TargetWindow(pid: -48700, bundleID: "test.unseen", appName: "Fixture", cgWindowID: id, axApp: window, axWindow: window,
                                toolkit: toolkit, backingScale: 2, scWindow: nil, frameCG: CGRect(x: 40, y: 60, width: 1100, height: 860), title: title)
        }

        private var typing = false, typedLooks = 0
        private func toggle() { boxWas = boxIsTicked; boxIsTicked.toggle(); focused = focusComes }
        private func reads() -> Bool {
            guard oldReads > 0, let boxWas else { return boxIsTicked }
            if oldReads != .max { oldReads -= 1 }
            return boxWas
        }
        private func look() -> AXSnapshot {
            var s = UnseenPressTests.snap(hidden: cover(), grey: tickShows && boxIsTicked ? 200 : 100)
            looks += 1
            if let control {
                s.value = control.value
                pageDoes(&s, presses)
                return s
            }
            if typing {
                typedLooks += 1
                s.value = fieldReads[min(typedLooks, fieldReads.count - 1)]
            } else if pageIsReadable {
                s.value = reads() ? "1" : "0"
                s.focused = focused
            } else {
                s.value = fieldReads[0]
            }
            return s
        }

        func click(_ at: [Int] = [152, 347]) async -> String { text(await ladder.run("left_click", ["coordinate": at])) }
        func find(_ name: String = "Brazil") async -> String { text(await ladder.findSettled(queries: [name])) }
        func scroll() async { _ = await ladder.run("scroll", ["coordinate": [152, 347]]); box.origin.y += 200 }
        func type(_ s: String) async -> String { text(await ladder.run("type", ["text": s])) }
        func text(_ r: ToolResult?) -> String {
            if let s = r?.content as? String { return s }
            return (r?.content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }
}
