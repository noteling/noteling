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

    @Test func aJustHeldBrowserIsReadAgainUntilItsTreeComes() async throws {
        let log = Log()
        let f = Fixture(log: log, pages: [Self.empty, Self.empty, Self.full])
        defer { f.remove() }
        try await f.ask()
        #expect(log.events == ["hold com.google.Chrome", "read", "read", "read", "release \(Self.pid)"])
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
