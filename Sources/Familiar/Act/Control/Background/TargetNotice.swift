import FamiliarContracts
import Foundation

/// A change in the target window the model hasn't seen yet (a new window or sheet).
/// It is told once, at the model's next computer action.
struct TargetNotice {
    private(set) var pending: String?

    mutating func windowAppeared(in appName: String?) {
        pending = "A new window or sheet appeared in \(appName ?? "the app"). Take a screenshot before continuing."
    }

    mutating func clear() { pending = nil }

    /// What the next action gets instead of running, if anything.
    mutating func take(before action: String) -> ToolResult? {
        guard let notice = pending else { return nil }
        pending = nil
        return .text(notice, isError: true)
    }
}
