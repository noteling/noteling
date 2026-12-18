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

    @Test func theUserEndingTheHoldKeepsItEndedUntilControlEnds() {
        var h = BubbleHold()
        _ = h.begin(visible: true)
        let ended = h.endForUser()
        let reheld = h.begin(visible: true)
        let now = h.requestShow()
        #expect(ended && !h.isHeld && h.endedByUser)
        #expect(!reheld && !h.isHeld, "no hold again within the same run")
        #expect(now, "a reply shows at once once the person has the bubble")
        let back = h.end()
        #expect(!back && !h.endedByUser, "control's end shows nothing more and clears the mark")
        let nextRun = h.begin(visible: true)
        #expect(nextRun && h.isHeld, "the next run holds again")
    }

    @Test func aHideDuringTheHoldSticks() {
        var h = BubbleHold()
        _ = h.begin(visible: true)
        h.requestHide()
        let back = h.end()
        #expect(!back)
    }

    @Test func aHideAfterAShowRequestStillSticks() {
        var h = BubbleHold()
        _ = h.begin(visible: false)
        _ = h.requestShow()
        h.requestHide()
        let back = h.end()
        #expect(!back)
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

    @MainActor @Test func menuShowDuringTheHoldShowsItNowAndTheHoldStaysEnded() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        p.holdForControl()
        #expect(!p.isVisible)
        p.endControlHoldForUser()        // what menu Show and Chat do first
        p.orderFrontRegardless()         // then they show it the usual way
        #expect(p.isVisible && !p.hold.isHeld)
        p.holdForControl()               // a second begin in the same run
        #expect(p.isVisible && !p.hold.isHeld, "the hold does not come back within the run")
    }

    @MainActor @Test func aHideDuringTheHoldStaysHiddenAfterRelease() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        p.holdForControl()
        p.orderFrontRegardless()   // a reply arrives
        p.orderOut(nil)            // then the person hides it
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

    /// Menu Show mid-run: the bubble stays up through the rest of the run and its end; the next run holds again.
    @MainActor @Test func aUserEndedHoldStaysEndedUntilControlEndsThenTheNextRunHolds() {
        let p = offscreenPanel(visible: true)
        defer { p.orderOut(nil) }
        let c = backgroundSession(p)
        p.endControlHoldForUser()
        p.orderFrontRegardless()
        c.holdBubble?(true)        // nothing re-holds it within the run
        #expect(p.isVisible)
        c.end()
        #expect(p.isVisible && !p.hold.endedByUser)
        p.holdForControl()         // the next run
        #expect(!p.isVisible && p.hold.isHeld)
        p.releaseControlHold()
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
