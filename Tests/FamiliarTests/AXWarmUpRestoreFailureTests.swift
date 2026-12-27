import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #393 r2 (Quill 06:11Z/06:12Z 12-21, after read-r7 returned warmAX ["unknown","set_and_restore_failed"] on
/// ChatGPT): a restore that does not succeed, for any reason, is reported in the result, blocks that app's
/// warm-up for the rest of the run, and no set is retried. The rest of the unwind still runs.
@Suite
struct AXWarmUpRestoreFailureTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"

    /// read-r7's statuses as inputs: manual unreadable (unknown); enhanced read off, its set failed and its
    /// restore failed (set_and_restore_failed).
    final class ReadR7App: @unchecked Sendable {
        var writes: [String] = []
        func get(_ a: String) -> Bool? { a == AXWarmUpRestoreFailureTests.manual ? nil : false }
        func set(_ a: String, _ on: Bool) -> AXError { writes.append("\(a)=\(on)"); return .cannotComplete }
    }

    @Test func readR7StatusesAreReportedAndBlockTheApp() {
        let app = ReadR7App()
        let blocks = TargetWindow.WarmUpBlocks()
        let w = TargetWindow.warmUp(pid: 41, blocks: blocks, get: app.get, set: app.set)
        #expect(w.attempted == [Self.enhanced])            // unknown manual is never written
        let unresolved = TargetWindow.restore(w, pid: 41, bundle: "com.openai.chat", blocks: blocks, set: app.set)
        #expect(unresolved == [TargetWindow.UnresolvedRestore(pid: 41, bundle: "com.openai.chat", flag: Self.enhanced,
                                                              error: AXError.cannotComplete.rawValue)])
        #expect(blocks.isBlocked(41))
        #expect(!blocks.isBlocked(42))
        #expect(app.writes == ["\(Self.enhanced)=true", "\(Self.enhanced)=false"])
    }

    @Test func aBlockedAppIsNeverWrittenAgain() {
        let app = ReadR7App()
        let blocks = TargetWindow.WarmUpBlocks()
        let w = TargetWindow.warmUp(pid: 9, blocks: blocks, get: app.get, set: app.set)
        _ = TargetWindow.restore(w, pid: 9, bundle: "b", blocks: blocks, set: app.set)
        app.writes = []
        let again = TargetWindow.warmUp(pid: 9, blocks: blocks, get: app.get, set: app.set)
        #expect(again.attempted.isEmpty)
        #expect(TargetWindow.restore(again, pid: 9, bundle: "b", blocks: blocks, set: app.set).isEmpty)
        #expect(app.writes.isEmpty)
    }

    /// Mirrors AnyAppTests.warmAXReportsFailedSetAndFailedRestore (NativeFlags): manual's enable succeeds,
    /// enhanced's enable fails, both restores fail. Both restores are still attempted, in reverse.
    @Test func dualFailureStillRunsTheRemainingUnwind() {
        var calls: [String] = []
        let set: (String, Bool) -> AXError = { key, value in
            calls.append("\(key)=\(value)")
            return key == Self.manual && value ? .success : .cannotComplete
        }
        let blocks = TargetWindow.WarmUpBlocks()
        let w = TargetWindow.warmUp(pid: 5, blocks: blocks, get: { _ in false }, set: set)
        let result = TargetWindow.unwindWarmUpFlags(w, set: set)
        #expect(calls == ["\(Self.manual)=true", "\(Self.enhanced)=true", "\(Self.enhanced)=false", "\(Self.manual)=false"])
        #expect(result.restored.isEmpty)
        #expect(result.failed.map(\.flag) == [Self.enhanced, Self.manual])
        let unresolved = TargetWindow.restore(w, pid: 5, bundle: "b", blocks: blocks, set: set)
        #expect(unresolved.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(blocks.isBlocked(5))
    }

    /// The log filter (warmUpSetFailed) drops attributeUnsupported/notImplemented, but the result must not when the
    /// flag can't be read back as off: it is unresolved and blocks the app. (Reading off is restored: #411.)
    @Test func unsupportedOrNotImplementedRestoresCountAsUnresolvedUnlessTheFlagReadsOff() {
        for (code, reads) in [(AXError.attributeUnsupported, nil), (.attributeUnsupported, true),
                              (.notImplemented, nil), (.notImplemented, true)] as [(AXError, Bool?)] {
            let blocks = TargetWindow.WarmUpBlocks()
            let unresolved = TargetWindow.restore(TargetWindow.AXWarmUp(attempted: [Self.manual]), pid: 4, bundle: "b",
                                                  blocks: blocks, get: { _ in reads }, set: { _, _ in code })
            #expect(unresolved == [TargetWindow.UnresolvedRestore(pid: 4, bundle: "b", flag: Self.manual, error: code.rawValue)])
            #expect(blocks.isBlocked(4))
        }
    }

    @Test func aCleanRestoreReportsWhatItRestoredAndDoesNotBlock() {
        let blocks = TargetWindow.WarmUpBlocks()
        let w = TargetWindow.AXWarmUp(attempted: [Self.manual, Self.enhanced])
        let result = TargetWindow.unwindWarmUpFlags(w, set: { _, _ in .success })
        #expect(result.restored == [Self.enhanced, Self.manual])
        #expect(result.failed.isEmpty)
        #expect(TargetWindow.restore(w, pid: 3, bundle: "b", blocks: blocks, set: { _, _ in .success }).isEmpty)
        #expect(!blocks.isBlocked(3))
    }

    @Test func backgroundClickPrintsEachUnresolvedRestoreAndOneMachineLine() {
        #expect(TargetWindow.unresolvedLines([]).isEmpty)
        let u = TargetWindow.UnresolvedRestore(pid: 41, bundle: "com.openai.chat", flag: Self.enhanced, error: -25204)
        #expect(TargetWindow.unresolvedLines([u]) == [
            "unresolved restore: AXEnhancedUserInterface error -25204 in com.openai.chat pid 41",
            #"unresolved_restores: [{"bundle":"com.openai.chat","error":-25204,"flag":"AXEnhancedUserInterface","pid":41}]"#,
        ])
    }
}
