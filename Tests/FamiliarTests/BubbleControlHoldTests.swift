import AppKit
import Foundation
import Testing
@testable import Familiar

/// #363: the bubble is held off screen while the background lane works, and comes back on every way control ends.
@Suite
struct BubbleControlHoldTests {

    // MARK: the state

    @Test func aBubbleOnScreenGoesOutAndComesBack() {
        var h = BubbleHold()
        let out = h.begin(visible: true)
        #expect(out && h.isHeld)
        let back = h.end()
        #expect(back && !h.isHeld)
    }

    @Test func aBubbleOffScreenStaysOffWhenNothingAskedForIt() {
        var h = BubbleHold()
        let out = h.begin(visible: false)
        let back = h.end()
        #expect(!out && !back)
    }

    @Test func aShowAskedForDuringTheHoldIsKeptForTheRelease() {
        var h = BubbleHold()
        _ = h.begin(visible: false)
        let now = h.requestShow()
        let back = h.end()
        let again = h.end()
        #expect(!now && back)
        #expect(!again, "released once")
    }

    @Test func withoutAHoldAShowGoesAheadAtOnce() {
        var h = BubbleHold()
        let now = h.requestShow()
        let back = h.end()
        #expect(now && !back)
    }

    @Test func aSecondBeginKeepsTheFirst() {
        var h = BubbleHold()
        let first = h.begin(visible: true)
        let second = h.begin(visible: false)
        let back = h.end()
        #expect(first && !second && back)
    }

    // MARK: the panel

    @MainActor private func offscreenPanel(visible: Bool) -> BubblePanel {
        let p = BubblePanel(hideFromScreenShare: true)
        p.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        if visible { p.orderFrontRegardless() }
        return p
    }

    @MainActor @Test func heldThePanelIsOutAndEveryWayOfShowingItWaits() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        #expect(p.isVisible)
        p.holdForControl()
        #expect(!p.isVisible)
        p.orderFrontRegardless()
        p.orderFront(nil)
        p.makeKeyAndOrderFront(nil)
        #expect(!p.isVisible)
        p.releaseControlHold()
        #expect(p.isVisible)
        #expect(!p.isKeyWindow, "it comes back without taking the keyboard")
    }

    @MainActor @Test func aReplyArrivingDuringTheHoldIsShownOnRelease() {
        let p = offscreenPanel(visible: false)
        defer { p.orderOut(nil) }
        p.holdForControl()
        p.orderFrontRegardless()   // what a reply or the chat opening does
        #expect(!p.isVisible)
        p.releaseControlHold()
        #expect(p.isVisible)
    }

    @MainActor @Test func aHiddenBubbleStaysHiddenAfterTheHold() {
        let p = offscreenPanel(visible: false)
        defer { p.orderOut(nil) }
        p.holdForControl()
        p.releaseControlHold()
        #expect(!p.isVisible)
    }

    // MARK: control's begin and end

    @MainActor private func target() -> TargetWindow {
        let ax = AXUIElementCreateApplication(-23461)
        return TargetWindow(pid: -23461, bundleID: "test.bubblehold", appName: "Fixture", cgWindowID: 17,
                            axApp: ax, axWindow: ax, toolkit: .appKit, backingScale: 1,
                            scWindow: nil, frameCG: CGRect(x: -9000, y: -9000, width: 400, height: 300), title: "Fixture")
    }

    @MainActor private func backgroundSession(_ p: BubblePanel) -> ComputerController {
        let c = ComputerController(backgroundSession: ActionLadder(target: target(), maxLongEdge: 800), mouseGranted: false)
        c.holdBubble = { [weak p] hold in if hold { p?.holdForControl() } else { p?.releaseControlHold() } }
        p.holdForControl()   // as beginBackground does
        return c
    }

    @MainActor @Test func beginningTheBackgroundLaneHoldsTheBubble() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        let c = ComputerController()
        c.ghostEnabled = false
        c.hudEnabled = false
        c.lane = .background
        c.target = target()
        c.holdBubble = { [weak p] hold in if hold { p?.holdForControl() } else { p?.releaseControlHold() } }
        c.begin()
        #expect(c.active)
        #expect(p.hold.isHeld)
        #expect(!p.isVisible)
        c.end()
        #expect(!p.hold.isHeld)
        #expect(p.isVisible)
    }

    @MainActor @Test func theForegroundLaneLeavesTheBubbleAsToday() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        let c = ComputerController()
        c.hudEnabled = false
        c.lane = .foreground
        c.holdBubble = { [weak p] hold in if hold { p?.holdForControl() } else { p?.releaseControlHold() } }
        c.begin()
        defer { c.end() }
        #expect(!p.hold.isHeld)
        #expect(p.isVisible)
    }

    /// Success, an error and a timeout all end through the task's cleanup, which ends control.
    @MainActor @Test func endingControlReleasesTheHold() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        let c = backgroundSession(p)
        #expect(!p.isVisible)
        c.end()
        #expect(p.isVisible)
    }

    /// Stop from the task panel, a cancel, and quitting (applicationWillTerminate stops, then ends).
    @MainActor @Test func stoppingThenEndingReleasesTheHold() {
        for reason in ["you asked", "Noteling is quitting"] {
            let p = offscreenPanel(visible: true)
            defer { p.orderOut(nil) }
            let c = backgroundSession(p)
            c.stop(reason: reason)
            #expect(!p.isVisible, "a stop alone keeps it out until the end: \(reason)")
            c.end()
            #expect(p.isVisible, "\(reason)")
        }
    }

    /// A reply asked for during the hold comes back at the end, once; a later end changes nothing.
    @MainActor @Test func aSecondEndChangesNothing() {
        let p = offscreenPanel(visible: false)
        defer { p.orderOut(nil) }
        let c = backgroundSession(p)
        p.orderFrontRegardless()
        c.end()
        #expect(p.isVisible)
        p.orderOut(nil)
        c.end()
        #expect(!p.isVisible)
    }
}
