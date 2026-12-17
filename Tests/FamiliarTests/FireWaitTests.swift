import Foundation
import Testing
@testable import Familiar

// Virtual post-press time, not device latency. Both arms run the named fire with
// identical guards. One simulated AX snapshot per sample; no underlying IPC.
@MainActor
struct FireWaitTests {
    enum Arm: CaseIterable {
        case fixed, poll
    }

    struct Trial {
        var samples = [Int]()
        var elapsed = 0
        var success = false
    }

    // The same unique control starts unchecked. The caller expects checked.
    // The oracle at 500ms is for scoring only, never supplied to the policy.
    private func run(_ arm: Arm, checked: Range<Int>, budget: Int = 500) throws -> Trial {
        let clicks = HeadlessClickTests.self
        func page(_ on: Bool) -> PageSnapshot {
            var control = HeadlessReadTests.element("AXCheckBox", "Notifications",
                                                    CGRect(x: 10, y: 10, width: 80, height: 30), kind: "checkbox")
            control.checked = on
            return clicks.shop([control])
        }
        let before = page(false)
        let prepared = clicks.prepare(before, name: "Notifications")
        let tokens = try #require(prepared.page_token) + "," + (try #require(prepared.hit_token))
        let told = HeadlessReadTests.Told()
        var browser = HeadlessReadTests.browser(told, fresh: false, pages: [before])
        var trial = Trial()
        var presses = 0
        var cached: PageSnapshot?
        browser.read = { _ in presses == 0 ? before : cached }
        browser.wait = { seconds in
            #expect(presses == 1 && seconds == 0.5)
            // Absolute offsets, not cumulative sleeps. Reuse the final snapshot
            // for the command's report. At 500ms retain fixed-arm semantics.
            let schedule = arm == .fixed ? [500] : [25, 75, 150, 300, 500]
            var previous = false
            for ms in schedule {
                guard ms <= budget else {
                    trial.elapsed = budget
                    cached = nil
                    return
                }
                trial.elapsed = ms
                trial.samples.append(ms)
                let snapshot = page(checked.contains(ms))
                cached = snapshot
                let matches = snapshot.elements.first?.checked == true
                if previous && matches { return }
                previous = matches
            }
        }
        let hands = HeadlessClick.Hands(browser: browser, isFront: { _ in true }, spend: { _ in true },
                                        resolve: { _, _ in .pressing { presses += 1; return true } })
        var output = ""
        let code = HeadlessClick.run(["--click", "Notifications", "--fire", "--json", "--token", clicks.key,
                                      "--expect", tokens, "--named-approval", "Notifications",
                                      "--require-front"], hands: hands) { output = $0 }
        let report = try JSONDecoder().decode(HeadlessClick.Report.self, from: Data(output.utf8))
        #expect(code == 0 && report.pressed == true && presses == 1 && told.settles == 1)
        trial.success = report.checked == true
        return trial
    }

    @Test func compareFireWait() throws {
        let delayed = [10, 50, 100, 200, 400].map { $0..<501 }
        let reverting = [10..<60, 10..<100]
        let unchanged = [0..<0]
        for arm in Arm.allCases {
            var times = [Int]()
            var calls = 0, unknown = 0, falseSuccess = 0
            for interval in delayed + reverting + unchanged {
                let result = try run(arm, checked: interval)
                times.append(result.elapsed)
                calls += result.samples.count
                if !result.success { unknown += 1 }
                if result.success && !interval.contains(500) { falseSuccess += 1 }
            }
            times.sort()
            func percentile(_ p: Int) -> Int { times[(times.count * p + 99) / 100 - 1] }
            print("FireWait \(arm) n=\(times.count) false=\(falseSuccess) unknown=\(unknown) AX=\(calls) p50=\(percentile(50))ms p95=\(percentile(95))ms")
            #expect(times == (arm == .fixed ? Array(repeating: 500, count: 8) : [75, 75, 150, 300, 500, 500, 500, 500]))
            #expect(falseSuccess == (arm == .fixed ? 0 : 1))
            #expect(unknown == (arm == .fixed ? 3 : 2))
            #expect(calls == (arm == .fixed ? 8 : 31))
        }
    }

    @Test func timeoutAndReversion() throws {
        let short = try run(.poll, checked: 10..<501, budget: 74)
        #expect(short.samples == [25] && short.elapsed == 74 && !short.success)
        let fixed = try run(.fixed, checked: 10..<501, budget: 499)
        #expect(fixed.samples.isEmpty && fixed.elapsed == 499 && !fixed.success)
        let fleeting = try run(.poll, checked: 10..<60)
        #expect(fleeting.samples == [25, 75, 150, 300, 500] && !fleeting.success)
        let reverted = try run(.poll, checked: 10..<100)
        #expect(reverted.samples == [25, 75] && reverted.success)
    }
}
