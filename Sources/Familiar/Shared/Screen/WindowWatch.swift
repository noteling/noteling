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

extension WindowWatch {
    /// A running app's front window, through an AXObserver (`AXWindowWatch`).
    static let windows = WindowWatch(name: "windows") { bundleID, names, changed in
        guard let app = RunningApp.named(bundleID) else { return nil }
        let watch = AXWindowWatch(pid: app.processIdentifier, names: names, changed: changed)
        return Watching(window: { watch.window }, stop: { watch.stop() })
    }
}

/// An AXObserver on one app's front window. The window is found and registered on a background queue and let go there,
/// so the main thread never waits on the app; the notifications come on the main run loop, and only tell `changed`.
final class AXWindowWatch: @unchecked Sendable {
    /// The refcon: holds the watch weakly, and is cut from it on stop, so a late callback is a no-op.
    private final class Box { weak var watch: AXWindowWatch? }

    private let lock = NSLock()
    private let changed: @MainActor (String) -> Void
    private var observer: AXObserver?
    private var watched: AXUIElement?
    private var registered: [String] = []
    private var box: Unmanaged<Box>?
    private var stopped = false

    init(pid: pid_t, names: [String], changed: @escaping @MainActor (String) -> Void) {
        self.changed = changed
        DispatchQueue.global(qos: .utility).async { [self] in setUp(pid: pid, names: names) }
    }

    /// The window watched, once found.
    var window: AXUIElement? { lock.withLock { watched } }

    private func setUp(pid: pid_t, names: [String]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let window = AX.element(app, kAXFocusedWindowAttribute) ?? AX.element(app, kAXMainWindowAttribute) else {
            Log.info("hints: no window to watch for pid \(pid)")
            return
        }
        let callback: AXObserverCallback = { _, _, name, refcon in
            guard let refcon else { return }
            let box = Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue()
            // The run loop source lives on the main run loop, so this is the main thread.
            MainActor.assumeIsolated { box.watch?.post(name as String) }
        }
        var made: AXObserver?
        let err = AXObserverCreate(pid, callback, &made)
        guard err == .success, let observer = made else {
            Log.info("hints: AXObserverCreate failed \(err.rawValue) for pid \(pid)")
            return
        }
        let b = Box()
        b.watch = self
        let box = Unmanaged.passRetained(b)
        let added = names.filter { AXObserverAddNotification(observer, window, $0 as CFString, box.toOpaque()) == .success }
        let kept: Bool = lock.withLock {
            guard !stopped else { return false }
            self.observer = observer
            self.watched = window
            self.registered = added
            self.box = box
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            return true
        }
        if !kept {
            for name in added { AXObserverRemoveNotification(observer, window, name as CFString) }
            box.release()
        } else if added.count < names.count {
            Log.info("hints: watching \(added.count) of \(names.count) window notifications for pid \(pid)")
        }
    }

    @MainActor private func post(_ name: String) { changed(name) }

    /// No notification is told after this (it runs on the main thread, as they do); the registrations are taken back
    /// on a background queue.
    @MainActor func stop() {
        let taken: (AXObserver, AXUIElement, [String], Unmanaged<Box>)? = lock.withLock {
            stopped = true
            defer { observer = nil; watched = nil; registered = []; box = nil }
            guard let observer, let watched, let box else { return nil }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            return (observer, watched, registered, box)
        }
        guard let (observer, window, names, box) = taken else { return }
        box.takeUnretainedValue().watch = nil
        let refcon = UInt(bitPattern: box.toOpaque())   // released after the registrations go, on the queue
        DispatchQueue.global(qos: .utility).async {
            for name in names { AXObserverRemoveNotification(observer, window, name as CFString) }
            if let pointer = UnsafeRawPointer(bitPattern: refcon) { Unmanaged<Box>.fromOpaque(pointer).release() }
        }
    }
}
