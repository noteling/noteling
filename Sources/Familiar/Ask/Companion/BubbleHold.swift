import Foundation

/// #363: while Noteling controls another app in the background, the bubble stays off screen. With it on screen, the
/// main thread blocked for 30-90 s at a time in a commit waiting on the render server (census runs n1, n2, s1, s4);
/// with it ordered out there were no stalls (s2, s3). The person follows the work through the ghost cursor, the menu
/// bar and the task panel meanwhile.
///
/// Pure state, so every path can be tested without a screen: `BubblePanel` asks it what to do.
struct BubbleHold: Equatable {
    /// True while background control holds the bubble off screen.
    private(set) var isHeld = false
    /// Whether the bubble comes back when the hold ends: it was on screen when the hold began, or something asked to
    /// show it during the hold (a reply, a notice, the chat opening). Nothing asked for is dropped.
    private(set) var showOnRelease = false
    /// The person asked for the bubble (menu Show or Chat) during this run: the hold ended for them and does not come
    /// back until control ends.
    private(set) var endedByUser = false

    /// Begin holding. Returns true when the caller must order the panel out now.
    mutating func begin(visible: Bool) -> Bool {
        guard !isHeld, !endedByUser else { return false }
        isHeld = true
        showOnRelease = visible
        return visible
    }

    /// A request to show the bubble. Returns true when it may be shown now; during a hold it is kept for the release.
    mutating func requestShow() -> Bool {
        guard isHeld else { return true }
        showOnRelease = true
        return false
    }

    /// The person hid the bubble during the hold: it stays hidden when the hold ends.
    mutating func requestHide() {
        guard isHeld else { return }
        showOnRelease = false
    }

    /// The person asked for the bubble during the hold. Returns true when a hold was ended; the caller then shows it
    /// the usual way. The hold does not begin again until `end` (control ended).
    mutating func endForUser() -> Bool {
        guard isHeld else { return false }
        isHeld = false
        showOnRelease = false
        endedByUser = true
        return true
    }

    /// Control ended. Returns true when the caller must bring the panel back now.
    mutating func end() -> Bool {
        endedByUser = false
        guard isHeld else { return false }
        isHeld = false
        defer { showOnRelease = false }
        return showOnRelease
    }
}
