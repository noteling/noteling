import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing
@testable import Familiar

/// #463: the picture of a window and the coordinates in it must cover the same area. The numbers are the live measurement's.
struct WindowCutTests {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 932)
    let right = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
    let left = CGRect(x: -1280, y: 100, width: 1280, height: 800)

    @Test func aSheetIsCutAtItsOwnFrame() {
        let sheet = CGRect(x: 170, y: 386, width: 420, height: 230)
        let cut = WindowCut(frame: sheet, displays: [main])
        #expect(cut?.display == 0)
        #expect(cut?.sourceRect == sheet)
    }

    @Test func onAnotherDisplayItCountsFromThatDisplaysCorner() {
        #expect(WindowCut(frame: CGRect(x: 1500, y: -100, width: 400, height: 300), displays: [main, right])?.sourceRect == CGRect(x: 60, y: 100, width: 400, height: 300))
        let cut = WindowCut(frame: CGRect(x: -1200, y: 150, width: 400, height: 300), displays: [main, right, left])
        #expect(cut?.display == 2)
        #expect(cut?.sourceRect == CGRect(x: 80, y: 50, width: 400, height: 300))
    }

    @Test func acrossTwoDisplaysTheLargerPartDecides() {
        let mostlyRight = CGRect(x: 1340, y: 100, width: 400, height: 300), mostlyMain = CGRect(x: 1140, y: 100, width: 400, height: 300)
        for (displays, r, m) in [([main, right], 1, 0), ([right, main], 0, 1)] {
            #expect(WindowCut(frame: mostlyRight, displays: displays)?.display == r)
            #expect(WindowCut(frame: mostlyMain, displays: displays)?.display == m)
        }
    }

    @Test func pastTheEdgeTheWholeWindowIsStillAskedFor() {
        let low = CGRect(x: 1310, y: 697, width: 400, height: 332)
        #expect(WindowCut(frame: low, displays: [main])?.sourceRect == low)
    }

    @Test func whereNoDisplayShowsItThereIsNothingToCut() {
        #expect(WindowCut(frame: CGRect(x: 5000, y: 0, width: 400, height: 300), displays: [main, right]) == nil)
        #expect(WindowCut(frame: CGRect(x: 1440, y: 0, width: 400, height: 300), displays: [main]) == nil)
        #expect(WindowCut(frame: main, displays: []) == nil)
    }

    @Test func aboveTheMainDisplayItCountsFromThatDisplaysCorner() {
        let above = CGRect(x: 200, y: -1080, width: 1920, height: 1080)
        let cut = WindowCut(frame: CGRect(x: 300, y: -1000, width: 400, height: 300), displays: [main, above])
        #expect(cut?.display == 1)
        #expect(cut?.sourceRect == CGRect(x: 100, y: 80, width: 400, height: 300))
    }

    // MARK: a window that isn't on screen

    @Test func theOldWayNeedsTheWholeGroupInsideTheWindow() {
        let parent = CGRect(x: 60, y: 275, width: 640, height: 452), sheet = CGRect(x: 170, y: 386, width: 420, height: 230)
        #expect(AttachedWindows.stayInside(parent, group: [parent]))
        #expect(AttachedWindows.stayInside(parent, group: [parent, sheet]))
        #expect(!AttachedWindows.stayInside(sheet, group: [sheet, parent]))
        #expect(!AttachedWindows.stayInside(parent, group: [parent, CGRect(x: 60, y: 700, width: 100, height: 100)]))
        #expect(!AttachedWindows.stayInside(parent, group: nil))    // macOS doesn't say
        #expect(!AttachedWindows.stayInside(parent, group: []))
    }

    @Test func nothingIsKnownAboutAWindowThatIsNotThere() {
        #expect(AttachedWindows.frames(with: 0xFFFF_FFF0) == nil)
        #expect(WindowPlacement.current(0xFFFF_FFF0) == nil)
    }

    /// #466: macOS answers -3811 for a window off screen that has something attached.
    @Test func offScreenMacOSsRefusalGetsThePlainReason() {
        let refusal = NSError(domain: SCStreamError.errorDomain, code: -3811)
        let plain = ScreenCaptureError.explain(refusal, onScreen: false)
        #expect(plain as? ScreenCaptureError == .offScreen)
        #expect(plain.localizedDescription.contains("isn't on screen"))
        #expect(plain.localizedDescription.contains("Bring the window to the front, then try again."))
    }

    @Test func everyOtherFailureKeepsItsOwnError() {
        let refusal = NSError(domain: SCStreamError.errorDomain, code: -3811)
        #expect(ScreenCaptureError.explain(refusal, onScreen: true) as NSError === refusal)
        for other in [NSError(domain: SCStreamError.errorDomain, code: -3801), NSError(domain: NSCocoaErrorDomain, code: -3811)] {
            #expect(ScreenCaptureError.explain(other, onScreen: false) as NSError === other)
        }
    }

    // MARK: the place, right before and right after

    private struct Broken: Error {}
    private static func at(_ x: CGFloat, onScreen: Bool = true) -> WindowPlacement { .init(frame: CGRect(x: x, y: 0, width: 100, height: 100), onScreen: onScreen) }

    /// The place at each reading in turn (the last one stays), and the places pictures were taken for.
    private func steady(_ places: [WindowPlacement?], tries: Int = 3, fail: Set<Int> = []) async -> (result: Result<CGFloat, Error>, taken: [CGFloat]) {
        var reads = 0, taken: [CGFloat] = []
        do {
            let x = try await WindowPlacement.steady(tries: tries, pause: .zero, place: { reads += 1; return places[min(reads, places.count) - 1] }) { p in
                taken.append(p.frame.minX)
                if fail.contains(taken.count) { throw Broken() }
                return p.frame.minX
            }
            return (.success(x), taken)
        } catch { return (.failure(error), taken) }
    }

    private func reason(_ r: Result<CGFloat, Error>) -> ScreenCaptureError? { if case .failure(let e) = r { return e as? ScreenCaptureError }; return nil }

    @Test func aWindowAtRestIsTakenOnce() async throws {
        let r = await steady([Self.at(1)])
        #expect(try r.result.get() == 1)
        #expect(r.taken == [1])
    }

    @Test func aWindowThatMovedMeanwhileIsTakenAgainAtItsNewPlace() async throws {
        let r = await steady([Self.at(1), Self.at(2)])
        #expect(try r.result.get() == 2)
        #expect(r.taken == [1, 2])
        // Leaving the screen meanwhile counts too: it decides which way the picture is taken.
        #expect(await steady([Self.at(1), Self.at(1, onScreen: false)]).taken == [1, 1])
        // So does a failure while it moved.
        #expect(try await steady([Self.at(1), Self.at(2)], fail: [1]).result.get() == 2)
    }

    @Test func aWindowThatKeepsMovingGetsNoPicture() async {
        let r = await steady((1...20).map { Self.at(CGFloat($0)) })
        #expect(reason(r.result) == .windowMoving)
        #expect(r.taken.count == 3)
    }

    @Test func aWindowThatIsGoneGetsNoPicture() async {
        #expect(reason(await steady([nil]).result) == .windowGone)
        #expect(reason(await steady([Self.at(1), nil]).result) == .windowGone)
    }

    @Test func aFailureAtRestIsReportedAtOnce() async {
        let r = await steady([Self.at(1)], fail: [1])
        if case .failure(let e) = r.result { #expect(e is Broken) } else { Issue.record("no failure") }
        #expect(r.taken == [1])
    }
}
