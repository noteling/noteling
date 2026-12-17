import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #326 (Quill ruling 14:57Z 12-17, a+b+c): Chrome's web tree can take over 2 s to appear after the warm-up
/// attributes are set (the r2b probe found it at 2.16 s), and it can sit deeper than 8 levels. The wait runs up to
/// 5 s but returns as soon as the tree is there; the search goes 12 levels deep; -25208 (notImplemented) is an
/// expected answer from older builds, not a failure.
@Suite
struct AXWarmUpTests {
    /// A clock that only moves when the code under test sleeps.
    final class FakeClock: @unchecked Sendable {
        var t: TimeInterval = 0
        var sleeps = 0
        func now() -> TimeInterval { t }
        func sleep(_ ns: UInt64) async { sleeps += 1; t += Double(ns) / 1e9 }
    }

    private func wait(_ clock: FakeClock, treeAt: TimeInterval?) async -> Bool {
        await TargetWindow.waitForWebArea(found: { treeAt.map { clock.t >= $0 } ?? false },
                                          now: clock.now, sleep: clock.sleep)
    }

    @Test func treeAppearingAt2point2SecondsIsFound() async {
        let c = FakeClock()
        #expect(await wait(c, treeAt: 2.2))
    }

    @Test func treeAppearingAt4point9SecondsIsFound() async {
        let c = FakeClock()
        #expect(await wait(c, treeAt: 4.9))
    }

    @Test func returnsAsSoonAsTheTreeIsThere() async {
        let c = FakeClock()
        #expect(await wait(c, treeAt: 0.5))
        #expect(c.t < 0.75)
        let c0 = FakeClock()
        #expect(await wait(c0, treeAt: 0))
        #expect(c0.sleeps == 0)
    }

    @Test func givesUpAfterFiveSecondsNotSooner() async {
        let c = FakeClock()
        #expect(await wait(c, treeAt: nil) == false)
        #expect(c.t >= 5.0)
        #expect(c.t <= 5.25)
        #expect(c.sleeps == 20)   // 250 ms polls up to the 5 s bound, not one more
    }

    @Test func treeAtFiveAndAHalfSecondsIsDegraded() async {
        let c = FakeClock()
        #expect(await wait(c, treeAt: 5.5) == false)
    }

    // MARK: depth

    /// A chain root → … → node at `depth` whose role is AXWebArea (root is depth 0).
    private func chain(webAreaAt depth: Int) -> Bool {
        TargetWindow.hasWebArea(under: 0,
                                role: { $0 == depth ? "AXWebArea" : "AXGroup" },
                                children: { $0 < depth ? [$0 + 1] : [] })
    }

    @Test func webAreaAtDepthNineIsFound() { #expect(chain(webAreaAt: 9)) }
    @Test func webAreaAtDepthTwelveIsFound() { #expect(chain(webAreaAt: 12)) }
    @Test func webAreaAtDepthThirteenIsNotSearched() { #expect(chain(webAreaAt: 13) == false) }
    @Test func shallowWebAreaStillFound() { #expect(chain(webAreaAt: 0)); #expect(chain(webAreaAt: 3)) }

    // MARK: set result labels

    @Test func notImplementedIsAnExpectedAnswer() {
        #expect(TargetWindow.warmUpSetFailed(.notImplemented) == false)   // -25208
        #expect(TargetWindow.warmUpSetFailed(.attributeUnsupported) == false)   // -25205
        #expect(TargetWindow.warmUpSetFailed(.success) == false)
    }

    @Test func realFailuresAreStillLogged() {
        #expect(TargetWindow.warmUpSetFailed(.cannotComplete))
        #expect(TargetWindow.warmUpSetFailed(.apiDisabled))
        #expect(TargetWindow.warmUpSetFailed(.illegalArgument))
    }
}
