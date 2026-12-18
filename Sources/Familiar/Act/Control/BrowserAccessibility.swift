import AppKit
import ApplicationServices

/// Some Chromium shells rename the framework as well as the app. Look one level deep, requiring
/// both a Chromium helper and its resource pack in the same framework. Crash reporting alone
/// is not evidence of a Chromium UI. This is a toolkit hint, never an app identity check.
enum ChromiumFramework {
    static func present(in bundleURL: URL?) -> Bool {
        guard let bundleURL, bundleURL.isFileURL else { return false }
        let root = bundleURL.appendingPathComponent("Contents/Frameworks")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return false }
        return entries.contains { framework in
            guard framework.pathExtension == "framework" else { return false }
            func file(_ path: String) -> Bool {
                var directory: ObjCBool = false
                return fm.fileExists(atPath: framework.appendingPathComponent(path).path, isDirectory: &directory)
                    && !directory.boolValue
            }
            return file("Helpers/browser_crashpad_handler") && file("Resources/chrome_100_percent.pak")
        }
    }
}

/// Chromium browsers and Firefox build a page's Accessibility tree only once an assistive app says one is listening,
/// the way VoiceOver does: by setting AXEnhancedUserInterface on the browser. Without it a page reads as an empty group,
/// so a control on it can be neither recorded, shown nor hinted. Noteling says so only while it needs the page's
/// controls (hints on the page in front, the pen, a way being shown, a Watch Me recording) and takes it back after,
/// unless the browser already had it on. (Chrome 158 ignores AXManualAccessibility from Noteling: measured 12-01.)
@MainActor
enum BrowserAccessibility {
    static let offDelay: TimeInterval = 8
    /// The live bookkeeping, telling the browsers through Accessibility.
    private static let book = BrowserHolds(flag: .accessibility, offDelay: offDelay)

    nonisolated static func needs(_ app: NSRunningApplication) -> Bool {
        needs(bundleID: app.bundleIdentifier, bundleURL: app.bundleURL)
    }

    nonisolated static func needs(bundleID: String?, bundleURL: URL?) -> Bool {
        (bundleID.map { PageReader.treeWhenListened.contains($0) } ?? false)
            || ChromiumFramework.present(in: bundleURL)
    }

    /// Turns the page trees on for `app` if it is a browser that needs it; true when this call holds it (release it later).
    @discardableResult
    static func hold(_ app: NSRunningApplication) -> Bool {
        guard needs(app), Permissions.accessibilityGranted else { return false }
        return book.hold(app.processIdentifier, name: app.bundleIdentifier ?? "\(app.processIdentifier)")
    }

    /// Says it again to a browser this holds whose page still reads empty: a page that loaded meanwhile, or a browser
    /// that missed it, then builds its tree.
    static func nudge(_ app: NSRunningApplication) { book.nudge(app.processIdentifier) }

    /// Every Chromium browser that is running: for a recording, which may move between them. Returns those held.
    static func holdAll() -> [pid_t] {
        NSWorkspace.shared.runningApplications.filter { hold($0) }.map(\.processIdentifier)
    }

    /// Lets go of a browser; it goes back off a few seconds later unless something holds it again meanwhile.
    static func release(_ pid: pid_t) { book.release(pid) }

    /// Turns off at once every browser Noteling turned on, held or waiting to go off: as Noteling quits, or as a
    /// command-line check ends, since nothing would be left to turn it off later.
    static func settle() { book.settle() }
}

/// Who holds which browser's page trees on, and turning them off again: only a browser Noteling turned on itself is
/// ever turned off. A browser already on as Noteling arrives (VoiceOver or another assistive app said so) is left alone,
/// held by no one here, and stays on after. Tests hand in a flag of their own; the app's tells the browsers.
@MainActor
final class BrowserHolds {
    /// The browser's "an assistive app listens" flag, by process.
    struct Flag {
        var isOn: @MainActor (pid_t) -> Bool
        var set: @MainActor (pid_t, Bool) -> Void

        static let accessibility = Flag(
            isOn: { pid in
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), attribute, &value) == .success
                    && (value as? Bool) == true
            },
            set: { pid, on in
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), attribute, on ? kCFBooleanTrue : kCFBooleanFalse)
            })
        private static let attribute = "AXEnhancedUserInterface" as CFString
    }

    let flag: Flag
    let offDelay: TimeInterval
    /// Who holds each browser on, by process; only the ones Noteling turned on itself are here.
    private(set) var holds: [pid_t: Int] = [:]
    /// Browsers let go of but not yet turned off. Chromium tears the tree down when told no one listens, and doesn't
    /// build it again for a while if told right after, so a quick check followed by a tour would find nothing.
    private var goingOff: [pid_t: DispatchWorkItem] = [:]

    /// What a hold was, for the command line's timing lines: only `turnedOn` set the flag; `foreign` holds nothing.
    enum Took: String { case turnedOn = "on", nested, reacquired, foreign }

    /// The timing lines' clock and where they go (Timing); when each browser was turned on, for the on->off span.
    private let now: () -> TimeInterval
    private let note: (String) -> Void
    private var onSince: [pid_t: TimeInterval] = [:]

    init(flag: Flag, offDelay: TimeInterval, now: @escaping () -> TimeInterval = Timing.now,
         note: @escaping (String) -> Void = Timing.line) {
        self.flag = flag
        self.offDelay = offDelay
        self.now = now
        self.note = note
    }

    /// `hold`, saying which case it was. A nested hold and one re-taken while going off hold it as truly as turning it
    /// on does, but only turning it on costs the browser a new tree: a reader timing a page must tell them apart.
    func take(_ pid: pid_t, name: String) -> Took {
        if let count = holds[pid] {
            holds[pid] = count + 1
            note("hold pid=\(pid) took=\(Took.nested.rawValue)")
            return .nested
        }
        if let off = goingOff.removeValue(forKey: pid) {   // still on from a moment ago: keep it on
            off.cancel()
            holds[pid] = 1
            note("hold pid=\(pid) took=\(Took.reacquired.rawValue)")
            return .reacquired
        }
        if flag.isOn(pid) {   // already on: not ours to turn off
            note("hold pid=\(pid) took=\(Took.foreign.rawValue)")
            return .foreign
        }
        let start = now()
        flag.set(pid, true)
        onSince[pid] = start
        holds[pid] = 1
        note("hold pid=\(pid) took=\(Took.turnedOn.rawValue) set_ms=\(Timing.ms(now() - start))")
        Log.info("browser: page trees on for \(name)")
        return .turnedOn
    }

    /// Turns the page trees on for `pid`; true when this call holds it (release it later), false when it was already
    /// on by someone else's say, so nothing here will turn it off.
    func hold(_ pid: pid_t, name: String) -> Bool {
        take(pid, name: name) != .foreign
    }

    func nudge(_ pid: pid_t) {
        guard holds[pid] != nil else { return }
        flag.set(pid, true)
    }

    func release(_ pid: pid_t) {
        guard let count = holds[pid] else { return }
        if count > 1 { holds[pid] = count - 1; return }
        holds[pid] = nil
        let off = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.turnOff(pid) } }
        goingOff[pid] = off
        DispatchQueue.main.asyncAfter(deadline: .now() + offDelay, execute: off)
    }

    func settle() {
        for pid in Array(goingOff.keys) + Array(holds.keys) { turnOff(pid) }
        holds = [:]
    }

    private func turnOff(_ pid: pid_t) {
        goingOff.removeValue(forKey: pid)?.cancel()
        let start = now()
        flag.set(pid, false)
        let end = now()
        note("flag off pid=\(pid) set_ms=\(Timing.ms(end - start))"
             + (onSince.removeValue(forKey: pid).map { " span_ms=\(Timing.ms(end - $0))" } ?? ""))
        Log.info("browser: page trees back off for \(pid)")
    }
}
