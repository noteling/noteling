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

    /// What a headless `--app` command binds to (#281). Unlike `choose` it never picks between copies a person could
    /// use: one of them may be the person's own, and a program must not send input there by guessing.
    enum Pick: Equatable {
        /// The one copy a person could use, or the copy `pid` named.
        case one(pid_t)
        /// No copy a person could use is running.
        case none
        /// More than one, with their pids in ascending order, so the caller can name one.
        case ambiguous([pid_t])
        /// `pid` isn't a copy of this app a person could use: another app's, gone, or background-only.
        case pidMismatch
    }

    /// The copy `pid` names, else the only copy a person could use. Background-only copies never count.
    static func pick(_ candidates: [Candidate], pid: pid_t?) -> Pick {
        let left = candidates.filter { $0.policy != .prohibited }
        if let pid { return left.contains { $0.pid == pid } ? .one(pid) : .pidMismatch }
        switch left.count {
        case 0: return .none
        case 1: return .one(left[0].pid)
        default: return .ambiguous(left.map(\.pid).sorted())
        }
    }

    /// Every running process with this bundle id, as the system lists it (`pick` decides which may be used).
    static func candidates(_ bundleID: String) -> [Candidate] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated }
            .map { Candidate(pid: $0.processIdentifier, policy: $0.activationPolicy) }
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
