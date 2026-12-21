import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #393 r2 (Quill 06:12Z 12-21, Juniper's points): the restore-failure rule holds at every restore site in
/// ComputerControl: a target switch (A→B→A), the late unwind of a warm-up that finished after the task moved on,
/// and the teardown in end(). Each reports, every attempted flag is unwound once, and the app is not warmed again.
@MainActor
@Suite(.serialized)
struct WarmUpRestoreControlTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"
    static let pidA: pid_t = -23471, pidB: pid_t = -23472

    final class Record {
        var probes: [pid_t] = []
        var restores: [String] = []
    }

    static func target(_ pid: pid_t) -> TargetWindow {
        let ax = AXUIElementCreateApplication(pid)
        return TargetWindow(pid: pid, bundleID: "test.restore\(-pid)", appName: "Fixture\(-pid)", cgWindowID: UInt32(-pid),
                            axApp: ax, axWindow: ax, toolkit: .chromium, backingScale: 1,
                            scWindow: nil, frameCG: CGRect(x: 20, y: 20, width: 800, height: 600), title: "Form")
    }

    /// A's restores fail; B's succeed. Every warm-up "attempted" both flags.
    private func fixture(_ rec: Record, delay: UInt64 = 0) -> (ComputerController, ActionLadder) {
        let ladder = ActionLadder(target: Self.target(Self.pidA), maxLongEdge: 800)
        ladder.refreshWindow = { _ in true }
        let control = ComputerController(backgroundSession: ladder, mouseGranted: false)
        control.warmUpBlocks = TargetWindow.WarmUpBlocks()
        control.probeWarmUp = { t in
            rec.probes.append(t.pid)
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            return (TargetWindow.AXWarmUp(attempted: [Self.manual, Self.enhanced]), false)
        }
        control.restoreSet = { t, flag, on in
            rec.restores.append("\(t.pid == Self.pidA ? "A" : "B") \(flag)=\(on)")
            return t.pid == Self.pidA ? .cannotComplete : .success
        }
        return (control, ladder)
    }

    private func settle(_ control: ComputerController, until: () -> Bool) async {
        for _ in 0..<500 where !until() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test func switchAToBToAUnwindsEveryFlagAndNeverWarmsAAgain() async {
        let rec = Record()
        let (control, ladder) = fixture(rec)
        control.startWarmUp(ladder)
        await settle(control) { control.storedWarmUpPID == Self.pidA }
        #expect(control.storedWarmUpPID == Self.pidA)

        let first = control.switchWarmUp(ladder, to: Self.target(Self.pidB))
        #expect(first.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(first.allSatisfy { $0.pid == Self.pidA && $0.bundle == "test.restore23471" })
        await settle(control) { control.storedWarmUpPID == Self.pidB }
        #expect(control.storedWarmUpPID == Self.pidB)

        let second = control.switchWarmUp(ladder, to: Self.target(Self.pidA))
        #expect(second.isEmpty)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(rec.probes == [Self.pidA, Self.pidB])     // A is not warmed again
        #expect(control.storedWarmUpPID == nil)
        #expect(rec.restores == ["A \(Self.enhanced)=false", "A \(Self.manual)=false",
                                 "B \(Self.enhanced)=false", "B \(Self.manual)=false"])
        #expect(control.unresolvedRestores.map(\.pid) == [Self.pidA, Self.pidA])
        control.end()
        #expect(rec.restores.count == 4)                  // nothing left to restore; no set retried
    }

    @Test func lateUnwindReportsAndBlocks() async {
        let rec = Record()
        let (control, ladder) = fixture(rec, delay: 200_000_000)
        control.startWarmUp(ladder)
        await settle(control) { !rec.probes.isEmpty }    // A's probe is under way
        #expect(rec.probes == [Self.pidA])
        ladder.target = Self.target(Self.pidB)            // the task moved on before A's warm-up finished
        await settle(control) { !rec.restores.isEmpty && !control.warmUpInFlight }
        #expect(rec.restores == ["A \(Self.enhanced)=false", "A \(Self.manual)=false"])
        #expect(control.unresolvedRestores.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(control.warmUpBlocks.isBlocked(Self.pidA))
        ladder.target = Self.target(Self.pidA)
        control.startWarmUp(ladder)
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(rec.probes == [Self.pidA])
        #expect(rec.restores.count == 2)
    }

    @Test func teardownReportsAndDoesNotRetry() async {
        let rec = Record()
        let (control, ladder) = fixture(rec)
        control.startWarmUp(ladder)
        await settle(control) { control.storedWarmUpPID == Self.pidA }
        control.end()
        #expect(rec.restores == ["A \(Self.enhanced)=false", "A \(Self.manual)=false"])
        #expect(control.unresolvedRestores.map(\.flag) == [Self.enhanced, Self.manual])
        #expect(control.warmUpBlocks.isBlocked(Self.pidA))
        control.end()
        #expect(rec.restores.count == 2)
    }
}
