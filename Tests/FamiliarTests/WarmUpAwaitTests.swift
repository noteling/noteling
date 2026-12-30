import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #326 (reopened 12-18): the Chromium warm-up runs off the action path, and in all five do_steps a-runs the first
/// find_on_screen ran ~50 ms after `began`, before the web tree existed (q=6 hits=0). The tools that read the
/// target's AX tree wait for a warm-up still in flight, up to a cap (clicks and keys: EarlyClickTests). No test here reads the clock:
/// the cap is far past the suite's time limit, so a wait that ends only at the cap fails by that limit, and a main actor
/// busy with other suites does not.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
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
        ladder.matchOverride = { _, _ in probe.seenByFind.append(probe.done); return [] }
        let control = ComputerController(backgroundSession: ladder, mouseGranted: false)
        control.warmUpWaitCap = 600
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
        control.startWarmUp(ladder)
        _ = await control.find(["queries": ["Name", "Email"]])
        #expect(probe.seenByFind == [true, true])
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
        let (control, ladder) = fixture(probe: probe, delay: 600_000_000_000)
        control.warmUpWaitCap = 0.2
        control.startWarmUp(ladder)
        _ = await control.find(["query": "Name"])
        #expect(probe.seenByFind == [false])   // the search ran on what there was
    }

    /// The cap in the app (the tests above set their own) leaves the warm-up all the time it may take.
    @Test func theCapIsLongerThanTheWarmUpsOwnLimit() {
        #expect(ComputerController().warmUpWaitCap > TargetWindow.webAreaWait)
    }

    @Test func noWarmUpMeansNoWait() async {
        let probe = Probe()
        let (control, _) = fixture(probe: probe)
        _ = await control.find(["query": "Name"])
        #expect(probe.seenByFind == [false])
    }
}
