import Foundation

/// Holding a browser's page trees on for the page one reads, by the browser's bundle id: the browser held, or nil when
/// it isn't held (not running, doesn't need it, already on by someone else). Chromium browsers and Firefox build a
/// page's tree only while an assistive app is said to listen. Hints and the pen each hold once while they are on a page
/// and let go as they leave, so the browser is told once, not on every read. The app wires the live one
/// (BrowserAccessibility); the default holds nothing, so a test never touches a real browser.
struct BrowserHold {
    var name: String
    var hold: @MainActor (_ bundleID: String) -> pid_t?
    var release: @MainActor (_ pid: pid_t) -> Void
    /// The same hold for one running copy, by process: a background task knows the exact window's app (#326 B).
    var holdPID: @MainActor (_ pid: pid_t) -> pid_t? = { _ in nil }

    static let none = BrowserHold(name: "none", hold: { _ in nil }, release: { _ in })
}
