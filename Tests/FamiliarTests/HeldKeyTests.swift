import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// hold_key in the background (#496): the key comes up once, as soon as the task stops.
@MainActor
struct HeldKeyTests {
    @Test(arguments: ["person stops it", "request cancelled", "task ends"])
    func aHeldKeyComesUpOnceWhenTheTaskStops(_ how: String) async {
        let f = Fixture()
        var held: Task<ToolResult, Never>?
        f.onPause = { [unowned f] in
            guard f.seconds == 2 else { return }
            switch how {
            case "person stops it": f.control.stop(reason: "you stopped it")
            case "request cancelled": held?.cancel()
            default: f.control.end()
            }
        }
        held = Task { @MainActor in await f.control.perform("hold_key", ["text": "shift+Down", "duration": 30]) }
        let r = await held!.value
        #expect(f.sent == [Half(down: true, at: 0), Half(down: false, at: 2)], "the rest of the 30 s isn't waited out")
        #expect(r.isError && (r.content as? String) == "Stopped.")
        f.control.end()
        #expect(f.sent.count == 2)
    }

    /// On a clock of its own, a second per pause: on a busy Mac a hold that is too short would look long enough.
    @Test(arguments: [0, 1, 30])
    func aHoldThatIsNotCutShortKeepsItsTime(_ seconds: Int) async {
        let f = Fixture()
        let r = await f.control.perform("hold_key", ["text": "shift+Down", "duration": seconds])
        #expect(f.sent == [Half(down: true, at: 0), Half(down: false, at: seconds)])
        #expect(!r.isError && (r.content as? String) == "OK")
    }

    private struct Half: Equatable {
        var code: CGKeyCode = 125
        var shift = true
        var pid: pid_t = -23496
        let down: Bool, at: Int
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder, control: ComputerController
        var sent: [Half] = [], seconds = 0
        var onPause: (() -> Void)?

        init() {
            let app = AXUIElementCreateApplication(-23496)
            let target = TargetWindow(pid: -23496, bundleID: "test.heldkey", appName: "Fixture", cgWindowID: 0,
                                      axApp: app, axWindow: app, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            ladder.refreshWindow = { _ in true }
            ladder.makeMainForTyping = { _ in true }
            ladder.readTypingFocus = { nil }
            ladder.readDefaultButton = { nil }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.idleNow = { [unowned self] in Date(timeIntervalSince1970: Double(seconds)) }
            ladder.idlePause = { [unowned self] in seconds += 1; onPause?(); await Task.yield() }
            ladder.postHeldKey = { [unowned self] pid, code, flags, down in
                sent.append(Half(code: code, shift: flags.contains(.maskShift), pid: pid, down: down, at: seconds))
            }
        }
    }
}
