import AppKit
import Foundation
import Testing
@testable import Familiar

/// l20r4 (12-01): on 0.10.20 hints never showed in Firefox. Firefox gives a page's address only once told someone
/// listens; hints find a page's notes by its address, so with none they found no notes and never told it. Now a
/// browser come to the front without an address is held, once for the visit, when some page has hints; when the
/// address comes, the hints for it hold the page afresh, then let that first hold go (no second flag send for the same
/// browser; the right copy held when the first went to another, R1/R2 t1 12-02). No address and no page hints: nothing
/// is held.
/// A stand-in browser and reader; nothing here reaches a real browser.
@Suite @MainActor
struct NoAddressHoldTests {
    typealias Lamp = ItemNameHintTests
    typealias S = ScrolledGuessTests
    typealias Log = BrowserHoldTests.Log
    static let pid = BrowserHoldTests.pid
    static let firefox = "org.mozilla.firefox"

    private func scene(_ url: String? = nil, bundle: String = NoAddressHoldTests.firefox, title: String = "Walmart") -> ScreenContext {
        ScreenContext(appName: "Firefox", bundleID: bundle, windowTitle: title, url: url, focused: nil, timestamp: Date())
    }

    private func hints(_ log: Log, pageNotes: Bool = true, gives pid: pid_t? = NoAddressHoldTests.pid) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.retryDelays = []
        hints.browserHold = BrowserHoldTests.hold(log, gives: pid)
        hints.hasPageNotes = { pageNotes }
        hints.reader = { scene, notes, reference in
            log.events.append("read")
            var page = S.pageB()
            page.documents = [PageDocument(url: scene.url ?? Lamp.urlB, frame: Lamp.window)]
            return HintsController.reading(notes, page: page, primaryMaxY: 1_000, since: reference).0
        }
        return hints
    }

    private var notes: [StickyNote] { [Lamp.titleNote(near: nil)] }

    @Test func noAddressYetHoldsTheBrowserWhenSomePageHasHints() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        await hints.settle()
        #expect(log.events == ["hold \(Self.firefox)"])
        #expect(hints.heldBrowser == Self.pid)
    }

    /// The address comes once the browser listens: the page's hints are read and placed. The page is held afresh before
    /// the address-less hold goes, so the same browser is held throughout (the app's book counts it; no second flag
    /// send), and the visit's holds and releases balance as it leaves.
    @Test func theAddressThenComingPlacesTheHintsUnderTheSameHold() async {
        let log = Log(), hints = hints(log)
        var placed: [Int] = []
        hints.onPlaced = { n, _ in placed.append(n) }
        hints.arrive(scene(), notes: [])
        await hints.settle()
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        #expect(log.holds == 2)
        #expect(log.releases == 1)
        #expect(log.reads >= 1)
        #expect(placed.last == 1)
        #expect(hints.heldBrowser == Self.pid)
        hints.leave()
        #expect(log.events.filter { !$0.hasPrefix("read") }
                == ["hold \(Self.firefox)", "hold \(Self.firefox)", "release \(Self.pid)", "release \(Self.pid)"])
    }

    @Test func noAddressAndNoPageHintsHoldsNothing() async {
        let log = Log(), hints = hints(log, pageNotes: false)
        hints.arrive(scene(), notes: [])
        await hints.settle()
        #expect(log.events.isEmpty)
        #expect(hints.heldBrowser == nil)
    }

    @Test func leavingBeforeTheAddressComesLetsGoOnce() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.leave()
        hints.leave()
        #expect(log.events == ["hold \(Self.firefox)", "release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    @Test func anotherAppInFrontBeforeTheAddressLetsGo() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(bundle: "com.apple.finder"), notes: [])
        #expect(log.events == ["hold \(Self.firefox)", "release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    /// The watcher sees the same address-less window again (a new title): still one hold.
    @Test func theSameWindowAgainWithoutAnAddressKeepsTheOneHold() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(title: "Walmart — loading"), notes: [])
        #expect(log.events == ["hold \(Self.firefox)"])
        #expect(hints.heldBrowser == Self.pid)
    }

    /// The address comes and that page has no hints: the hold goes, once.
    @Test func theAddressComingWithNoHintsForItLetsGo() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(Lamp.urlA), notes: [])
        #expect(log.events == ["hold \(Self.firefox)", "release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    /// Hints off: nothing is held for an address-less window; the one look for the glance needs a page's hints.
    @Test func hintsOffHoldNothingWithoutAnAddress() async {
        let log = Log(), hints = hints(log)
        hints.enabled = false
        hints.arrive(scene(), notes: [])
        await hints.settle()
        #expect(log.events.isEmpty)
    }

    /// Release only what we set: a browser already on (the hold gave nothing) is never let go. The page is asked for
    /// again when its address comes; it still gives nothing.
    @Test func aBrowserAlreadyOnIsNeverLetGo() async {
        let log = Log(), hints = hints(log, gives: nil)
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        hints.leave()
        #expect(log.holds == 2)
        #expect(log.releases == 0)
    }

    // MARK: the address-less hold went to nothing, or to another copy of the browser (R1/R2 t1, 12-02)

    /// A stand-in hold that gives each call's pid in turn: the address-less window first, then the page.
    private func hints(_ log: Log, gives pids: [pid_t?]) -> HintsController {
        let hints = hints(log)
        var left = pids
        hints.browserHold = BrowserHold(name: "test",
                                        hold: { log.events.append("hold \($0)"); return left.isEmpty ? nil : left.removeFirst() },
                                        release: { log.events.append("release \($0)") })
        return hints
    }

    static let other: pid_t = 5151

    /// The address-less window's hold got nothing (the browser's copy in front had no window yet): the page is held
    /// when its address comes, not left without a tree for the visit.
    @Test func anAddressLessHoldThatGotNothingIsAskedAgainForThePage() async {
        let log = Log(), hints = hints(log, gives: [nil, Self.pid])
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        #expect(log.holds == 2)
        #expect(hints.heldBrowser == Self.pid)
        hints.leave()
        #expect(log.events.filter { !$0.hasPrefix("read") } == ["hold \(Self.firefox)", "hold \(Self.firefox)", "release \(Self.pid)"])
    }

    /// Two copies of one browser: the address-less hold went to the other copy. The page's copy is held, then the
    /// other let go, once.
    @Test func aHoldOnAnotherCopyIsLetGoAfterThePagesCopyIsHeld() async {
        let log = Log(), hints = hints(log, gives: [Self.other, Self.pid])
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        #expect(hints.heldBrowser == Self.pid)
        #expect(log.events.filter { !$0.hasPrefix("read") } == ["hold \(Self.firefox)", "hold \(Self.firefox)", "release \(Self.other)"])
        hints.leave()
        #expect(log.events.filter { !$0.hasPrefix("read") }.last == "release \(Self.pid)")
        #expect(log.releases == 2)
    }

    /// Hints off as the address comes: the address-less hold goes and the one look holds for itself, as before.
    @Test func hintsOffAtTheAddressLetsGoAndLooksOnce() async {
        let log = Log(), hints = hints(log, gives: [Self.other, Self.pid])
        hints.arrive(scene(), notes: [])
        hints.enabled = false
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.events.filter { !$0.hasPrefix("read") }
                == ["hold \(Self.firefox)", "release \(Self.other)", "hold \(Self.firefox)", "release \(Self.pid)"])
        #expect(hints.heldBrowser == nil)
    }

    /// No hints for the page whose address came: the address-less hold goes, and nothing else is held.
    @Test func noHintsAtTheAddressLetsGoAndHoldsNothingElse() async {
        let log = Log(), hints = hints(log, gives: [Self.other, Self.pid])
        hints.arrive(scene(), notes: [])
        hints.arrive(scene(Lamp.urlA), notes: [])
        #expect(log.events == ["hold \(Self.firefox)", "release \(Self.other)"])
        #expect(hints.heldBrowser == nil)
    }

    @Test func aNewVisitAfterLeavingHoldsAgain() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.leave()
        hints.arrive(scene(), notes: [])
        #expect(log.events == ["hold \(Self.firefox)", "release \(Self.pid)", "hold \(Self.firefox)"])
        #expect(hints.heldBrowser == Self.pid)
    }

    /// An empty address is no address.
    @Test func anEmptyAddressCountsAsNone() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(""), notes: [])
        #expect(log.events == ["hold \(Self.firefox)"])
    }

    /// Hints turned off while held for an address: the page's one look holds for itself, and the visit's hold goes.
    @Test func theAddressComingWithHintsOffLetsTheVisitsHoldGo() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(), notes: [])
        hints.enabled = false
        hints.arrive(scene(Lamp.urlB), notes: notes)
        await hints.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.holds == log.releases)
        #expect(hints.heldBrowser == nil)
    }

    @Test func outsideABrowserNothingIsHeld() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(bundle: "com.apple.TextEdit"), notes: [])
        #expect(log.events.isEmpty)
    }

    /// A page with an address and no hints holds nothing, as before.
    @Test func aPageWithAnAddressAndNoHintsHoldsNothing() async {
        let log = Log(), hints = hints(log)
        hints.arrive(scene(Lamp.urlA), notes: [])
        #expect(log.events.isEmpty)
    }

    /// What the app answers: a hint kept for a page, yours or the team's; not one for an app's window.
    @Test func aPageHintCountsAnAppWindowHintDoesNot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noaddress-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ToolRegistry(root: root.appendingPathComponent("tools"), runner: ScriptRunner(config: Config()))
        let store = NotesStore(directory: root.appendingPathComponent("notes"))
        registry.notesStore = store
        await registry.reload()
        #expect(!registry.hasPageNotes)
        try store.save(StickyNote(id: "w1", anchor: NoteAnchor(bundle: "com.apple.TextEdit", window: "Untitled", role: "AXButton", label: "Save"),
                                  kind: "tip", text: "An app's", by: "Test", at: "2026-12-01", confirmed: "2026-12-01"))
        #expect(!registry.hasPageNotes)
        try store.save(StickyNote(id: "p1", anchor: NoteAnchor(host: "shop.example", role: "AXButton", label: "Add to cart"),
                                  kind: "tip", text: "A page's", by: "Test", at: "2026-12-01", confirmed: "2026-12-01"))
        #expect(registry.hasPageNotes)
    }

    @Test func nothingCountsAsAPageHintUntilTheAppSaysSo() {
        #expect(HintsController().hasPageNotes() == false)
    }
}
