import ApplicationServices
import Foundation

/// Being told when an app's front window moves or changes size, by the app's bundle id: what is drawn over the window
/// is then where the window was. The app wires the live one (an AXObserver on the window, `WindowWatch.windows`); the
/// default watches nothing, so a test never touches a real window.
struct WindowWatch {
    var name: String
    /// Starts watching the app's front window for these Accessibility notifications; `changed` is called on the main
    /// thread with a notification's name each time the window posts it. Nil when there is nothing to watch.
    var start: @MainActor (_ bundleID: String, _ names: [String], _ changed: @escaping @MainActor (String) -> Void) -> Watching?

    /// A watch under way.
    struct Watching {
        /// The window watched, once known: the app's front window may become another one.
        var window: @MainActor () -> AXUIElement?
        var stop: @MainActor () -> Void
    }

    static let none = WindowWatch(name: "none", start: { _, _, _ in nil })
}
