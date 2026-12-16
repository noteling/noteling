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
        let left = candidates.filter { $0.policy != .prohibited }
        guard left.count > 1 else { return left.first?.pid }
        for pid in frontWindowOwners() where left.contains(where: { $0.pid == pid }) { return pid }
        return left.first?.pid
    }

    /// The running copy of the app with this bundle id a person works in; nil when there is none.
    static func named(_ bundleID: String) -> NSRunningApplication? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        let candidates = apps.map { Candidate(pid: $0.processIdentifier, policy: $0.activationPolicy) }
        guard let pid = choose(candidates, frontWindowOwners: onScreenWindowOwners) else { return nil }
        return apps.first { $0.processIdentifier == pid }
    }

    /// Every running copy with this bundle id a person could work in (not background-only), with no choice made:
    /// for a caller that must refuse when there is more than one (`--ensure`) rather than take the front one.
    static func all(_ bundleID: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.activationPolicy != .prohibited && !$0.isTerminated }
    }

    /// The owners of on-screen ordinary (layer 0) windows, front first.
    static func onScreenWindowOwners() -> [pid_t] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            (window[kCGWindowLayer as String] as? Int) == 0 ? window[kCGWindowOwnerPID as String] as? pid_t : nil
        }
    }
}
