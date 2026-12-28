import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #422: `--warm-ax` waited a fixed 0.5 s, but Chrome's web area came about 2 s after one write and never while the
/// flag was written again (#326 probe r2b). It now writes each flag once, looks for up to 5 s, reads once and restores.
/// A web area that was there all along may still be empty, so after a write the read never comes before 0.5 s.
/// Stand-in app and clock: nothing here reads a real app, and no time passes.
@Suite @MainActor
struct WarmAXWaitTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"

    /// An app whose web area comes `builds` seconds after the last time a flag was turned on, as Chrome's did.
    final class App: @unchecked Sendable {
        var t: TimeInterval = 100
        var flags: [String: Bool?] = [WarmAXWaitTests.manual: false, WarmAXWaitTests.enhanced: false]
        var answer = AXError.success
        var builds: TimeInterval?
        var thereAlready = false
        var quitsAt: TimeInterval?
        var lookTakes: TimeInterval = 0
        var writes: [String] = [], looks = 0, looksAfterQuit = 0, waits = 0, readAt: [TimeInterval] = []
        private var turnedOn: TimeInterval?
        private let window: PageSnapshot

        @MainActor init(builds: TimeInterval?) { self.builds = builds; window = AnyAppTests.snapshot() }
        var quit: Bool { quitsAt.map { t >= 100 + $0 } ?? false }
        var hasTree: Bool { !quit && (thereAlready || builds.map { b in turnedOn.map { t - $0 >= b } ?? false } ?? false) }

        func write(_ name: String, _ on: Bool) -> AXError {
            writes.append("\(name)=\(on)")
            if quit { return .invalidUIElement }
            flags[name] = .some(on)
            if on { turnedOn = t }
            return answer
        }
        func look() -> Bool {
            looks += 1
            if quit { looksAfterQuit += 1 }
            t += lookTakes
            return hasTree
        }
        func read() -> PageSnapshot? {
            readAt.append(t - 100)
            guard !quit else { return nil }
            var page = window
            if !hasTree { page.elements.removeAll { $0.label == "Join" } }   // the button inside the web area
            return page
        }
    }

    private func run(_ app: App, _ extra: [String] = ["--warm-ax"]) throws -> (code: Int32, raw: String, report: HeadlessRead.Report) {
        var browser = HeadlessReadTests.browser(HeadlessReadTests.Told(), pages: [nil])
        browser.nativeFlags = { _ in
            var flags = NativeFlags(get: { app.flags[$0] ?? nil }, write: app.write)
            flags.webArea = app.look
            flags.gone = { app.quit }
            return flags
        }
        browser.now = { app.t }
        browser.wait = { app.waits += 1; app.t += $0 }
        browser.readWindow = { _ in app.read() }
        var out: [String] = []
        let code = HeadlessRead.run(["--find", "Join", "--app", AnyAppTests.bundle] + extra, browser: browser) { out.append($0) }
        let raw = try #require(out.first)
        #expect(out.count == 1)
        return (code, raw, try JSONDecoder().decode(HeadlessRead.Report.self, from: Data(raw.utf8)))
    }

    private static let onceEach = ["\(manual)=true", "\(enhanced)=true", "\(enhanced)=false", "\(manual)=false"]

    @Test func aWebAreaThatComesAfterTwoSecondsIsInTheRead() throws {
        let app = App(builds: 2)
        let (code, raw, report) = try run(app)
        #expect(code == 0 && report.find?.count == 1)
        #expect(app.readAt == [2])                      // one read, as soon as it was there
        #expect(app.writes == Self.onceEach)            // never written again while waiting
        #expect(report.webAreaBefore == false && report.webArea == true && report.webAreaWaitMs == 2_000)
        #expect(raw.contains("\"webAreaBefore\":false") && raw.contains("\"webArea\":true") && raw.contains("\"webAreaWaitMs\":2000"))
        #expect(report.warmAX == ["restored", "restored"] && report.unresolvedRestores == [])
    }

    @Test func aWebAreaThatNeverComesIsReadOnceAtFiveSeconds() throws {
        let app = App(builds: nil)
        let (code, _, report) = try run(app)
        #expect(code == HeadlessRead.Exit.notFound.rawValue)
        #expect(app.readAt == [5])
        #expect(app.waits == 20)                        // about every 250 ms
        #expect(app.writes == Self.onceEach)
        #expect(report.webArea == false && report.webAreaWaitMs == 5_000)
        #expect(report.warmAX == ["restored", "restored"] && report.unresolvedRestores == [])
    }

    /// It may be empty still, so it gets the half second every warmed read had before #422, and no more.
    @Test func aWebAreaThereBeforeTheWriteIsReadAtHalfASecond() throws {
        let app = App(builds: nil)
        app.thereAlready = true
        let (code, raw, report) = try run(app)
        #expect(code == 0 && app.readAt == [0.5])
        #expect(app.writes == Self.onceEach)
        #expect(report.webAreaBefore == true && report.webArea == true && report.webAreaWaitMs == 500)
        #expect(raw.contains("\"webAreaBefore\":true"))
        #expect(report.warmAX == ["restored", "restored"])
    }

    @Test func aWebAreaThatComesWithinHalfASecondIsReadAtHalfASecond() throws {
        for builds in [0, 0.25] {                       // 0: there right after the write, so only a look before it says false
            let app = App(builds: builds)
            let (code, _, report) = try run(app)
            #expect(code == 0 && app.readAt == [0.5])
            #expect(report.webAreaBefore == false && report.webArea == true && report.webAreaWaitMs == 500)
        }
    }

    /// From half a second on, the next look that finds it ends the wait.
    @Test func aWebAreaThatComesJustAfterHalfASecondIsReadAtTheNextLook() throws {
        let app = App(builds: 0.6)
        let (_, _, report) = try run(app)
        #expect(app.readAt == [0.75] && report.webArea == true && report.webAreaWaitMs == 750)
    }

    @Test func theHalfSecondHoldsAfterAWriteThatAnsweredAnError() throws {
        let app = App(builds: nil)
        app.thereAlready = true
        app.answer = .cannotComplete
        let (_, _, report) = try run(app)
        #expect(app.readAt == [0.5] && report.webAreaBefore == true && report.webAreaWaitMs == 500)
    }

    @Test func aWebAreaJustInsideTheLimitCountsAndJustOutsideDoesNot() throws {
        #expect(try run(App(builds: 4.9)).report.webArea == true)
        #expect(try run(App(builds: 5.1)).report.webArea == false)
    }

    /// Slow looks use up the five seconds too: at most the look in progress runs past them.
    @Test func slowLooksCountTowardsTheLimit() throws {
        let app = App(builds: nil)
        app.lookTakes = 0.78125                         // the fifth look ends at 4.90625, so the last pause is cut short
        let (_, _, report) = try run(app)
        #expect(app.readAt == [6.5625])                 // one look before the write, then the last began 5 s after it
        #expect(report.webArea == false && report.webAreaWaitMs == 5_781)
    }

    @Test func withNoFlagWrittenItLooksOnceAndDoesNotWait() throws {
        for (manual, enhanced) in [(true, true), (nil, nil), (nil, true)] as [(Bool?, Bool?)] {
            let app = App(builds: nil)
            app.flags = [Self.manual: manual, Self.enhanced: enhanced]
            let (_, _, report) = try run(app)
            #expect(app.waits == 0 && app.looks == 1 && app.writes == [] && app.readAt == [0])
            #expect(report.webAreaBefore == false && report.webArea == false && report.webAreaWaitMs == 0)
        }
    }

    @Test func aWebAreaThereWithNoFlagWrittenIsReadAtOnce() throws {
        let app = App(builds: nil)
        app.thereAlready = true
        app.flags = [Self.manual: true, Self.enhanced: true]
        let (code, _, report) = try run(app)
        #expect(code == 0 && app.waits == 0 && app.looks == 1 && app.writes == [] && app.readAt == [0])
        #expect(report.webAreaBefore == true && report.webArea == true && report.webAreaWaitMs == 0)
    }

    /// A write that answered an error may still have landed (a late reply), so it is waited for like any other.
    @Test func aWriteThatAnsweredAnErrorIsWaitedForToo() throws {
        let app = App(builds: 2)
        app.answer = .cannotComplete
        let (_, _, report) = try run(app)
        #expect(app.readAt == [2] && app.writes == Self.onceEach)
        #expect(report.webArea == true)
        #expect(report.warmAX == ["set_and_restore_failed", "set_and_restore_failed"])
    }

    @Test func anAppThatQuitsEndsTheWaitAndTheRestoreIsStillReported() throws {
        let app = App(builds: 2)
        app.quitsAt = 1
        let (code, _, report) = try run(app)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && report.reason == "no_app_window")
        #expect(app.readAt == [1] && app.looksAfterQuit == 0)
        #expect(app.writes == Self.onceEach)
        #expect(report.webArea == false && report.webAreaWaitMs == 1_000)
        #expect(report.warmAX == ["restore_failed", "restore_failed"])
        #expect(report.unresolvedRestores?.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(report.unresolvedRestores?.allSatisfy { $0.error == AXError.invalidUIElement.rawValue } == true)
    }

    /// The half second is for an app that is still there: one that quits is noticed at the next look.
    @Test func anAppThatQuitsWithinHalfASecondIsNotWaitedForFurther() throws {
        let app = App(builds: nil)
        app.thereAlready = true
        app.quitsAt = 0.1
        let (code, _, report) = try run(app)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(app.readAt == [0.25] && app.waits == 1 && app.looksAfterQuit == 0)
        #expect(app.writes == Self.onceEach)
        #expect(report.webAreaBefore == true && report.webArea == false && report.webAreaWaitMs == 250)
        #expect(report.warmAX == ["restore_failed", "restore_failed"])
        #expect(report.unresolvedRestores?.map(\.flag) == [Self.enhanced, Self.manual])
    }

    @Test func aPlainReadNeitherLooksNorWaitsNorSaysSo() throws {
        let app = App(builds: 2)
        let (_, raw, report) = try run(app, [])
        #expect(app.looks == 0 && app.waits == 0 && app.writes == [] && app.readAt == [0])
        #expect(report.webAreaBefore == nil && report.webArea == nil && report.webAreaWaitMs == nil && !raw.contains("webArea"))
    }

    /// The search itself can be given up, so an app that stops answering doesn't hold a look open.
    @Test func aLookThatIsLateStopsWithoutAskingFurther() {
        var asked = 0
        func search(late: @escaping (Int) -> Bool) -> Bool {
            asked = 0
            return TargetWindow.hasWebArea(under: 0, role: { asked += 1; return $0 == 6 ? "AXWebArea" : "AXGroup" },
                                           children: { [$0 + 1] }, late: { late(asked) })
        }
        #expect(search { _ in false })
        #expect(!search { $0 >= 3 })
        #expect(asked == 3)
    }
}
