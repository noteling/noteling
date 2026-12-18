import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #326 (reopened 12-18): the Chromium warm-up runs off the action path, and in all five do_steps a-runs the first
/// find_on_screen ran ~50 ms after `began`, before the web tree existed (q=6 hits=0). The tools that read the
/// target's AX tree wait for a warm-up still in flight, up to a cap; nothing else does.
@MainActor
@Suite(.serialized)
struct WarmUpAwaitTests {
    private final class Probe {
        var done = false
        var seenByFind: [Bool] = []
    }

    private func fixture(probe: Probe, delay: UInt64 = 300_000_000) -> (ComputerController, ActionLadder) {
        let ax = AXUIElementCreateApplication(-23463)
        let target = TargetWindow(pid: -23463, bundleID: "test.warmawait", appName: "Fixture", cgWindowID: 19,
                                  axApp: ax, axWindow: ax, toolkit: .chromium, backingScale: 1,
                                  scWindow: nil, frameCG: CGRect(x: 20, y: 20, width: 800, height: 600), title: "Form")
        let ladder = ActionLadder(target: target, maxLongEdge: 800)
        ladder.refreshWindow = { _ in true }
        ladder.collectOverride = { _, _, _ in probe.seenByFind.append(probe.done); return [] }
        let control = ComputerController(backgroundSession: ladder, mouseGranted: false)
        control.probeWarmUp = { _ in
            try? await Task.sleep(nanoseconds: delay)
            probe.done = true
            return (TargetWindow.AXWarmUp(), false)
        }
        return (control, ladder)
    }

    @Test func findWaitsForTheWarmUpInFlight() async {
        let probe = Probe()
        let (control, ladder) = fixture(probe: probe)
        // A long cap and a loose bound: the full suite's parallel load has delayed this ~0.3 s wait to ~7 s (one run,
        // 12-18), so only "ended at the cap" fails here, not a slow main actor.
        control.warmUpWaitCap = 30
        control.startWarmUp(ladder)
        let start = Date()
        _ = await control.find(["queries": ["Name", "Email"]])
        #expect(probe.seenByFind == [true, true])
        #expect(Date().timeIntervalSince(start) < 20)   // ends when the warm-up does, not at the cap
    }

    @Test func singleQueryFindWaitsToo() async {
        let probe = Probe()
        let (control, ladder) = fixture(probe: probe)
        control.startWarmUp(ladder)
        _ = await control.find(["query": "Name"])
        #expect(probe.seenByFind == [true])
    }

    @Test func clickElementWaits() async {
        let probe = Probe()
        let (control, ladder) = fixture(probe: probe)
        control.startWarmUp(ladder)
        _ = await control.clickElement(["id": 1])
        #expect(probe.done)
    }

    @Test func doStepsWaits() async {
        let probe = Probe()
        let (control, ladder) = fixture(probe: probe)
        control.startWarmUp(ladder)
        _ = await control.doSteps(["steps": [["press": 1]]])
        #expect(probe.done)
    }

    @Test func aStuckWarmUpIsWaitedForOnlyUpToTheCap() async {
        let probe = Probe()
        let (control, ladder) = fixture(probe: probe, delay: 30_000_000_000)
        control.warmUpWaitCap = 0.2
        control.startWarmUp(ladder)
        let start = Date()
        _ = await control.find(["query": "Name"])
        #expect(Date().timeIntervalSince(start) < 15)
        #expect(probe.seenByFind == [false])   // the search ran on what there was
    }

    @Test func noWarmUpMeansNoWait() async {
        let probe = Probe()
        let (control, _) = fixture(probe: probe)
        let start = Date()
        _ = await control.find(["query": "Name"])
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(probe.seenByFind == [false])
    }
}
