import AppKit
import Foundation
import Testing
import FamiliarContracts
@testable import FamiliarRuntime
@testable import Familiar

/// A typed question about the screen says "Got your screen" only when something of the screen was kept: a picture or
/// the page's text. Without Screen Recording nothing is, and the pad says so the way a pen pick does.
@Suite
@MainActor
struct ChatHeldChipTests {
    static let chrome = ScreenContext(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: "Shop",
                                      url: "https://shop.example/ip/milk/1", focused: nil, timestamp: Date())

    static let page = PageSnapshot(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: "Shop",
                                   documents: [PageDocument(url: "https://shop.example/ip/milk/1", frame: CGRect(x: 0, y: 0, width: 1_000, height: 800))],
                                   elements: [PageElement(kind: "button", role: "AXButton", label: "Add to cart",
                                                          frame: CGRect(x: 10, y: 10, width: 100, height: 30),
                                                          visible: true, enabled: true, document: 0)],
                                   selectedText: nil, windowFrame: CGRect(x: 0, y: 0, width: 1_000, height: 800),
                                   truncated: false, elapsed: 0.01)

    static func picture() -> CGImage {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage()!
    }

    @Test
    func withoutScreenRecordingATypedScreenQuestionIsNotHeldAndSaysWhy() async throws {
        let fixture = Fixture(mode: "always", scene: nil)
        defer { fixture.remove() }
        fixture.assistant.captureDisplay = { _ in throw ScreenCaptureError.notPermitted }

        fixture.assistant.question = "what is this window about"
        fixture.assistant.ask()
        try await fixture.answered()

        let question = try #require(fixture.assistant.transcript.first { $0.role == .user })
        #expect(question.seen?.held != true)
        let errors = fixture.assistant.transcript.filter { $0.role == .error }.map(\.text)
        // The pen pick's row, word for word.
        #expect(errors == [ScreenCaptureError.notPermitted.localizedDescription])
        #expect(fixture.client.asked == 1)
    }

    @Test
    func aKeptPictureIsStillHeld() async throws {
        let fixture = Fixture(mode: "always", scene: nil)
        defer { fixture.remove() }
        let screen = try #require(NSScreen.screens.first)
        let image = Self.picture()
        fixture.assistant.captureDisplay = { _ in RawCapture(image: image, screen: screen, pixelsPerPoint: 1) }

        fixture.assistant.question = "what is this window about"
        fixture.assistant.ask()
        try await fixture.answered()

        let question = try #require(fixture.assistant.transcript.first { $0.role == .user })
        #expect(question.seen?.held == true)
        #expect(question.seen?.pictures.isEmpty == false)
        #expect(!fixture.assistant.transcript.contains { $0.role == .error })
    }

    /// The page was read but no picture came (the capture failed some other way): the page's text is kept, so it holds.
    @Test
    func aPageReadWithoutAPictureIsStillHeld() async throws {
        let fixture = Fixture(mode: "auto", scene: Self.chrome)
        defer { fixture.remove() }
        fixture.assistant.captureDisplay = { _ in throw ScreenCaptureError.noDisplay }
        fixture.assistant.readPage = { _ in Self.page }

        fixture.assistant.question = "what's here"
        fixture.assistant.ask()
        try await fixture.answered()

        let question = try #require(fixture.assistant.transcript.first { $0.role == .user })
        #expect(question.seen?.held == true)
        #expect(question.seen?.pageText?.contains("Add to cart") == true)
        #expect(question.seen?.pictures.isEmpty == true)
        #expect(fixture.client.sentText.contains("Add to cart"))
        // Only a missing permission gets a row; other capture failures stay in the log, as before.
        #expect(!fixture.assistant.transcript.contains { $0.role == .error })
    }

    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-held-\(UUID().uuidString)")
        let assistant: Assistant
        let client = ChatNowLineTests.RecordingClient()

        init(mode: String, scene: ScreenContext?) {
            var config = Config()
            config.apiKey = "fixture-no-network"
            config.screenshotMode = mode
            let registry = ToolRegistry(root: root, runner: ScriptRunner(config: config))
            let root = root
            let learning = WatchLearnSession(operations: .init(
                start: { _ in }, stop: { Recording(dir: root, events: [], meta: WatchMeta(startedAt: "test", clicks: 0)) }, abandon: {},
                summarize: { _, _, _ in throw ClaudeError(message: "Not recording") }, write: { _ in [] }, reload: {}
            ))
            assistant = Assistant(config: config, watcher: ContextWatcher(), registry: registry, shell: ShellState(), learning: learning)
            assistant.askScene = { scene }
            assistant.readPage = { _ in nil }
            assistant.useConnection(client)
        }

        /// Waits until the question was sent and its answer landed.
        func answered() async throws {
            let end = Date().addingTimeInterval(30)
            while Date() < end, client.asked == 0 || assistant.chatBusy {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
