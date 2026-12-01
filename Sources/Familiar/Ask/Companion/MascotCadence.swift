import Foundation

/// How often the mascot's clock ticks, and the time-driven motion it draws from that clock.
///
/// At rest (idle, nothing charging) the only clock-driven motion is the slow breath (edges move under 0.4 pt) and a
/// 0.29 s brow flick every 5.3 s, so 8 ticks a second draws the same thing as 30 for a fraction of the work (#202).
/// Every other mood keeps 30 ticks a second for its bob and wobble. With Reduce Motion on there is no breath, flick,
/// bob or wobble, so there is no repeating tick at all; blinks and the mood springs still run.
enum MascotCadence {
    static let active: TimeInterval = 1.0 / 30.0
    static let rest: TimeInterval = 1.0 / 8.0

    /// Seconds between clock ticks; nil = no repeating tick.
    static func interval(mood: MascotMood, charge: CGFloat, reduceMotion: Bool) -> TimeInterval? {
        if reduceMotion { return nil }
        return mood == .idle && charge <= 0 ? rest : active
    }

    /// The charge the view actually draws: clamped to 0…1, and 0 when the extras around the note are off.
    static func effectiveCharge(_ charge: CGFloat, decorations: Bool) -> CGFloat {
        decorations ? max(0, min(1, charge)) : 0
    }

    // MARK: time-driven motion (the view draws exactly these)

    static let breathPeriod = 3.4
    static let twitchPeriod = 5.3

    static func breath(at t: Double, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 1 : 1 + 0.015 * sin(t * 2 * .pi / breathPeriod)
    }

    static func bob(at t: Double, mood: MascotMood, size: CGFloat, reduceMotion: Bool) -> CGFloat {
        !reduceMotion && mood == .thinking ? 0.02 * size * sin(t * 2 * .pi / 1.6) : 0
    }

    /// Tremble while bracing: degrees of extra lean.
    static func wobble(at t: Double, charge: CGFloat, reduceMotion: Bool) -> CGFloat {
        !reduceMotion && charge > 0.15 ? CGFloat(sin(t * 2 * .pi * 11)) * 2.2 * charge : 0
    }

    /// A tiny brow flick every ~5 s while idle: how far the left brow lifts, in points.
    static func browTwitch(at t: Double, mood: MascotMood, size: CGFloat, reduceMotion: Bool) -> CGFloat {
        !reduceMotion && mood == .idle && sin(t * 2 * .pi / twitchPeriod + 1.2) > 0.985 ? 0.008 * size : 0
    }
}
