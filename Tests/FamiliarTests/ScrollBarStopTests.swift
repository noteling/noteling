import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// When a scroll does nothing, the scroll bar is moved instead, but not once the task has stopped (#478).
@MainActor
struct ScrollBarStopTests {
    @Test(arguments: ["person stops it", "request cancelled", "task ends"], ["while the scroll is checked", "at the look before the bar"])
    func aStoppedTaskLeavesTheScrollBar(_ how: String, _ when: String) async {
        let f = Fixture()
        var scroll: Task<ToolResult, Never>?
        f.onMoment = { [unowned f] in
            guard $0 == when else { return }
            switch how {
            case "person stops it": f.control.stop(reason: "you stopped it")
            case "request cancelled": scroll?.cancel()
            default: f.control.end()
            }
        }
        scroll = Task { @MainActor in await f.scroll("down") }
        let r = await scroll!.value
        #expect(f.scrolls == 1 && f.moved.isEmpty)
        #expect(r.isError && (r.content as? String) == "Stopped.")
    }

    @Test(arguments: [("down", true, 0.65), ("up", true, 0.35), ("right", false, 0.65), ("left", false, 0.35)])
    func aScrollThatDoesNothingMovesTheBar(_ direction: String, _ vertical: Bool, _ to: Double) async {
        let f = Fixture()
        let r = await f.scroll(direction)
        #expect(f.scrolls == 1 && f.asked == [vertical])
        #expect(f.moved.count == 1 && abs((f.moved.first ?? 0) - to) < 0.0001)
        #expect(!r.isError && (r.content as? String) == "OK")
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder, control: ComputerController
        var scrolls = 0, looks = 0, asked: [Bool] = [], moved: [Double] = []
        var onMoment: ((String) -> Void)?

        init() {
            let app = AXUIElementCreateApplication(-23478)
            let target = TargetWindow(pid: -23478, bundleID: "test.scrollbar", appName: "Fixture", cgWindowID: 0,
                                      axApp: app, axWindow: app, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            ladder.refreshWindow = { _ in true }
            ladder.clearOverride = { true }
            ladder.postScroll = { [unowned self] _ in scrolls += 1 }
            ladder.takeSnapshot = { [unowned self] in
                looks += 1
                if looks == 2 { onMoment?("at the look before the bar") }
                return AXSnapshot()
            }
            ladder.verifyOverride = { [unowned self] _ in
                guard moved.isEmpty else { return .confirmed("moved") }
                onMoment?("while the scroll is checked")
                return .noEffect("nothing moved")
            }
            ladder.readScrollBar = { [unowned self] _, vertical in asked.append(vertical); return (AXUIElementCreateApplication(-23479), 0.5) }
            ladder.moveScrollBar = { [unowned self] _, value in moved.append(value) }
        }

        func scroll(_ direction: String) async -> ToolResult {
            await control.perform("scroll", ["coordinate": [100, 100], "scroll_direction": direction, "scroll_amount": 3])
        }
    }
}
