import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #411: Chrome answers -25208 (notImplemented) to a write of AXEnhancedUserInterface that did land (#326 probe r2b).
/// On that code, or -25205, the flag is read back once and its value decides; every other error counts as before.
@Suite @MainActor
struct WarmUpReadbackTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"
    static let misleading: [AXError] = [.notImplemented, .attributeUnsupported]

    /// Manual can't be read, as on Chrome 159. A write of enhanced answers `code`, and lands unless `stuck` lists it.
    final class Chrome: @unchecked Sendable {
        var value: Bool? = false
        var code: AXError
        var stuck: Set<Bool>
        var unreadableAfterOff = false
        var trace: [String] = []
        init(_ code: AXError, stuck: Set<Bool> = []) { self.code = code; self.stuck = stuck }
        func get(_ a: String) -> Bool? {
            guard a == WarmUpReadbackTests.enhanced else { return nil }
            trace.append("read"); return value
        }
        func set(_ a: String, _ on: Bool) -> AXError {
            trace.append(on ? "on" : "off")
            if !stuck.contains(on) { value = on }
            if !on && unreadableAfterOff { value = nil }
            return code
        }
    }

    private func task(_ app: Chrome, _ blocks: TargetWindow.WarmUpBlocks) -> [TargetWindow.UnresolvedRestore] {
        let w = TargetWindow.warmUp(pid: 7, blocks: blocks, get: app.get, set: app.set)
        return TargetWindow.restore(w, pid: 7, bundle: "com.google.Chrome", blocks: blocks, get: app.get, set: app.set)
    }

    // MARK: background tasks

    @Test func aMisleadingCodeLeavesTheAppFreeForASecondTask() {
        for code in Self.misleading {
            let app = Chrome(code), blocks = TargetWindow.WarmUpBlocks()
            #expect(task(app, blocks) == [])
            #expect(!blocks.isBlocked(7))
            #expect(app.value == false)
            app.trace = []
            #expect(task(app, blocks) == [])
            #expect(app.trace.filter { $0 != "read" } == ["on", "off"])     // the second task warms it up again
        }
    }

    @Test func aFlagThatReadsBackOffCountsAsRestored() {
        for code in Self.misleading {
            let app = Chrome(code); app.value = true
            let out = TargetWindow.unwindWarmUpFlags(.init(attempted: [Self.enhanced]), get: app.get, set: app.set)
            #expect(out == TargetWindow.WarmUpUnwind(restored: [Self.enhanced], failed: []))
            #expect(app.trace == ["off", "read"])                          // one write, one read back
        }
    }

    @Test func aFlagStillOnOrUnreadableIsUnresolvedAndBlocks() {
        for code in Self.misleading {
            for unreadable in [false, true] {
                let app = Chrome(code, stuck: [false]), blocks = TargetWindow.WarmUpBlocks()
                app.unreadableAfterOff = unreadable
                #expect(task(app, blocks) == [.init(pid: 7, bundle: "com.google.Chrome", flag: Self.enhanced, error: code.rawValue)])
                #expect(blocks.isBlocked(7))
                #expect(app.trace.filter { $0 == "off" }.count == 1)       // the write is never retried
            }
        }
    }

    @Test func anyOtherErrorIsUnresolvedWithoutAReadBack() {
        for code in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] {
            let app = Chrome(code), blocks = TargetWindow.WarmUpBlocks()
            app.value = true
            let out = TargetWindow.restore(.init(attempted: [Self.enhanced]), pid: 7, bundle: "b", blocks: blocks,
                                           get: app.get, set: app.set)
            #expect(out.map(\.error) == [code.rawValue])
            #expect(blocks.isBlocked(7))
            #expect(app.trace == ["off"])
        }
    }

    /// The whole step a task runs at its end, not just its pure core.
    @Test func theTargetsOwnRestoreReadsBack() {
        let ax = AXUIElementCreateApplication(-23473)
        let target = TargetWindow(pid: -23473, bundleID: "b", appName: "Fixture", cgWindowID: 1, axApp: ax, axWindow: ax,
                                  toolkit: .chromium, backingScale: 1, scWindow: nil, frameCG: .zero, title: "Form")
        let app = Chrome(.notImplemented), blocks = TargetWindow.WarmUpBlocks(); app.value = true
        #expect(target.restoreAccessibility(.init(attempted: [Self.enhanced]), blocks: blocks, get: app.get, set: app.set) == [])
        #expect(!blocks.isBlocked(-23473))
    }

    // MARK: --warm-ax

    private func warmAX(_ app: Chrome) -> ([String], [Int32]) {
        var flags = NativeFlags(get: app.get, write: app.set)
        var t: TimeInterval = 100
        flags.webArea = { true }
        let reading = flags.readReporting(wait: { t += $0 }, now: { t }, window: { nil })
        return (reading.status, reading.unresolved.map(\.error))
    }

    @Test func warmAXReportsWhatTheFlagReads() {
        for code in Self.misleading {
            let app = Chrome(code)
            var (status, errors) = warmAX(app)
            #expect(status == ["unknown", "restored"] && errors == [])
            #expect(app.trace == ["read", "on", "read", "off", "read"])

            (status, errors) = warmAX(Chrome(code, stuck: [true]))          // turning it on did nothing
            #expect(status == ["unknown", "set_failed"] && errors == [])

            (status, errors) = warmAX(Chrome(code, stuck: [false]))         // turning it off did nothing
            #expect(status == ["unknown", "restore_failed"] && errors == [code.rawValue])

            let lost = Chrome(code); lost.unreadableAfterOff = true
            (status, errors) = warmAX(lost)
            #expect(status == ["unknown", "restore_failed"] && errors == [code.rawValue])
        }
    }

    @Test func warmAXStillReportsATimeoutWithoutAReadBack() {
        let app = Chrome(.cannotComplete)
        let (status, errors) = warmAX(app)
        #expect(status == ["unknown", "set_and_restore_failed"] && errors == [AXError.cannotComplete.rawValue])
        #expect(app.trace == ["read", "on", "off"])
    }
}
