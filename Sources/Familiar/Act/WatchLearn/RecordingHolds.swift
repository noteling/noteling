import AppKit

/// The app in front, as a recording sees it: enough to tell whether it is a browser that needs its page trees held.
struct FrontApp: Equatable {
    var pid: pid_t
    var bundleID: String?
}

/// Telling browsers a recording listens, so a click on a page carries the control's name. The app wires the live one
/// (BrowserAccessibility); tests hand in their own, so a test never touches a real browser.
struct WatchBrowsers {
    /// The app in front now.
    var front: @MainActor () -> FrontApp?
    /// Whether this app builds its page tree only while someone listens.
    var needs: (FrontApp) -> Bool
    /// Every such browser running now; returns those held (release them later).
    var holdAll: @MainActor () -> [pid_t]
    /// True when this call holds it; false when it is already on by someone else's say, or not held.
    var hold: @MainActor (FrontApp) -> Bool
    var release: @MainActor (pid_t) -> Void

    static let live = WatchBrowsers(
        front: { NSWorkspace.shared.frontmostApplication.map { FrontApp(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier) } },
        needs: { app in app.bundleID.map { PageReader.treeWhenListened.contains($0) } ?? false },
        holdAll: { BrowserAccessibility.holdAll() },
        hold: { app in NSRunningApplication(processIdentifier: app.pid).map { BrowserAccessibility.hold($0) } ?? false },
        release: { BrowserAccessibility.release($0) })
}

/// The browsers one recording holds: those running as it starts, and any brought to the front while it records
/// (opened after Start, or quit and opened again). Every one is let go as the recording ends.
@MainActor
final class RecordingHolds {
    let browsers: WatchBrowsers
    /// Held by this recording, so let go at its end.
    private(set) var held: [pid_t] = []

    init(browsers: WatchBrowsers) { self.browsers = browsers }

    func begin() {
        held = browsers.holdAll()
    }

    /// On each look at the screen while recording.
    func poll() {
    }

    func end() {
        for pid in held { browsers.release(pid) }
        held = []
    }
}
