import Foundation

/// The Chromium/Electron AX warm-up (#326) sets app-level attributes, so it belongs to an app (pid), not a window.
/// These pure decisions say what happens to it when the task switches target window (#356) and when a warm-up
/// finishes after the target has moved on. ComputerControl does the AX calls.
enum WarmUpSwitch {
    struct Plan: Equatable {
        var restoreStored: Bool   // restore the stored warm-up of the old target's app
        var warmNew: Bool         // start a warm-up for the new target's app
        var carryDegraded: Bool   // the new target keeps the old target's axDegraded verdict (same app)
    }

    /// On target_window select during an active background task.
    /// - stored: pid of the app whose warm-up is stored (nil when none finished yet)
    /// - pending: pids with a warm-up still in flight
    /// - oldPID: pid of the current target; newPID: pid of the selected one
    /// - newNeedsWarm: the new target is Chromium or Electron
    static func onSelect(stored: pid_t?, pending: Set<pid_t>, oldPID: pid_t, newPID: pid_t, newNeedsWarm: Bool) -> Plan {
        let sameApp = oldPID == newPID
        return Plan(restoreStored: stored != nil && stored != newPID,
                    warmNew: newNeedsWarm && !sameApp && stored != newPID && !pending.contains(newPID),
                    carryDegraded: sameApp)
    }

    /// When a warm-up of `warmedWindow` in `warmedPID` finishes: keep it (store it for restore at the end of the
    /// task) or restore it at once because the task has moved on.
    static func keepFinished(warmedPID: pid_t, warmedWindow: UInt32, currentPID: pid_t?, currentWindow: UInt32?) -> Bool {
        currentPID == warmedPID
    }
}
