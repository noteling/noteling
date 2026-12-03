import FamiliarContracts
import Foundation

/// A change in the target window the model hasn't seen yet (a new window or sheet).
/// It is told once, at the model's next computer action, as news rather than a failure:
/// on the Claude Code path an error result stops every later computer action in the turn,
/// so a recoverable notice must never be one (like the hand-back notice, takeGrantNotice).
struct TargetNotice {
    private(set) var pending: String?

    mutating func windowAppeared(in appName: String?) {
        pending = "Not done: a new window or sheet appeared in \(appName ?? "the app"). Take a screenshot, then continue."
    }

    mutating func clear() { pending = nil }

    /// What the next action gets instead of running, if anything. A screenshot is what the notice
    /// asks for, so it runs and takes the notice away; any other action is not run, and the notice
    /// is returned in its place.
    mutating func take(before action: String) -> ToolResult? {
        guard let notice = pending else { return nil }
        pending = nil
        if action == "screenshot" { return nil }
        return .text(notice)
    }
}
