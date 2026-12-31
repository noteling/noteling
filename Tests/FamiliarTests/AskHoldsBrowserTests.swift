import AppKit
import Foundation
import Testing
import FamiliarContracts
@testable import FamiliarRuntime
@testable import Familiar

/// #326 B (Quill 19:22Z 12-18): a typed question about a Chrome page read an empty tree in all five do_steps a-runs
/// ("ask: page unreadable" ~1.2 s after submit). Their config had hints off (autoHints false), so nothing had told
/// Chrome someone listens. The ask's read now holds the browser for that read only and reads again until the page
/// has a tree or `treeWait` is up, as the pen does. Whether the flag goes back off is BrowserHolds' rule (release only
/// what we set, BrowserHoldTests "Release only what we set"): here the hold that gave nothing is never released.
@Suite(.serialized)
@MainActor
struct AskHoldsBrowserTests {
    typealias Log = BrowserHoldTests.Log
    static let pid = BrowserHoldTests.pid
    static let chrome = ChatHeldChipTests.chrome

    static func page(_ elements: [PageElement]) -> PageSnapshot {
        let p = ChatHeldChipTests.page
        return PageSnapshot(appName: p.appName, bundleID: p.bundleID, windowTitle: p.windowTitle, documents: p.documents,
                            elements: elements, selectedText: nil, windowFrame: p.windowFrame, truncated: false, elapsed: 0.01)
    }
    static let full = ChatHeldChipTests.page
    static let empty = page([])

    @Test func theReadIsHeldAndLetGoAfter() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [Self.full])
        defer { f.remove() }
        try await f.ask()
        #expect(log.events == ["hold com.google.Chrome", "read", "release \(Self.pid)"])
        #expect(f.question?.seen?.pageText?.isEmpty == false)
    }

    /// Quill event-00a65e4c (log-only): a Claude Code start logs whether a question's page read was still running, so
    /// the read counts itself while it runs.
    @Test func aQuestionsPageReadCountsAsRunningWhileItReads() async {
        let f = Fixture(log: Log(), pages: [Self.full])
        defer { f.remove() }
        var seen: [Bool] = []
        f.assistant.readPage = { _ in
            seen.append(PageReads.shared.running)
            return AskHoldsBrowserTests.full
        }
        _ = await f.assistant.readHeldPage("com.google.Chrome")
        #expect(seen == [true])
    }

    @Test func aJustHeldBrowserIsReadAgainUntilItsTreeComes() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [Self.empty, Self.empty, Self.full])
        defer { f.remove() }
        try await f.ask()
        #expect(log.events == ["hold com.google.Chrome", "read", "read", "read", "release \(Self.pid)"])
        #expect(f.question?.seen?.pageText?.isEmpty == false)
    }

    /// #388: a page with a sheet over it and no elements is one the question can use (its caller's rule), so a just-held
    /// browser is read once and not again until `treeWait` is up.
    @Test func aSheetOnlyPageIsUsedAtOnce() async throws {
        let log = Log()
        var sheetOnly = Self.empty
        sheetOnly.sheet = "Print"
        let f = Fixture(log: log, pages: [sheetOnly, Self.full])
        f.assistant.treeWait = 2
        f.assistant.treeRetry = 0.05
        defer { f.remove() }
        try await f.ask()
        #expect(log.events == ["hold com.google.Chrome", "read", "release \(Self.pid)"])
        #expect(f.question?.seen?.pageText?.isEmpty == false)
    }

    /// A read that never gets a tree (or times out each time) still lets go, once, and falls back to a picture.
    @Test func aReadThatNeverGetsATreeStillLetsGo() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [nil])
        f.assistant.treeWait = 0.1
        f.assistant.treeRetry = 0.02
        defer { f.remove() }
        try await f.ask()
        #expect(log.releases == 1 && log.events.last == "release \(Self.pid)")
        #expect(log.reads >= 2)
        #expect(f.question?.seen?.pageText == nil)
    }

    /// Already on (VoiceOver, or hints holding it): the hold gives nothing, nothing is let go, and an empty page is
    /// read once as before, with no extra wait.
    @Test func aBrowserAlreadyOnIsLeftAloneAndNotWaitedFor() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [Self.empty, Self.full], gives: nil)
        defer { f.remove() }
        try await f.ask()
        #expect(log.events == ["hold com.google.Chrome", "read"])
    }

    /// The a-run config: hints off, so nothing else holds the browser; the ask holds it itself.
    @Test func withHintsOffTheAskStillHoldsTheBrowser() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [Self.full], autoHints: false)
        defer { f.remove() }
        try await f.ask()
        #expect(log.holds == 1 && log.releases == 1)
    }

    @MainActor private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ask-hold-\(UUID().uuidString)")
        let assistant: Assistant
        let client = ChatNowLineTests.RecordingClient()
        var question: ChatMessage? { assistant.transcript.first { $0.role == .user } }

        /// `pages` are handed out in order; the last one repeats.
        init(log: Log, pages: [PageSnapshot?], gives: pid_t? = AskHoldsBrowserTests.pid, autoHints: Bool = true) {
            var config = Config()
            config.apiKey = "fixture-no-network"
            config.screenshotMode = "auto"
            config.autoHints = autoHints
            let registry = ToolRegistry(root: root, runner: ScriptRunner(config: config))
            let root = root
            let learning = WatchLearnSession(operations: .init(
                start: { _ in }, stop: { Recording(dir: root, events: [], meta: WatchMeta(startedAt: "test", clicks: 0)) }, abandon: {},
                summarize: { _, _, _ in throw ClaudeError(message: "Not recording") }, write: { _ in [] }, reload: {}
            ))
            assistant = Assistant(config: config, watcher: ContextWatcher(), registry: registry, shell: ShellState(), learning: learning)
            assistant.askScene = { AskHoldsBrowserTests.chrome }
            assistant.captureDisplay = { _ in throw ScreenCaptureError.noDisplay }
            var left = pages
            assistant.readPage = { _ in
                log.events.append("read")
                return left.count > 1 ? left.removeFirst() : left.first ?? nil
            }
            assistant.browserHold = BrowserHoldTests.hold(log, gives: gives)
            assistant.treeRetry = 0.01
            assistant.useConnection(client)
        }

        func ask() async throws {
            assistant.question = "what's here"
            assistant.ask()
            let end = Date().addingTimeInterval(30)
            while Date() < end, client.asked == 0 || assistant.chatBusy {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}

/// #326 B: the ask's hold is let go ~1-3 s after the question and the live book turns the flag off 8 s later
/// (BrowserAccessibility.offDelay), which is mid-way through the background task that question starts. The task's
/// own warm-up saw the flag on, so it would also restore it to on at the end and leave Chrome on for good. A
/// background task on a browser that needs it holds that browser through the same book until the task ends.
@Suite(.serialized)
@MainActor
struct ControlHoldsBrowserTests {
    typealias Log = BrowserHoldTests.Log

    private func target(bundle: String, toolkit: TargetWindow.Toolkit) -> TargetWindow {
        let ax = AXUIElementCreateApplication(-23464)
        return TargetWindow(pid: -23464, bundleID: bundle, appName: "Fixture", cgWindowID: 21,
                            axApp: ax, axWindow: ax, toolkit: toolkit, backingScale: 1,
                            scWindow: nil, frameCG: CGRect(x: -9000, y: -9000, width: 400, height: 300), title: "Fixture")
    }

    private func controller(_ log: Log, _ t: TargetWindow, gives: pid_t? = 5151) -> ComputerController {
        let c = ComputerController()
        c.ghostEnabled = false
        c.hudEnabled = false
        c.lane = .background
        c.target = t
        var hold = BrowserHoldTests.hold(log)
        hold.holdPID = { log.events.append("holdpid \($0)"); return gives }
        c.browserHold = hold
        return c
    }

    @Test func aBrowserTaskHoldsItsBrowserUntilItEnds() {
        let log = Log()
        let c = controller(log, target(bundle: "com.google.Chrome", toolkit: .chromium))
        c.begin()
        #expect(log.events == ["holdpid -23464"])
        c.end()
        #expect(log.events == ["holdpid -23464", "release 5151"])
    }

    /// A dropdown's list that may open late is watched past the task's end (#483).
    @Test func aLateListsHoldOutlastsTheTask() {
        let log = Log()
        let c = controller(log, target(bundle: "com.google.Chrome", toolkit: .chromium))
        c.begin()
        let letGo = c.ladder?.holdPageTrees?(-23464)
        c.end()
        #expect(log.events == ["holdpid -23464", "holdpid -23464", "release 5151"])
        letGo?()
        #expect(log.events.last == "release 5151" && log.events.count == 4)
    }

    @Test func aBrowserAlreadyOnIsNotLetGoAtTheEnd() {
        let log = Log()
        let c = controller(log, target(bundle: "com.google.Chrome", toolkit: .chromium), gives: nil)
        c.begin()
        c.end()
        #expect(log.events == ["holdpid -23464"])
    }

    @Test func otherAppsAreNotHeld() {
        let log = Log()
        let c = controller(log, target(bundle: "com.tinyspeck.slackmacgap", toolkit: .electron))
        c.begin()
        c.end()
        #expect(log.events.isEmpty)
    }
}
