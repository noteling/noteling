import AppKit
import Foundation
import Testing
@testable import Familiar

/// #278 PR 2: `--type TEXT --into NAME` sets one named field's whole value through Accessibility, at most once, and
/// `--submit` presses Return after it under a confirm-class approval. Made-up windows and stand-in hands, so no test
/// reads a real app, types or presses anything.
@Suite @MainActor
struct TypeIntoTests {
    static let key = AnyAppTests.key
    static let bundle = AnyAppTests.bundle

    static func field(_ role: String, _ name: String, subrole: String? = nil, kind: String? = nil, value: String? = nil,
                      visible: Bool = true, enabled: Bool = true, y: CGFloat = 250) -> PageElement {
        PageElement(kind: kind ?? PageWalk.kinds[role] ?? "control", role: role, label: name, value: value,
                    frame: CGRect(x: 120, y: y, width: 200, height: 24), visible: visible, enabled: enabled, document: 0,
                    subrole: subrole)
    }

    static let message = field("AXTextArea", "Message")
    static let search = field("AXTextField", "Search", subrole: "AXSearchField", kind: "search field", y: 280)
    static let password = field("AXTextField", "Password", subrole: "AXSecureTextField", kind: "password field", y: 310)

    /// AnyAppTests' native window (a close button, "7", "Clear", a menu item…) plus fields.
    static func window(_ extra: [PageElement] = [message, search, password], title: String = "Calc") -> PageSnapshot {
        var page = AnyAppTests.snapshot(title: title)
        page.elements += extra
        return page
    }

    static func ask(_ name: String = "Message", text: String = "hello", fire: Bool = false, expect: (String, String)? = nil,
                    named: String? = nil, submit: Bool = false, requireFront: Bool = false) -> HeadlessClick.Ask {
        var a = HeadlessClick.Ask(name: name, role: nil, key: key, fire: fire, expect: expect, namedApproval: named,
                                  requireFront: requireFront)
        a.text = text
        a.submit = submit
        return a
    }

    static func prepare(_ page: PageSnapshot? = nil, _ name: String = "Message", submit: Bool = false) -> HeadlessClick.Report {
        HeadlessClick.decideType(page ?? window(), ask(name, submit: submit), front: true).0
    }

    static func tokens(_ page: PageSnapshot? = nil, _ name: String = "Message") -> (String, String) {
        let r = prepare(page, name)
        return (r.page_token ?? "", r.hit_token ?? "")
    }

    static func fire(_ page: PageSnapshot? = nil, _ name: String = "Message", expect: (String, String)? = nil,
                     named: String? = nil, submit: Bool = false, front: Bool = true,
                     requireFront: Bool = false) -> (HeadlessClick.Report, PageElement?) {
        HeadlessClick.decideType(page ?? window(), ask(name, fire: true, expect: expect ?? tokens(), named: named, submit: submit,
                                           requireFront: requireFront), front: front)
    }

    // MARK: - Prepare

    @Test func prepareOnAFieldGivesTokensAndASafeGuardButTypesNothing() {
        let r = Self.prepare()
        #expect(r.ok && r.exit == 0 && r.reason == nil && r.guard == "safe")
        #expect(HeadlessClick.isToken(r.page_token) && HeadlessClick.isToken(r.hit_token))
        #expect(r.find?.match == "exact" && r.find?.count == 1)
        #expect(r.typed == nil && r.typed_chars == nil && r.submitted == nil && r.had_value == nil)
    }

    @Test func prepareWithSubmitSaysConfirm() {
        let r = Self.prepare(Self.window(), "Message", submit: true)
        #expect(r.ok && r.exit == 0 && r.guard == "confirm")
    }

    @Test func aSearchFieldAndAComboBoxAreFields() {
        #expect(Self.prepare(Self.window(), "Search").ok)
        let combo = Self.field("AXComboBox", "To", y: 340)
        #expect(Self.prepare(Self.window([combo]), "To").ok)
    }

    @Test func aButtonIsNotAField() {
        let r = Self.prepare(Self.window(), "Clear")
        #expect(!r.ok && r.exit == 8 && r.reason == "not_a_field" && r.hit_token == nil)
    }

    @Test func aPasswordFieldIsForbiddenAndNamesNoTokenToFireWith() {
        let r = Self.prepare(Self.window(), "Password")
        #expect(!r.ok && r.exit == 7 && r.reason == "guard_forbidden" && r.guard == "forbidden")
    }

    @Test func aSecureFieldWithAnOrdinaryNameIsForbiddenByItsKind() {
        let pin = Self.field("AXTextField", "Your entry", subrole: "AXSecureTextField", kind: "password field", y: 340)
        let r = Self.prepare(Self.window([pin]), "Your entry")
        #expect(!r.ok && r.exit == 7 && r.reason == "guard_forbidden" && r.hit_token == nil)
    }

    @Test func aWindowStillMovingDuringFireIsRefusedBeforeAnything() {
        var moving = Self.window()
        moving.windowMoved = true
        let (r, hit) = Self.fire(moving)
        #expect(r.exit == 6 && r.reason == "window_moved" && hit == nil)
    }

    @Test func aFieldNamedLikeASecretIsForbiddenToo() {
        let plain = Self.field("AXTextField", "API key", y: 340)
        let r = Self.prepare(Self.window([plain]), "API key")
        #expect(!r.ok && r.exit == 7 && r.reason == "guard_forbidden")
    }

    @Test func missingHiddenDisabledOrTwoAreRefusedAsClickRefusesThem() {
        #expect(Self.prepare(Self.window(), "Subject").exit == 1)
        let hidden = Self.field("AXTextField", "Note", visible: false, y: 340)
        #expect(Self.prepare(Self.window([hidden]), "Note").reason == "not_visible")
        let off = Self.field("AXTextField", "Note", enabled: false, y: 340)
        #expect(Self.prepare(Self.window([off]), "Note").reason == "disabled")
        let twice = [Self.field("AXTextField", "Note", y: 340), Self.field("AXTextArea", "Note", y: 370)]
        let r = Self.prepare(Self.window(twice), "Note")
        #expect(r.exit == 8 && r.reason == "not_unique")
    }

    @Test func anOpenSheetRefusesBeforeTyping() {
        var page = Self.window()
        page.sheet = "Save?"
        let r = Self.prepare(page)
        #expect(r.exit == 7 && r.reason == "sheet_open")
    }

    // MARK: - Fire

    @Test func fireWithTheTokensMayType() {
        let (r, hit) = Self.fire()
        #expect(r.ok && r.exit == 0 && hit?.label == "Message")
    }

    @Test func aClicksTokensNeverFireAType() {
        let click = HeadlessClick.decide(Self.window(), HeadlessClick.Ask(name: "Message", role: nil, key: Self.key), front: true).0
        #expect(click.hit_token != nil && click.hit_token != Self.tokens().1)
        let (r, hit) = Self.fire(expect: (click.page_token ?? "", click.hit_token ?? ""))
        #expect(r.exit == 6 && r.reason == "control_changed" && hit == nil)
    }

    @Test func aFieldWhoseValueChangedSincePrepareIsControlChanged() {
        let before = Self.tokens()
        var edited = Self.message
        edited.value = "someone typed here"
        let (r, hit) = Self.fire(Self.window([edited, Self.search]), expect: before)
        #expect(r.exit == 6 && r.reason == "control_changed" && hit == nil)
    }

    @Test func anotherWindowIsPageChanged() {
        let (r, hit) = Self.fire(Self.window(title: "Other"), expect: Self.tokens())
        #expect(r.exit == 6 && r.reason == "page_changed" && hit == nil)
    }

    @Test(arguments: [(nil, 7), ("Send", 7), ("message", 0), ("Message", 0)] as [(String?, Int32)])
    func submitNeedsTheFieldsNameAsApproval(named: String?, exit: Int32) {
        let (r, hit) = Self.fire(named: named, submit: true)
        #expect(r.exit == exit && (hit != nil) == (exit == 0))
        if exit == 7 { #expect(r.reason == "guard_confirm") }
        #expect(r.guard == "confirm")
    }

    @Test func typingWithoutSubmitNeedsNoApproval() {
        #expect(Self.fire(named: nil, submit: false).0.ok)
    }

    @Test func requireFrontRefusesABackgroundApp() {
        let (r, hit) = Self.fire(front: false, requireFront: true)
        #expect(r.exit == 9 && r.reason == "not_front" && hit == nil)
        #expect(Self.fire(front: false).0.ok)
    }

    // MARK: - Arguments

    @Test func argumentsAreRead() throws {
        let t = String(repeating: "cd", count: 32)
        let a = try HeadlessClick.askType(["--type", "hi there", "--into", "Message", "--json", "--token", Self.key, "--fire",
                                           "--expect", t + "," + t, "--submit", "--named-approval", "Message",
                                           "--quiet-for", "1.5"]).get()
        #expect(a.text == "hi there" && a.name == "Message" && a.fire && a.submit && a.namedApproval == "Message")
        #expect(a.expect?.page == t && a.quietFor == 1.5)
        let p = try HeadlessClick.askType(["--type", "x", "--into", "Search", "--role", "search field", "--json",
                                           "--token", Self.key, "--prepare"]).get()
        #expect(!p.fire && !p.submit && p.role == "search field")
    }

    @Test(arguments: [
        ["--type", "", "--into", "M", "--json", "--token", key, "--prepare"],
        ["--type", "x", "--json", "--token", key, "--prepare"],
        ["--type", "x", "--into", "", "--json", "--token", key, "--prepare"],
        ["--type", "x", "--into", "M", "--token", key, "--prepare"],
        ["--type", "x", "--into", "M", "--json", "--token", "nope", "--prepare"],
        ["--type", "x", "--into", "M", "--json", "--token", key],
        ["--type", "x", "--into", "M", "--json", "--token", key, "--fire"],
        ["--type", "x", "--into", "M", "--json", "--token", key, "--prepare", "--expect", key + "," + key],
        ["--type", "x", "--into", "M", "--json", "--token", key, "--prepare", "--quiet-for", "2"],
        ["--type", "x", "--into", "M", "--click", "M", "--json", "--token", key, "--prepare"],
        ["--type", "--into", "M", "--json", "--token", key, "--prepare"],
    ])
    func badArgumentsAreUsage(args: [String]) {
        if case .success = HeadlessClick.askType(args) { Issue.record("accepted \(args)") }
    }

    // MARK: - Running (stand-in hands)

    final class Log {
        var spent = 0, set: [String] = [], submits = 0, focusChecks = 0, idleReads = 0, resolved = 0
    }

    static func hands(_ log: Log, windows: [PageSnapshot?], spend: Bool = true, live: Bool = true, takes: Bool = true,
                      readBack: LiveType.ReadBack? = nil,
                      hadValue: Bool = false, focused: Bool = true,
                      idle: @escaping (Int) -> TimeInterval = { _ in 999 }) -> HeadlessClick.Hands {
        let told = HeadlessReadTests.Told()
        var h = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [nil], windows: windows),
                                    isFront: { _ in true }, spend: { _ in log.spent += 1; return spend },
                                    resolve: { _, _ in Issue.record("--type pressed"); return .failed(.noPressable, nil) },
                                    idle: { log.idleReads += 1; return idle(log.idleReads) })
        h.field = { _, _ in
            log.resolved += 1
            guard live else { return nil }
            return HeadlessClick.LiveField(hadValue: hadValue,
                                           set: { log.set.append($0)
                                               return readBack ?? LiveType.ReadBack(matched: takes, first: takes) },
                                           focused: { log.focusChecks += 1; return focused },
                                           submit: { log.submits += 1; return true })
        }
        return h
    }

    static func run(_ extra: [String], text: String = "hello", hands: HeadlessClick.Hands,
                    expect: (String, String)? = nil) -> (Int32, HeadlessClick.Report, String) {
        let t = expect ?? tokens()
        var out: [String] = []
        let code = HeadlessClick.runType(["--type", text, "--into", "Message", "--app", bundle, "--fire", "--json",
                                          "--token", key, "--expect", t.0 + "," + t.1] + extra, hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, out[0])
    }

    @Test func fireTypesOnceAndNeverEchoesTheText() {
        let log = Log()
        let (code, r, json) = Self.run([], text: "secret plan", hands: Self.hands(log, windows: [Self.window()]))
        #expect(code == 0 && r.ok && r.typed == true && r.typed_chars == 11 && r.had_value == false)
        #expect(r.submitted == nil && log.set == ["secret plan"] && log.submits == 0 && log.spent == 1)
        #expect(!json.contains("secret plan"))
    }

    @Test func typedCharsCountsUnicodeScalars() {
        let log = Log()
        // "e" plus a combining acute is one Character but two scalars; the cat is one of each.
        let (_, r, _) = Self.run([], text: "he\u{301}llo \u{1F408}", hands: Self.hands(log, windows: [Self.window()]))
        #expect(r.typed_chars == 8)
    }

    @Test func hadValueSaysOnlyThatTheFieldWasntEmpty() {
        let log = Log()
        let (_, r, json) = Self.run([], hands: Self.hands(log, windows: [Self.window()], hadValue: true))
        #expect(r.had_value == true && r.typed == true)
        #expect(!json.contains("\"value\""))
    }

    @Test func aValueThatDidntTakeIsValueNotSetAndNothingElseIsTried() {
        let log = Log()
        let (code, r, _) = Self.run(["--submit", "--named-approval", "Message"],
                                    hands: Self.hands(log, windows: [Self.window()], takes: false))
        #expect(code == 6 && r.reason == "value_not_set" && r.typed == false && r.submitted != true)
        #expect(log.set.count == 1 && log.submits == 0)
    }

    @Test func submitPressesReturnOnceAfterTheType() {
        let log = Log()
        let (code, r, _) = Self.run(["--submit", "--named-approval", "Message"], hands: Self.hands(log, windows: [Self.window()]))
        #expect(code == 0 && r.typed == true && r.submitted == true && r.guard == "confirm")
        #expect(log.set.count == 1 && log.focusChecks == 1 && log.submits == 1)
    }

    @Test func submitWithoutApprovalTypesNothingAndSpendsNothing() {
        let log = Log()
        let (code, r, _) = Self.run(["--submit"], hands: Self.hands(log, windows: [Self.window()]))
        #expect(code == 7 && r.reason == "guard_confirm" && r.typed != true)
        #expect(log.spent == 0 && log.resolved == 0 && log.set.isEmpty && log.submits == 0)
    }

    @Test func focusMovedBeforeReturnIsTypedNotSubmitted() {
        let log = Log()
        let (code, r, _) = Self.run(["--submit", "--named-approval", "Message"],
                                    hands: Self.hands(log, windows: [Self.window()], focused: false))
        #expect(code == 6 && r.reason == "focus_moved" && r.typed == true && r.submitted == false)
        #expect(log.submits == 0)
    }

    @Test func aBusyPersonBeforeTheSpendLeavesTheTokenUnspent() {
        let log = Log()
        let (code, r, _) = Self.run(["--quiet-for", "2"], hands: Self.hands(log, windows: [Self.window()], idle: { _ in 0.5 }))
        #expect(code == 10 && r.reason == "user_active" && r.typed != true)
        #expect(log.spent == 0 && log.set.isEmpty)
    }

    @Test func aBusyPersonAfterTheSpendStopsBeforeTyping() {
        let log = Log()
        let (code, r, _) = Self.run(["--quiet-for", "2"],
                                    hands: Self.hands(log, windows: [Self.window()], idle: { $0 == 1 ? 9 : 0.5 }))
        #expect(code == 6 && r.reason == "user_active_after_spend" && r.typed != true)
        #expect(log.spent == 1 && log.set.isEmpty)
    }

    @Test func aBusyPersonJustBeforeReturnIsTypedNotSubmitted() {
        let log = Log()
        let (code, r, _) = Self.run(["--quiet-for", "2", "--submit", "--named-approval", "Message"],
                                    hands: Self.hands(log, windows: [Self.window()], idle: { $0 <= 2 ? 9 : 0.5 }))
        #expect(code == 6 && r.reason == "user_active_before_submit" && r.typed == true && r.submitted == false)
        #expect(log.set.count == 1 && log.submits == 0 && log.idleReads == 3)
    }

    @Test func aFieldThatCantBeFoundAgainIsControlChanged() {
        let log = Log()
        let (code, r, _) = Self.run([], hands: Self.hands(log, windows: [Self.window()], live: false))
        #expect(code == 6 && r.reason == "control_changed" && r.typed != true && log.set.isEmpty)
    }

    @Test func aUsedTokenTypesNothing() {
        let log = Log()
        let (code, r, _) = Self.run([], hands: Self.hands(log, windows: [Self.window()], spend: false))
        #expect(code == 6 && r.reason == "token_used" && log.resolved == 0 && log.set.isEmpty)
    }

    @Test func prepareNeverTypesOrSpends() {
        let log = Log()
        var out: [String] = []
        let code = HeadlessClick.runType(["--type", "x", "--into", "Message", "--app", Self.bundle, "--prepare", "--json",
                                          "--token", Self.key], hands: Self.hands(log, windows: [Self.window()])) { out.append($0) }
        #expect(code == 0 && log.spent == 0 && log.resolved == 0 && log.set.isEmpty && out.count == 1)
    }

    // MARK: - The live field, pure parts

    static func seen(_ role: String?, title: String? = nil, description: String? = nil, placeholder: String? = nil,
                     subrole: String? = nil, enabled: Bool? = true, settable: Bool = true) -> LiveType.Seen {
        LiveType.Seen(role: role, subrole: subrole, title: title, description: description, placeholder: placeholder,
                      enabled: enabled, settable: settable)
    }

    @Test func pickClimbsFromTheTextInsideToTheField() {
        let chain = [Self.seen("AXStaticText"), Self.seen("AXTextArea", description: "Message")]
        #expect(LiveType.pick(chain, for: Self.message) == 1)
        #expect(LiveType.pick([Self.seen("AXTextArea", placeholder: "Message")], for: Self.message) == 0)
    }

    @Test func pickRefusesAnythingButThatSameSettableField() {
        #expect(LiveType.pick([Self.seen("AXTextArea", title: "Subject")], for: Self.message) == nil)
        #expect(LiveType.pick([Self.seen("AXTextField", title: "Message")], for: Self.message) == nil)
        #expect(LiveType.pick([Self.seen("AXTextArea", title: "Message", settable: false)], for: Self.message) == nil)
        #expect(LiveType.pick([Self.seen("AXTextArea", title: "Message", enabled: false)], for: Self.message) == nil)
        #expect(LiveType.pick([Self.seen("AXTextArea", title: "Message", subrole: "AXSecureTextField")], for: Self.message) == nil)
        #expect(LiveType.pick([Self.seen("AXButton", title: "Message")], for: Self.message) == nil)
        #expect(LiveType.pick([], for: Self.message) == nil)
    }

    @Test func readBackMustMatchExactlyInUTF16() {
        #expect(LiveType.matches("h\u{E9}", "h\u{E9}"))
        #expect(!LiveType.matches("he\u{301}", "h\u{E9}"))
        #expect(!LiveType.matches("hello ", "hello"))
        #expect(!LiveType.matches(nil, "hello"))
    }

    // Chrome takes the value (the page's own input handler fires) but its Accessibility value catches up
    // a moment later, so an immediate read-back said value_not_set although the text was typed (#291, live run4 12-16).
    @Test func readBackWaitsBrieflyForALaggingValue() {
        var reads = 0, waited = 0.0
        let lagging: () -> String? = { reads += 1; return reads < 4 ? "" : "hello" }
        // waited is also the clock here: reads take no time, so the measured wait is the three 50 ms waits.
        let r = LiveType.settles("hello", read: lagging, wait: { waited += $0 }, now: { waited })
        #expect(r == LiveType.ReadBack(matched: true, first: false, polls: 3, waitedMs: 150))
        #expect(reads == 4 && waited <= LiveType.readBackFor)
    }

    @Test func readBackGivesUpAtTheCapWhenTheValueNeverMatches() {
        var reads = 0, waited = 0.0
        let r = LiveType.settles("hello", read: { reads += 1; return "hell" }, wait: { waited += $0 }, now: { waited })
        #expect(!r.matched && r.first == false && r.polls == 20 && r.waitedMs == 1000)
        #expect(waited <= LiveType.readBackFor + 1e-9 && waited >= LiveType.readBackFor - LiveType.readBackEvery - 1e-9)
        #expect(reads == Int((LiveType.readBackFor / LiveType.readBackEvery).rounded()) + 1)
    }

    @Test func readBackThatMatchesAtOnceNeverWaits() {
        var waited = 0.0
        #expect(LiveType.settles("hi", read: { "hi" }, wait: { waited += $0 }) == LiveType.ReadBack(matched: true, first: true))
        #expect(waited == 0)
    }

    @Test func aLaggingReadBackThatCatchesUpIsTypedAndReportsTheWait() {
        let log = Log()
        let lag = LiveType.ReadBack(matched: true, first: false, polls: 3, waitedMs: 150)
        let (code, r, json) = Self.run([], hands: Self.hands(log, windows: [Self.window()], readBack: lag))
        #expect(code == 0 && r.ok && r.typed == true && r.reason == nil)
        #expect(r.readback_first == false && r.readback_polls == 3 && r.readback_ms == 150)
        #expect(!json.contains("hello"))
    }

    @Test func aReadBackThatNeverCatchesUpIsStillValueNotSet() {
        let log = Log()
        let never = LiveType.ReadBack(matched: false, first: false, polls: 20, waitedMs: 1000)
        let (code, r, _) = Self.run([], hands: Self.hands(log, windows: [Self.window()], readBack: never))
        #expect(code == 6 && !r.ok && r.typed == false && r.reason == "value_not_set")
        #expect(r.readback_first == false && r.readback_polls == 20 && r.readback_ms == 1000)
        #expect(log.set.count == 1)
    }

    @Test func aValueThatCouldntBeSetReportsNoReadBack() {
        let log = Log()
        let (code, r, _) = Self.run([], hands: Self.hands(log, windows: [Self.window()], readBack: .refused))
        #expect(code == 6 && r.reason == "value_not_set" && r.typed == false)
        #expect(r.readback_first == nil && r.readback_polls == nil && r.readback_ms == nil)
    }

    @Test func aFieldThatMatchesAtOnceReportsNoWait() {
        let log = Log()
        let (_, r, _) = Self.run([], hands: Self.hands(log, windows: [Self.window()]))
        #expect(r.readback_first == true && r.readback_polls == 0 && r.readback_ms == 0)
    }
}
