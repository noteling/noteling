import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// Quill 21:43Z 12-18 (from Juniper's #392 note): the background warm-up must follow HeadlessRead's NativeFlags
/// rules. Set only a flag that reads off; never write one we could not read (another assistive tool may own it);
/// unwind in reverse; restore only what we set; a failed set can be a timed-out reply, so it is unwound too.
@Suite
struct AXWarmUpFlagTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"

    final class FakeApp: @unchecked Sendable {
        var values: [String: Bool?]
        var failing: Set<String> = []
        var writes: [String] = []
        init(manual: Bool?, enhanced: Bool?) { values = [AXWarmUpFlagTests.manual: manual, AXWarmUpFlagTests.enhanced: enhanced] }
        func get(_ a: String) -> Bool? { values[a] ?? nil }
        func set(_ a: String, _ on: Bool) -> AXError {
            writes.append("\(a)=\(on)")
            if failing.contains(a) && on { return .cannotComplete }
            values[a] = on
            return .success
        }
    }

    private func warm(_ app: FakeApp) -> TargetWindow.AXWarmUp {
        TargetWindow.setWarmUpFlags(get: app.get, set: app.set)
    }
    private func unwind(_ w: TargetWindow.AXWarmUp, _ app: FakeApp) {
        TargetWindow.unwindWarmUpFlags(w, set: app.set)
    }

    @Test func unknownFlagsAreNeitherWrittenNorRestored() {
        let app = FakeApp(manual: nil, enhanced: nil)
        let w = warm(app)
        #expect(app.writes.isEmpty)
        unwind(w, app)
        #expect(app.writes.isEmpty)
    }

    @Test func alreadyOnFlagsAreNotWritten() {
        let app = FakeApp(manual: true, enhanced: true)
        let w = warm(app)
        #expect(app.writes.isEmpty)
        unwind(w, app)
        #expect(app.writes.isEmpty)
        #expect(app.values[Self.manual] == true && app.values[Self.enhanced] == true)
    }

    @Test func offFlagsAreSetThenRestoredInReverse() {
        let app = FakeApp(manual: false, enhanced: false)
        let w = warm(app)
        #expect(app.writes == ["\(Self.manual)=true", "\(Self.enhanced)=true"])
        app.writes = []
        unwind(w, app)
        #expect(app.writes == ["\(Self.enhanced)=false", "\(Self.manual)=false"])
    }

    @Test func aFailedSetIsStillUnwound() {
        let app = FakeApp(manual: false, enhanced: false)
        app.failing = [Self.enhanced]
        let w = warm(app)
        #expect(app.writes == ["\(Self.manual)=true", "\(Self.enhanced)=true"])
        app.writes = []
        unwind(w, app)
        #expect(app.writes == ["\(Self.enhanced)=false", "\(Self.manual)=false"])
    }

    @Test func onlyTheOffFlagIsTouchedWhenTheOtherIsUnknownOrOn() {
        let a = FakeApp(manual: nil, enhanced: false)
        let wa = warm(a)
        unwind(wa, a)
        #expect(a.writes == ["\(Self.enhanced)=true", "\(Self.enhanced)=false"])
        let b = FakeApp(manual: false, enhanced: true)
        let wb = warm(b)
        unwind(wb, b)
        #expect(b.writes == ["\(Self.manual)=true", "\(Self.manual)=false"])
        #expect(b.values[Self.enhanced] == true)
    }

    @Test func theReadStateOfEachFlagIsLogged() {
        #expect(TargetWindow.warmUpReadLine(manual: false, enhanced: nil) == "target: warm-up flags manual=off enhanced=unknown")
        #expect(TargetWindow.warmUpReadLine(manual: nil, enhanced: true) == "target: warm-up flags manual=unknown enhanced=on")
    }

    @Test func anEmptyWarmUpRestoresNothing() {
        let app = FakeApp(manual: nil, enhanced: nil)
        unwind(TargetWindow.AXWarmUp(), app)
        #expect(app.writes.isEmpty)
    }
}
