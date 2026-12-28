import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #393 r2 (B), Quill 06:14Z 12-21: `--warm-ax` runs across separate calls, so the caller enforces "don't warm that
/// pid again". Every --warm-ax report carries `unresolvedRestores` ([] when clean; {pid, bundle, flag, error} with
/// the raw AXError otherwise); without --warm-ax it is absent. `warmAX` is unchanged.
@Suite @MainActor
struct WarmAXUnresolvedTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"
    static let bundle = "com.example.native"

    private func run(_ extra: [String], flags: NativeFlags?) -> (Int32, String, HeadlessRead.Report) {
        var browser = HeadlessReadTests.browser(HeadlessReadTests.Told(), pages: [nil], windows: [nil])
        var t: TimeInterval = 100
        browser.now = { t }
        browser.wait = { t += $0 }
        if var flags { flags.webArea = { true }; browser.nativeFlags = { _ in flags } }
        var out: [String] = []
        let code = HeadlessRead.run(["--find", "7", "--app", Self.bundle] + extra, browser: browser) { out.append($0) }
        return (code, out[0], try! JSONDecoder().decode(HeadlessRead.Report.self, from: Data(out[0].utf8)))
    }

    private var me: (pid: Int32, bundle: String) {
        (NSRunningApplication.current.processIdentifier, NSRunningApplication.current.bundleIdentifier ?? Self.bundle)
    }

    @Test func cleanRestoreReportsAnEmptyList() {
        let flags = NativeFlags(get: { _ in false }, write: { _, _ in .success })
        let (_, raw, report) = run(["--warm-ax"], flags: flags)
        #expect(report.warmAX == ["restored", "restored"])
        #expect(report.unresolvedRestores == [])
        #expect(raw.contains("\"unresolvedRestores\":[]"))
    }

    @Test func restoreFailedIsOneEntryWithTheRawError() {
        let flags = NativeFlags(get: { $0 == Self.manual ? false : true },
                                write: { _, on in on ? .success : .cannotComplete })
        let (_, _, report) = run(["--warm-ax"], flags: flags)
        #expect(report.warmAX == ["restore_failed", "already_on"])
        #expect(report.unresolvedRestores == [TargetWindow.UnresolvedRestore(pid: me.pid, bundle: me.bundle, flag: Self.manual,
                                                                             error: AXError.cannotComplete.rawValue)])
    }

    /// read-r7's statuses: manual unknown, enhanced off with both writes failing.
    @Test func setAndRestoreFailedIsOneEntryWithTheRawError() {
        let flags = NativeFlags(get: { $0 == Self.manual ? nil : false }, write: { _, _ in .cannotComplete })
        let (_, _, report) = run(["--warm-ax"], flags: flags)
        #expect(report.warmAX == ["unknown", "set_and_restore_failed"])
        #expect(report.unresolvedRestores == [TargetWindow.UnresolvedRestore(pid: me.pid, bundle: me.bundle, flag: Self.enhanced,
                                                                             error: AXError.cannotComplete.rawValue)])
    }

    /// The restore answers -25205 or -25208 and the flag still reads on. (Reading off is restored: #411.)
    @Test func unsupportedOrNotImplementedRestoresCountWhileTheFlagReadsOn() {
        for code in [AXError.attributeUnsupported, .notImplemented] {
            var on = false
            let flags = NativeFlags(get: { $0 == Self.enhanced ? on : true },
                                    write: { _, want in if want { on = true }; return want ? .success : code })
            let (_, _, report) = run(["--warm-ax"], flags: flags)
            #expect(report.unresolvedRestores?.map(\.error) == [code.rawValue])
            #expect(report.unresolvedRestores?.map(\.flag) == [Self.enhanced])
        }
    }

    @Test func withoutWarmAXTheFieldIsAbsent() {
        let (_, raw, report) = run([], flags: nil)
        #expect(report.unresolvedRestores == nil)
        #expect(!raw.contains("unresolvedRestores"))
        #expect(report.warmAX == nil)
    }

    @Test func aWarmAXRefusalStillCarriesTheEmptyList() {
        var browser = HeadlessReadTests.browser(HeadlessReadTests.Told(), pages: [nil])
        browser.nativeFlags = { _ in NativeFlags(get: { _ in false }, write: { _, _ in .success }) }
        var out: [String] = []
        let code = HeadlessRead.run(["--find", "7", "--warm-ax"], browser: browser) { out.append($0) }   // no native --app
        #expect(code == HeadlessRead.Exit.usage.rawValue)
        #expect(out[0].contains("\"unresolvedRestores\":[]"))
    }

    /// The Bool form NativeFlags already had keeps working (AnyAppTests); a false write maps to AXError.failure.
    @Test func theBoolSetFormStillReportsAFailedRestore() {
        let flags = NativeFlags(get: { _ in false }, set: { _, on in on })
        let (_, _, report) = run(["--warm-ax"], flags: flags)
        #expect(report.warmAX == ["restore_failed", "restore_failed"])
        #expect(report.unresolvedRestores?.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(report.unresolvedRestores?.allSatisfy { $0.error == AXError.failure.rawValue } == true)
    }
}
