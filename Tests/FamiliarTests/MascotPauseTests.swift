import AppKit
import Foundation
import Testing
@testable import Familiar

/// #202 follow-up: nobody can see the mascot while the screen is locked or the display sleeps, so its clock
/// stops ticking then and comes back on unlock/wake at the cadence the view asks for by then.
@MainActor
@Suite
struct MascotPauseTests {
    typealias Ticks = MascotCadenceTests.Ticks
    typealias Setting = MascotCadenceTests.Setting

    static let locked = Notification.Name("com.apple.screenIsLocked")
    static let unlocked = Notification.Name("com.apple.screenIsUnlocked")
    static let slept = NSWorkspace.screensDidSleepNotification
    static let woke = NSWorkspace.screensDidWakeNotification

    struct Rig {
        let ticks = Ticks()
        let setting = Setting()
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let clock: MascotClock
        @MainActor init() {
            clock = MascotClock(makeTick: ticks.factory(), readReduceMotion: { [setting] in setting.reduceMotion },
                                center: workspace, lockCenter: distributed, blinks: false)
        }
        func lock() { distributed.post(name: MascotPauseTests.locked, object: nil) }
        func unlock() { distributed.post(name: MascotPauseTests.unlocked, object: nil) }
        func sleep() { workspace.post(name: MascotPauseTests.slept, object: nil) }
        func wake() { workspace.post(name: MascotPauseTests.woke, object: nil) }
        var live: [TimeInterval] { ticks.live.map(\.interval) }
    }

    private func runningAtRest() -> Rig {
        let r = Rig()
        r.clock.setCadence(mood: .idle, charge: 0, decorations: true)
        r.clock.begin()
        return r
    }

    @Test func lockingTheScreenStopsTheTickAndUnlockingBringsItBack() {
        let r = runningAtRest()
        #expect(r.live == [1.0 / 8.0])
        r.lock()
        #expect(r.live.isEmpty)
        r.unlock()
        #expect(r.live == [1.0 / 8.0])
    }

    @Test func theDisplaySleepingStopsTheTickAndWakingBringsItBack() {
        let r = runningAtRest()
        r.sleep()
        #expect(r.live.isEmpty)
        r.wake()
        #expect(r.live == [1.0 / 8.0])
    }

    @Test func wakingWhileStillLockedStaysStoppedUntilUnlock() {
        let r = runningAtRest()
        r.sleep(); r.lock(); r.wake()
        #expect(r.live.isEmpty)
        r.unlock()
        #expect(r.live == [1.0 / 8.0])
    }

    @Test func unlockingWhileTheDisplayStillSleepsStaysStoppedUntilWake() {
        let r = runningAtRest()
        r.lock(); r.sleep(); r.unlock()
        #expect(r.live.isEmpty)
        r.wake()
        #expect(r.live == [1.0 / 8.0])
    }

    @Test func aCadenceChangeWhileStoppedStartsNothingAndResumesAtTheNewCadence() {
        let r = runningAtRest()
        r.lock()
        r.clock.setCadence(mood: .thinking, charge: 0, decorations: true)
        #expect(r.live.isEmpty)
        r.unlock()
        #expect(r.live == [1.0 / 30.0])
    }

    @Test func beginningWhileLockedStartsNothingUntilUnlock() {
        let r = Rig()
        r.clock.setCadence(mood: .idle, charge: 0, decorations: true)
        r.lock()
        r.clock.begin()
        #expect(r.live.isEmpty)
        r.unlock()
        #expect(r.live == [1.0 / 8.0])
    }

    @Test func unlockingAClockThatWasEndedStartsNothing() {
        let r = runningAtRest()
        r.lock()
        r.clock.end()
        r.unlock()
        #expect(r.live.isEmpty)
    }

    @Test func unlockingWithReduceMotionOnStartsNothing() {
        let r = Rig()
        r.setting.reduceMotion = true
        r.workspace.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        r.clock.setCadence(mood: .idle, charge: 0, decorations: true)
        r.clock.begin()
        r.lock(); r.unlock()
        #expect(r.live.isEmpty)
    }

    @Test func aRepeatedUnlockOrWakeMakesNoSecondTick() {
        let r = runningAtRest()
        r.unlock(); r.wake()
        #expect(r.ticks.made.count == 1)
        r.lock(); r.unlock(); r.unlock()
        #expect(r.live == [1.0 / 8.0])
        #expect(r.ticks.made.count == 2)
    }

    @Test func eachSignalIsHeardOnlyOnItsOwnCenter() {
        let r = runningAtRest()
        r.workspace.post(name: MascotPauseTests.locked, object: nil)      // lock is a distributed notification
        r.distributed.post(name: MascotPauseTests.slept, object: nil)     // display sleep is NSWorkspace's
        #expect(r.live == [1.0 / 8.0])
    }
}
