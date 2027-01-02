import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #483: choosing an option in a web page's dropdown in the background.
@Suite
@MainActor
struct WebDropdownTests {
    // MARK: whose input it was

    private static let start = Date(timeIntervalSince1970: 1_000)
    private static func at(_ s: TimeInterval) -> Date { start.addingTimeInterval(s) }

    /// The clock says 100 s; the watching began at `watched`.
    private func idle(last: TimeInterval?, own: [TimeInterval] = [], hidden: TimeInterval? = nil, held: Bool = false, secret: Bool = false,
                      watched: TimeInterval? = 0, seen: TimeInterval? = nil) -> TimeInterval {
        let book = OwnInput()
        for (i, s) in own.enumerated() { book.willSend(lastOnMac: i == 0 ? hidden.map(Self.at) : nil, now: Self.at(s)) }
        let input = PersonInput(lastOnMac: { last.map(Self.at) }, buttonHeld: { held }, isOurs: { book.isOurs($0) },
                                hiddenPerson: { book.hiddenPerson }, keysAreSecret: { secret }, now: { Self.at(100) })
        return input.idle(watchedSince: watched.map(Self.at), seen: seen.map(Self.at))
    }

    @Test
    func aKeyInNotelingsOwnWindowCounts() {
        #expect(idle(last: 99) == 1)              // macOS has it, the global monitor never sees it
        #expect(idle(last: 99, seen: 40) == 1)
    }

    @Test
    func notelingsOwnKeysDontCount() {
        #expect(idle(last: 99.05, own: [99]) == 100)
        #expect(idle(last: 99.005, own: [99, 99.05]) == 100)   // macOS is one send behind
    }

    @Test
    func aKeyOfThePersonsBeforeOrAfterNotelingsStillCounts() {
        #expect(idle(last: 99.05, own: [99], hidden: 98) == 2)
        #expect(idle(last: 99.05, own: [99], seen: 97) == 3)
        #expect(idle(last: 99.5, own: [99]) == 0.5)
    }

    @Test
    func nothingSeenYetIsNotIdle() {
        #expect(idle(last: 99.05, own: [99], watched: 98) == 2)
        #expect(idle(last: 99.05, own: [99], watched: nil) == 0)
        #expect(idle(last: nil) == 0)
        #expect(idle(last: 99, watched: 98) == 1)
    }

    @Test
    func aHeldButtonIsNeverIdle() { #expect(idle(last: 10, held: true) == 0) }

    @Test
    func whileAPasswordFieldHasTheKeyboardEveryKeyCounts() { #expect(idle(last: 99, own: [99], secret: true) == 1) }

    @Test
    func theMonitorNotesKeysAndButtonsButNotOursOrMoves() {
        var now = Self.at(0)
        let window = AXUIElementCreateApplication(-23456)
        let target = TargetWindow(pid: -23456, bundleID: "test.dropdown", appName: "Fixture", cgWindowID: 0, axApp: window, axWindow: window, toolkit: .chromium,
                                  backingScale: 1, scWindow: nil, frameCG: .zero, title: "Fixture")
        let m = ConflictMonitor(target: target, recordOutstanding: { false }, expectingActivation: { false }, onStop: { _ in }, onDirty: {}, onAbortRecord: {}, now: { now })
        m.frontmostPID = { nil }
        func send(_ kind: ConflictMonitor.Input.Kind, ours: Bool = false) { m.handle(.init(kind: kind, locationCG: .zero, isOurs: ours)) }
        send(.keyDown(0), ours: true); send(.mouseMoved); send(.scroll)
        #expect(m.lastPersonInput == nil)
        for (i, kind) in [ConflictMonitor.Input.Kind.keyDown(0), .mouseDown, .mouseUp].enumerated() {
            now = Self.at(Double(i + 1)); send(kind)
            #expect(m.lastPersonInput == now)
        }
    }

    // MARK: the wait

    @Test
    func aFieldTypedJustBeforeDoesntMakeItWaitAndTheListIsUsedOnce() async {
        let f = Fixture()

        let result = await f.choose("French")

        #expect(f.did == ["open", "press French"])
        #expect(f.captions.contains { $0.contains("Waiting") } == false)
        #expect(f.said(result).contains("done: #1 now shows “French” (it showed “English” before)"))
        #expect(f.confirmed == 1)
        #expect(f.logged == ["bg: rung=ax.choose chosen escape=no", "bg: do_steps n=1 ran=1 end=done"])
    }

    @Test
    func itWaitsForFiveSecondsOfPause() async {
        let f = Fixture()
        f.lastInput = -1

        let result = await f.choose("French")

        #expect(f.captions.filter { $0 == "Waiting for you to pause…" }.count == 1)
        #expect(f.opened.map { $0 >= 4 && $0 < 4.2 } == true)
        #expect(f.said(result).contains("done"))
    }

    @Test
    func itHandsBackAfterThirtySecondsInAllAndOpensNothing() async {
        let f = Fixture()
        f.busy = true
        f.ladder.clearOverride = { f.clears += 1; f.time += 31; return true }

        let result = await f.choose("French")

        #expect(f.did.isEmpty)
        #expect(f.clears == 0)
        #expect(f.time >= 30 && f.time < 30.2)
        #expect(f.said(result).contains("waiting for you"))
        #expect(f.logged == ["bg: do_steps n=1 ran=1 end=waiting at=choose"])
    }

    @Test
    func aStopDuringTheWaitOpensNothing() async {
        let f = Fixture()
        f.busy = true
        f.stopAt = 3

        let result = await f.choose("French")

        #expect(f.did.isEmpty && f.time < 4)
        #expect(f.said(result).contains("Stopped."))
    }

    @Test
    func aPageThatChangedDuringTheWaitIsNotUsed() async {
        let f = Fixture()
        f.lastInput = -1
        f.duringWait = { f.info.role = "AXButton" }

        _ = await f.choose("French")

        #expect(f.did.isEmpty)
    }

    @Test
    func aSheetThatClosedDuringTheWaitEndsIt() async {
        let f = Fixture()
        f.lastInput = -1
        f.duringWait = { f.ladder.sheetClosed = true }

        _ = await f.choose("French")

        #expect(f.did.isEmpty)
        #expect(f.logged == ["bg: do_steps n=1 ran=1 end=stop:sheet_closed at=choose"])
    }

    @Test
    func aKeyRightBeforeOpeningOpensNothing() async {
        let f = Fixture()
        f.onCaption = { if $0.hasPrefix("Choosing") { f.lastInput = f.time } }

        let result = await f.choose("French")

        #expect(f.did.isEmpty)
        #expect(f.said(result).contains("waiting for you"))
    }

    // MARK: what it refuses before opening

    @Test(arguments: ["button", "native", "safari", "degraded", "guarded name", "guarded option", "declared", "greyed out"])
    func itOpensNothing(for why: String) async {
        let f = Fixture()
        var name = "French"
        switch why {
        case "button": f.info.role = "AXButton"
        case "native": f.onPage = false
        case "safari": f.setTarget(.webKit)
        case "degraded": f.ladder.target.axDegraded = true
        case "guarded name": f.info.title = "Delete account"
        case "guarded option": name = "Delete"
        case "declared": f.ladder.declaredIrreversible = ["French"]
        default: f.ladder.readControlState = { _ in .greyedOut }
        }

        let result = await f.choose(name)

        #expect(f.did.isEmpty)
        #expect(!f.said(result).contains("now shows"))
        #expect(f.refused == (["guarded name", "guarded option", "declared"].contains(why) ? 1 : 0))
    }

    /// #487: the page couldn't be read at first, and a find has the dropdown now. On a page still covered its list doesn't open.
    @Test(arguments: [true, false])
    func afterAFindInThePageItMayChoose(opens: Bool) async {
        let f = Fixture()
        f.ladder.target.axDegraded = true
        f.opens = opens
        _ = f.ladder.find("Language")
        #expect(f.ladder.target.pageUnreadable, "nothing found")
        f.ladder.matchOverride = { _, _ in [(AXUIElementCreateApplication(-30001), "PopUpButton “Language”")] }
        _ = f.ladder.find("Language")

        let result = await f.choose("French")

        #expect(f.did == (opens ? ["open", "press French"] : ["open"]))
        #expect(f.said(result).contains(opens ? "now shows “French”" : "nothing was chosen in #1: the list didn't open"))
        #expect(f.said(result).contains("Leave this dropdown to the user") == !opens)
        #expect(f.logged.last == "bg: do_steps n=1 ran=1 end=\(opens ? "done" : "stop:not_opened at=choose")")
        #expect(f.confirmed == (opens ? 1 : 0))
        await f.watchingEnds()
    }

    @Test
    func anOptionThatIsAlreadyChosenNeedsNoWaitAndNoList() async {
        let f = Fixture()
        f.busy = true

        let result = await f.choose("English")

        #expect(f.did.isEmpty && f.time == 0)
        #expect(f.said(result).contains("already shows “English”"))
    }

    @Test
    func whatItShowsNowIsNotAGuardedName() async {
        let f = Fixture()
        f.info.value = "Delete"

        _ = await f.choose("French")

        #expect(f.did == ["open", "press French"])
    }

    @Test
    func theStepNeedsBothItsParts() async {
        let f = Fixture()
        #expect(await f.ladder.doSteps([["choose": "French"]]).isError)
        #expect(await f.ladder.doSteps([["choose": "French", "in": 9]]).isError)
        #expect(f.did.isEmpty)
    }

    @Test
    func typingIntoADropdownNamesTheChooseStep() async {
        let f = Fixture()

        let result = await f.ladder.doSteps([["type": "French", "into": 1]])

        #expect(f.did.isEmpty)
        #expect(f.said(result).contains("use a choose step"))
        #expect(f.logged == ["bg: do_steps n=1 ran=1 end=stop:not_text at=type"])
    }

    // MARK: with the list open

    @Test(arguments: [("Klingon", "no option"), ("Twin", "more than one"), ("Grey", "greyed out"), ("Unread", "couldn't be read")])
    func aNameThatCantBeChosenClosesTheListAndChoosesNothing(name: String, says: String) async {
        let f = Fixture()

        let result = await f.choose(name)

        #expect(f.did == ["open", "escape"])
        #expect(f.said(result).contains("nothing was chosen") && f.said(result).contains(says))
        #expect(f.confirmed == 0)
    }

    @Test
    func aListThatDoesntOpenIsGivenUpAfterFiveSecondsWithoutAKey() async {
        let f = Fixture()
        f.opens = false

        let result = await f.choose("French")

        #expect(f.did == ["open"])
        #expect(f.gaveUp.map { $0 > 4.99 && $0 < 5.1 } == true)
        #expect(f.said(result).contains("nothing was chosen") && f.said(result).contains("may be busy or covered"))
        await f.watchingEnds()
        #expect(f.did == ["open"])
    }

    @Test
    func aSlowPagesListIsStillUsed() async {
        let f = Fixture()
        f.opensAfter = 4.5

        let result = await f.choose("French")

        #expect(f.did == ["open", "press French"])
        #expect(f.said(result).contains("done"))
        #expect(!f.isWatched)
    }

    @Test
    func aKeyWhileAPageIsSlowClosesTheListUnread() async {
        let f = Fixture()
        f.opensAfter = 3
        f.keyAt = 2

        let result = await f.choose("French")

        #expect(f.did == ["open", "escape"] && f.reads == 0)
        #expect(f.said(result).contains("A key may be lost"))
    }

    /// The click may be reported only after the list was seen open.
    @Test(arguments: [2, 3.02])
    func aListIsLeftToAPersonWhoClickedThereMeanwhile(at click: TimeInterval) async {
        let f = Fixture()
        f.opensAfter = 3
        f.keyAt = 2
        f.clickAt = click

        let result = await f.choose("French")

        #expect(f.did == ["open"] && f.isOpen)
        #expect(f.said(result).contains("nothing was chosen") && f.said(result).contains("left to them"))
        #expect(f.logged == ["bg: rung=ax.choose person_clicked escape=no", "bg: do_steps n=1 ran=1 end=stop:person at=choose"])
        #expect(!f.isWatched)
    }

    @Test
    func aStopWhileAPageIsSlowEndsTheStepAtOnceAndTheLateListIsStillClosed() async {
        let f = Fixture()
        f.opensAfter = 8
        f.stopAt = 2

        let result = await f.choose("French")

        #expect(f.gaveUp.map { $0 < 2.1 } == true)
        #expect(f.said(result).contains("Stopped.") && f.did == ["open"])
        await f.watchingEnds()
        #expect(f.did == ["open", "escape"] && !f.isOpen)
    }

    // MARK: a list that opens after it was given up

    @Test
    func aListThatOpensLateGetsOneEscapeAndThePageTreesStayOnUntilThen() async {
        let f = Fixture()
        f.opensAfter = 8

        _ = await f.choose("French")
        #expect(f.did == ["open"] && f.held == 1)
        await f.watchingEnds()

        #expect(f.did == ["open", "escape"] && !f.isOpen)
        #expect(f.held == 0 && f.holds == 1)
        #expect(f.logged.contains("bg: late list: closed 3 s after it was given up"))
    }

    @Test
    func aLateListIsLeftToAPersonWhoClickedThere() async {
        let f = Fixture()
        f.opensAfter = 8
        f.clickAt = 7

        _ = await f.choose("French")
        await f.watchingEnds()

        #expect(f.did == ["open"])
        #expect(f.held == 0)
    }

    @Test
    func theNextBatchWaitsUntilTheLateListIsClosed() async {
        let f = Fixture()
        f.opensAfter = 8

        _ = await f.choose("French")
        _ = await f.ladder.doSteps([["press": 1]])

        #expect(f.did == ["open", "escape", "plain press"])
    }

    @Test
    func aNewChooseStepIsNotDisturbedByTheOldOne() async {
        let f = Fixture()
        f.opens = false
        _ = await f.choose("French")
        f.opens = true

        let result = await f.choose("French")

        #expect(f.said(result).contains("done"))
        await f.watchingEnds()
        #expect(f.did == ["open", "open", "press French"])
    }

    @Test
    func aListStillFillingIsReadAgain() async {
        let f = Fixture()
        f.extraCounts = [2, 3]

        _ = await f.choose("French")

        #expect(f.reads == 3)
        #expect(f.did == ["open", "press French"])
    }

    @Test
    func aKeyBeforeThePressClosesTheListAndChoosesNothing() async {
        let f = Fixture()
        f.onRead = { f.lastInput = f.time }

        let result = await f.choose("French")

        #expect(f.did == ["open", "escape"])
        #expect(f.said(result).contains("A key may be lost"))
        #expect(f.logged == ["bg: rung=ax.choose person_came escape=yes", "bg: do_steps n=1 ran=1 end=stop:person at=choose"])
    }

    @Test
    func aStopBeforeThePressClosesTheListAndChoosesNothing() async {
        let f = Fixture()
        f.onRead = { f.stopAt = 0 }

        _ = await f.choose("French")

        #expect(f.did == ["open", "escape"])
    }

    @Test
    func aListThatClosedByItselfGetsNoPressAndNoEscape() async {
        let f = Fixture()
        f.onRead = { f.isOpen = false }

        let result = await f.choose("French")

        #expect(f.did == ["open"])
        #expect(f.said(result).contains("nothing was chosen"))
    }

    // MARK: after the press

    @Test
    func aKeyAfterThePressIsReported() async {
        let f = Fixture()
        f.onPress = { f.lastInput = f.time }

        let result = await f.choose("French")

        #expect(f.said(result).contains("done") && f.said(result).contains("a key may be lost"))
    }

    @Test
    func aListThatStaysOpenAfterThePressGetsOneEscape() async {
        let f = Fixture()
        f.closesOnPress = false

        let result = await f.choose("French")

        #expect(f.did == ["open", "press French", "escape"])
        #expect(f.said(result).contains("done"))
    }

    @Test
    func aListThatEscapeDoesntCloseIsReportedAndTheBatchStops() async {
        let f = Fixture()
        f.closesOnPress = false
        f.closesOnEscape = false

        let result = await f.ladder.doSteps([["choose": "French", "in": 1], ["press": 1]])

        #expect(f.did == ["open", "press French", "escape"])
        #expect(f.said(result).contains("may still be open") && f.said(result).contains("not run"))
    }

    @Test(arguments: ["German", nil] as [String?])
    func anotherResultIsNeverCalledDoneOrTriedAgain(shows: String?) async {
        let f = Fixture()
        f.becomes = { _ in shows }

        let result = await f.choose("French")

        #expect(f.did == ["open", "press French"])
        #expect(f.said(result).contains(shows.map { "now shows “\($0)”, not “French”" } ?? "isn't clear"))
        #expect(!f.said(result).contains("done"))
        #expect(f.confirmed == 0)
    }

    // MARK: the log (#491)

    /// One way a choice can end: the option asked for, the page and the person, and the log line wanted.
    struct Ending: CustomTestStringConvertible, Sendable {
        let line: String, option: String
        let set: @MainActor @Sendable (WebDropdownTests.Fixture) -> Void
        var testDescription: String { "\(option): \(line)" }
        init(_ line: String, _ option: String = "French", _ set: @escaping @MainActor @Sendable (WebDropdownTests.Fixture) -> Void = { _ in }) {
            self.line = line; self.option = option; self.set = set
        }
    }

    nonisolated private static let endings: [Ending] = [
        Ending("chosen escape=no"),
        Ending("chosen escape=yes") { $0.closesOnPress = false },
        Ending("chosen person_came escape=no") { f in f.onPress = { f.lastInput = f.time } },
        Ending("not_opened escape=no") { $0.opens = false },
        Ending("unreadable escape=yes", "Unread"),
        Ending("no_option escape=yes", "Klingon"),
        Ending("twice escape=yes", "Twin"),
        Ending("greyed_out escape=yes", "Grey"),
        Ending("closed escape=no") { f in f.onRead = { f.isOpen = false } },
        Ending("person_came escape=yes") { f in f.onRead = { f.lastInput = f.time } },
        Ending("person_clicked escape=no") { $0.opensAfter = 3; $0.clickAt = 2 },
        Ending("stopped escape=no") { $0.opensAfter = 8; $0.stopAt = 2 },
        Ending("stopped escape=yes") { f in f.onRead = { f.stopAt = 0 } },
        Ending("shows_other escape=no") { $0.becomes = { _ in "German" } },
        Ending("shows_other person_came escape=yes") { f in f.becomes = { _ in "German" }; f.closesOnPress = false; f.onPress = { f.lastInput = f.time } },
        Ending("unclear escape=no") { $0.becomes = { _ in nil } },
        Ending("still_open escape=yes", "Grey") { $0.closesOnEscape = false },
        Ending("still_open pressed escape=yes") { $0.closesOnPress = false; $0.closesOnEscape = false },
    ]

    @Test(arguments: endings)
    func everyEndingIsLoggedOnceWithItsEscapeAndNoTextOfThePage(_ ending: Ending) async {
        let f = Fixture()
        ending.set(f)

        _ = await f.choose(ending.option)
        let sent = f.did.contains("escape")
        await f.watchingEnds()

        #expect(f.logged.filter { $0.contains("rung=") } == ["bg: rung=ax.choose \(ending.line)"])
        #expect(ending.line.hasSuffix(sent ? "escape=yes" : "escape=no"))
        for text in [ending.option, "Language", "English", "German"] { #expect(!f.logged.contains { $0.contains(text) }) }
    }

    @Test
    func aChoiceThatOpensNoListHasNoLineOfItsOwn() async {
        let f = Fixture()
        _ = await f.choose("English")
        f.busy = true
        _ = await f.choose("French")
        #expect(f.did.isEmpty && !f.logged.contains { $0.contains("rung=") })
    }

    // MARK: reading it again afterwards

    /// A made-up page: its parts from top to bottom, "x" for text, "Name" for a dropdown of that name.
    private final class Part {
        let name: String, parts: [Part]
        init(_ name: String, _ parts: [Part] = []) { self.name = name; self.parts = parts }
    }

    private static func texts(_ n: Int) -> [Part] { (0..<n).map { _ in Part("x") } }

    private func current(of used: Part, on page: [Part]) -> Part? {
        let root = Part("page", page)
        return WebDropdown<Part>.current(of: used, under: root, children: { $0.parts }, isDropdown: { $0.name.first?.isUppercase == true },
                                         fits: { $0.name == used.name }, same: { $0 === $1 })
    }

    @Test
    func onALongPageTheDropdownNearTheTopIsReadNotItsNamesakeFurtherDown() {
        let used = Part("Quantity"), other = Part("Quantity")
        #expect(current(of: used, on: [used] + Self.texts(4000) + [other]) === used)
        #expect(current(of: used, on: [Part("row", [used])] + Self.texts(4000)) === used)
    }

    @Test
    func onAPageThatWasNotReadToItsEndOnlyTheUsedDropdownCounts() {
        let used = Part("Quantity"), other = Part("Quantity")
        #expect(current(of: used, on: [other] + Self.texts(4000) + [used]) == nil)
        #expect(current(of: used, on: [other] + Self.texts(4000)) == nil)
        #expect(current(of: used, on: [other, used] + Self.texts(4000)) === used)
    }

    @Test
    func onAPageReadToItsEndARedrawnDropdownCountsIfItIsTheOnlyOne() {
        let used = Part("Quantity"), redrawn = Part("Quantity"), other = Part("Quantity")
        #expect(current(of: used, on: [redrawn, Part("Size")] + Self.texts(20)) === redrawn)
        #expect(current(of: used, on: [redrawn] + Self.texts(2998)) === redrawn)   // the page itself is the 3000th
        #expect(current(of: used, on: [redrawn] + Self.texts(2999)) == nil)
        #expect(current(of: used, on: [redrawn, other]) == nil)
        #expect(current(of: used, on: [other, used]) === used)
        #expect(current(of: used, on: Self.texts(20)) == nil)
    }

    /// A page with one dropdown, a person, and a clock that only moves when something waits.
    @MainActor
    final class Fixture {
        let ladder: ActionLadder
        var info = IrreversibleGuard.ElementInfo(role: "AXPopUpButton", title: "Language", value: "English")
        var onPage = true, opens = true, closesOnPress = true, closesOnEscape = true, isOpen = false, busy = false
        var time: TimeInterval = 0, lastInput: TimeInterval = -60, stopAt: TimeInterval?, opened: TimeInterval?
        var becomes: (String) -> String? = { $0 }
        var extraCounts: [Int] = [], reads = 0, clears = 0, confirmed = 0, refused = 0
        var onCaption: (String) -> Void = { _ in }, duringWait: () -> Void = {}, onRead: () -> Void = {}, onPress: () -> Void = {}
        /// How long the page takes to open the list; when a key comes; when a click in that window is reported.
        var opensAfter: TimeInterval = 0, opensAt: TimeInterval?, keyAt: TimeInterval?, clickAt: TimeInterval?
        var gaveUp: TimeInterval?, held = 0, holds = 0
        var did: [String] = [], captions: [String] = [], logged: [String] = []
        private let dropdown = AXUIElementCreateApplication(-30001)
        private let names: [(String, Bool?)] = [("English", true), ("French", true), ("German", true), ("Twin", true), ("Twin", true), ("Grey", false), ("Unread", nil)]

        /// Each its own app: a late list is watched per app. Kept, because the watching outlasts the step.
        private static var kept: [Fixture] = []
        var isWatched: Bool { LateList.watched[ladder.target.pid] != nil }
        func watchingEnds() async {
            for _ in 0..<100_000 where isWatched { await Task.yield() }   // a minute's watching takes about 1200 turns
            #expect(!isWatched)
        }

        init() {
            let window = AXUIElementCreateApplication(-23456)
            ladder = ActionLadder(target: Self.target(window, .chromium, pid: pid_t(-40000 - Self.kept.count)), maxLongEdge: 640)
            Self.kept.append(self)
            ladder.holdPageTrees = { [unowned self] _ in held += 1; holds += 1; return { self.held -= 1 } }
            ladder.verifyOverride = { _ in .confirmed("test") }
            ladder.takeSnapshot = { AXSnapshot(value: nil, focused: false, appFocusedElementID: nil, windowTitle: "", windowCount: 1) }
            ladder.refreshWindow = { _ in true }
            ladder.setHitsForTesting([1: dropdown])
            ladder.readPressInfo = { [unowned self] _ in info }
            ladder.readControlState = { _ in .active }
            ladder.isOnPage = { [unowned self] _ in onPage }
            ladder.clearOverride = { true }
            ladder.personIdle = { [unowned self] in busy ? 0 : time - lastInput }
            ladder.idleNow = { [unowned self] in WebDropdownTests.at(time) }
            ladder.idlePause = { [unowned self] in time += 0.05; duringWait() }
            ladder.isStopped = { [unowned self] in stopAt.map { time >= $0 } ?? false }
            ladder.caption = { [unowned self] in captions.append($0); onCaption($0) }
            ladder.onConfirmed = { [unowned self] in confirmed += 1 }
            ladder.onRefused = { [unowned self] _ in refused += 1 }
            ladder.performPress = { [unowned self] _ in did.append("plain press") }
            ladder.finalLook = { .text("look") }
            ladder.logBatch = { [unowned self] in
                logged.append($0)
                if $0.contains("do_steps") { gaveUp = time }
            }
            let items = names.indices.map { AXUIElementCreateApplication(pid_t(-31000 - $0)) }
            ladder.webDropdown = WebDropdown(
                isOpen: { [unowned self] _ in
                    if let at = opensAt, time >= at { isOpen = true; opensAt = nil }
                    return isOpen
                },
                options: { [unowned self] _ in
                    reads += 1; onRead()
                    return zip(items, names).map { .init(element: $0, name: $1.0, usable: $1.1) }
                },
                optionCount: { [unowned self] _ in names.count + (extraCounts.isEmpty ? 0 : extraCounts.removeFirst()) },
                open: { [unowned self] _ in did.append("open"); opened = time; if opens { opensAt = time + opensAfter } },
                press: { [unowned self] el in
                    let name = names[items.firstIndex { CFEqual($0, el) }!].0
                    did.append("press \(name)"); info.value = becomes(name); onPress()
                    if closesOnPress { isOpen = false }
                },
                escape: { [unowned self] in did.append("escape"); if closesOnEscape { isOpen = false } },
                shows: { [unowned self] in info.value },
                personCameSince: { [unowned self] in
                    if let at = keyAt, time >= at { lastInput = max(lastInput, at) }
                    return lastInput >= $0.timeIntervalSince(WebDropdownTests.at(0))
                },
                isStopped: { [unowned self] in stopAt.map { time >= $0 } ?? false },
                personClicked: { [unowned self] in clickAt.map { time >= $0 } ?? false },
                now: { [unowned self] in WebDropdownTests.at(time) },
                pause: { [unowned self] in time += $0; await Task.yield() })
        }

        private static func target(_ window: AXUIElement, _ toolkit: TargetWindow.Toolkit, pid: pid_t) -> TargetWindow {
            TargetWindow(pid: pid, bundleID: "test.dropdown", appName: "Fixture", cgWindowID: 0, axApp: window, axWindow: window, toolkit: toolkit,
                         backingScale: 1, scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
        }

        func setTarget(_ toolkit: TargetWindow.Toolkit) { ladder.target = Self.target(ladder.target.axWindow, toolkit, pid: ladder.target.pid) }

        func choose(_ name: String) async -> ToolResult {
            await ladder.doSteps([["choose": name, "in": 1]])
        }

        func said(_ result: ToolResult) -> String { result.content as? String ?? "" }
    }
}
