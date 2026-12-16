import Foundation

/// `timing:` lines on stderr and in the log, for profiling a command-line page read (0.10.42). Only a command-line
/// run turns them on, so the app's own reads never write them. Times are monotonic (system uptime).
enum Timing {
    nonisolated(unsafe) static var on = false
    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1_000).rounded()) }
    static func line(_ text: String) { if on { Log.info("timing: \(text)") } }
}
