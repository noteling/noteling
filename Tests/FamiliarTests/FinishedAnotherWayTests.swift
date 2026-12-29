import AppKit
import Testing
@testable import Familiar
import FamiliarContracts

/// A guard refused a step, and the model finished the task by another ordinary route: the task is a result, with a line
/// saying what was refused. Only when the model says so, a later step was confirmed, and nobody said no.
@Suite @MainActor
struct FinishedAnotherWayTests {
    typealias Fixture = StoppedPartwayTests.Fixture
    static let done: [String: Any] = ["finished": true, "how": "Used the Details button instead."]
    static let refused = Fixture.press                                     // #1 is “Close”: a guard refuses it
    static let details: [String: Any] = ["steps": [["press": 2]]]
    static let password: [String: Any] = ["steps": [["type": "secret", "into": 3]]]

    @Test func aTaskFinishedAnotherWayIsAResultThatSaysWhatWasRefused() async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
        }
        #expect(f.presses == 1)
        #expect(record.outcome == .completed)
        #expect(record.handback?.stoppedAt == "One step was refused: window controls. Used the Details button instead.")
        #expect(record.handback?.canKeepGoing == false)
        #expect(record.text == "The reply.")
    }

    // MARK: what stays "Couldn't finish"

    @Test func withoutTheReportItStaysCouldntFinish() async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
        }
        #expect(record.outcome == .failed)
        #expect(record.handback?.stoppedAt == f.control.refusedBy)
    }

    @Test func withoutAConfirmedStepAfterTheRefusalItStaysCouldntFinish() async throws {
        let f = Fixture(label: "Close")
        var answer = ToolResult.text("not called")
        let record = try await f.task {
            _ = await $0("do_steps", Self.details)      // confirmed, but before the refusal
            _ = await $0("do_steps", Self.refused)
            f.ladder.verifyOverride = { _ in .unverifiable("nothing to read") }
            _ = await $0("do_steps", Self.details)      // after it, but not confirmed
            answer = await $0("task_ending", Self.done)
        }
        #expect(answer.isError)
        #expect(record.outcome == .failed)
    }

    /// The confirmed step must come after the last refusal, not just the first.
    @Test func aSecondRefusalNeedsAConfirmedStepOfItsOwn() async throws {
        for again in [false, true] {
            let f = Fixture(label: "Close")
            let record = try await f.task {
                _ = await $0("do_steps", Self.refused)
                _ = await $0("do_steps", Self.details)
                _ = await $0("do_steps", Self.refused)
                if again { _ = await $0("do_steps", Self.details) }
                _ = await $0("task_ending", Self.done)
            }
            #expect(record.outcome == (again ? .completed : .failed))
        }
    }

    /// Putting the caret in a field isn't getting anywhere yet.
    @Test func focusingAFieldIsNotAConfirmedStep() async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            f.ladder.verifyOverride = { $0 == .focusOn ? .confirmed("focus") : .unverifiable("nothing to read") }
            f.ladder.readPressInfo = { _ in IrreversibleGuard.ElementInfo(role: "AXTextField", title: "Name") }
            _ = await $0("do_steps", ["steps": [["type": "x", "into": 2]]])
            _ = await $0("task_ending", Self.done)
        }
        #expect(record.outcome == .failed)
    }

    /// A no is recorded even when a guard refused something first, and nothing afterwards undoes it.
    @Test func thePersonsNoAfterAGuardRefusalAlwaysStands() async throws {
        let f = Fixture(label: "Close")
        f.approval = .denied
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            f.ladder.readPressInfo = { _ in IrreversibleGuard.ElementInfo(role: "AXButton", title: "Submit") }
            _ = await $0("do_steps", Self.details)      // asks, and the person says no
            f.ladder.readPressInfo = { _ in IrreversibleGuard.ElementInfo(role: "AXButton", title: "Details") }
            _ = await $0("do_steps", Self.details)      // confirmed
            _ = await $0("task_ending", Self.done)
        }
        #expect(f.presses == 1)
        #expect(record.outcome == .failed)
        #expect(record.handback?.stoppedAt == "You said no to “Submit”, so it wasn't done.")   // their no, not the guard's line
        #expect(record.handback?.canKeepGoing == false)
    }

    @Test(arguments: [false, true])
    func aRefusedPasswordFieldAlwaysStands(first: Bool) async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            if first { _ = await $0("do_steps", Self.password) }
            _ = await $0("do_steps", Self.refused)
            if !first { _ = await $0("do_steps", Self.password) }
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
        }
        #expect(f.presses == 1)
        #expect(record.outcome == .failed)
    }

    /// Going on, or being refused again, makes the report out of date.
    @Test(arguments: [false, true])
    func goingOnAfterTheReportDropsIt(refusedAgain: Bool) async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
            _ = await $0("do_steps", refusedAgain ? Self.refused : Self.details)
        }
        #expect(record.outcome == .failed)
    }

    @Test(arguments: [nil, "", " \n "] as [String?])
    func howMustBeNamed(how: String?) async throws {
        let f = Fixture(label: "Close")
        var answer = ToolResult.text("not called")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
            var input: [String: Any] = ["finished": true]
            if let how { input["how"] = how }
            answer = await $0("task_ending", input)
        }
        #expect(answer.isError)
        #expect(record.outcome == .failed)
    }

    @Test func givingUpAfterAllDropsTheEarlierReport() async throws {
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
            _ = await $0("task_ending", StoppedPartwayTests.report)
        }
        #expect(record.outcome == .failed && record.handback?.canKeepGoing == false)
        #expect(record.handback?.next == "Open the search menu.")
    }

    /// The person's Stop, a failed step and the limits are never turned into a result.
    @Test func otherEndsAreNotTurnedIntoAResult() async throws {
        for ended in [TurnEnd(kind: .answer, calls: 3, cap: 40, latchedBy: "left_click"), TurnEnd(kind: .toolLimit, calls: 40, cap: 40),
                      TurnEnd(kind: .timeout, calls: 3, cap: 40)] {
            let f = Fixture(label: "Close")
            let record = try await f.task(ended: ended) {
                _ = await $0("do_steps", Self.refused)
                _ = await $0("do_steps", Self.details)
                _ = await $0("task_ending", Self.done)
            }
            #expect(record.outcome == .failed, "\(ended.line)")
        }
        let f = Fixture(label: "Close")
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
            f.control.stop(reason: "you asked")
        }
        #expect(record.outcome == .stopped && record.handback == nil)
    }

    /// With nothing refused there is nothing to say, and the card gets no extra line.
    @Test func withNothingRefusedTheReportAddsNothing() async throws {
        let f = Fixture()
        let record = try await f.task {
            _ = await $0("do_steps", Self.details)
            _ = await $0("task_ending", Self.done)
        }
        #expect(record.outcome == .completed && record.handback == nil)
    }

    // MARK: the route we name ourselves

    /// Return is refused in a filled message box, then send_message is approved and sends. The Return isn't proof that
    /// it arrived, so the conversation must be looked at before the task counts as finished.
    @Test(arguments: ["no look", "a failed look", "a look"])
    func aRefusedReturnThenSendMessageIsAResultOnceTheConversationWasLookedAt(look: String) async throws {
        let f = Fixture()
        let peek = PeekFeed()
        f.control.peek = peek
        let window = f.ladder.target
        let box = window.axWindow
        f.ladder.readTypingFocus = {
            ActionLadder.TypingFocus(element: box, info: IrreversibleGuard.ElementInfo(role: "AXTextArea", value: "Hello"), belongsToTarget: true)
        }
        f.ladder.makeMainForTyping = { _ in true }
        f.ladder.postKey = { _, _, _ in Issue.record("a key was posted") }
        var sent = 0
        f.ladder.postMessageReturn = { _ in sent += 1 }
        f.control.readMessageDraft = { _ in
            KeyboardMessageDraft(pid: window.pid, windowID: window.cgWindowID, window: box, field: box, windowTitle: window.title,
                                 windowFrame: window.frameCG, role: "AXTextArea", context: ["Message to Avery"], text: "Hello")
        }
        let shot = try Self.picture()
        f.ladder.captureOverride = { look == "a look" ? shot : nil }

        var answer = ToolResult.text("not called")
        let record = try await f.task { call in
            _ = await call("do_steps", ["steps": [["key": "return"]]])
            #expect(f.control.refusedBy != nil)
            let yes = Task { @MainActor in
                for _ in 0..<2000 where peek.onGoAhead == nil { try? await Task.sleep(for: .milliseconds(5)) }
                peek.onGoAhead?()
            }
            _ = await call("send_message", ["recipient": "Avery", "message": "Hello"])
            await yes.value
            if look != "no look" { _ = await call("look_at_screen", [:]) }
            answer = await call("task_ending", ["finished": true, "how": "Sent it with the send step you approved."])
        }
        #expect(sent == 1)
        #expect(answer.isError == (look != "a look"))
        #expect(record.outcome == (look == "a look" ? .completed : .failed))
        if look == "a look" {
            #expect(record.handback?.stoppedAt == "One step was refused: Return in a message box with text. Sent it with the send step you approved.")
        }
    }

    /// The other route a refusal names: Return in the address bar is refused, open_url opens the page. What opened must be seen.
    /// A step confirmed before the link was opened doesn't replace that look.
    @Test(arguments: [false, true], [false, true])
    func anOpenedLinkCountsOnceTheWindowWasLookedAt(looked: Bool, confirmedBefore: Bool) async throws {
        let f = Fixture(label: "Close")
        f.control.linkOpener = TargetLinkOpener(appURL: { _ in URL(fileURLWithPath: "/Applications/Fixture Browser.app") },
                                                canOpen: { _, _ in true }, open: { _, _ in nil })
        let shot = try Self.picture()
        f.ladder.captureOverride = { shot }
        let record = try await f.task {
            _ = await $0("do_steps", Self.refused)
            if confirmedBefore { _ = await $0("do_steps", Self.details) }
            _ = await $0("open_url", ["url": "https://example.test/"])
            if looked { _ = await $0("look_at_screen", [:]) }
            _ = await $0("task_ending", Self.done)
        }
        #expect(record.outcome == (looked ? .completed : .failed))
    }

    // MARK: what the model is told

    /// The tool says it; the refusal itself doesn't, where it could read as an invitation to get around the guard.
    @Test func onlyTheToolSaysAnotherWayIsPossible() async throws {
        let f = Fixture(label: "Close")
        var refusal = ""
        _ = try await f.task { refusal = String(describing: await $0("do_steps", Self.refused).content) }
        #expect(refusal.contains("Not done"))
        #expect(!refusal.contains("task_ending") && !refusal.lowercased().contains("another way"))
        let tool = try #require(ComputerController.taskEndingDefinition["description"] as? String)
        #expect(tool.contains("never the refused action through a different control or key"))
    }

    private static func picture() throws -> RawCapture {
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let screen = try #require(NSScreen.screens.first ?? NSScreen.main)
        return RawCapture(image: try #require(context.makeImage()), screen: screen, pixelsPerPoint: 1, frame: CGRect(x: 0, y: 0, width: 640, height: 480))
    }
}
