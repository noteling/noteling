import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

/// The live Zoom side of `--ensure`: copies by bundle id with their process start times, every AX window of a copy
/// paired with its window-server id by frame, and the press of an exact control re-found in that window.
enum LiveZoom {
    static func startTime(_ pid: pid_t) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    static func copies() -> [HeadlessEnsure.Copy] {
        RunningApp.all(HeadlessEnsure.Zoom.bundle)
            .compactMap { app in startTime(app.processIdentifier).map { HeadlessEnsure.Copy(pid: app.processIdentifier, started: $0) } }
    }

    static func alive(_ copy: HeadlessEnsure.Copy) -> Bool {
        kill(copy.pid, 0) == 0 && startTime(copy.pid).map { HeadlessEnsure.ms($0) == HeadlessEnsure.ms(copy.started) } == true
    }

    /// Zoom's meeting helper processes (names from #298 r6/r7, unverified).
    static let helperNames: Set<String> = ["aomhost", "CptHost"]

    /// How many helper processes this copy has as its direct children; nil when they can't be listed, or when a
    /// child that is still there can't be named (#371: it might be a helper, so the count is unreadable, not lower).
    static func helpers(_ copy: HeadlessEnsure.Copy) -> Int? {
        guard alive(copy) else { return nil }
        var pids = [pid_t](repeating: 0, count: 1024)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(copy.pid), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes >= 0 else { return nil }
        let n = min(Int(bytes) / MemoryLayout<pid_t>.stride, pids.count)
        return countHelpers(Array(pids.prefix(n)), read: readChild)
    }

    /// What reading one child's name gave: its name, gone (it exited after the listing), or there but unnamed.
    enum ChildRead: Equatable { case named(String), gone, unreadable }

    /// The helpers among these children. A child gone since the listing is skipped; one still there whose name
    /// couldn't be read makes the whole count nil (#371, Quill 12-18 ruling 1).
    static func countHelpers(_ pids: [pid_t], read: (pid_t) -> ChildRead) -> Int? {
        var count = 0
        for pid in pids where pid > 0 {
            switch read(pid) {
            case .named(let name): if helperNames.contains(name) { count += 1 }
            case .gone: continue
            case .unreadable: return nil
            }
        }
        return count
    }

    /// The name read's outcome from `proc_name` (nil when it failed) and, after a failure, `kill(pid, 0)` and its
    /// errno: only ESRCH (no such process) is gone; the process still there (0) or not ours to signal (EPERM), or any
    /// other error, is unreadable.
    static func classify(name: String?, kill result: Int32, errno code: Int32) -> ChildRead {
        if let name { return .named(name) }
        return result != 0 && code == ESRCH ? .gone : .unreadable
    }

    private static func readChild(_ pid: pid_t) -> ChildRead {
        var name = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &name, UInt32(name.count)) > 0 { return classify(name: String(cString: name), kill: 0, errno: 0) }
        let result = kill(pid, 0)
        return classify(name: nil, kill: result, errno: result == 0 ? 0 : errno)
    }

    private static func axWindows(_ pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success,
              let list = v as? [AXUIElement] else { return [] }
        return list
    }

    /// One window-server window of a copy: its id, frame and layer.
    struct CGWin: Equatable { var id: UInt32; var bounds: CGRect; var layer: Int }

    /// The copy's window-server windows on every layer (#367: a popover or panel is off layer 0).
    private static func cgAll(_ pid: pid_t) -> [CGWin] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return CGWin(id: id, bounds: bounds, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// The copy's window-server windows on layer 0: the only ones every path but the `left` scan matches.
    private static func cgWindows(_ pid: pid_t) -> [(id: UInt32, bounds: CGRect)] {
        cgAll(pid).filter { $0.layer == 0 }.map { ($0.id, $0.bounds) }
    }

    /// #367 (Quill 12-18 ruling 2): the one window-server window on any layer with this frame (within 2 points, the
    /// unique-frame rule of `windowID`); nil when none or more than one fits, which the `left` scan counts as unknown.
    static func match(_ frame: CGRect?, in cg: [CGWin]) -> CGWin? {
        guard let frame else { return nil }
        let fits = cg.filter { abs($0.bounds.minX - frame.minX) <= 2 && abs($0.bounds.minY - frame.minY) <= 2
            && abs($0.bounds.width - frame.width) <= 2 && abs($0.bounds.height - frame.height) <= 2 }
        return fits.count == 1 ? fits[0] : nil
    }

    /// #298 generic path: the owner of what is in front (EnsureGeneric.frontOwner), from the on-screen window list,
    /// front to back. Reads owner pid, layer and alpha only: never a title, never an AX read of another app.
    static func frontOwner() -> EnsureGeneric.Owner? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let entries: [EnsureGeneric.WindowEntry] = list.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            return EnsureGeneric.WindowEntry(pid: pid, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                             alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
        return EnsureGeneric.frontOwner(entries, ownBundle: Bundle.main.bundleIdentifier,
                                        bundleOf: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
    }

    /// The one window-server window with this frame (within 2 points); nil when none or more than one fits.
    static func windowID(_ frame: CGRect?, in cg: [(id: UInt32, bounds: CGRect)]) -> UInt32? {
        guard let frame else { return nil }
        let fits = cg.filter { abs($0.bounds.minX - frame.minX) <= 2 && abs($0.bounds.minY - frame.minY) <= 2
            && abs($0.bounds.width - frame.width) <= 2 && abs($0.bounds.height - frame.height) <= 2 }
        return fits.count == 1 ? fits[0].id : nil
    }

    static func windows(_ copy: HeadlessEnsure.Copy) -> [HeadlessEnsure.Window] { read(copy, cgWindows(copy.pid)) }

    /// #368: the one window-server window for this frame: the one on layer 0 as `windowID` finds it, else the one on any
    /// layer as `match` finds it (a dialog or panel off layer 0); nil when neither finds exactly one. Every window the
    /// layer-0 list found is still found the same way.
    static func matchAnyLayer(_ frame: CGRect?, in cg: [CGWin]) -> CGWin? {
        let zero = cg.filter { $0.layer == 0 }
        if let id = windowID(frame, in: zero.map { ($0.id, $0.bounds) }) { return zero.first { $0.id == id } }
        return match(frame, in: cg)
    }

    /// #368: every path's view of the copy but the `left` readback's, in one pass: each AX window matched by
    /// `matchAnyLayer` (its layer recorded), and the count matched to none or unread (an unreadable list counts as one).
    static func anyLayer(_ copy: HeadlessEnsure.Copy) -> HeadlessEnsure.LeftScan {
        let axApp = AXUIElementCreateApplication(copy.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v)
        guard status == .success || status == .noValue else { return HeadlessEnsure.LeftScan(windows: [], unknown: 1) }
        let ax = (v as? [AXUIElement]) ?? []
        let cg = cgAll(copy.pid)
        var windows: [HeadlessEnsure.Window] = [], unknown = 0
        for window in ax {
            guard let hit = matchAnyLayer(AXPageNode(element: window).frame, in: cg),
                  var w = readOne(copy, window, hit.id) else { unknown += 1; continue }
            w.layer = hit.layer
            windows.append(w)
        }
        return HeadlessEnsure.LeftScan(windows: windows, unknown: unknown)
    }

    /// #367: the `left` readback's scan, in one pass: every AX window of the copy matched to exactly one window-server
    /// window on any layer (its layer recorded), and the count that matched none or several, or couldn't be read (an
    /// unreadable window list counts as one). r7 f4's Leave confirm (a 248x121 popover) matched no layer-0 window, so
    /// `windows` never returned it (inferred: its layer wasn't read).
    static func scan(_ copy: HeadlessEnsure.Copy) -> HeadlessEnsure.LeftScan {
        let axApp = AXUIElementCreateApplication(copy.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v)
        guard status == .success || status == .noValue else { return HeadlessEnsure.LeftScan(windows: [], unknown: 1) }
        let ax = (v as? [AXUIElement]) ?? []
        let cg = cgAll(copy.pid)
        var windows: [HeadlessEnsure.Window] = [], unknown = 0
        for window in ax {
            guard let hit = match(AXPageNode(element: window).frame, in: cg),
                  var w = readOne(copy, window, hit.id) else { unknown += 1; continue }
            w.layer = hit.layer
            windows.append(w)
        }
        return HeadlessEnsure.LeftScan(windows: windows, unknown: unknown)
    }

    /// The AX window with this window-server id: matched on layer 0 first, else on any layer as the `left` scan
    /// matches (a popover or panel, #367).
    private static func axWindow(_ pid: pid_t, _ windowID: UInt32) -> AXUIElement? {
        let ax = axWindows(pid)
        let cg0 = cgWindows(pid)
        if let w = ax.first(where: { self.windowID(AXPageNode(element: $0).frame, in: cg0) == windowID }) { return w }
        let all = cgAll(pid)
        return ax.first { match(AXPageNode(element: $0).frame, in: all)?.id == windowID }
    }

    private static func read(_ copy: HeadlessEnsure.Copy, _ cg: [(id: UInt32, bounds: CGRect)]) -> [HeadlessEnsure.Window] {
        axWindows(copy.pid).compactMap { window in
            windowID(AXPageNode(element: window).frame, in: cg).flatMap { readOne(copy, window, $0) }
        }
    }

    /// One AX window read as a `Window` with this window-server id; nil when the read didn't hold still.
    private static func readOne(_ copy: HeadlessEnsure.Copy, _ window: AXUIElement, _ id: UInt32) -> HeadlessEnsure.Window? {
        let node = AXPageNode(element: window)
        let held = PageWalk.whileStill(frame: { node.frame }) { viewport in
            PageWalk.readWindow(window: node, viewport: viewport, budget: PageWalk.Budget())
        }
        guard let result = held.result else { return nil }
        return HeadlessEnsure.Window(id: id, pid: copy.pid, role: AX.string(window, kAXRoleAttribute) ?? "",
                                     subrole: AX.string(window, kAXSubroleAttribute),
                                     identifier: AX.string(window, kAXIdentifierAttribute), elements: result.elements,
                                     truncated: result.truncated, fullScreen: fullScreen(window),
                                     closable: closeButton(window) != nil,
                                     defaultIndex: defaultIndex(AX.element(window, kAXDefaultButtonAttribute).flatMap { AXPageNode(element: $0).frame },
                                                                in: result.elements),
                                     tiles: HeadlessEnsure.tileLabels(node), tileControls: HeadlessEnsure.tileControls(node))
    }

    /// Which read element is the window's default button: the one button whose frame is the AXDefaultButton's (within 2
    /// points); nil when the window has none, or none or more than one button fits.
    static func defaultIndex(_ frame: CGRect?, in elements: [PageElement]) -> Int? {
        guard let frame else { return nil }
        let fits = elements.indices.filter { i in
            guard elements[i].role == "AXButton", let f = elements[i].frame else { return false }
            return abs(f.minX - frame.minX) <= 2 && abs(f.minY - frame.minY) <= 2
                && abs(f.width - frame.width) <= 2 && abs(f.height - frame.height) <= 2
        }
        return fits.count == 1 ? fits[0] : nil
    }

    /// AXFullScreen; unreadable counts as full screen, so the close button is never pressed on a guess.
    static func fullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success, let on = value as? Bool else { return true }
        return on
    }

    /// The window's own title-bar close button, when it has one that takes AXPress.
    static func closeButton(_ window: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let button = value as! AXUIElement
        return LivePress.actions(button).contains(kAXPressAction as String) ? button : nil
    }

    /// That window's close button's AXPress (no posted input); nil when it has none.
    static func close(_ copy: HeadlessEnsure.Copy, _ windowID: UInt32) -> (() -> Bool)? {
        let cg = cgWindows(copy.pid)
        guard let window = axWindows(copy.pid).first(where: { self.windowID(AXPageNode(element: $0).frame, in: cg) == windowID }),
              !fullScreen(window), let button = closeButton(window) else { return nil }
        return { AXUIElementPerformAction(button, kAXPressAction as CFString) == .success }
    }

    /// #410: this copy's menu bar, for reading its items without opening a menu.
    static func menuBar(_ copy: HeadlessEnsure.Copy) -> AXPageNode? {
        let app = AXUIElementCreateApplication(copy.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return AX.element(app, kAXMenuBarAttribute).map { AXPageNode(element: $0) }
    }

    /// IOHIDSystem's HIDIdleTime in seconds: how long since a person (or posted input) last touched this Mac.
    static func hidIdle() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return nil }
        return value.doubleValue / 1_000_000_000
    }

    /// Walks that window for exactly one enabled control named `element`'s label and returns its AXPress.
    static func press(_ copy: HeadlessEnsure.Copy, _ windowID: UInt32, _ element: PageElement) -> (() -> Bool)? {
        guard let want = NoteAnchor.norm(element.label) else { return nil }
        guard let window = axWindow(copy.pid, windowID) else { return nil }
        var found: [AXUIElement] = []
        var queue = [window], seen = 0
        while !queue.isEmpty, seen < 3_000 {
            let el = queue.removeFirst()
            seen += 1
            let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { NoteAnchor.norm(AX.string(el, $0)) }
            if names.contains(want), LivePress.actions(el).contains(kAXPressAction as String) { found.append(el) }
            queue += AX.children(el)
        }
        guard found.count == 1, let target = found.first else { return nil }
        var enabled: CFTypeRef?
        if AXUIElementCopyAttributeValue(target, kAXEnabledAttribute as CFString, &enabled) == .success,
           (enabled as? Bool) == false { return nil }
        return { AXUIElementPerformAction(target, kAXPressAction as CFString) == .success }
    }
}
