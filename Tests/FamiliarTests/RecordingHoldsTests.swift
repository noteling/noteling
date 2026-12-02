import Foundation
import Testing
@testable import Familiar

/// Watch Me told browsers it listens only once, as the recording started (holdAll). A browser opened after Start was
/// never told, so its page read as an empty group and every click in it was kept as "missed", with no name for the
/// pen to fix either. Now each look at the screen while recording holds the browser in front if it needs it and isn't
/// held yet, and every browser held, early or late, is let go as the recording ends.
@Suite @MainActor
struct RecordingHoldsTests {
    static let chrome = "com.google.Chrome"
    static let early: pid_t = 100
    static let late: pid_t = 200

    /// A Mac with browsers on it: which app is in front, which pids were held and let go, in order.
    final class Mac {
        var front: FrontApp?
        var running: [FrontApp] = []
        /// Pids already on by someone else's say: holding them gives false.
        var alreadyOn: Set<pid_t> = []
        var events: [String] = []
        var holdCalls: [pid_t] { events.compactMap { $0.hasPrefix("hold ") ? pid_t($0.dropFirst(5)) : nil } }
        var releases: [pid_t] { events.compactMap { $0.hasPrefix("release ") ? pid_t($0.dropFirst(8)) : nil } }

        static func needs(_ app: FrontApp) -> Bool { app.bundleID.map { PageReader.treeWhenListened.contains($0) } ?? false }

        func hold(_ app: FrontApp) -> Bool {
            events.append("hold \(app.pid)")
            return !alreadyOn.contains(app.pid)
        }

        var browsers: WatchBrowsers {
            WatchBrowsers(
                front: { [unowned self] in self.front },
                needs: Mac.needs,
                holdAll: { [unowned self] in
                    self.events.append("holdAll")
                    return self.running.filter { Mac.needs($0) && !self.alreadyOn.contains($0.pid) }.map(\.pid)
                },
                hold: { [unowned self] app in self.hold(app) },
                release: { [unowned self] pid in self.events.append("release \(pid)") })
        }
    }

    static func browser(_ pid: pid_t) -> FrontApp { FrontApp(pid: pid, bundleID: chrome) }

    private func count(_ pids: [pid_t], _ pid: pid_t) -> Int { pids.filter { $0 == pid }.count }

    @Test func aBrowserBroughtToTheFrontAfterStartIsHeldOnTheNextLook() {
        let mac = Mac()
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()                      // nothing running yet
        mac.front = Self.browser(Self.late)
        holds.poll()
        let calls = mac.holdCalls
        #expect(count(calls, Self.late) == 1)
        #expect(holds.held.contains(Self.late))
    }

    @Test func itIsHeldOnceHoweverManyLooksFollow() {
        let mac = Mac()
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = Self.browser(Self.late)
        for _ in 0..<20 { holds.poll() }
        let calls = mac.holdCalls
        #expect(count(calls, Self.late) == 1)
        let held = holds.held
        #expect(count(held, Self.late) == 1)
    }

    @Test func aBrowserHeldAtStartIsNotAskedAgainWhenInFront() {
        let mac = Mac()
        mac.running = [Self.browser(Self.early)]
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = Self.browser(Self.early)
        for _ in 0..<5 { holds.poll() }
        let calls = mac.holdCalls
        #expect(calls.isEmpty)
        let held = holds.held
        #expect(held == [Self.early])
    }

    @Test func everyBrowserHeldEarlyOrLateIsLetGoAtTheEnd() {
        let mac = Mac()
        mac.running = [Self.browser(Self.early)]
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = Self.browser(Self.late)
        holds.poll()
        holds.end()
        let released = mac.releases.sorted()
        #expect(released == [Self.early, Self.late])
        let held = holds.held
        #expect(held.isEmpty)
    }

    @Test func aBrowserQuitAndOpenedAgainIsHeldUnderItsNewPid() {
        let mac = Mac()
        mac.running = [Self.browser(Self.early)]
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = Self.browser(Self.early)
        holds.poll()
        mac.front = Self.browser(Self.late)   // the same browser, opened again
        holds.poll()
        let calls = mac.holdCalls
        #expect(calls == [Self.late])
        holds.end()
        let released = mac.releases.sorted()
        #expect(released == [Self.early, Self.late])
    }

    @Test func anAppThatIsNotSuchABrowserIsNeverHeld() {
        let mac = Mac()
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = FrontApp(pid: 300, bundleID: "com.apple.finder")
        for _ in 0..<3 { holds.poll() }
        mac.front = FrontApp(pid: 301, bundleID: nil)
        holds.poll()
        let calls = mac.holdCalls
        #expect(calls.isEmpty)
        holds.end()
        let released = mac.releases
        #expect(released.isEmpty)
    }

    @Test func aBrowserAlreadyOnBySomeoneElsesSayIsNeverTurnedOff() {
        let mac = Mac()
        mac.alreadyOn = [Self.late]
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        mac.front = Self.browser(Self.late)
        for _ in 0..<5 { holds.poll() }
        let held = holds.held
        #expect(!held.contains(Self.late))
        holds.end()
        let released = mac.releases
        #expect(!released.contains(Self.late))
        let calls = mac.holdCalls
        #expect(count(calls, Self.late) == 1)   // asked once, not on every look
    }

    @Test func nothingIsHeldBeforeBeginOrAfterEnd() {
        let mac = Mac()
        let holds = RecordingHolds(browsers: mac.browsers)
        mac.front = Self.browser(Self.late)
        holds.begin()
        holds.end()
        let before = mac.holdCalls
        #expect(before.isEmpty)
        holds.poll()                       // a late tick after the recording ended
        let after = mac.holdCalls
        #expect(after.isEmpty)
        let held = holds.held
        #expect(held.isEmpty)
    }

    @Test func noFrontAppHoldsNothing() {
        let mac = Mac()
        let holds = RecordingHolds(browsers: mac.browsers)
        holds.begin()
        holds.poll()
        let calls = mac.holdCalls
        #expect(calls.isEmpty)
    }

    @Test func theLiveNeedsMatchesBrowserAccessibility() {
        #expect(WatchBrowsers.live.needs(FrontApp(pid: 1, bundleID: Self.chrome)))
        #expect(WatchBrowsers.live.needs(FrontApp(pid: 1, bundleID: "org.mozilla.firefox")))
        #expect(!WatchBrowsers.live.needs(FrontApp(pid: 1, bundleID: "com.apple.finder")))
        #expect(!WatchBrowsers.live.needs(FrontApp(pid: 1, bundleID: nil)))
    }
}
