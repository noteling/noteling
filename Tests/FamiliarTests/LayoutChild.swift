#if DEBUG
import Darwin
import Foundation

/// A child process a layout test watches. `Process`, or a test's stand-in.
protocol WatchedChild: AnyObject {
    var processIdentifier: Int32 { get }
    var isRunning: Bool { get }
    /// Only once `isRunning` is false.
    var terminationStatus: Int32 { get }
    func stop()
}

extension Process: WatchedChild {
    func stop() { ChildEnd.kill(processIdentifier) }
}

/// How a watched child ended. Every wait here has a limit: `waitUntilExit` has none, and has been seen not to come back
/// after the child was over and `isRunning` false, which stopped a whole run with nothing said.
struct ChildEnd {
    /// The child was still running at least once when it was looked at.
    var seenRunning = false
    /// It was still running at the limit.
    var timedOut = false
    /// It didn't end by itself, not even in the time allowed after the limit, so it was stopped.
    var stopped = false
    /// For one that ended by itself after the limit: how many seconds after, at most (`late` runs meanwhile).
    var lateBy: TimeInterval?
    /// Its exit status, or the signal that ended it; nil when its end was never reported, even after it was stopped.
    var status: Int32?

    /// Watches the child until it ends or the limit runs out; then calls `late`, waits up to `grace` more seconds for
    /// it to end by itself, stops it if it hasn't, and gives its end `afterStop` more seconds to be reported. The child
    /// is stopped too when the test itself is cancelled meanwhile.
    static func of(_ child: some WatchedChild, limit: TimeInterval, grace: TimeInterval = 0, afterStop: TimeInterval = 10, late: () async -> Void = {}) async throws -> ChildEnd {
        var end = ChildEnd()
        let started = Date()
        func over(within seconds: TimeInterval) async throws -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while child.isRunning {
                end.seenRunning = true
                if Date() >= deadline { return false }
                try await Task.sleep(for: .milliseconds(100))
            }
            return true
        }
        do {
            if try await !over(within: limit) {
                end.timedOut = true
                await late()
                if try await !over(within: grace) {
                    end.stopped = true
                    child.stop()
                    guard try await over(within: afterStop) else { return end }
                } else {
                    end.lateBy = Date().timeIntervalSince(started) - limit
                }
            }
        } catch {
            if child.isRunning { child.stop() }
            throw error
        }
        end.status = child.terminationStatus
        return end
    }

    /// Whether the process is there and a child of this one: an end never reported leaves a number that may by now be
    /// somebody else's.
    static func isOurs(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_ppid == UInt32(getpid())
    }

    static func kill(_ pid: pid_t) {
        if isOurs(pid) { _ = Darwin.kill(pid, SIGKILL) }
    }

    /// What is known of the child, for a failure: its end, whether it was seen running, and its log.
    func told(_ child: some WatchedChild, log: String) -> String {
        let how = switch (timedOut, stopped, status) {
        case (false, _, let status?): "ended by itself with status \(status)"
        case (true, false, let status?): "ended by itself after the limit, with status \(status)"
        case (true, true, let status?): "was stopped after the limit, and ended with status \(status)"
        case (_, _, nil): "was not over at the limit, and its end was never reported (process \(Self.isOurs(child.processIdentifier) ? "still there" : "gone"))"
        }
        return "The child (pid \(child.processIdentifier)) was \(seenRunning ? "seen running" : "never seen running") and \(how). Its log:\n\(log.isEmpty ? "(empty)" : log)"
    }

    /// The line a run prints for a child that was late but not hung: its test passes, and its files stay to be read.
    func lateLine(limit: TimeInterval, kept directory: URL) -> String? {
        lateBy.map { String(format: "late: the child ended by itself up to %.1f s after its %.0f s limit; files kept in %@", $0, limit, directory.path) }
    }

    /// A sample of a child that stopped responding, for its failure artifacts. Bounded too.
    static func sample(_ child: some WatchedChild, to file: URL, output: FileHandle) async {
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = [String(child.processIdentifier), "1", "1", "-file", file.path]
        sample.standardOutput = output
        sample.standardError = output
        guard (try? sample.run()) != nil else { return }
        _ = try? await ChildEnd.of(sample, limit: 20)
    }
}
#endif
