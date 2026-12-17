import Foundation
import Testing
@testable import Familiar

/// #298 generic path: who owns the front window (Quill ruling (b), event-b865e0fa): CGWindowList owner pid + the app's
/// bundle id, no title, no AX read of other apps. An OS prompt can sit above normal windows, so a known prompt app
/// anywhere on screen is the owner.
@Suite
struct EnsureFrontOwnerTests {
    typealias W = EnsureGeneric.WindowEntry
    static let bundles: [Int32: String] = [
        10: "us.zoom.xos", 11: "us.zoom.xos", 20: "com.apple.dock", 30: "app.noteling.mac", 40: "com.apple.UserNotificationCenter",
        41: "com.apple.SecurityAgent", 42: "com.apple.coreservices.uiagent", 50: "com.google.Chrome", 60: "com.apple.WindowManager",
    ]
    func owner(_ list: [W]) -> EnsureGeneric.Owner? {
        EnsureGeneric.frontOwner(list, ownBundle: "app.noteling.mac", bundleOf: { Self.bundles[$0] })
    }

    @Test
    func theFrontNormalWindowsOwner() {
        #expect(owner([W(pid: 10, layer: 0), W(pid: 50, layer: 0)]) == .init(pid: 10, bundle: "us.zoom.xos"))
        #expect(owner([W(pid: 50, layer: 0), W(pid: 10, layer: 0)]) == .init(pid: 50, bundle: "com.google.Chrome"))
    }

    @Test
    func aPromptAppAnywhereOnScreenWins() {
        for pid: Int32 in [40, 41, 42] {
            // Behind Zoom in the list, or at a high level: still the owner.
            #expect(owner([W(pid: 10, layer: 0), W(pid: pid, layer: 8)])?.pid == pid)
            #expect(owner([W(pid: pid, layer: 1000), W(pid: 10, layer: 0)])?.pid == pid)
            #expect(owner([W(pid: 10, layer: 0), W(pid: pid, layer: 0)])?.pid == pid)
        }
    }

    @Test
    func theDockMenusAndOverlaysAreSkipped() {
        #expect(owner([W(pid: 20, layer: 20), W(pid: 60, layer: 25), W(pid: 10, layer: 0)])?.pid == 10)
        #expect(owner([W(pid: 50, layer: -20), W(pid: 10, layer: 0)])?.pid == 10)
    }

    @Test
    func noteling_ownWindowsAndInvisibleOnesAreSkipped() {
        #expect(owner([W(pid: 30, layer: 3), W(pid: 10, layer: 0)])?.pid == 10)
        #expect(owner([W(pid: 50, layer: 0, alpha: 0), W(pid: 10, layer: 0)])?.pid == 10)
    }

    @Test
    func aFloatingWindowOfAnotherAppIsTheOwner() {
        // A floating panel above Zoom is in front of it, so it isn't Zoom's screen.
        #expect(owner([W(pid: 50, layer: 3), W(pid: 10, layer: 0)])?.pid == 50)
    }

    @Test
    func nothingOnScreenIsNoOwner() {
        #expect(owner([]) == nil)
        #expect(owner([W(pid: 20, layer: 20)]) == nil)
    }

    @Test
    func anUnknownBundleKeepsThePid() {
        #expect(owner([W(pid: 77, layer: 0)]) == .init(pid: 77, bundle: nil))
    }
}
