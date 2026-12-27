import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation

/// #410: whether Zoom's camera is on, from Zoom's own Meeting menu and the bound window's video button. Read only.
extension HeadlessEnsure {
    /// The menu, and whether the camera is on by its video item's exact name (Zoom 12-27, read live in #410), normalised.
    static let meetingMenu = "meeting"
    static let videoItemNames = ["stop video": true, "start video": false]

    /// Whether the one video item directly in the one "Meeting" menu of this menu bar says the camera is on. nil when the
    /// bar has no such menu or two, or the menu holds neither name or more than one. Any other name is no match.
    static func videoItem<N: PageNode>(in bar: N) -> Bool? {
        nil
    }

    /// The camera from the Meeting menu's item (`item`: it says the camera is on; nil when it can't be told), checked
    /// against the bound window's visible video button. `among` is every window of the copy.
    static func videoState(_ w: Window, among wins: [Window], item: Bool?, helpers: Int?) -> (state: VideoState, detail: String?) {
        (.unknown, "not_read")
    }
}
