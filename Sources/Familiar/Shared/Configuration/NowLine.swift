import Foundation

/// What time it is for the person, as a line of a prompt: "Now: 2026-09-21T10:13:20-04:00". The chat's context and the
/// minister's turns both carry it, so "today", "lunch", "close" and `until` have something to go by.
enum NowLine {
    static func text(_ now: Date, zone: TimeZone) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        format.timeZone = zone
        return "Now: " + format.string(from: now) + "\n"
    }
}
