import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// #443: with asking first off nobody is asked, so nothing the model reads or the person sees may say they approved it.
/// With it on, a real yes keeps the text it had. Every case goes through the controller's own setting, not a stand-in.
@Suite @MainActor struct AskedWordingTests {
    enum Way: CaseIterable { case press, key }

    static let approved = "The user approved pressing this exact control, “Send”, once in the background task screen. That approval was consumed by this press."
    static let notAsked = "“Send” was pressed once without asking. The user was not asked, because asking first is turned off in Settings. Don't say they approved it."

    // MARK: a press or a key

    @Test(arguments: Way.allCases)
    func offSaysNobodyWasAskedAndKeepsTheResult(way: Way) async {
        let cases: [(Verdict, String)] = [
            (.confirmed("the page changed"), "OK — verified a change: the page changed."),
            (.unverifiable("no reading"), "Its outcome is not fully verified (no reading). Inspect the window to check the result; do not press again."),
            (.noEffect("same"), "No change was detected. Inspect the window before deciding what to do next; do not press again."),
        ]
        for (verdict, end) in cases {
            let f = Fixture(asksFirst: false)
            f.verdict = verdict
            let result = await f.act(way)
            #expect(f.pressed == 1 && f.questions == 0)
            #expect(result == "\(Self.notAsked) \(end)")
        }
    }

    @Test(arguments: Way.allCases)
    func onKeepsTheTextAfterARealYes(way: Way) async {
        let cases: [(Verdict, String)] = [
            (.confirmed("the page changed"), "OK — pressed once and verified a change: the page changed."),
            (.unverifiable("no reading"), "One approved press was attempted, but its outcome is not fully verified (no reading). Inspect the window to check the result; do not press again using this approval."),
            (.noEffect("same"), "One approved press was attempted, but no change was detected. Inspect the window before deciding what to do next; do not press again using this approval."),
        ]
        for (verdict, end) in cases {
            let f = Fixture(asksFirst: true)
            f.verdict = verdict
            let result = await f.act(way)
            #expect(f.pressed == 1 && f.questions == 1)
            #expect(result == "\(Self.approved) \(end)")
        }
    }

    /// The control changes at the 1st check (before the question), the 2nd (after the yes) or the 3rd (just before the press).
    @Test(arguments: Way.allCases, [1, 2, 3])
    func aControlThatChangedIsReportedWithoutAnApprovalNobodyGave(way: Way, check: Int) async {
        for asksFirst in [false, true] {
            let f = Fixture(asksFirst: asksFirst)
            f.bindingFailsAt = check
            let result = await f.act(way)
            #expect(f.pressed == 0)
            #expect(f.questions == (asksFirst && check > 1 ? 1 : 0))
            #expect(result == (asksFirst && check > 1
                ? "Not pressed: the target window or control changed while waiting for approval. Inspect it again before requesting a new approval."
                : "Not pressed: the target window or control changed before it could be pressed. Inspect it again before pressing it."))
        }
    }

    // MARK: send_message

    @Test func aMessageSentWithoutAskingSaysSo() async {
        let f = Fixture(asksFirst: false)
        let result = await f.send()
        #expect(f.sent == 1 && f.questions == 0)
        #expect(result == "Return was pressed once for the checked draft, without asking. The user was not asked, because asking first is turned off in Settings. Don't say they approved it. Delivery is not yet verified; inspect the conversation and do not automatically repeat the send.")
        #expect(f.captions == ["Sending the message"])
    }

    @Test func aMessageSentAfterAYesKeepsItsText() async {
        let f = Fixture(asksFirst: true)
        let result = await f.send()
        #expect(f.sent == 1 && f.questions == 1)
        #expect(result == "Return was pressed once for the approved draft. Delivery is not yet verified; inspect the conversation and do not automatically repeat the send.")
        #expect(f.captions == ["Sending the approved message"])
    }

    enum Unsent: CaseIterable { case changed, windowNotReady, busy, loanLostFocus }

    @Test(arguments: Unsent.allCases)
    func aMessageThatWasNotSentMentionsAnApprovalOnlyAfterAYes(why: Unsent) async {
        for asksFirst in [false, true] {
            let f = Fixture(asksFirst: asksFirst, loan: why == .loanLostFocus)
            switch why {
            case .changed: f.draftReadsBeforeChange = 1
            case .windowNotReady: f.ladder.makeMainForTyping = { _ in false }
            case .busy: f.ladder.clearOverride = { false }
            case .loanLostFocus: break   // the made-up app is never the one in front
            }
            let result = await f.send()
            #expect(f.sent == 0)
            #expect(f.questions == (asksFirst ? 1 : 0))
            #expect(result.lowercased().contains("approv") == asksFirst, "\(why): \(result)")
            let expected = switch why {
            case .changed: "changed"
            case .windowNotReady: "cannot receive a background Return"
            case .busy: "input is busy"
            case .loanLostFocus: "no longer has input focus"
            }
            #expect(result.contains(expected), "\(why): \(result)")
        }
    }

    /// The tool's description is the same with either setting, so it may not promise that the person is always asked.
    @Test func theSendToolDoesNotPromiseAnApproval() throws {
        let text = try #require(ComputerController.sendMessageDefinition["description"] as? String)
        #expect(text.contains("if the user wants to be asked first, it shows them for one-action approval"))
    }

    // MARK: the mouse on loan

    /// Only the text: a loan that starts puts monitors on the person's real mouse and keys, so no test starts one.
    @Test func aBorrowedMouseIsHandedOverOnlyAfterAYes() {
        let rest = "The task's window was brought to the front. Clicks and keys go only to that window. Take a screenshot first: coordinates are now pixels of the whole display. Do the foreground part in one go, then call give_the_mouse_back."
        #expect(ComputerController.mouseBorrowed(asked: true).content as? String == "The user handed you the mouse. \(rest)")
        #expect(ComputerController.mouseBorrowed(asked: false).content as? String
            == "You borrowed the mouse without asking. The user was not asked, because asking first is turned off in Settings. Don't say they agreed to it. \(rest)")
    }

    enum NoLoan: CaseIterable { case saidNo, windowChanged, noTaskScreen }

    /// Through the real call. "The user said not now" was also the answer when they had said yes or were never asked.
    @Test(arguments: NoLoan.allCases)
    func withoutTheMouseNothingClaimsWhatTheUserSaid(why: NoLoan) async {
        let f = Fixture(asksFirst: true)
        if why == .noTaskScreen { f.control.peek = nil }
        var result: ToolResult?
        let task = Task { result = await f.control.askForMouse(["reason": "a drag"]) }
        if why != .noTaskScreen {
            for _ in 0..<2_000 where f.feed.onGoAhead == nil { await Task.yield() }
            #expect(f.feed.onGoAhead != nil && f.feed.onNotNow != nil)
            if why == .windowChanged {
                f.ladder.target = f.otherWindow
                f.feed.onGoAhead?()
            } else {
                f.feed.onNotNow?()
            }
        }
        await task.value
        #expect(!f.control.grantActive)
        #expect(result?.isError == true)
        #expect(result?.content as? String == "You didn't get the mouse. Do what you can in the background, or stop and say what is left to do by hand.")
        f.control.end()
    }

    @MainActor private final class Fixture {
        let control: ComputerController
        let ladder: ActionLadder
        let feed = PeekFeed()
        let element = AXUIElementCreateApplication(-23491)
        var verdict: Verdict = .confirmed("changed")
        var bindingFailsAt: Int?
        var draftReadsBeforeChange = Int.max
        var pressed = 0, sent = 0, questions = 0
        var captions: [String] = []
        private var bindingChecks = 0, draftReads = 0
        private let draft: KeyboardMessageDraft
        let otherWindow: TargetWindow

        init(asksFirst: Bool, loan: Bool = false) {
            let window = AXUIElementCreateApplication(-23490)
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            let target = TargetWindow(pid: -23490, bundleID: "test.asked", appName: "Fixture", cgWindowID: 14,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: frame, title: "Conversation")
            otherWindow = TargetWindow(pid: -23490, bundleID: "test.asked", appName: "Fixture", cgWindowID: 15,
                                       axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                       scWindow: nil, frameCG: frame, title: "Another")
            draft = KeyboardMessageDraft(pid: target.pid, windowID: target.cgWindowID, window: window, field: window,
                                         windowTitle: target.title, windowFrame: frame, role: "AXTextArea",
                                         context: ["Message to Avery"], text: "Hello")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            control = ComputerController(backgroundSession: ladder, mouseGranted: loan)
            control.loanFront = .taskInFront
            control.asksFirst = asksFirst
            control.peek = feed
            control.readMessageDraft = { [unowned self] _ in
                draftReads += 1
                var now = draft
                if draftReads > draftReadsBeforeChange { now.text += " changed" }
                return now
            }
            let info = IrreversibleGuard.ElementInfo(role: "AXButton", title: "Send")
            ladder.refreshWindow = { _ in true }
            ladder.makeMainForTyping = { _ in true }
            ladder.clearOverride = { true }
            ladder.readPressInfo = { _ in info }
            ladder.readTypingFocus = { [unowned self] in ActionLadder.TypingFocus(element: element, info: info, belongsToTarget: true) }
            ladder.approvalBindingOverride = { [unowned self] _ in
                bindingChecks += 1
                return bindingChecks != bindingFailsAt
            }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.verifyOverride = { [unowned self] _ in verdict }
            ladder.performPress = { [unowned self] _ in pressed += 1 }
            ladder.postKey = { [unowned self] _, _, _ in pressed += 1 }
            ladder.postMessageReturn = { [unowned self] _ in sent += 1 }
            ladder.caption = { [unowned self] in captions.append($0) }
        }

        func act(_ way: Way) async -> String {
            await answering { [ladder, element] in
                switch way {
                case .press: await ladder.pressElement(element)
                case .key: await ladder.run("key", ["text": "Return"])
                }
            }
        }

        func send() async -> String {
            await answering { [control] in await control.sendMessage(["recipient": "Avery", "message": "Hello"]) }
        }

        /// Runs the action and says yes to the question, if one is asked.
        private func answering(_ action: @escaping @MainActor () async -> ToolResult) async -> String {
            var result: ToolResult?
            let task = Task { result = await action() }
            for _ in 0..<2_000 where result == nil {
                if let yes = feed.onGoAhead { questions += 1; yes() }
                await Task.yield()
            }
            await task.value
            control.end()
            return result?.content as? String ?? ""
        }
    }
}
