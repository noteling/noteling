import AppKit
import Foundation
import Testing
@testable import Familiar

/// M1 (12-01): on 0.10.19 hints showed nothing in Chrome 158 or Firefox for a user with no assistive app running.
/// Neither browser builds a page's tree until it is told someone listens (AXEnhancedUserInterface), and hints and the
/// pen read without telling it. Now hints hold the browser once as they arrive on a page and let go as they leave;
/// the pen holds it while it is up or shows notes; Firefox is one of the browsers that need it.
@Suite @MainActor
struct BrowserHoldTests {
    typealias Lamp = ItemNameHintTests
    typealias S = ScrolledGuessTests

    /// What was held, let go and read, in order.
    final class Log {
        var events: [String] = []
        var holds: Int { events.filter { $0.hasPrefix("hold") }.count }
        var releases: Int { events.filter { $0.hasPrefix("release") }.count }
        var reads: Int { events.filter { $0 == "read" }.count }
    }

    static let pid: pid_t = 4242

    static func hold(_ log: Log, gives pid: pid_t? = BrowserHoldTests.pid) -> BrowserHold {
        BrowserHold(name: "test", hold: { log.events.append("hold \($0)"); return pid }, release: { log.events.append("release \($0)") })
    }

    private func scene(_ url: String = Lamp.urlB, title: String = "Walmart", bundle: String = "com.google.Chrome") -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: bundle, windowTitle: title, url: url, focused: nil, timestamp: Date())
    }

    private func hints(_ log: Log, gives pid: pid_t? = BrowserHoldTests.pid) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = []
        hints.browserHold = Self.hold(log, gives: pid)
        hints.reader = { scene, notes, reference in
            log.events.append("read")
            var page = S.pageB()   // the page the scene is on
            page.documents = [PageDocument(url: scene.url ?? Lamp.urlB, frame: Lamp.window)]
            return HintsController.reading(notes, page: page, primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    private var notes: [StickyNote] { [Lamp.titleNote(near: nil)] }

    // MARK: - Hints

    @Test func arrivingOnABrowserPageHoldsItBeforeTheFirstRead() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        #expect(log.events.first == "hold com.google.Chrome")
        #expect(log.reads >= 1)
        #expect(hints.heldBrowser == Self.pid)
    }

    @Test func laterReadsOnThePageNeverHoldAgain() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        for _ in 0..<3 { hints.touch(); hints.read(); await hints.settle() }
        #expect(log.reads >= 4)
        #expect(log.holds == 1)
        #expect(log.releases == 0)
    }

    @Test func leavingLetsGoOnce() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        hints.leave()
        hints.leave()
        #expect(log.events.filter { $0.hasPrefix("release") } == ["release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    @Test func theSamePageWithANewTitleKeepsTheHold() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        hints.arrive(scene(title: "Walmart (2)"), notes: notes)
        await hints.settle()
        #expect(log.holds == 1)
        #expect(log.releases == 0)
    }

    @Test func anotherPageLetsGoThenHoldsAgainBalanced() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        hints.arrive(scene(Lamp.urlA), notes: notes)
        await hints.settle()
        #expect(log.events.filter { !$0.hasPrefix("read") } == ["hold com.google.Chrome", "release \(Self.pid)", "hold com.google.Chrome"])
        hints.leave()
        #expect(log.holds == log.releases)
    }

    @Test func aBrowserNotHeldIsNeverLetGo() async {
        let log = Log(), hints = hints(log, gives: nil)   // Safari, or on already by an assistive app
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        hints.leave()
        #expect(log.holds == 1)
        #expect(log.releases == 0)
    }

    @Test func aPageWithNoHintsHoldsNothing() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        await hints.settle()
        hints.leave()
        #expect(log.events.isEmpty)
    }

    @Test func turningHintsOffAndOnIsBalanced() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        hints.setEnabled(false, scene: scene(), notes: notes)
        await hints.settle()
        hints.setEnabled(true, scene: scene(), notes: notes)
        await hints.settle()
        hints.leave()
        #expect(log.holds >= 2)
        #expect(log.holds == log.releases)
    }

    /// Hints off: one look for the glance, under a hold that is let go once the look is read.
    @Test func theOneLookWithHintsOffHoldsForItAndLetsGo() async {
        let log = Log(), hints = hints(log)
        hints.enabled = false
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.events == ["hold com.google.Chrome", "read", "release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    /// Release only what we set: a look on a browser whose hold gave nothing (already on) lets nothing go.
    @Test func theOneLookOnABrowserNotHeldLetsNothingGo() async {
        let log = Log(), hints = hints(log, gives: nil)
        hints.enabled = false
        hints.arrive(scene(), notes: notes)
        await hints.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.events == ["hold com.google.Chrome", "read"])
    }

    /// Pin: what the app reads with by default holds nothing, so a test never touches a real browser.
    @Test func byDefaultNothingIsHeld() {
        #expect(HintsController().browserHold.name == "none")   // by name: calling it would touch a real browser if it held
        #expect(WandController().browserHold.name == "none")
    }

    // MARK: - Which browsers

    @Test func firefoxNeedsToBeToldLikeChromium() {
        #expect(PageReader.treeWhenListened.contains("org.mozilla.firefox"))
        #expect(PageReader.treeWhenListened.isSuperset(of: PageReader.chromium))
        #expect(!PageReader.treeWhenListened.contains("com.apple.Safari"))
    }

    // MARK: - The pen

    private func pen(_ log: Log, bundle: String = "com.google.Chrome", gives pid: pid_t? = BrowserHoldTests.pid) -> WandController {
        let pen = WandController()
        pen.browserHold = Self.hold(log, gives: pid)
        pen.sceneProvider = { [self] in scene(bundle: bundle) }
        pen.takeScene()
        return pen
    }

    @Test func thePenHoldsItsBrowserOnce() {
        let log = Log(), pen = pen(log)
        pen.holdBrowser()
        pen.holdBrowser()
        #expect(log.events == ["hold com.google.Chrome"])
        #expect(pen.heldBrowser == Self.pid)
    }

    @Test func thePenLetsGoOnceWhenNothingOfItsIsUp() {
        let log = Log(), pen = pen(log)
        pen.holdBrowser()
        pen.letGoOfBrowser()
        pen.letGoOfBrowser()
        #expect(log.events == ["hold com.google.Chrome", "release \(Self.pid)"])
        #expect(pen.heldBrowser == nil)
    }

    /// Release only what we set: a pen whose hold gave nothing (already on) never lets the browser go.
    @Test func thePenNeverLetsGoOfABrowserItDidNotHold() {
        let log = Log(), pen = pen(log, gives: nil)
        pen.holdBrowser()
        pen.letGoOfBrowser()
        #expect(log.events == ["hold com.google.Chrome"])
        #expect(pen.heldBrowser == nil)
    }

    @Test func thePenHoldsNothingOutsideABrowser() {
        let log = Log(), pen = pen(log, bundle: "com.apple.finder")
        pen.holdBrowser()
        #expect(log.events.isEmpty)
    }
}

/// Release only what we set (Quill's ruling 12-01): a browser already on as Noteling arrives — VoiceOver or another
/// assistive app said so — is never turned off by Noteling, however its holds come and go. A fake flag, by process;
/// nothing here reaches a real browser.
@Suite @MainActor
struct BrowserHoldsTests {
    final class Fake {
        var on: Set<pid_t> = []
        var sets: [String] = []
        var flag: BrowserHolds.Flag {
            BrowserHolds.Flag(isOn: { self.on.contains($0) },
                              set: { pid, v in self.sets.append("\(pid) \(v)"); if v { self.on.insert(pid) } else { self.on.remove(pid) } })
        }
    }

    static let pid: pid_t = 4243

    private func settled() async { try? await Task.sleep(nanoseconds: 100_000_000) }   // past offDelay 0

    @Test func aBrowserAlreadyOnIsNotHeldAndStaysOnAfter() async {
        let fake = Fake(); fake.on = [Self.pid]
        let book = BrowserHolds(flag: fake.flag, offDelay: 0)
        #expect(book.hold(Self.pid, name: "test") == false)
        book.release(Self.pid)
        await settled()
        book.settle()
        #expect(fake.on.contains(Self.pid))
        #expect(fake.sets.isEmpty)
    }

    @Test func aBrowserWeTurnedOnGoesOffAfterTheLastRelease() async {
        let fake = Fake()
        let book = BrowserHolds(flag: fake.flag, offDelay: 0)
        #expect(book.hold(Self.pid, name: "test"))
        #expect(book.hold(Self.pid, name: "test"))   // a second holder: counted, not told again
        #expect(fake.sets == ["\(Self.pid) true"])
        book.release(Self.pid)
        await settled()
        #expect(fake.on.contains(Self.pid))
        book.release(Self.pid)
        await settled()
        #expect(!fake.on.contains(Self.pid))
        #expect(fake.sets == ["\(Self.pid) true", "\(Self.pid) false"])
    }

    @Test func holdingAgainWhileGoingOffKeepsItOnUntold() async {
        let fake = Fake()
        let book = BrowserHolds(flag: fake.flag, offDelay: 0.3)
        #expect(book.hold(Self.pid, name: "test"))
        book.release(Self.pid)
        #expect(book.hold(Self.pid, name: "test"))   // another page within offDelay
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(fake.on.contains(Self.pid))
        #expect(fake.sets == ["\(Self.pid) true"])   // never re-sent
    }
}
