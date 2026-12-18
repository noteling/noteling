import AppKit
import FamiliarContracts
import Testing
@testable import Familiar

/// Title-dirty (Quill ruling event-bfd1c196, options 1 + 3): a window whose only change since the model's last look is
/// its title (an unread counter, an "Edited" marker, a form echoing each keystroke) no longer refuses every click by
/// coordinates outright. The click gets one re-look: a capture of the target window kept in memory, compared with the
/// last screenshot in a generous region around the point. Unchanged there: the click goes on. Anything else fails
/// closed with the same refusal as before: a failed capture, a different size, a change in the region, any reason
/// besides the title, or a change that arrives during the re-look. The log line holds reason names only.
@Suite
@MainActor
struct TitleDirtyRecheckTests {
    static let refusal = "Take a new screenshot before clicking"

    /// A white window image with black squares at these pixel rects.
    nonisolated static func image(_ w: Int = 640, _ h: Int = 480, black: [CGRect] = []) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        // CGContext's origin is bottom-left; the rects are given top-left like the capture's pixels.
        for r in black { ctx.fill(CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height)) }
        return ctx.makeImage()!
    }

    @MainActor
    final class Fixture {
        let ladder: ActionLadder
        let control: ComputerController
        /// What each capture returns, in order; nil is a failed capture.
        var shots: [CGImage?] = []
        var captures = 0
        var logged: [String] = []
        var duringCapture: (() -> Void)?
        /// Where the next captures say the window is, and at what scale.
        var origin = CGPoint.zero
        var scale: CGFloat = 1

        init() {
            let element = AXUIElementCreateApplication(-23458)
            let target = TargetWindow(pid: -23458, bundleID: "test.titledirty", appName: "Fixture", cgWindowID: 0,
                                      axApp: element, axWindow: element, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            control.dispatchEvent = { _ in Issue.record("Unexpected native input") }
            let screen = NSScreen.screens.first ?? NSScreen.main!
            ladder.captureOverride = { [unowned self] in
                self.captures += 1
                self.duringCapture?()
                guard !self.shots.isEmpty, let img = self.shots.removeFirst() else { return nil }
                return RawCapture(image: img, screen: screen, pixelsPerPoint: self.scale,
                                  frame: CGRect(origin: self.origin, size: CGSize(width: CGFloat(img.width) / self.scale, height: CGFloat(img.height) / self.scale)))
            }
            ladder.recheckLog = { [unowned self] in self.logged.append($0) }
        }

        /// The model's look: one screenshot of `img`, then the view is fresh.
        func look(_ img: CGImage = TitleDirtyRecheckTests.image()) async {
            shots = [img]
            _ = await ladder.screenshot()
            #expect(!ladder.viewportDirty)
        }

        func click(_ x: Int = 100, _ y: Int = 100) async -> String {
            let r = await control.perform("left_click", ["coordinate": [x, y]])
            return r.content as? String ?? ""
        }
    }

    // MARK: - Fail-first: on main every one of these refused (title-only marked the view stale with no re-look)

    @Test func aTitleOnlyChangeWithTheRegionUnchangedLetsTheClickGoOn() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("Inbox (3)"))
        f.shots = [Self.image()]
        let text = await f.click()
        #expect(!text.contains(Self.refusal), "\(text)")
        #expect(text.contains("needs_foreground"), "went on to the click rungs: \(text)")
        #expect(f.captures == 2, "the look, then exactly one re-look")
        #expect(f.logged == ["stale view: title re-check unchanged"])
    }

    @Test func aChangeFarFromThePointDoesNotStopTheClick() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("Draft — Edited"))
        f.shots = [Self.image(black: [CGRect(x: 520, y: 380, width: 60, height: 60)])]
        let text = await f.click(100, 100)
        #expect(!text.contains(Self.refusal), "\(text)")
    }

    // MARK: - Fails closed

    @Test func aSmallChangeInsideTheRegionRefuses() async {
        // 10x10 pixels near the point: 100 of the region's 57600, above the 0.1% threshold.
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("Inbox (4)"))
        f.shots = [Self.image(black: [CGRect(x: 150, y: 150, width: 10, height: 10)])]
        let text = await f.click(100, 100)
        #expect(text.contains(Self.refusal))
        #expect(f.ladder.viewportDirty)
        #expect(f.logged == ["stale view: title re-check region_changed"])
    }

    @Test func atScaleTwoATenByTenPointChangeRefuses() async {
        // Quill r1 (PR #373): the per-mille count is in pixels, so at 2x the region is 480x480 px and the limit 230 px.
        // A 10x10 pt change is 20x20 = 400 px there: refused. The same image unchanged still passes at 2x.
        let f = Fixture()
        f.scale = 2
        await f.look(Self.image(1280, 960))
        f.control.targetEvent(.titleChanged("Inbox (5)"))
        f.shots = [Self.image(1280, 960, black: [CGRect(x: 300, y: 300, width: 20, height: 20)])]
        let text = await f.click(100, 100)
        #expect(text.contains(Self.refusal), "\(text)")
        #expect(f.logged == ["stale view: title re-check region_changed"])

        let g = Fixture()
        g.scale = 2
        await g.look(Self.image(1280, 960))
        g.control.targetEvent(.titleChanged("Inbox (5)"))
        g.shots = [Self.image(1280, 960)]
        #expect(!(await g.click(100, 100)).contains(Self.refusal))
        #expect(g.logged == ["stale view: title re-check unchanged"])
    }

    @Test func aFailedCaptureRefuses() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("x"))
        f.shots = [nil]
        #expect(await f.click().contains(Self.refusal))
        #expect(f.logged == ["stale view: title re-check capture_failed"])
    }

    @Test func aDifferentSizeRefuses() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("x"))
        f.shots = [Self.image(600, 480)]
        #expect(await f.click().contains(Self.refusal))
        #expect(f.logged == ["stale view: title re-check size_changed"])
    }

    @Test func anyOtherReasonRefusesWithNoCapture() async {
        for other in [TargetEvent.resized, .sheetCreated, .windowCreated, .minimized, .deminiaturized] {
            let f = Fixture()
            await f.look()
            f.control.targetEvent(.titleChanged("x"))
            f.control.targetEvent(other)
            f.shots = [Self.image()]
            // A new sheet or window first comes back as its own notice (unchanged); the click after it is refused.
            var text = await f.click()
            if other == .sheetCreated || other == .windowCreated { text = await f.click() }
            #expect(text.contains(Self.refusal), "\(other): \(text)")
            #expect(f.captures == 1, "no re-look for \(other)")
            #expect(f.logged.count == 1 && f.logged[0].hasPrefix("stale view: refused ") && f.logged[0].contains("title"))
        }
    }

    @Test func humanInputWithTheTitleRefusesWithNoCapture() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("x"))
        f.control.personTouchedTarget()
        #expect(await f.click().contains(Self.refusal))
        #expect(f.captures == 1)
        #expect(f.logged == ["stale view: refused input,title"])
    }

    @Test func aWindowThatMovedOrChangedScaleRefuses() async {
        for change in ["moved", "scale"] {
            let f = Fixture()
            await f.look()
            f.control.targetEvent(.titleChanged("x"))
            if change == "moved" { f.origin = CGPoint(x: 40, y: 0); f.shots = [Self.image()] }
            else { f.scale = 2; f.shots = [Self.image(1280, 960)] }
            // Moved: the same pixels, yet the point is no longer where the model saw it. Refused either way.
            #expect(await f.click().contains(Self.refusal), "\(change)")
            #expect(f.logged == ["stale view: title re-check size_changed"], "\(change)")
        }
    }

    @Test func noScreenshotYetRefusesWithNoCapture() async {
        let f = Fixture()
        f.ladder.viewportDirty = false
        f.control.targetEvent(.titleChanged("x"))
        #expect(await f.click().contains(Self.refusal))
        #expect(f.captures == 0)
        #expect(f.logged == ["stale view: title re-check no_baseline"])
    }

    @Test func aChangeDuringTheReLookRefuses() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("x"))
        f.shots = [Self.image()]
        f.duringCapture = { f.control.targetEvent(.resized) }
        #expect(await f.click().contains(Self.refusal))
        #expect(f.logged == ["stale view: title re-check changed_during_recheck"])
    }

    @Test func eachClickGetsAtMostOneReLookAndTheViewStaysStale() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("x"))
        f.shots = [Self.image(), Self.image()]
        _ = await f.click()
        #expect(f.captures == 2)
        #expect(f.ladder.viewportDirty, "one region unchanged is not a fresh look")
        _ = await f.click(300, 200)
        #expect(f.captures == 3)
        // A real look clears it; then no re-look at all.
        await f.look()
        _ = await f.click()
        #expect(f.captures == 4)
    }

    @Test func theLogNeverHoldsTheTitleOrPixels() async {
        let f = Fixture()
        await f.look()
        f.control.targetEvent(.titleChanged("Secret project — Inbox (12)"))
        f.shots = [Self.image(black: [CGRect(x: 100, y: 100, width: 30, height: 30)])]
        _ = await f.click()
        f.control.targetEvent(.resized)
        _ = await f.click()
        #expect(f.logged.count == 2)
        for line in f.logged { #expect(!line.contains("Secret") && !line.contains("Inbox") && !line.contains("12")) }
    }

    // MARK: - The compare

    @Test func theThresholdIsAtMostOneInAThousandPixelsOfTheRegion() {
        let a = Self.image()
        // Region around (320, 240): 240x240 = 57600 pixels; 57 changed pass, 58 refuse.
        let fiftySeven = Self.image(black: [CGRect(x: 300, y: 200, width: 57, height: 1)])
        let fiftyEight = Self.image(black: [CGRect(x: 300, y: 200, width: 58, height: 1)])
        #expect(TitleRecheck.compare(a, fiftySeven, centerPx: CGPoint(x: 320, y: 240), halfSidePx: 120) == .unchanged)
        #expect(TitleRecheck.compare(a, fiftyEight, centerPx: CGPoint(x: 320, y: 240), halfSidePx: 120) == .regionChanged)
        #expect(TitleRecheck.compare(a, Self.image(320, 240), centerPx: CGPoint(x: 10, y: 10), halfSidePx: 120) == .sizeChanged)
    }

    @Test func aRegionAtTheEdgeIsClippedNotRefused() {
        let a = Self.image()
        #expect(TitleRecheck.compare(a, Self.image(), centerPx: CGPoint(x: 2, y: 478), halfSidePx: 120) == .unchanged)
        #expect(TitleRecheck.compare(a, Self.image(black: [CGRect(x: 0, y: 470, width: 10, height: 10)]),
                                     centerPx: CGPoint(x: 2, y: 478), halfSidePx: 120) == .regionChanged)
    }
}
