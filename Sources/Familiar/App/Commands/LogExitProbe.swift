#if DEBUG
import Foundation

/// Logs a burst of lines and exits at once from a detached task, the way the headless commands end, so a test can
/// check that a process's last log lines reach stderr and the log file (#307).
enum LogExitProbe {
    static func run() -> Never {
        Task.detached {
            for n in 1...400 { Log.info("probe line \(n) of 400") }
            Log.info("timing: probe last line")
            exit(0)
        }
        RunLoop.main.run()
        exit(1)
    }
}
#endif
