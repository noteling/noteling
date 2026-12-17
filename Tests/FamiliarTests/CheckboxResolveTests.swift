import AppKit
import Foundation
import Testing
@testable import Familiar

@Suite @MainActor
struct CheckboxResolveTests {
    @Test func checkboxCentre() throws {
        let name = "Hide address"
        let box = HeadlessReadTests.element("AXCheckBox", name, CGRect(x: 10, y: 10, width: 16, height: 16), kind: "checkbox")
        let page = HeadlessClickTests.shop([box])
        func seen(_ role: String?, _ press: Bool = true) -> LivePress.Seen {
            .init(role: role, title: role == "AXCheckBox" ? name : "Private label",
                  description: nil, enabled: true, pressable: press)
        }
        let text = seen("AXStaticText", false), right = seen("AXCheckBox")
        let cases: [([LivePress.Seen], String, String?, String?)] = [
            ([seen("AXStaticText"), right], "role_mismatch", "differing", "direct"),
            ([text, seen("AXGroup"), right], "role_mismatch", "differing", "ancestor"),
            ([seen(nil), right], "role_mismatch", "unavailable", "direct"),
            ([text, seen(nil), right], "role_mismatch", "unavailable", "ancestor"),
            ([text, right], "ok", nil, nil), ([right], "ok", nil, nil),
            ([text], "no_pressable", nil, nil)
        ]
        for (chain, expected, role, source) in cases {
            let told = HeadlessReadTests.Told()
            let count = ResolveCheckTests.Count()
            let hands = HeadlessClick.Hands(
                browser: HeadlessReadTests.browser(told, fresh: false, pages: [page, page]),
                isFront: { _ in true }, spend: { _ in count.spends += 1; return true },
                resolve: { _, hit in
                    count.resolves += 1
                    #expect(hit.role == "AXCheckBox")
                    return LivePress.resolveCandidate(chain, for: hit) { _ in
                        { count.presses += 1; return 0 }
                    }
                })
            var out = [String]()
            let rc = HeadlessClick.run(["--click", name, "--role", "checkbox", "--prepare", "--resolve-check",
                                        "--json", "--token", HeadlessClickTests.key], hands: hands) { out.append($0) }
            #expect(out.count == 1)
            let line = try #require(out.first)
            let report = try JSONDecoder().decode(HeadlessClick.Report.self, from: Data(line.utf8))
            #expect(rc == 0 && report.ok && report.resolve_stage == expected)
            #expect(report.resolve_ax_status == nil && report.pressed == nil)
            #expect(count.resolves == 1 && count.spends == 0 && count.presses == 0)
            let json = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            var keys: Set<String> = ["resolve_stage"]
            if expected == "role_mismatch" { keys.formUnion(["resolve_role", "resolve_source"]) }
            #expect(Set(json.keys.filter { $0.hasPrefix("resolve_") }) == keys)
            #expect(json["resolve_role"] as? String == role)
            #expect(json["resolve_source"] as? String == source)
            #expect(!line.contains("Private label") && !line.contains("AXStaticText") && !line.contains("AXGroup"))
        }
    }
}
