import Foundation
import Testing
@testable import Familiar

/// #356 (Quill 22:06Z 12-17): on target_window select, warm the new target the same once-per-target way; restore the
/// old target's warm-up only when it is a different app (pid); never restore and re-warm the same app. The warm-up
/// attributes are app-level, so a warm-up that finishes after a same-app switch is still the task's.
@Suite
struct WarmUpSwitchTests {
    private let chrome: pid_t = 501, slack: pid_t = 777, textEdit: pid_t = 900

    private func plan(stored: pid_t?, pending: Set<pid_t> = [], old: pid_t, new: pid_t, warm: Bool = true) -> WarmUpSwitch.Plan {
        WarmUpSwitch.onSelect(stored: stored, pending: pending, oldPID: old, newPID: new, newNeedsWarm: warm)
    }

    // MARK: same app

    @Test func sameAppSwitchKeepsTheWarmUp() {
        let p = plan(stored: chrome, old: chrome, new: chrome)
        #expect(p.restoreStored == false)   // would turn Enhanced UI off for the app being worked in
        #expect(p.warmNew == false)         // and not set the attributes a second time
        #expect(p.carryDegraded)
    }

    @Test func sameAppSwitchWhileItsWarmUpIsInFlightStartsNoSecond() {
        let p = plan(stored: nil, pending: [chrome], old: chrome, new: chrome)
        #expect(p == WarmUpSwitch.Plan(restoreStored: false, warmNew: false, carryDegraded: true))
    }

    @Test func sameAppWithNoWarmUpLeftIsNotWarmedAgain() {
        // The app's one warm-up already ran and was dropped (e.g. its task moved on before it finished).
        let p = plan(stored: nil, pending: [], old: chrome, new: chrome)
        #expect(p == WarmUpSwitch.Plan(restoreStored: false, warmNew: false, carryDegraded: true))
    }

    @Test func warmUpFinishingAfterSameAppSwitchIsKept() {
        #expect(WarmUpSwitch.keepFinished(warmedPID: chrome, warmedWindow: 11, currentPID: chrome, currentWindow: 22))
        #expect(WarmUpSwitch.keepFinished(warmedPID: chrome, warmedWindow: 11, currentPID: chrome, currentWindow: 11))
    }

    // MARK: different app

    @Test func differentChromiumAppIsWarmedAndOldRestoredOnce() {
        let p = plan(stored: chrome, old: chrome, new: slack)
        #expect(p == WarmUpSwitch.Plan(restoreStored: true, warmNew: true, carryDegraded: false))
    }

    @Test func differentNonChromiumAppRestoresOldAndWarmsNothing() {
        let p = plan(stored: chrome, old: chrome, new: textEdit, warm: false)
        #expect(p == WarmUpSwitch.Plan(restoreStored: true, warmNew: false, carryDegraded: false))
    }

    @Test func switchBeforeTheFirstWarmUpFinishedStillWarmsTheNewApp() {
        let p = plan(stored: nil, pending: [chrome], old: chrome, new: slack)
        #expect(p == WarmUpSwitch.Plan(restoreStored: false, warmNew: true, carryDegraded: false))
    }

    @Test func appWithAWarmUpInFlightIsNotWarmedTwice() {
        // Back to an app whose warm-up has not finished: a second one would read "on" as the previous value.
        let p = plan(stored: nil, pending: [chrome, slack], old: slack, new: chrome)
        #expect(p.warmNew == false)
    }

    @Test func backToTheStoredAppIsNotRestored() {
        // Stored warm-up belongs to the app being selected again (e.g. its in-flight successor finished later).
        let p = plan(stored: chrome, old: slack, new: chrome)
        #expect(p.restoreStored == false)
        #expect(p.warmNew == false)
    }

    @Test func warmUpFinishingAfterDifferentAppSwitchIsRestored() {
        #expect(WarmUpSwitch.keepFinished(warmedPID: chrome, warmedWindow: 11, currentPID: slack, currentWindow: 33) == false)
        #expect(WarmUpSwitch.keepFinished(warmedPID: chrome, warmedWindow: 11, currentPID: nil, currentWindow: nil) == false)
    }
}
