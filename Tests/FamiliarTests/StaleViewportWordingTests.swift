import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// The stale-viewport refusal must not blame the person for a change they didn't make. A page whose title changes
/// by itself (an unread counter, an "Edited" marker, a form echoing what was typed) marks the view stale too, so the
/// text can't say the user scrolled or resized the window. Only the wording is under test: the refusal still happens.
@Suite
@MainActor
struct StaleViewportWordingTests {
    @Test
    func titleOnlyChangeRefusesWithoutClaimingTheUserScrolledOrResized() async {
        let fixture = Fixture()
        fixture.ladder.viewportDirty = false

        fixture.control.targetEvent(.titleChanged("Inbox (3)"))
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])

        let text = result.content as? String ?? ""
        #expect(fixture.ladder.viewportDirty, "a title change still marks the view stale")
        #expect(text.contains("Take a new screenshot before clicking"), "the refusal itself is unchanged")
        #expect(!text.contains("scrolled"), "the person didn't scroll: \(text)")
        #expect(!text.contains("resized"), "the person didn't resize: \(text)")
        #expect(!text.contains("the user"), "don't attribute the change to the person: \(text)")
    }

    @Test
    func resizeStillRefusesWithTheSameNeutralText() async {
        let fixture = Fixture()
        fixture.ladder.viewportDirty = false

        fixture.control.targetEvent(.resized)
        let result = await fixture.control.perform("left_click", ["coordinate": [100, 100]])

        let text = result.content as? String ?? ""
        #expect(fixture.ladder.viewportDirty)
        #expect(text == "Not done: the window changed since your last screenshot. Take a new screenshot before clicking by coordinates.")
    }

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let control: ComputerController

        init() {
            let element = AXUIElementCreateApplication(-23457)
            let target = TargetWindow(pid: -23457, bundleID: "test.wording", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            control.dispatchEvent = { _ in Issue.record("Unexpected native input") }
        }
    }
}
