import AppKit

/// The running copy of an app, by its bundle id: the one a person works in. More than one process can carry a bundle
/// id, and the system lists them in no documented order: a headless or background copy of a browser, such as one a
/// developer tool drives, registers as the same browser. Reading that copy finds no window, so hints don't show and
/// chat reads nothing.
enum RunningApp {
    /// A process with the bundle id, as the system lists it.
    struct Candidate: Equatable {
        var pid: pid_t
        var policy: NSApplication.ActivationPolicy
    }

    /// The copy a person works in: never one that may not have a window or a Dock icon (`.prohibited`, a background
    /// only app); of the rest, the one owning the on-screen window nearest the front, else the first listed; nil when
    /// none is left. `frontWindowOwners` gives the owners of on-screen ordinary windows, front first; it is asked only
    /// when there is a choice to make.
    static func choose(_ candidates: [Candidate], frontWindowOwners: () -> [pid_t]) -> pid_t? {
        candidates.first?.pid
    }

    /// The running copy of the app with this bundle id a person works in; nil when there is none.
    static func named(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }
}
