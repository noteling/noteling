import AppKit
import ApplicationServices

/// While the mouse is on loan, clicks and keys are real ones: they go to whatever is in front (#493). This says what
/// that is, before anything is sent, and brings the task's window forward once, when the loan starts.
struct LoanFront {
    /// What would get the input instead of the task's window.
    enum Block: Equatable {
        case app(String)
        case otherWindow(String)     // of the task's own app
        /// A permission, password, Keychain or Touch ID question from macOS.
        case prompt
        case noteling
        case unreadable
    }

    struct Owner: Equatable {
        var pid: pid_t
        var name: String
        var bundleID: String?
    }

    /// Where an element of the task's app is.
    enum Place: Equatable { case task, menu, otherWindow, unreadable }

    /// What a click at the point (CG coordinates) would meet; nil when that is the task's.
    var atPoint: (TargetWindow, CGPoint) -> Block?
    /// What has the keyboard; nil when that is the task's window.
    var atKeys: (TargetWindow) -> Block?
    /// Whether the point, or the window with the keyboard, is in an Open or Save panel or a sheet on one; nil when that
    /// can't be read. Read apart from `readPointPress`, which says "nothing" for a file's row that can't be pressed.
    var panelAtPoint: (CGPoint) -> Bool?
    var panelAtKeys: () -> Bool?
    /// Brings the window forward and waits for it; nil once it is there, else what is in front instead.
    var bringForward: @MainActor (TargetWindow) async -> Block?
    var frontmost: () -> pid_t?
    var activate: (pid_t) -> Void

    // MARK: the rules

    /// `id` and `owner` are those of the window that would take the click. `place` is asked only for a window of the
    /// task's app, and for the menu bar, which the window server draws.
    static func block(id: CGWindowID, owner: Owner?, target: TargetWindow, me: pid_t, place: () -> Place) -> Block? {
        guard let owner else { return .unreadable }
        if let other = foreign(owner, target: target, me: me) {
            return owner.name == "Window Server" && place() == .menu ? nil : other
        }
        return id != 0 && id == target.cgWindowID ? nil : block(place(), target: target)
    }

    /// `place` is that of the app's focused window.
    static func keyBlock(owner: Owner?, target: TargetWindow, me: pid_t, place: () -> Place) -> Block? {
        guard let owner else { return .unreadable }
        return foreign(owner, target: target, me: me) ?? block(place(), target: target)
    }

    private static func foreign(_ owner: Owner, target: TargetWindow, me: pid_t) -> Block? {
        if owner.bundleID.map(EnsureGeneric.promptBundles.contains) == true { return .prompt }
        if owner.pid == me { return .noteling }
        return owner.pid == target.pid ? nil : .app(owner.name)
    }

    private static func block(_ place: Place, target: TargetWindow) -> Block? {
        switch place {
        case .task, .menu: nil
        case .otherWindow: .otherWindow(target.appName)
        case .unreadable: .unreadable
        }
    }

    /// Climbs from an element to the window it is in. A sheet, a list or a pop-up of the task's window ends at that window.
    /// So does an Open or Save panel shown as a sheet. One shown as a window of its own doesn't say which window opened it
    /// (measured on macOS 26.6, sandboxed or not, #493), so any of the task's app counts.
    static func place<E>(of element: E, target: E, role: (E) -> String?, parent: (E) -> E?, same: (E, E) -> Bool,
                         filePanel: (E) -> Bool) -> Place {
        var node = element, inMenu = false
        for _ in 0..<100 {
            if same(node, target) { return .task }
            guard let role = role(node) else { return .unreadable }
            switch role {
            case "AXWindow": return filePanel(node) ? .task : .otherWindow
            case "AXMenu", "AXMenuBar": inMenu = true
            case "AXApplication": return inMenu ? .menu : .unreadable
            default: break
            }
            guard let next = parent(node) else { return .unreadable }
            node = next
        }
        return .unreadable
    }

    /// What the model is told. `what` says what was not sent.
    static func told(_ block: Block, _ what: String) -> String {
        let front: String
        switch block {
        case .prompt:
            return "\(what): macOS is asking the user something, such as a permission or a password. Never click or type there. You gave the mouse back. Tell the user that macOS is waiting for their answer, and stop."
        case .app(let name): front = "\(name.isEmpty ? "another app" : name) is in front there, not the task's window"
        case .otherWindow(let app): front = "another window of \(app) is in front there, not the task's"
        case .noteling: front = "Noteling's own window is in front there"
        case .unreadable: front = "I can't tell which window is in front there"
        }
        return "\(what): \(front). The task's window isn't brought forward again, because the user may have just switched. Call give_the_mouse_back, tell the user what is in the way, and let them decide. If that window is part of this task, give the mouse back first, then switch to it with target_window."
    }

    /// What the model reads instead of a double click, Command+Down or Command+O in an Open or Save panel.
    static func opensFile(_ what: String) -> String {
        "\(what): in an Open or Save panel, a double click, Command+Down or Command+O can open or save a file, and only the user may do that. Single clicks still work: click a folder once in the sidebar, or in column view, to look inside it. When the right file or folder is selected, call give_the_mouse_back and ask the user to open or save it."
    }

    /// The display that shows most of a window. Nil when none shows any of it.
    static func display(showing frame: CGRect, among displays: [CGRect]) -> Int? {
        let areas = displays.map { d in let r = d.intersection(frame); return r.isNull ? 0 : r.width * r.height }
        guard let most = areas.max(), most > 0 else { return nil }
        return areas.firstIndex(of: most)
    }
}

// MARK: reading the Mac

extension LoanFront {
    static let live = LoanFront(
        atPoint: { target, p in
            // The window a mouse button would reach, in any app. Windows that let clicks through don't count.
            let id = CGWindowID(max(0, NSWindow.windowNumber(at: CaptureSpace.appKit(p), belowWindowWithWindowNumber: 0)))
            guard id != 0 else { return .unreadable }
            return block(id: id, owner: owner(ofWindow: id), target: target, me: getpid()) {
                var hit: AXUIElement?
                let app = AXUIElementCreateApplication(target.pid)
                AXUIElementSetMessagingTimeout(app, 0.5)
                guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success, let hit else { return .unreadable }
                return place(of: hit, target: target)
            }
        },
        atKeys: { hasKeys($0) },
        panelAtPoint: { p in
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.5)
            var hit: AXUIElement?
            let err = AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit)
            if err == .noValue { return false }   // nothing is there, as in `systemPointPress`
            guard err == .success, let hit else { return nil }
            return SheetReading.live.inFilePanel(hit)
        },
        panelAtKeys: {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.5)
            guard let app = AX.element(system, kAXFocusedApplicationAttribute), let window = AX.element(app, kAXFocusedWindowAttribute) else { return nil }
            return SheetReading.live.inFilePanel(window)
        },
        bringForward: { target in
            let keys = KeyWindow.live(target.axApp)
            var window = target.axWindow
            while let under = keys.directlyUnder(window) { window = under }   // a sheet comes with its window
            NSRunningApplication(processIdentifier: target.pid)?.activate()
            AXUIElementSetAttributeValue(target.axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            var block: Block? = .unreadable
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                block = hasKeys(target)
                if block == nil {
                    if onScreen(target.cgWindowID) { return nil }
                    block = .unreadable
                }
                if Task.isCancelled { break }
            }
            return block
        },
        frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        activate: { NSRunningApplication(processIdentifier: $0)?.activate() })

    private static func hasKeys(_ target: TargetWindow) -> Block? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var pid: pid_t = 0
        guard let app = AX.element(system, kAXFocusedApplicationAttribute), AXUIElementGetPid(app, &pid) == .success else { return .unreadable }
        AXUIElementSetMessagingTimeout(app, 0.5)
        return keyBlock(owner: owner(pid), target: target, me: getpid()) {
            AX.element(app, kAXFocusedWindowAttribute).map { place(of: $0, target: target) } ?? .unreadable
        }
    }

    private static func place(of element: AXUIElement, target: TargetWindow) -> Place {
        let keys = KeyWindow.live(target.axApp)
        return place(of: element, target: target.axWindow, role: keys.role, parent: keys.parent, same: keys.same, filePanel: keys.filePanel)
    }

    private static func owner(_ pid: pid_t, named: String? = nil) -> Owner {
        let app = NSRunningApplication(processIdentifier: pid)
        return Owner(pid: pid, name: app?.localizedName ?? named ?? "", bundleID: app?.bundleIdentifier)
    }

    private static func owner(ofWindow id: CGWindowID) -> Owner? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        guard let w = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }),
              let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
        return owner(pid, named: w[kCGWindowOwnerName as String] as? String)
    }

    private static func onScreen(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
    }
}
