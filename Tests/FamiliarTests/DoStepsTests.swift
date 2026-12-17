import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// do_steps (handback slice 2): several press/type/key steps per look, each verified, guarded and yielding like a
/// single step; the batch stops at the first step that isn't verified and takes exactly one look at the end.
@Suite
@MainActor
struct DoStepsTests {
    // MARK: whole-call checks before any step

    @Test(arguments: [0, 7])
    func batchSizeOutsideOneToSixIsRejectedBeforeAnyStep(count: Int) async {
        let f = Fixture(ids: 7)
        let steps: [[String: Any]] = (0..<count).map { ["press": NSNumber(value: $0 % 7 + 1)] }

        let result = await f.ladder.doSteps(steps)

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
        #expect(f.looks == 0)
    }

    @Test
    func oneStaleIdRejectsTheWholeCallWithNothingPressed() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 9]])

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
        #expect((result.content as? String)?.contains("#9") == true)
    }

    @Test
    func anUnknownStepKindRejectsTheWholeCall() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["press": 1], ["scroll": 2]])

        #expect(result.isError)
        #expect(f.pressed.isEmpty)
    }

    // MARK: in order, stop at the first step that isn't verified

    @Test
    func allVerifiedStepsRunInOrder() async {
        let f = Fixture(ids: 3)

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(!result.isError)
        #expect(f.pressed == [1, 2, 3])
    }

    @Test
    func batchStopsAtTheFirstUnverifiableStep() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .unverifiable("nothing to read"), .confirmed("changed")]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1, 2])
        #expect(!result.isError)   // a stop is a normal result: it must not latch later actions
        let text = f.text(result)
        #expect(text.contains("not run"))
    }

    @Test
    func batchStopsAtTheFirstNoEffectStep() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.noEffect("no change"), .confirmed("changed"), .confirmed("changed")]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(!result.isError)
        #expect(f.text(result).contains("not run"))
    }

    // MARK: the guard applies per step

    @Test
    func aConfirmClassPressStopsBeforePressingAndNeverAsks() async {
        let f = Fixture(ids: 3)
        f.labels[2] = "Send"

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(f.approvals == 0)
        #expect(f.refusals.isEmpty)     // not a refusal: the model may press it alone with click_element, which asks
        #expect(!result.isError)
        #expect(f.text(result).contains("click_element"))
    }

    @Test
    func aForbiddenPressStopsAndRecordsTheRefusal() async {
        let f = Fixture(ids: 3)
        f.roles[2] = "AXMenuItem"

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(f.refusals.count == 1)  // so the task is not offered Keep going (#306)
        #expect(result.isError)
    }

    @Test
    func aForbiddenKeyStepStopsAndRecordsTheRefusal() async {
        let f = Fixture(ids: 1)

        let result = await f.ladder.doSteps([["press": 1], ["key": "cmd+w"]])

        #expect(f.pressed == [1])
        #expect(f.refusals.count == 1)
        #expect(result.isError)
    }

    // MARK: the yield applies per step

    @Test
    func aBusyPersonBeforeStepThreeStopsTheBatchThere() async {
        let f = Fixture(ids: 3)
        f.clearAnswers = [true, true, false]

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1, 2])
        #expect(f.clearCalls == 3)      // the yield runs before every step, presses included
        #expect(!result.isError)
        #expect(f.text(result).contains("not run") || f.text(result).lowercased().contains("waiting"))
    }

    @Test
    func stopDuringTheBatchEndsItAsStopped() async {
        let f = Fixture(ids: 3)
        f.stopAfterPresses = 1

        let result = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.pressed == [1])
        #expect(result.isError)
        #expect(f.text(result).contains("Stopped"))
    }

    // MARK: type into a field

    @Test
    func typeIntoANonTextControlStopsWithoutTyping() async {
        let f = Fixture(ids: 2)

        let result = await f.ladder.doSteps([["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(f.posted.isEmpty)
        #expect(f.pressed.isEmpty)
        #expect(!result.isError)
        #expect(f.text(result).contains("not run"))
    }

    @Test
    func typeIntoAFieldFocusesItThenTypesThenGoesOn() async {
        let f = Fixture(ids: 2)
        f.roles[1] = "AXTextField"
        f.focusedID = 1

        let result = await f.ladder.doSteps([["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(f.posted == ["Ada Field"])
        #expect(f.pressed == [2])
        #expect(!result.isError)
    }

    // MARK: one look at the end

    @Test
    func exactlyOneLookAfterAFinishedBatch() async {
        let f = Fixture(ids: 3)

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.looks == 1)
    }

    @Test
    func exactlyOneLookAfterAStoppedBatch() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .noEffect("no change")]

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.looks == 1)
    }

    // MARK: one log line per batch: kinds and counts only (Quill event-0efc0ae4, measured in the after-runs)

    @Test
    func aFinishedBatchLogsOneLineWithCountsAndDone() async {
        let f = Fixture(ids: 3)

        _ = await f.ladder.doSteps([["press": 1], ["press": 2], ["press": 3]])

        #expect(f.logged == ["bg: do_steps n=3 ran=3 end=done"])
    }

    @Test
    func aStoppedBatchLogsTheStopKindAndTheStepKindWhereItStopped() async {
        let f = Fixture(ids: 3)
        f.verdicts = [.confirmed("changed"), .unverifiable("nothing to read")]
        let a = await logLine(f, [["press": 1], ["press": 2], ["press": 3]])
        #expect(a == "bg: do_steps n=3 ran=2 end=stop:not_verified at=press")

        let g = Fixture(ids: 3)
        g.verdicts = [.noEffect("no change")]
        #expect(await logLine(g, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stop:no_effect at=press")

        let h = Fixture(ids: 3)
        h.labels[2] = "Send"
        #expect(await logLine(h, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=2 end=stop:needs_approval at=press")

        let k = Fixture(ids: 2)
        #expect(await logLine(k, [["type": "Ada Field", "into": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stop:not_text at=type")
    }

    @Test
    func aTypeStepWhoseFocusIsNotVerifiedLogsAsATypeStop() async {
        let f = Fixture(ids: 2)
        f.roles[1] = "AXTextField"
        f.verdicts = [.unverifiable("focus can't be read")]

        let line = await logLine(f, [["type": "Ada Field", "into": 1], ["press": 2]])

        #expect(line == "bg: do_steps n=2 ran=1 end=stop:not_verified at=type")
        #expect(f.posted.isEmpty)
    }

    @Test
    func refusedStoppedWaitingAndRejectedBatchesLogTheirKind() async {
        let r = Fixture(ids: 3)
        r.roles[2] = "AXMenuItem"
        #expect(await logLine(r, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=2 end=refused at=press")

        let s = Fixture(ids: 3)
        s.stopAfterPresses = 1
        #expect(await logLine(s, [["press": 1], ["press": 2]]) == "bg: do_steps n=2 ran=1 end=stopped at=press")

        let w = Fixture(ids: 3)
        w.clearAnswers = [true, false]
        #expect(await logLine(w, [["press": 1], ["key": "tab"]]) == "bg: do_steps n=2 ran=2 end=waiting at=key")

        let x = Fixture(ids: 2)
        #expect(await logLine(x, [["press": 1], ["press": 9]]) == "bg: do_steps n=2 ran=0 end=rejected")

        let y = Fixture(ids: 2)
        #expect(await logLine(y, [["press": 1], ["scroll": 2]]) == "bg: do_steps n=2 ran=0 end=rejected")

        let z = Fixture(ids: 7)
        #expect(await logLine(z, (0..<7).map { ["press": NSNumber(value: $0 % 7 + 1)] }) == "bg: do_steps n=7 ran=0 end=rejected")

        let gone = Fixture(ids: 2)
        gone.ladder.refreshWindow = { _ in false }
        #expect(await logLine(gone, [["press": 1]]) == "bg: do_steps n=1 ran=0 end=no_target")
        #expect(gone.pressed.isEmpty)
    }

    @Test
    func theLogLineNeverCarriesLabelsTypedTextOrTheAppName() async {
        let f = Fixture(ids: 3)
        f.roles[1] = "AXTextField"
        f.focusedID = 1
        f.labels[2] = "Secret Label"
        f.verdicts = [.confirmed("changed"), .confirmed("changed"), .noEffect("Secret Label did not change")]

        _ = await f.ladder.doSteps([["type": "hunter2 typed", "into": 1], ["press": 2], ["press": 3]])

        #expect(f.logged.count == 1)
        let line = f.logged.first ?? ""
        for secret in ["Secret", "hunter2", "Fixture", "Item", "#"] { #expect(!line.contains(secret), "\(line)") }
    }

    private func logLine(_ f: Fixture, _ steps: [[String: Any]]) async -> String? {
        _ = await f.ladder.doSteps(steps)
        #expect(f.logged.count == 1, "\(f.logged)")
        return f.logged.first
    }

    // MARK: find with several queries

    @Test
    func singleQueryFindIsUnchangedThroughTheQueriesForm() {
        let f = Fixture(ids: 0)

        let single = f.ladder.find("Save")
        let multi = f.ladder.find(queries: ["Save"])

        #expect(single.content as? String == multi.content as? String)
        #expect(single.isError == multi.isError)
    }

    @Test(arguments: [0, 7])
    func queriesOutsideOneToSixAreRejected(count: Int) {
        let f = Fixture(ids: 0)

        let result = f.ladder.find(queries: (0..<count).map { "q\($0)" })

        #expect(result.isError)
    }

    // MARK: find_on_screen log line: counts only, so an a-run tells "never looked" from "looked, then typed" (#324)

    /// Plants `hits[query]` result lines per query; the walk itself needs a live Accessibility tree.
    private func plantFind(_ f: Fixture, _ hits: [String: Int]) {
        f.ladder.collectOverride = { query, firstID, limit in
            (0..<min(hits[query] ?? 0, limit)).map { "#\(firstID + $0) Button “\(query) \($0)”" }
        }
    }

    @Test
    func aMultiQueryFindLogsQueryHitAndEmptyCountsOnly() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Full Name": 3, "Email": 1, "Postcode": 0])   // 4 hits over 3 queries: hits counts ids, not queries

        _ = f.ladder.find(queries: ["Full Name", "Email", "Postcode"])

        #expect(f.logged == ["bg: find q=3 hits=4 empty=1"])
        #expect(!f.logged.joined().contains("Name") && !f.logged.joined().contains("Email") && !f.logged.joined().contains("#"))
    }

    @Test
    func aSingleQueryFindLogsTheSameLine() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Save": 2])

        _ = f.ladder.find("Save")
        _ = f.ladder.find(queries: ["Nothing here"])

        #expect(f.logged == ["bg: find q=1 hits=2 empty=0", "bg: find q=1 hits=0 empty=1"])
    }

    @Test
    func aRejectedFindLogsNothing() {
        let f = Fixture(ids: 0)
        plantFind(f, ["Save": 1])

        _ = f.ladder.find("")
        _ = f.ladder.find(queries: (0..<7).map { "q\($0)" })
        _ = f.ladder.find(queries: ["Save", ""])

        #expect(f.logged.isEmpty)
    }

    // MARK: prompt: say plainly to fill forms with find_on_screen queries + do_steps (#324, variant P)

    @Test(arguments: [false, true])
    func theBackgroundPromptSaysToFillFormsWithOneFindAndDoSteps(smooth: Bool) {
        let lane = Prompt.background(smooth: smooth)

        #expect(lane.contains("To fill a form or do several known steps: call find_on_screen once with queries for every label you need (up to 6), then do them with do_steps (up to 6 steps per call)."))
        #expect(lane.contains("Don't fill a form field by field with click and type."))
        #expect(lane.contains("Use single actions only when do_steps stopped or nothing has a label."))
        #expect(!lane.contains("For several known steps in one go"))
    }

    // MARK: wiring

    @Test
    func doStepsIsABackgroundToolAndFindTakesQueries() {
        let names = ComputerController.backgroundDefinitions.compactMap { $0["name"] as? String }
        #expect(names.contains("do_steps"))
        #expect(ComputerController.backgroundToolNames.contains("do_steps"))
        let schema = ComputerController.findDefinition["input_schema"] as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        #expect(properties?["queries"] != nil)
        #expect(properties?["query"] != nil)
    }

    @Test
    func handbackNamesDoStepsInPlainWords() {
        #expect(TaskHandback.plainStep("do_steps") == "A few steps in a row")
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        var pressed: [Int] = []
        var verdicts: [Verdict] = []
        var labels: [Int: String] = [:]
        var roles: [Int: String] = [:]
        var approvals = 0
        var refusals: [String] = []
        var clearAnswers: [Bool] = []
        var clearCalls = 0
        var looks = 0
        var stopAfterPresses: Int?
        var posted: [String] = []
        var focusedID: Int?
        var logged: [String] = []
        private var stopped = false
        private var verifyCalls = 0

        init(ids: Int) {
            let window = AXUIElementCreateApplication(-23456)
            let target = TargetWindow(pid: -23456, bundleID: "test.dosteps", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            var map: [Int: AXUIElement] = [:]
            for id in 0..<ids { map[id + 1] = AXUIElementCreateApplication(pid_t(-30000 - id - 1)) }
            ladder.setHitsForTesting(map)
            // AXUIElementGetPid doesn't answer for these fake elements; match the planted handle instead.
            func idOf(_ el: AXUIElement) -> Int {
                map.first(where: { CFEqual($0.value, el) })?.key ?? -1
            }
            ladder.readPressInfo = { [unowned self] el in
                let id = idOf(el)
                return IrreversibleGuard.ElementInfo(role: roles[id] ?? "AXButton", title: labels[id] ?? "Item \(id)")
            }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.performPress = { [unowned self] el in
                pressed.append(idOf(el))
                if let n = stopAfterPresses, pressed.count >= n { stopped = true }
            }
            ladder.verifyOverride = { [unowned self] _ in
                defer { verifyCalls += 1 }
                return verifyCalls < verdicts.count ? verdicts[verifyCalls] : .confirmed("changed")
            }
            ladder.clearOverride = { [unowned self] in
                defer { clearCalls += 1 }
                return clearCalls < clearAnswers.count ? clearAnswers[clearCalls] : true
            }
            ladder.finalLook = { [unowned self] in
                looks += 1
                return .text("look")
            }
            ladder.requestApproval = { [unowned self] _ in
                approvals += 1
                return .approved
            }
            ladder.onRefused = { [unowned self] in refusals.append($0) }
            ladder.makeMainForTyping = { _ in true }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.postTypedText = { [unowned self] _, text, _ in posted.append(text) }
            ladder.readTypingFocus = { [unowned self] in
                guard let id = focusedID, let el = map[id] else { return nil }
                return ActionLadder.TypingFocus(element: el, info: IrreversibleGuard.ElementInfo(role: roles[id] ?? "AXButton"),
                                                belongsToTarget: true)
            }
            ladder.isStopped = { [unowned self] in stopped }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }

        func text(_ result: ToolResult) -> String {
            if let s = result.content as? String { return s }
            if let blocks = result.content as? [[String: Any]] {
                return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            return ""
        }
    }
}
