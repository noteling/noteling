import AppKit
import Foundation
import Testing
@testable import Familiar

/// #331: a fired `--click` that stops with "control_changed" after the spend says which step stopped it, as a code
/// (`stage`) and, for the two AX calls, their numeric AXError (`ax_status`). Reason, exit and pressed stay as before.
@Suite @MainActor
struct ClickStageTests {
    typealias C = HeadlessClickTests
    typealias S = LivePress.Seen

    static let hit = C.cart

    // MARK: - The pure check names the stage

    static func button(_ title: String? = "Add to cart", role: String? = "AXButton", enabled: Bool? = true) -> S {
        S(role: role, title: title, description: nil, enabled: enabled, pressable: true)
    }
    static let text = S(role: "AXStaticText", title: "Add to cart", description: nil, enabled: true, pressable: false)

    @Test func theRightControlIsPicked() {
        #expect(LivePress.check([Self.text, Self.button()], for: Self.hit) == .success(1))
    }

    @Test func nothingPressableUpTheChainIsNoPressable() {
        #expect(LivePress.check([Self.text], for: Self.hit) == .failure(.noPressable))
        #expect(LivePress.check(Array(repeating: Self.text, count: LivePress.climb) + [Self.button()], for: Self.hit)
                == .failure(.noPressable))
    }

    @Test func anotherRoleIsRoleMismatch() {
        #expect(LivePress.check([Self.button(role: "AXLink")], for: Self.hit) == .failure(.roleMismatch))
    }

    @Test func anotherNameIsNameMismatch() {
        #expect(LivePress.check([Self.button("Buy now")], for: Self.hit) == .failure(.nameMismatch))
    }

    @Test func aDisabledControlIsDisabled() {
        #expect(LivePress.check([Self.button(enabled: false)], for: Self.hit) == .failure(.disabled))
    }

    @Test func roleIsCheckedBeforeNameAndNameBeforeEnabled() {
        #expect(LivePress.check([Self.button("Buy now", role: "AXLink", enabled: false)], for: Self.hit) == .failure(.roleMismatch))
        #expect(LivePress.check([Self.button("Buy now", enabled: false)], for: Self.hit) == .failure(.nameMismatch))
    }

    @Test func pickStaysTheCheckIndex() {
        #expect(LivePress.pick([Self.text, Self.button()], for: Self.hit) == 1)
        #expect(LivePress.pick([Self.button(enabled: false)], for: Self.hit) == nil)
    }

    // MARK: - The fired click reports it

    final class Count { var presses = 0 }

    func fire(_ resolved: @escaping (Count) -> LivePress.Resolved, spend: Bool = true) -> (Int32, HeadlessClick.Report, String, Int) {
        let told = HeadlessReadTests.Told()
        let n = Count()
        let tokens = C().expect(C.shop())
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: [C.shop(), C.shop()]),
                                        isFront: { _ in true }, spend: { _ in spend }, resolve: { _, _ in resolved(n) })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", "Add to cart", "--fire", "--json", "--token", C.key,
                                      "--expect", tokens.0 + "," + tokens.1, "--named-approval", "Add to cart",
                                      "--require-front"], hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, out[0], n.presses)
    }

    @Test(arguments: [LivePress.Stage.noFrame, .noPressable, .roleMismatch, .nameMismatch, .disabled])
    func aResolveStageIsReported(stage: LivePress.Stage) {
        let (code, report, line, presses) = fire { _ in .failed(stage, nil) }
        #expect(code == 6 && report.reason == "control_changed" && report.pressed == false && presses == 0)
        #expect(report.stage == stage.rawValue && report.ax_status == nil && !line.contains("ax_status"))
    }

    @Test func aPointLookupMissCarriesItsAXError() {
        let (code, report, _, _) = fire { _ in .failed(.pointLookupMiss, AXError.cannotComplete.rawValue) }
        #expect(code == 6 && report.reason == "control_changed" && report.pressed == false)
        #expect(report.stage == "point_lookup_miss" && report.ax_status == AXError.cannotComplete.rawValue)
    }

    @Test func aFailedAXPressIsAxpressErrorWithItsStatus() {
        let (code, report, _, presses) = fire { n in .press { n.presses += 1; return AXError.actionUnsupported.rawValue } }
        #expect(code == 6 && report.reason == "control_changed" && report.pressed == false && presses == 1)
        #expect(report.stage == "axpress_error" && report.ax_status == AXError.actionUnsupported.rawValue)
    }

    @Test func aPressThatWorksHasNoStage() {
        let (code, report, line, presses) = fire { n in .press { n.presses += 1; return AXError.success.rawValue } }
        #expect(code == 0 && report.pressed == true && presses == 1)
        #expect(report.stage == nil && report.ax_status == nil && !line.contains("stage") && !line.contains("ax_status"))
    }

    @Test func anotherFailureHasNoStage() {
        let (code, report, line, _) = fire({ _ in .failed(.nameMismatch, nil) }, spend: false)
        #expect(code == 6 && report.reason == "token_used" && report.stage == nil && !line.contains("stage"))
    }
}
