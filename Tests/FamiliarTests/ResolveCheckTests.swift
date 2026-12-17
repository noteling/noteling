import AppKit
import Foundation
import Testing
@testable import Familiar

/// #336: `--click NAME --prepare --resolve-check` also runs the press's own re-find (#331's `LivePress.resolve`) and
/// reports `resolve_stage`: "ok" or the same stage codes. It is read-only: the press it returns is never called, the
/// token is never spent, and the browser is touched no more than by a plain `--prepare` (no extra hold, nudge, wait or
/// read), so nothing is posted and focus doesn't move.
@Suite @MainActor
struct ResolveCheckTests {
    typealias C = HeadlessClickTests

    final class Count { var presses = 0, spends = 0, resolves = 0 }

    struct Ran {
        var code: Int32
        var report: HeadlessClick.Report
        var line: String
        var n: Count
        var told: HeadlessReadTests.Told
    }

    func prepare(_ extra: [String] = ["--resolve-check"], page given: PageSnapshot? = nil,
                 _ resolved: @escaping (Count) -> LivePress.Resolved = { n in .press { n.presses += 1; return 0 } }) -> Ran {
        let page = given ?? C.shop()
        let told = HeadlessReadTests.Told()
        let n = Count()
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: [page, page]),
                                        isFront: { _ in true }, spend: { _ in n.spends += 1; return true },
                                        resolve: { _, _ in n.resolves += 1; return resolved(n) })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", "Add to cart", "--prepare", "--json", "--token", C.key] + extra,
                                     hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return Ran(code: code, report: report, line: out[0], n: n, told: told)
    }

    static let allStages: [LivePress.Stage] = [.noFrame, .pointLookupMiss, .noPressable, .roleMismatch, .nameMismatch,
                                               .disabled, .axpressError]

    /// What a plain prepare does to the browser, for comparing: the check must add nothing to it.
    func touches(_ t: HeadlessReadTests.Told) -> [Int] { [t.holds, t.nudges, t.reads, t.settles, t.waits, t.windowReads] }

    @Test(arguments: allStages)
    func everyStageIsReportedAndNothingIsPressedSpentOrPosted(stage: LivePress.Stage) {
        let plain = prepare([])
        let ran = prepare { _ in .failed(stage, nil) }
        #expect(ran.n.resolves == 1)
        #expect(ran.report.resolve_stage == stage.rawValue)
        #expect(ran.n.presses == 0 && ran.n.spends == 0)
        #expect(touches(ran.told) == touches(plain.told))
        // The prepare itself is unchanged: same exit, ok, tokens; no fire-only keys.
        #expect(ran.code == plain.code && ran.report.ok == plain.report.ok)
        #expect(ran.report.page_token == plain.report.page_token && ran.report.hit_token == plain.report.hit_token)
        #expect(ran.report.pressed == nil && ran.report.stage == nil && ran.report.ax_status == nil)
    }

    @Test func aControlThePressWouldFindIsOkAndItsPressIsNeverCalled() {
        let plain = prepare([])
        let ran = prepare()
        #expect(ran.n.resolves == 1 && ran.report.resolve_stage == "ok")
        #expect(ran.n.presses == 0 && ran.n.spends == 0)
        #expect(touches(ran.told) == touches(plain.told))
        #expect(ran.code == 0 && ran.report.ok && ran.report.resolve_ax_status == nil && !ran.line.contains("resolve_ax_status"))
    }

    @Test func aPointLookupMissCarriesItsAXError() {
        let ran = prepare { _ in .failed(.pointLookupMiss, AXError.cannotComplete.rawValue) }
        #expect(ran.report.resolve_stage == "point_lookup_miss")
        #expect(ran.report.resolve_ax_status == AXError.cannotComplete.rawValue)
        #expect(ran.n.presses == 0 && ran.n.spends == 0)
    }

    @Test func withoutTheFlagNothingIsResolvedAndNoKeyAppears() {
        let ran = prepare([])
        #expect(ran.n.resolves == 0 && ran.report.resolve_stage == nil && !ran.line.contains("resolve_"))
    }

    @Test func aRefusedPrepareIsNotChecked() {
        let ran = prepare(page: HeadlessReadTests.empty)
        #expect(ran.code != 0 && ran.n.resolves == 0 && ran.report.resolve_stage == nil && !ran.line.contains("resolve_"))
    }

    /// A refusal with exactly one exact hit (the control is disabled): still not checked, since only a prepare
    /// that succeeded is.
    @Test func aRefusedPrepareWithOneExactHitIsNotChecked() {
        let off = C.shop([HeadlessReadTests.element("AXButton", "Add to cart", CGRect(x: 0, y: 0, width: 9, height: 9),
                                                    enabled: false)])
        let ran = prepare(page: off)
        #expect(ran.code != 0 && !ran.report.ok)
        #expect(ran.n.resolves == 0 && ran.report.resolve_stage == nil && !ran.line.contains("resolve_"))
    }

    /// Only a point lookup miss carries the AXError; a status that comes with any other stage is dropped.
    @Test(arguments: allStages.filter { $0 != .pointLookupMiss })
    func onlyALookupMissCarriesAStatus(stage: LivePress.Stage) {
        let ran = prepare { _ in .failed(stage, AXError.cannotComplete.rawValue) }
        #expect(ran.report.resolve_stage == stage.rawValue)
        #expect(ran.report.resolve_ax_status == nil && !ran.line.contains("resolve_ax_status"))
    }

    /// Two asks that differ only by the flag are different asks.
    @Test func theFlagIsPartOfTheAsk() throws {
        let t = ["--click", "Add to cart", "--prepare", "--json", "--token", C.key]
        let with = try HeadlessClick.ask(t + ["--resolve-check"]).get(), without = try HeadlessClick.ask(t).get()
        #expect(with != without)
    }

    @Test func itGoesWithAPreparedNamedClickOnly() {
        let t = ["--json", "--token", C.key, "--resolve-check"]
        let tokens = C().expect(C.shop())
        #expect(throws: (any Error).self) {
            try HeadlessClick.ask(["--click", "Add to cart", "--fire", "--expect", tokens.0 + "," + tokens.1] + t).get()
        }
        #expect(throws: (any Error).self) { try HeadlessClick.askAt(["--click-at", "5,5", "--prepare"] + t).get() }
        #expect(throws: (any Error).self) { try HeadlessClick.askType(["--type", "milk", "--into", "Search", "--prepare"] + t).get() }
        #expect((try? HeadlessClick.ask(["--click", "Add to cart", "--prepare"] + t).get())?.resolveCheck == true)
    }
}
