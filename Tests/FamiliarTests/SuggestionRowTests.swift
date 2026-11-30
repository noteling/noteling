import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// Issue #85 (c): a way that types an id into a field and clicks the suggestion for it ("Search for “4471”") teaches the
/// suggestion for what the person types this time, and only a row of the same shape: never another row that merely
/// holds the value ("5520 – Acme Corp" opens an account; "Page 1 of 3" is a page number).
@MainActor
@Suite
struct SuggestionRowTests {
    nonisolated static let window = CGRect(x: 0, y: 0, width: 1_200, height: 900)
    nonisolated static let byID = "https://portal.example.com/search/by-id"
    nonisolated static let roles = ["AXMenuItem", "AXRow", "AXGroup", "AXStaticText"]

    // MARK: - Recording: which step is a suggestion step

    static func click(_ i: Int, _ label: String?, role: String) -> WatchEvent {
        var e = WatchEvent(index: i, t: Double(i), kind: "click", app: "Google Chrome", title: "Portal", url: byID)
        e.label = label
        e.axRole = role
        e.rect = [0.25, 0.22, 0.42, 0.04]
        return e
    }

    static func typed(_ i: Int, _ text: String?, hidden: Bool = false) -> WatchEvent {
        WatchEvent(index: i, t: Double(i), kind: "typed", app: "Google Chrome", title: "Portal", url: byID,
                   role: hidden ? "password field" : "text field", label: hidden ? nil : "text field “Account”",
                   value: hidden ? WatchEvent.notRecorded : nil, text: hidden ? nil : text)
    }

    static func path(_ events: [WatchEvent]) -> ShowPath? {
        let recording = Recording(dir: URL(fileURLWithPath: "/tmp/none"), events: events, meta: WatchMeta(startedAt: "2026-11-30T06:00:00Z"))
        return ShowPath.from(recording: recording, picks: events.filter { $0.kind == "click" }.map { ($0.index, "") },
                             title: "Find an account", recorded: nil)
    }

    @Test(arguments: roles)
    func aClickOnTheFieldsSuggestionKeepsWhatWasTyped(role: String) throws {
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, "4471"),
                                        Self.click(2, "Search for “4471”", role: role)]))
        #expect(p.steps.count == 2)
        #expect(p.steps[0].typed == nil)
        #expect(p.steps[1].typed == "4471")
        #expect(p.steps[1].label == "Search for “4471”")
    }

    @Test
    func aClickWhoseLabelDoesntHoldWhatWasTypedIsNoSuggestionStep() throws {
        // Case 12: "acm" typed, "Acme Corp" clicked: not a whole word of the label, the step goes by its name as today.
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, "acm"),
                                        Self.click(2, "Acme Corp", role: "AXMenuItem")]))
        #expect(p.steps[1].typed == nil)
    }

    @Test
    func aValueTheLabelHoldsTwiceIsNoSuggestionStep() throws {
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, "12"),
                                        Self.click(2, "12 of 12", role: "AXMenuItem")]))
        #expect(p.steps[1].typed == nil)
    }

    @Test
    func textNotWrittenDownMakesNoSuggestionStep() throws {
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, nil, hidden: true),
                                        Self.click(2, "Search for “4471”", role: "AXMenuItem")]))
        #expect(p.steps[1].typed == nil)
    }

    @Test
    func withoutAFieldStepBeforeItNothingIsASuggestionStep() throws {
        // Typed somewhere the way doesn't go through: no field step to read next time.
        let p = try #require(Self.path([Self.click(0, "Accounts", role: "AXLink"), Self.typed(1, "4471"),
                                        Self.click(2, "Search for “4471”", role: "AXMenuItem")]))
        #expect(p.steps.allSatisfy { $0.typed == nil })
    }

    @Test
    func theLastTextTypedInTheFieldIsTheOneKept() throws {
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, "9999"), Self.typed(2, "4471"),
                                        Self.click(3, "Search for “4471”", role: "AXMenuItem")]))
        #expect(p.steps[1].typed == "4471")
    }

    @Test
    func textTypedAfterTheClickIsNotWhatTheSuggestionWasFor() throws {
        let p = try #require(Self.path([Self.click(0, "Account", role: "AXTextField"), Self.typed(1, "9999"),
                                        Self.click(2, "Search for “4471”", role: "AXMenuItem"), Self.typed(3, "4471")]))
        #expect(p.steps[1].typed == nil)
    }

    @Test
    func aPageTooBigToReadInFullHasNoOneSuggestion() {
        // Two rows of the shape, the second past the budget: what was read can't say it is the only one.
        let tree = Self.page([("Search for “5520”", "AXMenuItem"), ("Search for “5520”", "AXMenuItem")])
        let step = Self.step(role: "AXMenuItem", label: "Search for “5520”", typed: nil)
        #expect(ShowFinder.findTheOne(step, in: tree.window, visibleArea: Self.window, budget: 7) == nil)
        #expect(ShowFinder.findTheOne(step, in: tree.window, visibleArea: Self.window, budget: 8_000) == nil)
        let one = Self.page([("Search for “5520”", "AXMenuItem"), ("5520 – Acme Corp", "AXMenuItem")])
        #expect(ShowFinder.findTheOne(step, in: one.window, visibleArea: Self.window, budget: 6) == nil)
        #expect(ShowFinder.findTheOne(step, in: one.window, visibleArea: Self.window)?.frame?.minY == Self.y(0))
    }

    @Test
    func aPathKeptBeforeThisReadsBackWithoutIt() throws {
        let json = #"{"title":"t","steps":[{"say":"Click","role":"AXMenuItem","label":"Search for “4471”"}]}"#
        let p = try JSONDecoder().decode(ShowPath.self, from: Data(json.utf8))
        #expect(p.steps[0].typed == nil)
    }

    // MARK: - Teaching: the suggestion for what is typed today

    /// The page after typing: the field, and the suggestion list as the browser shows it, each row as `role` (the
    /// rows given as (text, role) keep theirs).
    static func page(_ rows: [(String, String)]) -> (window: FakeNode, page: FakeNode) {
        let nodes = rows.enumerated().map { i, row -> FakeNode in
            let frame = CGRect(x: 300, y: 200 + CGFloat(i) * 36, width: 500, height: 36)
            let text = FakeNode("AXStaticText", ["AXValue": row.0], frame: frame.insetBy(dx: 12, dy: 9))
            return row.1 == "AXStaticText" ? FakeNode("AXStaticText", ["AXValue": row.0], frame: frame) : FakeNode(row.1, [:], frame: frame, [text])
        }
        let list = FakeNode("AXList", [:], frame: CGRect(x: 300, y: 200, width: 500, height: 36 * CGFloat(max(rows.count, 1))), nodes)
        let field = FakeNode("AXTextField", ["AXDescription": "Account"], frame: CGRect(x: 300, y: 160, width: 500, height: 36))
        let page = FakeNode("AXWebArea", ["AXURL": byID], frame: window, [field, list])
        return (FakeNode("AXWindow", [:], frame: window, [page]), page)
    }

    static func step(role: String, label: String = "Search for “4471”", typed: String? = "4471") -> ShowStep {
        var s = ShowStep(say: "Click the suggestion", role: role, label: label, url: byID, rect: [0.25, 0.22, 0.42, 0.04])
        s.typed = typed
        return s
    }

    /// What the tour rings for `step` with `today` typed: nil when the step is missing.
    static func ring(_ step: ShowStep, today: String?, on rows: [(String, String)]) -> ShowFinder.Found<FakeNode>? {
        let tree = page(rows)
        guard let this = ShowFinder.suggestion(step, today: today) else { return nil }
        return ShowFinder.findInWindow(this.step, window: tree.window, page: tree.page, inBrowser: true, theOne: this.theOne)
    }

    static func y(_ row: Int) -> CGFloat { 200 + CGFloat(row) * 36 }

    @Test(arguments: roles)
    func case1_theSuggestionForTodaysValueIsRinged(role: String) {
        let found = Self.ring(Self.step(role: role), today: "5520", on: [("Search for “5520”", role)])
        #expect(found?.frame?.minY == Self.y(0), "\(role)")
    }

    @Test(arguments: roles)
    func case2_theSameValueAgainIsFoundAsToday(role: String) {
        let found = Self.ring(Self.step(role: role), today: "4471", on: [("4471 – Acme Corp", role), ("Search for “4471”", role)])
        #expect(found?.frame?.minY == Self.y(1), "\(role)")
    }

    @Test(arguments: roles)
    func case2_theSameValueAgainIsLookedForAsRecorded(role: String) {
        // Typed as when it was shown: the step as recorded, by its name and where it was, as before this rule. Two rows
        // of the name are told apart by the recorded spot, where only-the-one would give up.
        let found = Self.ring(Self.step(role: role), today: "4471", on: [("Search for “4471”", role), ("Search for “4471”", role)])
        #expect(found?.frame?.minY == Self.y(0), "\(role)")
    }

    @Test(arguments: roles)
    func case3_theSameShapeAmongRowsThatHoldTheValue(role: String) {
        let found = Self.ring(Self.step(role: role), today: "5520",
                              on: [("5520 – Acme Corp", role), ("5520 – Acme Ltd", role), ("Search for “5520”", role)])
        #expect(found?.frame?.minY == Self.y(2), "\(role)")
    }

    @Test(arguments: roles)
    func case4_rowsThatOnlyHoldTheValueStayMissing(role: String) {
        #expect(Self.ring(Self.step(role: role), today: "5520", on: [("5520 – Acme Corp", role), ("5520 – Acme Ltd", role)]) == nil, "\(role)")
    }

    @Test(arguments: roles)
    func case4_oneRowThatOnlyHoldsTheValueStaysMissing(role: String) {
        // The one row with today's value opens an account; the step searched. Alone on screen it is still not the step.
        #expect(Self.ring(Self.step(role: role), today: "5520", on: [("5520 – Acme Corp", role)]) == nil, "\(role)")
    }

    @Test(arguments: roles)
    func case5_aShortValueRingsItsOwnShape(role: String) {
        let found = Self.ring(Self.step(role: role), today: "12", on: [("12 Main St", role), ("Search for “12”", role)])
        #expect(found?.frame?.minY == Self.y(1), "\(role)")
    }

    @Test(arguments: roles)
    func case6_aValueInsideAnotherNumberIsNotIt(role: String) {
        let found = Self.ring(Self.step(role: role), today: "12", on: [("Invoice 4412", role), ("Search for “12”", role)])
        #expect(found?.frame?.minY == Self.y(1), "\(role)")
    }

    @Test(arguments: roles)
    func case7_oneDigitRingsItsOwnShapeBesideAPageNumber(role: String) {
        let found = Self.ring(Self.step(role: role), today: "1", on: [("Page 1 of 3", role), ("Search for “1”", role)])
        #expect(found?.frame?.minY == Self.y(1), "\(role)")
    }

    @Test(arguments: roles)
    func case8_aPageNumberAloneStaysMissing(role: String) {
        #expect(Self.ring(Self.step(role: role), today: "1", on: [("Page 1 of 3", role)]) == nil, "\(role)")
    }

    @Test
    func case9_theRightWordsInAnotherKindStayMissing() {
        #expect(Self.ring(Self.step(role: "AXMenuItem"), today: "5520", on: [("Search for “5520”", "AXStaticText")]) == nil)
    }

    @Test(arguments: roles)
    func case10_13_noSuggestionsOnScreenStayMissing(role: String) {
        // The list still loading, or gone after Enter: nothing to ring, the tour keeps looking as today.
        #expect(Self.ring(Self.step(role: role), today: "5520", on: []) == nil, "\(role)")
    }

    @Test(arguments: roles)
    func case11_aFieldThatCouldntBeReadLooksForTheStepAsRecorded(role: String) {
        // Nothing read: the recorded suggestion only, which isn't on screen for another value.
        #expect(Self.ring(Self.step(role: role), today: nil, on: [("Search for “5520”", role)]) == nil, "\(role)")
        #expect(Self.ring(Self.step(role: role), today: nil, on: [("Search for “4471”", role)])?.frame?.minY == Self.y(0), "\(role)")
    }

    @Test(arguments: roles)
    func twoRowsOfTheShapeStayMissing(role: String) {
        #expect(Self.ring(Self.step(role: role), today: "5520", on: [("Search for “5520”", role), ("Search for “5520”", role)]) == nil, "\(role)")
    }

    @Test(arguments: ["AXMenuItem", "AXButton"])
    func theTextInsideAControlStandsForIt(role: String) {
        // A suggestion that also shows a key to press: the control's words run on ("… ↵"), its first text is the shape.
        let frame = CGRect(x: 300, y: 200, width: 500, height: 36)
        let item = FakeNode(role, [:], frame: frame, [FakeNode("AXStaticText", ["AXValue": "Search for “5520”"], frame: CGRect(x: 312, y: 209, width: 300, height: 18)),
                                                      FakeNode("AXStaticText", ["AXValue": "Enter"], frame: CGRect(x: 740, y: 209, width: 40, height: 18))])
        let page = FakeNode("AXWebArea", ["AXURL": Self.byID], frame: Self.window, [FakeNode("AXList", [:], frame: frame, [item])])
        let tree = FakeNode("AXWindow", [:], frame: Self.window, [page])
        let this = ShowFinder.suggestion(Self.step(role: role), today: "5520")
        let found = this.flatMap { ShowFinder.findInWindow($0.step, window: tree, page: page, inBrowser: true, theOne: $0.theOne) }
        #expect(found?.frame == frame, "\(role)")
    }

    @Test(arguments: ["AXMenuItem", "AXRow"])
    func aRowThatSaysMoreThanTheShapeIsNotIt(role: String) {
        // Part of a name would take it for a control; a suggestion step takes its shape only.
        #expect(Self.ring(Self.step(role: role), today: "5520", on: [("Search for “5520” in all accounts", role)]) == nil, "\(role)")
    }

    @Test(arguments: roles)
    func aLabelThatIsTheValueAloneNeedsThreeCharacters(role: String) {
        let bare = Self.step(role: role, label: "4471")
        #expect(Self.ring(bare, today: "12", on: [("12", role)]) == nil, "\(role)")
        #expect(Self.ring(bare, today: "1", on: [("1", role)]) == nil, "\(role)")
        #expect(Self.ring(bare, today: "552", on: [("Page 552", role), ("552", role)])?.frame?.minY == Self.y(1), "\(role)")
    }

    @Test
    func theShapeIsComparedAsNamesAre() {
        // Lower case and spaces collapsed, as every name; the words around the value as recorded.
        let found = Self.ring(Self.step(role: "AXMenuItem"), today: " 5520 ", on: [("SEARCH  for “5520”", "AXMenuItem")])
        #expect(found?.frame?.minY == Self.y(0))
    }

    @Test
    func theValueIsFoundOnceAsWholeWords() {
        let parts = { (value: String, label: String) in ShowFinder.around(value, in: label).map { [$0.before, $0.after] } }
        #expect(parts("4471", "Search for “4471”") == ["search for “", "”"])
        #expect(parts("12", "Invoice 4412") == nil)
        #expect(parts("12", "12 of 12") == nil)
        #expect(parts("acme corp", "Open Acme  Corp now") == ["open ", " now"])
        #expect(parts("4471", "4471") == ["", ""])
    }

    @Test
    func aStepThatIsntASuggestionIsAsRecorded() throws {
        let plain = Self.step(role: "AXMenuItem", typed: nil)
        let this = try #require(ShowFinder.suggestion(plain, today: "5520"))
        #expect(this.step == plain && !this.theOne)
    }

    // MARK: - Reading the field

    static func read(role: String = "AXTextField", subrole: String? = nil, description: String? = "Account",
                     bundle: String = "com.google.Chrome", value: String?) -> String? {
        ShowTour.typedValue(bundle: bundle, role: role, subrole: subrole, title: nil, description: description, placeholder: nil, value: value)
    }

    @Test
    func whatWasTypedIsReadFromATextField() {
        #expect(Self.read(value: " 5520 ") == "5520")
        #expect(Self.read(role: "AXSearchField", value: "5520") == "5520")
    }

    @Test
    func aPasswordOrSecretFieldIsNeverRead() {
        #expect(Self.read(subrole: "AXSecureTextField", value: "5520") == nil)
        #expect(Self.read(description: "Password", value: "5520") == nil)
        #expect(Self.read(description: "API token", value: "5520") == nil)
        #expect(Self.read(bundle: "com.apple.Terminal", value: "5520") == nil)
    }

    @Test
    func whatLooksLikeAKeyOrACardIsNeverRead() {
        #expect(Self.read(value: "4111 1111 1111 1111") == nil)
        #expect(Self.read(value: "sk-abcdefghijklmnopqrstuvwx") == nil)
    }

    @Test
    func emptyOrNotAFieldIsNotRead() {
        #expect(Self.read(value: "   ") == nil)
        #expect(Self.read(value: nil) == nil)
        #expect(Self.read(role: "AXStaticText", value: "5520") == nil)
        #expect(Self.read(role: "AXButton", value: "5520") == nil)
    }
}
