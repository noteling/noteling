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
        let menus = bar.children.filter { NoteAnchor.norm($0.string(kAXTitleAttribute)) == meetingMenu }
        guard menus.count == 1 else { return nil }
        let found = menus[0].children.filter { $0.string(kAXRoleAttribute) == "AXMenu" }.flatMap(\.children)
            .filter { $0.string(kAXRoleAttribute) == "AXMenuItem" }
            .compactMap { NoteAnchor.norm($0.string(kAXTitleAttribute)).flatMap { videoItemNames[$0] } }
        return found.count == 1 ? found[0] : nil
    }

    /// The camera from the Meeting menu's item (`item`: it says the camera is on; nil when it can't be told), checked
    /// against the bound window's visible video button. `among` is every window of the copy.
    static func videoState(_ w: Window, among wins: [Window], item: Bool?, helpers: Int?) -> (state: VideoState, detail: String?) {
        guard !wins.contains(where: { $0.id != w.id && (isMeetingWindow($0) || controlsHidden($0)) }) else { return (.unknown, "windows") }
        guard !w.truncated else { return (.unknown, "read_truncated") }
        // Without its labels the window alone doesn't say a meeting is on; Zoom's running helpers do.
        guard isMeeting(w) || (helpers ?? 0) > 0 else { return (.unknown, "no_helpers") }
        guard let item else { return (.unknown, "no_item") }
        let stops = controls(w, "stop video").count, starts = controls(w, "start video").count
        guard item ? starts == 0 : stops == 0 else { return (.unknown, "disagree") }
        // A menu label can be out of date while its app is in the background, so the menu alone never says off. A false
        // "on" only makes a caller leave.
        guard item || starts > 0 else { return (.unknown, "menu_only") }
        return (item ? .on : .off, nil)
    }
}
