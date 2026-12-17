import Dispatch
import Darwin

/// #320: in the app, SIGTERM and SIGHUP quit as the Quit item does, so `applicationWillTerminate` runs and Claude Code
/// children end with Noteling. Their default action ends the process at once and left them running under launchd.
/// Headless commands keep their own handlers (HeadlessSession.endOnSignals); this is installed only by `runApp`.
enum AppSignals {
    static let quitting: [Int32] = [SIGTERM, SIGHUP]

    /// Kept alive by the caller for as long as the signals should quit.
    static func quitOn(_ signals: [Int32] = quitting, queue: DispatchQueue = .main,
                       quit: @escaping () -> Void) -> [DispatchSourceSignal] {
        signals.map { sig in
            signal(sig, SIG_IGN)   // the source hears it only once the default action is off
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler(handler: quit)
            source.resume()
            return source
        }
    }
}
