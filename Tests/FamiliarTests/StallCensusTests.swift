import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Familiar

/// #363: a reported main-thread stall also records Noteling's own windows (geometry and state only), HID idle
/// at executionStarted, and whether the sampled main thread was in RenderBox. Nothing of this runs when the
/// main thread is healthy, and no window title can reach the output.
@Suite
struct StallCensusTests {
    static let title = "SECRET-WINDOW-TITLE-7f3c Inbox (3)"

    // MARK: window-server list

    @Test func serverWindowsKeepOnlyThisPidAndNeverTheName() throws {
        let list: [[String: Any]] = [
            [kCGWindowOwnerPID as String: NSNumber(value: 4242), kCGWindowNumber as String: NSNumber(value: 77),
             kCGWindowLayer as String: NSNumber(value: 3), kCGWindowIsOnscreen as String: NSNumber(value: true),
             kCGWindowAlpha as String: NSNumber(value: 0.5), kCGWindowName as String: Self.title,
             kCGWindowOwnerName as String: "Noteling",
             kCGWindowBounds as String: ["X": 10.4, "Y": 20.6, "Width": 360, "Height": 400]],
            [kCGWindowOwnerPID as String: NSNumber(value: 999), kCGWindowNumber as String: NSNumber(value: 5),
             kCGWindowName as String: "other app"],
        ]
        let windows = StallCensus.serverWindows(list, pid: 4242)
        #expect(windows == [.init(number: 77, layer: 3, x: 10, y: 21, width: 360, height: 400, onscreen: true, alpha: 0.5)])
        let json = String(decoding: try JSONEncoder().encode(windows), as: UTF8.self)
        #expect(!json.contains("SECRET"), "a window title reached the census: \(json)")
        #expect(!json.contains("other app"))
    }

    // MARK: sample scan

    static let stalledSample = """
    Call graph:
        159 Thread_129766201: Main Thread   DispatchQueue_<multiple>
        + 159 start  (in dyld) + 6992  [0x1]
        +   159 -[RBLayer display]  (in RenderBox) + 100  [0x2]
        +     159 -[RBLayer displayWithBounds:callback:]  (in RenderBox) + 80  [0x3]
        +       159 RB::SharedSurfaceClient::waitForCommitId(unsigned long long)  (in RenderBox) + 40  [0x4]
        159 Thread_129766304: com.apple.NSEventThread
        + 159 -[RBLayer display]  (in RenderBox) + 100  [0x5]
        + 159 waitForCommitId  (in RenderBox)
    """

    @Test func scanCountsRenderBoxFramesOnlyOnTheMainThread() {
        let scan = StallCensus.scan(sample: Self.stalledSample)
        #expect(scan == .init(mainThreadFound: true, rbLayerDisplayLines: 2, waitForCommitLines: 1))
    }

    @Test func scanOfASampleWithoutRenderBoxSaysSo() {
        let text = """
            12 Thread_1: Main Thread   DispatchQueue_1: com.apple.main-thread  (serial)
            + 12 mach_msg2_trap  (in libsystem_kernel.dylib)
        """
        #expect(StallCensus.scan(sample: text) == .init(mainThreadFound: true, rbLayerDisplayLines: 0, waitForCommitLines: 0))
        #expect(StallCensus.scan(sample: "garbage") == .init(mainThreadFound: false, rbLayerDisplayLines: 0, waitForCommitLines: 0))
    }

    // MARK: watchdog wiring

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func hit(_ k: String) { lock.lock(); counts[k, default: 0] += 1; lock.unlock() }
        func count(_ k: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[k] ?? 0 }
    }

    static func diagnostics(_ dir: URL, _ calls: Calls, sample: String? = stalledSample) -> MainThreadDiagnostics {
        let providers = MainThreadDiagnostics.Providers(
            serverWindows: {
                calls.hit("server")
                return [.init(number: 77, layer: 3, x: 0, y: 0, width: 360, height: 400, onscreen: true, alpha: 1)]
            },
            appWindows: {
                calls.hit("app")
                return [.init(number: 77, windowClass: "PeekPanel", level: 3, visible: true, occlusionVisible: true, alpha: 1)]
            },
            hidIdleSeconds: { calls.hit("idle"); return 612 },
            sample: { _, destination in
                calls.hit("sample")
                guard let sample else { return .failed }
                try? sample.write(to: destination, atomically: true, encoding: .utf8)
                return .saved
            })
        return MainThreadDiagnostics(directory: dir, providers: providers, clock: { 0 })
    }

    static func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stall-census-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func events(_ dir: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: dir.appendingPathComponent("events.jsonl"), encoding: .utf8)
        return try text.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func healthyHeartbeatsNeverTakeACensusOrASample() throws {
        let dir = Self.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let d = Self.diagnostics(dir, calls)
        d.markForTesting(.chatSubmitted)
        for tick in 0..<40 {
            let now = Double(tick) / 2
            let token = try #require(d.pollForTesting(at: now))
            d.acknowledgeForTesting(token, at: now + 0.01)
        }
        d.flushForTesting()
        #expect(calls.count("server") == 0)
        #expect(calls.count("app") == 0)
        #expect(calls.count("sample") == 0)
        #expect(calls.count("idle") == 0, "HID idle is read only at executionStarted")
    }

    @Test func aReportedStallRecordsWindowsIdleAndRenderBoxFramesOnce() throws {
        let dir = Self.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let d = Self.diagnostics(dir, calls)
        d.markForTesting(.executionStarted)
        let token = try #require(d.pollForTesting(at: 10))
        d.pollForTesting(at: 13)          // reported: 3 s
        d.pollForTesting(at: 14)          // same episode, not reported again
        d.flushForTesting()
        d.acknowledgeForTesting(token, at: 15)
        d.flushForTesting()

        #expect(calls.count("idle") == 1)
        #expect(calls.count("server") == 1)
        #expect(calls.count("sample") == 1)
        #expect(calls.count("app") == 1)

        let events = try Self.events(dir)
        let stalled = try #require(events.first { $0["kind"] as? String == "main-thread-stalled" })
        let windows = try #require(stalled["windows"] as? [[String: Any]])
        #expect(windows.first?["number"] as? Int == 77 && windows.first?["layer"] as? Int == 3)
        #expect(windows.first?["onscreen"] as? Bool == true)
        let phases = try #require(stalled["recentPhases"] as? [[String: Any]])
        #expect(phases.last?["phase"] as? String == "executionStarted")
        #expect(phases.last?["hidIdleSeconds"] as? Int == 612)

        let saved = try #require(events.first { $0["kind"] as? String == "sample-saved" })
        let scan = try #require(saved["sampleScan"] as? [String: Any])
        #expect(scan["mainThreadFound"] as? Bool == true)
        #expect(scan["rbLayerDisplayLines"] as? Int == 2)
        #expect(scan["waitForCommitLines"] as? Int == 1)

        let recovered = try #require(events.first { $0["kind"] as? String == "main-thread-recovered" })
        let app = try #require(recovered["appWindows"] as? [[String: Any]])
        #expect(app.first?["windowClass"] as? String == "PeekPanel")
        #expect(app.first?["number"] as? Int == 77)
    }

    @Test func otherPhasesCarryNoIdleField() throws {
        let dir = Self.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let d = Self.diagnostics(dir, calls)
        d.markForTesting(.chatSubmitted)
        d.markForTesting(.requestFinished)
        d.flushForTesting()
        let text = try String(contentsOf: dir.appendingPathComponent("events.jsonl"), encoding: .utf8)
        #expect(!text.contains("hidIdleSeconds"))
        #expect(calls.count("idle") == 0)
    }

    // MARK: live app windows never carry a title

    @MainActor
    @Test func liveAppWindowCensusNeverContainsATitle() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 50, height: 50),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = Self.title
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let census = StallCensus.liveAppWindows()
        let json = String(decoding: try JSONEncoder().encode(census), as: UTF8.self)
        #expect(!json.contains("SECRET"), "a window title reached the census: \(json)")
        #expect(census.contains { $0.number == window.windowNumber }, "the census must include the titled window for this check to mean anything")
    }
}
