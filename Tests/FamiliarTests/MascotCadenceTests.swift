import AppKit
import Foundation
import Testing
@testable import Familiar

/// #202: the mascot's clock ticks 8 times a second at rest, 30 otherwise, and not at all with Reduce Motion on.
@MainActor
@Suite
struct MascotCadenceTests {
    final class FakeTick: MascotTick {
        let interval: TimeInterval
        var invalidated = false
        init(_ interval: TimeInterval) { self.interval = interval }
        func invalidate() { invalidated = true }
    }

    final class Ticks {
        var made: [FakeTick] = []
        var live: [FakeTick] { made.filter { !$0.invalidated } }
        func factory() -> MascotClock.TickFactory {
            { [unowned self] interval, _ in let t = FakeTick(interval); self.made.append(t); return t }
        }
    }

    final class Setting { var reduceMotion = false }

    /// Private centers only: a real Mac lock or display sleep mid-test must not stop a tick (#205 follow-up F1).
    private func clock(_ ticks: Ticks, _ setting: Setting = Setting(), center: NotificationCenter = NotificationCenter()) -> MascotClock {
        MascotClock(makeTick: ticks.factory(), readReduceMotion: { setting.reduceMotion }, center: center,
                    lockCenter: NotificationCenter(), blinks: false)
    }

    private let nonIdle: [MascotMood] = MascotMood.allCases.filter { $0 != .idle }

    // 1
    @Test func restingIdleTicksAt8Hz() {
        #expect(MascotCadence.interval(mood: .idle, charge: 0, reduceMotion: false) == 1.0 / 8.0)
        let ticks = Ticks(); let c = clock(ticks)
        c.setCadence(mood: .idle, charge: 0, decorations: true)
        c.begin()
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])
    }

    // 2
    @Test func everyNonIdleMoodTicksAt30Hz() {
        for mood in nonIdle {
            #expect(MascotCadence.interval(mood: mood, charge: 0, reduceMotion: false) == 1.0 / 30.0, "\(mood)")
        }
    }

    // 3
    @Test func chargeAboveZeroTicksAt30HzEvenWhenIdle() {
        for charge: CGFloat in [0.01, 0.1, 0.5, 1] {
            #expect(MascotCadence.interval(mood: .idle, charge: charge, reduceMotion: false) == 1.0 / 30.0, "\(charge)")
        }
    }

    // 4
    @Test func reduceMotionHasNoRepeatingTickInAnyMood() {
        for mood in MascotMood.allCases {
            for charge: CGFloat in [0, 0.6] {
                #expect(MascotCadence.interval(mood: mood, charge: charge, reduceMotion: true) == nil, "\(mood) \(charge)")
            }
        }
        let ticks = Ticks(); let setting = Setting(); setting.reduceMotion = true
        let c = clock(ticks, setting)
        c.setCadence(mood: .thinking, charge: 0, decorations: true)
        c.begin()
        #expect(ticks.made.isEmpty)
    }

    @Test func reduceMotionStopsEveryClockDrivenMotionInEveryMood() {
        for mood in MascotMood.allCases {
            for t in stride(from: 0.0, to: 11.0, by: 0.01) {
                #expect(MascotCadence.breath(at: t, reduceMotion: true) == 1)
                #expect(MascotCadence.bob(at: t, mood: mood, size: 64, reduceMotion: true) == 0)
                #expect(MascotCadence.wobble(at: t, charge: 0.8, reduceMotion: true) == 0)
                #expect(MascotCadence.browTwitch(at: t, mood: mood, size: 64, reduceMotion: true) == 0)
            }
        }
    }

    @Test func withoutReduceMotionTheRestingMotionIsTodays() {
        // The same curves as before #202, so the look at 30 Hz is unchanged.
        for t in stride(from: 0.0, to: 11.0, by: 0.05) {
            func near(_ a: CGFloat, _ b: Double) -> Bool { abs(Double(a) - b) < 1e-9 }
            #expect(near(MascotCadence.breath(at: t, reduceMotion: false), 1 + 0.015 * sin(t * 2 * .pi / 3.4)))
            let twitchOn = sin(t * 2 * .pi / 5.3 + 1.2) > 0.985
            #expect(near(MascotCadence.browTwitch(at: t, mood: .idle, size: 64, reduceMotion: false), twitchOn ? 0.008 * 64 : 0))
            #expect(near(MascotCadence.bob(at: t, mood: .thinking, size: 64, reduceMotion: false), 0.02 * 64 * sin(t * 2 * .pi / 1.6)))
            #expect(near(MascotCadence.wobble(at: t, charge: 0.5, reduceMotion: false), sin(t * 2 * .pi * 11) * 2.2 * 0.5))
        }
    }

    // 5
    @Test func leavingRestSwitchesTo30HzAtOnceAndBack() {
        let ticks = Ticks(); let c = clock(ticks)
        c.setCadence(mood: .idle, charge: 0, decorations: true)
        c.begin()
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])

        c.setCadence(mood: .curious, charge: 0, decorations: true)
        #expect(ticks.made.count == 2)
        #expect(ticks.made[0].invalidated)
        #expect(ticks.live.map(\.interval) == [1.0 / 30.0])

        c.setCadence(mood: .idle, charge: 0.4, decorations: true)   // charging from rest stays fast
        #expect(ticks.made.count == 2)

        c.setCadence(mood: .idle, charge: 0, decorations: true)
        #expect(ticks.made.count == 3)
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])
    }

    @Test func theSameCadenceDoesNotRestartTheTick() {
        let ticks = Ticks(); let c = clock(ticks)
        c.setCadence(mood: .thinking, charge: 0, decorations: true)
        c.begin()
        c.setCadence(mood: .happy, charge: 0, decorations: true)
        c.setCadence(mood: .thinking, charge: 0.3, decorations: true)
        #expect(ticks.made.count == 1)
        #expect(ticks.live.count == 1)
    }

    // 6
    @Test func theBrowFlickIsNeverSkippedAtRestCadence() {
        let step = MascotCadence.rest
        for ms in stride(from: 0, to: Int(MascotCadence.twitchPeriod * 1000), by: 1) {
            let t0 = Double(ms) / 1000
            var hits = 0
            for k in 0..<Int((MascotCadence.twitchPeriod / step).rounded(.up)) {
                if MascotCadence.browTwitch(at: t0 + Double(k) * step, mood: .idle, size: 64, reduceMotion: false) > 0 { hits += 1 }
            }
            #expect(hits >= 1, "phase \(t0)")
            if hits < 1 { return }
        }
    }

    // 7
    @Test func theBreathStepAtRestIsUnderATenthOfAPoint() {
        let side: CGFloat = 0.8 * 64   // body side at the bubble's size
        var worst: CGFloat = 0
        for t in stride(from: 0.0, to: MascotCadence.breathPeriod, by: 0.001) {
            let a = MascotCadence.breath(at: t, reduceMotion: false), b = MascotCadence.breath(at: t + MascotCadence.rest, reduceMotion: false)
            worst = max(worst, abs(b - a) * side / 2)
        }
        #expect(worst <= 0.1, "edge step \(worst) pt")
    }

    // 8
    @Test func aStoppedClockSchedulesNothing() {
        let ticks = Ticks(); let c = clock(ticks)
        c.setCadence(mood: .idle, charge: 0, decorations: true)
        c.begin()
        c.end()
        #expect(ticks.live.isEmpty)
        c.setCadence(mood: .thinking, charge: 0, decorations: true)
        #expect(ticks.made.count == 1)
        c.begin()
        #expect(ticks.live.map(\.interval) == [1.0 / 30.0])
    }

    @Test func turningReduceMotionOnWhileRunningStopsTheTickAndOffBringsItBack() {
        let ticks = Ticks(); let setting = Setting(); let center = NotificationCenter()
        let c = clock(ticks, setting, center: center)
        c.setCadence(mood: .idle, charge: 0, decorations: true)
        c.begin()
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])
        #expect(c.reduceMotion == false)

        setting.reduceMotion = true
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(c.reduceMotion == true)
        #expect(ticks.live.isEmpty)

        setting.reduceMotion = false
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(c.reduceMotion == false)
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])
    }

    @Test func theCadenceFollowsTheChargeTheViewDraws() {
        #expect(MascotCadence.effectiveCharge(0.6, decorations: false) == 0)
        #expect(MascotCadence.effectiveCharge(1.4, decorations: true) == 1)
        #expect(MascotCadence.effectiveCharge(-0.2, decorations: true) == 0)
        let ticks = Ticks(); let c = clock(ticks)
        c.setCadence(mood: .idle, charge: 0.6, decorations: false)   // charge isn't drawn without decorations
        c.begin()
        #expect(ticks.live.map(\.interval) == [1.0 / 8.0])
        c.setCadence(mood: .idle, charge: 0.6, decorations: true)
        #expect(ticks.live.map(\.interval) == [1.0 / 30.0])
    }
}
