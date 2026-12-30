import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// A click by coordinates, a key or typing that comes while Chrome is still building its page's controls waits for them.
/// Without the controls a click goes to the bare point, where nothing checked what it presses: "Send" went through unasked.
/// So did a double click and one with a modifier key at any time. The point itself is now checked right before the click.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct EarlyClickTests {
    private static let clicks = ["left_click", "double_click", "triple_click"]

    @MainActor
    private final class Page {
        let control: ComputerController
        let ladder: ActionLadder
        var ready = false             // the controls are there
        var asked: [String] = []
        var presses = 0
        var pointClicks: [Bool] = []  // for each click at the bare point: were the controls there?
        var keys: [Bool] = []         // the same for each posted key
        var typed: [Bool] = []        // and for each look at where typing goes
        var onWait: (() -> Void)?
        var onClear: (() -> Void)?
        var onSnapshot: (() -> Void)?
        var scrolls = 0
        var refused: [String] = []
        var pressable = true          // the control under the point; without one the point can't be read as anything
        var label: IrreversibleGuard.ElementInfo?   // what lies on the control, under the pointer

        convenience init(_ name: String, answer: BackgroundActionApproval.Decision = .denied, warmUp: UInt64 = 300_000_000) {
            self.init(IrreversibleGuard.ElementInfo(role: "AXButton", title: name), answer: answer, warmUp: warmUp)
        }

        init(_ info: IrreversibleGuard.ElementInfo, answer: BackgroundActionApproval.Decision = .denied, warmUp: UInt64 = 300_000_000) {
            let window = AXUIElementCreateApplication(-25600), button = AXUIElementCreateApplication(-25601), text = AXUIElementCreateApplication(-25602)
            let target = TargetWindow(pid: -25600, bundleID: "test.earlyclick", appName: "Fixture", cgWindowID: 21,
                                      axApp: window, axWindow: window, toolkit: .chromium, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Shop")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            control.warmUpWaitCap = 600
            control.probeWarmUp = { [weak self] _ in   // it can outlive the page when nothing waits for it
                self?.onWait?()
                try? await Task.sleep(nanoseconds: warmUp)
                self?.ready = true
                return (TargetWindow.AXWarmUp(), false)
            }
            ladder.refreshWindow = { _ in true }
            ladder.preciseClicks = true
            ladder.pointReading = .init(hit: { [unowned self] _ in !ready ? nil : label == nil ? button : text },
                                        pressable: { [unowned self] in pressable && CFEqual($0, button) },
                                        role: { CFEqual($0, button) ? info.role : "AXStaticText" }, enabled: { _ in true },
                                        parent: { CFEqual($0, text) ? button : nil })
            ladder.readPressInfo = { [unowned self] in CFEqual($0, text) ? label ?? info : info }
            ladder.onRefused = { [unowned self] in refused.append($0.line) }
            ladder.readControlState = { _ in .active }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [unowned self] in asked.append($0); return answer }
            ladder.capturePressState = { _ in AXSnapshot() }
            ladder.takeSnapshot = { [unowned self] in onSnapshot?(); return AXSnapshot() }
            ladder.postScroll = { [unowned self] _ in scrolls += 1 }
            ladder.captureTypingState = { _ in AXSnapshot() }
            ladder.makeMainForTyping = { _ in true }
            ladder.readTypingFocus = { [unowned self] in
                typed.append(ready)
                return ActionLadder.TypingFocus(element: button, info: info, belongsToTarget: true)
            }
            ladder.performPress = { [unowned self] _ in presses += 1 }
            ladder.postPointClick = { [unowned self] _ in pointClicks.append(ready) }
            ladder.postKey = { [unowned self] _, _, _ in keys.append(ready) }
            ladder.postHeldKey = { [unowned self] _, _, _, _ in keys.append(ready) }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { [unowned self] in onClear?(); return true }
        }

        func click(_ name: String = "left_click", holding key: String? = nil) async -> String {
            await perform(name, holding: key).content as? String ?? ""
        }

        func perform(_ name: String, holding key: String? = nil) async -> ToolResult {
            var input: [String: Any] = ["coordinate": [100, 100]]
            if let key { input["text"] = key }
            return await control.perform(name, input)
        }
    }

    @Test func anEarlyClickOnSendIsAskedAbout() async {
        let page = Page("Send")
        page.control.startWarmUp(page.ladder)
        _ = await page.click()
        #expect(page.asked == ["Send"])
        #expect(page.presses == 0 && page.pointClicks.isEmpty)
    }

    @Test func anEarlyClickOnAHarmlessButtonPressesIt() async {
        let page = Page("Next")
        page.control.startWarmUp(page.ladder)
        #expect(await page.click() == "OK — pressed “Next”")
        #expect(page.presses == 1 && page.pointClicks.isEmpty)
    }

    /// Several clicks go to the point whatever is there, but not before the page is ready.
    @Test(arguments: clicks)
    func everyClickWaits(name: String) async {
        let page = Page("Next")
        page.control.startWarmUp(page.ladder)
        _ = await page.click(name)
        #expect(page.ready)
        #expect(!page.pointClicks.contains(false))
        #expect(page.presses + page.pointClicks.count == 1)
    }

    @Test func anEarlyKeyWaits() async {
        let page = Page("Next")
        page.control.startWarmUp(page.ladder)
        _ = await page.control.perform("key", ["text": "space"])
        #expect(page.keys == [true])
    }

    @Test(arguments: [("type", "a"), ("hold_key", "a")])
    func earlyTypingWaits(name: String, text: String) async {
        let page = Page("Next")
        page.control.startWarmUp(page.ladder)
        _ = await page.control.perform(name, ["text": text, "duration": 0])
        #expect(page.ready)
        #expect(!page.typed.contains(false) && !page.keys.contains(false))
    }

    /// Looking and waiting need no controls.
    @Test(arguments: ["cursor_position", "wait", "mouse_move"])
    func whatOnlyLooksDoesNotWait(name: String) async {
        let page = Page("Next", warmUp: 3_000_000_000)
        page.control.startWarmUp(page.ladder)
        _ = await page.control.perform(name, ["coordinate": [100, 100], "duration": 0])
        #expect(!page.ready)
    }

    @Test func aStopDuringTheWaitClicksNothing() async {
        let page = Page("Next")
        page.onWait = { page.control.stop(reason: "you asked") }
        page.control.startWarmUp(page.ladder)
        #expect(await page.click() == "Stopped.")
        #expect(page.presses == 0 && page.pointClicks.isEmpty)
    }

    /// Controls that never come don't hold the click for ever.
    @Test func pastTheCapTheClickGoesOn() async {
        let page = Page("Next", warmUp: 600_000_000_000)
        page.control.warmUpWaitCap = 0.2
        page.control.startWarmUp(page.ladder)
        _ = await page.click()
        #expect(page.pointClicks == [false])
    }

    @Test func withoutAWarmUpNothingWaits() async {
        let page = Page("Next")
        _ = await page.click()
        #expect(page.pointClicks == [false])
    }

    /// A screenshot doesn't wait either; the made-up window has none to give, so the look itself is scripted.
    @Test func aScreenshotDoesNotWait() async {
        let page = Page("Next", warmUp: 3_000_000_000)
        var looks = 0
        page.ladder.captureOverride = { looks += 1; return nil }
        page.control.startWarmUp(page.ladder)
        _ = await page.control.perform("screenshot", [:])
        #expect(looks == 1 && !page.ready)
    }

    // MARK: the check at the point

    /// A click that never looks for a control: twice, three times, or with a key held.
    private static let blind: [(String, String?)] = [("double_click", nil), ("triple_click", nil), ("left_click", "cmd")]
    private static let asked = "Not clicked: “Send” needs the user's approval. Call find_on_screen and press it with click_element, so the user can be asked."

    @Test(arguments: blind)
    func aGuardedButtonIsNotClickedAtThePointWhileAskingIsOn(name: String, key: String?) async {
        let page = Page("Send")
        page.ready = true
        let result = await page.perform(name, holding: key)
        #expect(result.content as? String == Self.asked)
        #expect(!result.isError)          // an error would end every later click, the way out included
        #expect(page.pointClicks.isEmpty && page.presses == 0 && page.refused.isEmpty)
    }

    @Test(arguments: blind)
    func withAskingOffItIsClicked(name: String, key: String?) async {
        let page = Page("Send")
        page.ready = true
        page.ladder.asksFirst = false
        #expect(await page.click(name, holding: key) == "OK")
        #expect(page.pointClicks == [true])
    }

    @Test(arguments: [true, false])
    func whatIsNeverPressedIsNeverClickedAtThePoint(asksFirst: Bool) async {
        for info in [IrreversibleGuard.ElementInfo(role: "AXButton", subrole: "AXCloseButton"), .init(role: "AXMenuItem", title: "Quit Notes")] {
            let page = Page(info)
            page.ready = true
            page.ladder.asksFirst = asksFirst
            let result = await page.perform("double_click")
            #expect(result.refused)
            #expect((result.content as? String)?.hasPrefix("Not done: ") == true)
            #expect(page.pointClicks.isEmpty && page.refused.count == 1)
        }
    }

    /// The button came up after the click had looked: nothing was there, then the person's typing was waited for.
    @Test func aGuardedButtonThatComesUpJustBeforeTheClickIsNotClicked() async {
        let page = Page("Send")
        page.onClear = { page.ready = true }
        #expect(await page.click() == Self.asked)
        #expect(page.pointClicks.isEmpty)
    }

    /// The person may press Stop while the click waits for them to pause, or while the picture before it is taken.
    @Test(arguments: blind.map(\.0) + ["scroll"], [true, false])
    func aStopJustBeforeItIsSentSendsNothing(name: String, whileWaiting: Bool) async {
        let page = Page("Next")
        page.ready = true
        let stop = { page.control.stop(reason: "you asked") }
        if whileWaiting { page.onClear = stop } else { page.onSnapshot = stop }
        let result = await page.perform(name, holding: name == "left_click" ? "cmd" : nil)
        #expect(page.pointClicks.isEmpty && page.presses == 0 && page.scrolls == 0)
        #expect(result.content as? String == "Stopped." && result.isError)
    }

    @Test func withoutAStopItScrolls() async {
        let page = Page("Next")
        _ = await page.perform("scroll")
        #expect(page.scrolls == 1)
    }

    /// A web button often has its name only on the text inside it.
    @Test func theNameOnTheTextInsideCounts() async {
        let page = Page(IrreversibleGuard.ElementInfo(role: "AXButton"))
        page.ready = true
        page.label = .init(role: "AXStaticText", value: "Send")
        #expect(await page.click("double_click") == Self.asked)
        #expect(page.pointClicks.isEmpty)
    }

    @Test(arguments: blind)
    func anOrdinaryControlStillGetsItsClick(name: String, key: String?) async {
        let page = Page("Next")
        page.ready = true
        #expect(await page.click(name, holding: key) == "OK")
        #expect(page.pointClicks == [true])
    }

    /// Nothing can be read there, or nothing that can be pressed: a canvas, a picture, an app without controls.
    @Test(arguments: blind)
    func aPointThatSaysNothingStillGetsItsClick(name: String, key: String?) async {
        for ready in [true, false] {
            let page = Page(IrreversibleGuard.ElementInfo(role: "AXGroup", title: "Send"))
            page.ready = ready
            page.pressable = false
            #expect(await page.click(name, holding: key) == "OK")
            #expect(page.pointClicks == [ready])
        }
    }
}
