import Foundation
import Testing
@testable import Familiar

/// #298 generic path, the loop core (Quill scope r2 + rulings event-b865e0fa): look → one press → strict reread, at most
/// 4 presses, 60 s and 16 tool calls; success only from the strict readback; front window owned by anyone but the
/// bound Zoom app → needs_person 17; a text field in the way → needs_text 18; a never-do control → 19, nothing pressed.
@Suite
struct EnsureGenericLoopTests {
    typealias L = EnsureGeneric
    typealias Info = IrreversibleGuard.ElementInfo

    static let zoom = L.Owner(pid: 4109, bundle: "us.zoom.xos")

    final class Rig {
        var clock = Date(timeIntervalSince1970: 1_000)
        var turns: [L.Turn] = []
        var readbacks: [L.Readback] = []
        var owners: [L.Owner?] = []
        var active: [Bool] = []
        var pressed: [String] = []
        var pressOK = true
        var ambiguous = false
        var turnCost: TimeInterval = 5
        var turnsTaken = 0

        func hands() -> L.Hands {
            L.Hands(
                now: { self.clock },
                userActive: { self.active.isEmpty ? false : self.active.removeFirst() },
                frontOwner: { self.owners.isEmpty ? EnsureGenericLoopTests.zoom : self.owners.removeFirst() },
                turn: { _, _ in
                    self.turnsTaken += 1
                    self.clock.addTimeInterval(self.turnCost)
                    return self.turns.isEmpty ? L.Turn(move: .giveUp, calls: 1) : self.turns.removeFirst()
                },
                press: { info in
                    if self.ambiguous { return .ambiguous }
                    self.pressed.append(info.label); return self.pressOK ? .pressed : .failed
                },
                readback: { self.readbacks.isEmpty ? .notYet("not_recognized") : self.readbacks.removeFirst() })
        }

        func run(_ limits: L.Limits = L.Limits()) -> L.Outcome {
            L.run(bound: EnsureGenericLoopTests.zoom, limits: limits, hands: hands())
        }
    }

    static func button(_ title: String) -> Info { Info(role: "AXButton", title: title) }
    static func press(_ title: String, calls: Int = 2, inSheet: Bool = true) -> L.Turn {
        L.Turn(move: .press(button(title), inSheet: inSheet), calls: calls)
    }

    @Test
    func clearedOnlyByTheStrictReadback() {
        let r = Rig()
        r.turns = [Self.press("Got it"), Self.press("Join with Computer Audio")]
        r.readbacks = [.notYet("not_recognized"), .reached("unmuted")]
        let o = r.run()
        #expect(o.exit == 0)
        #expect(o.reason == "generic_cleared")
        #expect(r.pressed == ["Got it", "Join with Computer Audio"])
        #expect(o.steps.map(\.pressed) == ["Got it", "Join with Computer Audio"])
        #expect(o.steps.map(\.readback) == ["not_recognized", "unmuted"])
        #expect(o.steps.allSatisfy { $0.owner == Self.zoom })
    }

    @Test
    func theModelSayingDoneIsNotSuccess() {
        let r = Rig()
        r.turns = [L.Turn(move: .giveUp, calls: 1)]
        let o = r.run()
        #expect(o.exit == 16)
        #expect(o.reason == "generic_stuck")
        #expect(r.pressed.isEmpty)
    }

    @Test
    func atMostFourPresses() {
        let r = Rig()
        r.turns = (1...6).map { _ in Self.press("Next", calls: 1) }
        let o = r.run()
        #expect(o.exit == 16)
        #expect(r.pressed.count == 4)
        #expect(o.steps.count == 4)
    }

    @Test
    func sixteenToolCallsEndIt() {
        let r = Rig()
        r.turns = [Self.press("Next", calls: 10), Self.press("Next", calls: 10), Self.press("Next", calls: 1)]
        let o = r.run()
        #expect(o.exit == 16)
        // The second turn went over 16 calls: its press is not made.
        #expect(r.pressed == ["Next"])
    }

    @Test
    func sixtySecondsEndIt() {
        let r = Rig()
        r.turnCost = 25
        r.turns = (1...4).map { _ in Self.press("Next", calls: 1) }
        let o = r.run()
        #expect(o.exit == 16)
        // 25 s and 50 s pressed; the third turn ends at 75 s, past the wall, so nothing more is pressed.
        #expect(r.pressed.count == 2)
    }

    @Test
    func anotherAppInFrontNeedsAPerson() {
        let r = Rig()
        r.owners = [L.Owner(pid: 222, bundle: "com.apple.UserNotificationCenter")]
        r.turns = [Self.press("Allow")]
        let o = r.run()
        #expect(o.exit == 17)
        #expect(o.reason == "needs_person")
        #expect(r.pressed.isEmpty)
        #expect(r.turnsTaken == 0)
        // F3 (Quill 12-17): an OS prompt is a system_prompt blocker, never a step's owner.
        #expect(o.blocker == "system_prompt")
        #expect(o.steps.allSatisfy { $0.owner == nil })
    }

    @Test
    func anotherOrdinaryAppInFrontIsNamedAsTheOwner() {
        let r = Rig()
        r.owners = [L.Owner(pid: 333, bundle: "com.example.other")]
        r.turns = [Self.press("Allow")]
        let o = r.run()
        #expect(o.exit == 17 && o.reason == "needs_person")
        #expect(o.blocker == nil)
        #expect(o.steps.last?.owner?.bundle == "com.example.other")
        #expect(r.pressed.isEmpty)
    }

    @Test
    func anotherZoomProcessOfTheSameAppIsFine() {
        // Zoom draws some sheets from a helper pid of the same app.
        let r = Rig()
        r.owners = [L.Owner(pid: 37541, bundle: "us.zoom.xos")]
        r.turns = [Self.press("Got it")]
        r.readbacks = [.reached("audio_joined")]
        #expect(r.run().exit == 0)
    }

    @Test
    func noOwnerReadNeedsAPerson() {
        let r = Rig()
        r.owners = [nil]
        #expect(r.run().exit == 17)
    }

    @Test
    func theOwnerIsReadBeforeEveryPress() {
        let r = Rig()
        r.turns = [Self.press("Got it"), Self.press("OK")]
        // Read before each turn and again just before each press (a turn takes seconds).
        r.owners = [Self.zoom, Self.zoom, L.Owner(pid: 9, bundle: "com.apple.SecurityAgent")]
        let o = r.run()
        #expect(o.exit == 17)
        #expect(r.pressed == ["Got it"])
        #expect(r.turnsTaken == 1)

        let late = Rig()
        late.turns = [Self.press("Got it")]
        late.owners = [Self.zoom, L.Owner(pid: 9, bundle: "com.apple.SecurityAgent")]   // appears during the turn
        #expect(late.run().exit == 17)
        #expect(late.pressed.isEmpty)
    }

    @Test
    func aTextFieldInTheWayNeedsText() {
        let r = Rig()
        r.turns = [L.Turn(move: .needsText, calls: 2)]
        let o = r.run()
        #expect(o.exit == 18)
        #expect(o.reason == "needs_text")
        #expect(r.pressed.isEmpty)
    }

    @Test
    func aNeverDoControlIsRefusedAndNothingPressed() {
        for title in ["End meeting for all", "Share Screen", "Leave meeting", "Unmute", "Upgrade now", "Send"] {
            let r = Rig()
            r.turns = [Self.press(title)]
            let o = r.run()
            #expect(o.exit == 19, Comment(rawValue: title))
            #expect(o.reason == "never_do_refused", Comment(rawValue: title))
            #expect(r.pressed.isEmpty, Comment(rawValue: title))
            #expect(o.steps.last?.pressed == nil, Comment(rawValue: title))
        }
    }

    @Test
    func anUnlabelledControlOutsideADialogIsRefused() {
        let r = Rig()
        r.turns = [L.Turn(move: .press(Info(role: "AXButton"), inSheet: false), calls: 1)]
        #expect(r.run().exit == 19)
        #expect(r.pressed.isEmpty)
    }

    @Test
    func userActivityIsCheckedBeforeTheLoopAndBeforeEveryPress() {
        let before = Rig()
        before.active = [true]
        before.turns = [Self.press("Got it")]
        let o1 = before.run()
        #expect(o1.exit == 10)
        #expect(o1.reason == "user_active")
        #expect(before.turnsTaken == 0)

        let between = Rig()
        between.active = [false, true]   // loop start ok; just before the press, a person is at the Mac
        between.turns = [Self.press("Got it")]
        let o2 = between.run()
        #expect(o2.exit == 10)
        #expect(between.pressed.isEmpty)
    }

    @Test
    func aPressThatFailsIsLoggedWithoutALabel() {
        let r = Rig()
        r.pressOK = false
        r.turns = [Self.press("Got it")]
        let o = r.run()
        #expect(o.exit == 16)
        #expect(o.steps.first?.pressed == nil)
    }

    @Test
    func pressedIsTheControlsOwnLabelNeverModelText() {
        let r = Rig()
        r.turns = [L.Turn(move: .press(Info(role: "AXButton", title: "", description: "Close"), inSheet: true), calls: 1)]
        r.readbacks = [.reached("audio_joined")]
        let o = r.run()
        #expect(o.steps.first?.pressed == "Close")
        // Quill event-a71fdd0d (a): no free model text anywhere; a step carries only the AX label.
        let json = String(decoding: try! JSONEncoder().encode(o.steps), as: UTF8.self)
        #expect(json.contains("\"Close\""))
    }

    // Quill event-c8ef4d31 (3): a bad answer costs its call and presses nothing; a second bad answer in a row is 16.
    @Test
    func oneBadAnswerCostsACallAndTheLoopGoesOn() {
        let r = Rig()
        r.turns = [L.Turn(move: .bad, calls: 1), Self.press("Got it", calls: 1)]
        r.readbacks = [.reached("audio_joined")]
        let o = r.run()
        #expect(o.exit == 0)
        #expect(r.pressed == ["Got it"])
        #expect(r.turnsTaken == 2)
    }

    @Test
    func twoBadAnswersInARowAreStuck() {
        let r = Rig()
        r.turns = [L.Turn(move: .bad, calls: 1), L.Turn(move: .bad, calls: 1), Self.press("Got it", calls: 1)]
        let o = r.run()
        #expect(o.exit == 16)
        #expect(o.reason == "generic_stuck")
        #expect(o.detail == "bad_answers")
        #expect(r.pressed.isEmpty)
        #expect(r.turnsTaken == 2)
    }

    @Test
    func badAnswersMustBeInARow() {
        let r = Rig()
        r.turns = [L.Turn(move: .bad, calls: 1), Self.press("Next", calls: 1), L.Turn(move: .bad, calls: 1),
                   Self.press("Got it", calls: 1)]
        r.readbacks = [.notYet("not_recognized"), .reached("audio_joined")]
        let o = r.run()
        #expect(o.exit == 0)
        #expect(r.pressed == ["Next", "Got it"])
    }

    @Test
    func badAnswersCountTowardTheSixteenCalls() {
        let r = Rig()
        // bad, press, bad, press ... each one call: 16 calls end it before a 9th press could be reached.
        r.turns = (1...20).flatMap { _ in [L.Turn(move: .bad, calls: 1), Self.press("Next", calls: 1)] }
        let o = r.run(L.Limits(presses: 99, wall: 999, calls: 16))
        #expect(o.exit == 16)
        #expect(r.turnsTaken == 16)
        #expect(r.pressed.count == 8)
    }

    @Test
    func aStuckTurnEndsWithItsDetail() {
        for detail in ["no_ax_controls", "ambiguous_target"] {
            let r = Rig()
            r.turns = [L.Turn(move: .stuck(detail), calls: 0)]
            let o = r.run()
            #expect(o.exit == 16, Comment(rawValue: detail))
            #expect(o.reason == "generic_stuck", Comment(rawValue: detail))
            #expect(o.detail == detail, Comment(rawValue: detail))
            #expect(r.pressed.isEmpty, Comment(rawValue: detail))
        }
    }

    @Test
    func aTargetMissingOrDoubledAtPressTimeIsStuckNotRetried() {
        let r = Rig()
        r.ambiguous = true
        r.turns = [Self.press("Got it"), Self.press("Got it")]
        let o = r.run()
        #expect(o.exit == 16)
        #expect(o.detail == "ambiguous_target")
        #expect(r.pressed.isEmpty)
        #expect(r.turnsTaken == 1)
        #expect(o.steps.last?.pressed == nil)
    }

    @Test
    func exitNumbersAreTheRuledOnes() {
        #expect(L.Exit.cleared.rawValue == 0)
        #expect(L.Exit.stuck.rawValue == 16)
        #expect(L.Exit.needsPerson.rawValue == 17)
        #expect(L.Exit.needsText.rawValue == 18)
        #expect(L.Exit.neverDo.rawValue == 19)
        #expect(L.Limits() == L.Limits(presses: 4, wall: 60, calls: 16))
    }

    // MARK: Quill event-a71fdd0d (b) one token per call, (c) a caller's own never-do

    @Test
    func theTokenIsSpentOnceJustBeforeTheFirstPress() {
        let r = Rig()
        r.turns = [Self.press("Got it"), Self.press("OK")]
        r.readbacks = [.notYet("preflight"), .reached("recognized")]
        var spentAt: [Int] = []
        var h = r.hands()
        h.spend = { spentAt.append(r.pressed.count); return true }
        let o = L.run(bound: Self.zoom, hands: h)
        #expect(o.exit == 0)
        #expect(spentAt == [0])
        #expect(o.spent)
    }

    @Test
    func aUsedTokenStopsTheLoopBeforeAnyPress() {
        let r = Rig()
        r.turns = [Self.press("Got it")]
        var h = r.hands()
        h.spend = { false }
        let o = L.run(bound: Self.zoom, hands: h)
        #expect(o.exit == HeadlessClick.Exit.pageChanged.rawValue)
        #expect(o.reason == "token_used")
        #expect(r.pressed.isEmpty)
        #expect(o.steps.map(\.pressed) == [nil])
        #expect(!o.spent)
    }

    @Test
    func noPressNoSpend() {
        let r = Rig()
        r.turns = [L.Turn(move: .giveUp, calls: 1)]
        var spends = 0
        var h = r.hands()
        h.spend = { spends += 1; return true }
        let o = L.run(bound: Self.zoom, hands: h)
        #expect(o.exit == 16)
        #expect(spends == 0 && !o.spent)
    }

    @Test(arguments: ["Join without Video", "Join Audio", "Join with Computer Audio"])
    func recoversJoinRefusalIsNineteenWithNothingPressedOrSpent(_ label: String) {
        let r = Rig()
        r.turns = [Self.press(label)]
        var spends = 0
        var h = r.hands()
        h.spend = { spends += 1; return true }
        h.refuse = HeadlessEnsure.joins
        let o = L.run(bound: Self.zoom, hands: h)
        #expect(o.exit == 19)
        #expect(o.reason == "never_do_refused")
        #expect(r.pressed.isEmpty && spends == 0)
    }

    @Test
    func withoutARefusalJoinIsAnOrdinaryPress() {
        let r = Rig()
        r.turns = [Self.press("Join without Video")]
        r.readbacks = [.reached("recognized")]
        let o = r.run()
        #expect(o.exit == 0)
        #expect(r.pressed == ["Join without Video"])
    }
}
