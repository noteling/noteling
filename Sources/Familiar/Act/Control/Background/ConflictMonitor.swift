import AppKit

/// Stops or pauses a background session when the human's input would collide with the target window.
/// The human keeps the mouse and keyboard while Noteling drives one window in the background, so most input is
/// none of our business; only a click into the target, or switching to its app, ends the job. Typing and a held
/// mouse button pause it briefly so posted keys never interleave with the human's.
@MainActor final class ConflictMonitor {
    enum Verdict: Equatable { case ignore, stop(String), pause(TimeInterval), dirty }
    struct Input: Equatable {
        enum Kind: Equatable { case mouseDown, mouseUp, scroll, keyDown(UInt16), mouseMoved, appActivated(pid_t) }
        var kind: Kind
        var locationCG: CGPoint
        var isOurs: Bool              // eventSourceUserData == ComputerController.tag
    }

    /// Pure classification. `topWindowAt` resolves the topmost on-screen window id at a CG point (nil = none).
    /// STOP: mouseDown whose top window is the target; appActivated(target pid) unless we asked for it. PAUSE 0.5 s:
    /// any keyDown, a mouseDown elsewhere (the button is held). PAUSE 1.5 s: keyDown while an activation record is
    /// outstanding (the caller aborts the record). DIRTY: scroll with the target on top. IGNORE: everything else.
    nonisolated static func classify(_ e: Input, targetPID: pid_t, targetWindowID: CGWindowID, targetFrameCG: CGRect, appName: String,
                         topWindowAt: (CGPoint) -> CGWindowID?, recordOutstanding: Bool, expectingActivation: Bool) -> Verdict {
        if e.isOurs { return .ignore }
        // Only ask the window server when the point is inside the target's frame: outside it the target cannot be on top.
        func onTarget() -> Bool { targetFrameCG.contains(e.locationCG) && topWindowAt(e.locationCG) == targetWindowID }
        switch e.kind {
        case .mouseDown:
            return onTarget() ? .stop("you clicked in \(appName)") : .pause(0.5)
        case .keyDown:
            return .pause(recordOutstanding ? 1.5 : 0.5)
        case .scroll:
            return onTarget() ? .dirty : .ignore
        case .appActivated(let pid):
            return pid == targetPID && !expectingActivation ? .stop("you switched to \(appName)") : .ignore
        case .mouseUp, .mouseMoved:
            return .ignore
        }
    }

    /// The topmost on-screen window at a CG point, excluding `excludingPID` (our own overlays sit above the target
    /// but let clicks through), layer < 20 (below menus and popovers' shields), alpha >= 0.05.
    nonisolated static func topWindow(atCG p: CGPoint, excludingPID: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {   // front to back
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID else { continue }
            guard let layer = w[kCGWindowLayer as String] as? Int, layer < 20 else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            guard let bdict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: bdict), bounds.contains(p),
                  let id = w[kCGWindowNumber as String] as? Int else { continue }
            return CGWindowID(id)
        }
        return nil
    }

    var targetFrameCG: CGRect             // refreshed by the owner as the window moves
    private(set) var pausedUntil: Date?
    private(set) var mouseButtonHeld = false

    private let targetPID: pid_t
    private let targetWindowID: CGWindowID
    private let appName: String
    private let recordOutstanding: () -> Bool
    private let expectingActivation: () -> Bool
    private let onStop: (String) -> Void
    private let onDirty: () -> Void
    /// The person used the target window or switched to its app: Noteling steps aside until they pause instead of
    /// ending the job. Told why, once per spell.
    private let onYield: ((String) -> Void)?
    /// How long the person must leave the target alone after using it before Noteling carries on.
    static let yieldSeconds: TimeInterval = 2.5
    private var yieldedUntil: Date?
    /// The person clicked in the target window or in one of `sheetsUnder`, or pressed a key while the app was in front (#454).
    var onUse: () -> Void = {}
    var sheetsUnder: Set<CGWindowID> = []
    var topWindowAt: (CGPoint) -> CGWindowID? = { ConflictMonitor.topWindow(atCG: $0, excludingPID: ProcessInfo.processInfo.processIdentifier) }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    private let onAbortRecord: () -> Void
    private var monitor: Any?
    private var ownWindows: Any?
    /// When the watching began, and the person's last key or mouse button since, Noteling's own windows included (#483).
    private(set) var watchedSince: Date?
    private(set) var lastPersonInput: Date?
    private var activation: NSObjectProtocol?
    private var stopped = false
    /// The time source for pauses and yields; tests pass a clock they move by hand so a busy main thread can't
    /// make a pause run out early.
    private let now: () -> Date

    init(target: TargetWindow, recordOutstanding: @escaping () -> Bool, expectingActivation: @escaping () -> Bool,
         onStop: @escaping (String) -> Void, onDirty: @escaping () -> Void, onYield: ((String) -> Void)? = nil,
         onAbortRecord: @escaping () -> Void, now: @escaping () -> Date = Date.init) {
        self.now = now
        targetPID = target.pid
        targetWindowID = target.cgWindowID
        appName = target.appName
        targetFrameCG = target.frameCG
        self.recordOutstanding = recordOutstanding
        self.expectingActivation = expectingActivation
        self.onStop = onStop
        self.onDirty = onDirty
        self.onYield = onYield
        self.onAbortRecord = onAbortRecord
    }

    /// NSEvent global monitor (mouseDown/Up, scroll, keyDown, mouseMoved) + NSWorkspace didActivate. Global monitors
    /// never see events delivered to Noteling itself, and events posted with postToPid never reach them at all.
    func install() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
                                           .scrollWheel, .keyDown, .mouseMoved]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] e in
            guard let self else { return }
            let kind: Input.Kind
            switch e.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
            case .leftMouseUp, .rightMouseUp, .otherMouseUp: kind = .mouseUp
            case .scrollWheel: kind = .scroll
            case .keyDown: kind = .keyDown(e.keyCode)
            default: kind = .mouseMoved
            }
            let ours = e.cgEvent?.getIntegerValueField(.eventSourceUserData) == ComputerController.tag
            self.handle(Input(kind: kind, locationCG: CaptureSpace.cg(NSEvent.mouseLocation), isOurs: ours))
        }
        // The global monitor never sees what goes to Noteling itself. This only notes the time; it pauses nothing.
        ownWindows = NSEvent.addLocalMonitorForEvents(matching: mask.subtracting([.scrollWheel, .mouseMoved])) { [weak self] e in
            if e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ComputerController.tag { self?.notePerson() }
            return e
        }
        watchedSince = now()
        lastPersonInput = nil
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                // Activation notifications can be queued while a short input loan
                // already restored the user's app. Do not stop on that stale event.
                guard let self, let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.handle(Input(kind: .appActivated(pid), locationCG: .zero, isOurs: false))
            }
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let ownWindows { NSEvent.removeMonitor(ownWindows) }
        ownWindows = nil
        watchedSince = nil
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    /// True when no pause is in effect (waits up to `timeout`, polling 50 ms); false on timeout.
    func waitUntilClear(timeout: TimeInterval) async -> Bool {
        let deadline = now().addingTimeInterval(timeout)
        while paused {
            if now() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    func notePerson() { lastPersonInput = now() }

    var paused: Bool {
        // A missed mouseUp (the drag ended over Noteling's own window) must not pause forever: trust the hardware state.
        if mouseButtonHeld, NSEvent.pressedMouseButtons == 0 { mouseButtonHeld = false }
        if let until = pausedUntil, until > now() { return true }
        return mouseButtonHeld
    }

    func handle(_ e: Input) {
        guard !stopped else { return }
        if !e.isOurs {
            if e.kind == .mouseDown { mouseButtonHeld = true }
            if e.kind == .mouseUp { mouseButtonHeld = false }
            switch e.kind {
            case .mouseDown, .mouseUp, .keyDown: notePerson()
            case .scroll, .mouseMoved, .appActivated: break
            }
        }
        let verdict = Self.classify(e, targetPID: targetPID, targetWindowID: targetWindowID, targetFrameCG: targetFrameCG, appName: appName,
                                    topWindowAt: topWindowAt,
                                    recordOutstanding: recordOutstanding(), expectingActivation: expectingActivation())
        if !e.isOurs {
            switch (e.kind, verdict) {
            case (.mouseDown, .stop): onUse()
            case (.mouseDown, _) where !sheetsUnder.isEmpty && topWindowAt(e.locationCG).map(sheetsUnder.contains) == true: onUse()
            case (.keyDown, _) where frontmostPID() == targetPID: onUse()
            default: break
            }
        }
        switch verdict {
        case .ignore:
            break
        case .stop(let reason):
            guard let onYield else {
                stopped = true
                Log.info("conflict: stop (\(reason))")
                onStop(reason)
                return
            }
            // Step aside rather than end: wait until they leave the window alone, and look again before acting.
            let until = now().addingTimeInterval(Self.yieldSeconds)
            let fresh = yieldedUntil.map { $0 < now() } ?? true
            yieldedUntil = until
            if pausedUntil.map({ $0 < until }) ?? true { pausedUntil = until }
            onDirty()
            if fresh {
                Log.info("conflict: yield (\(reason))")
                onYield(reason)
            }
        case .pause(var seconds):
            // Typing into the window Noteling works in: wait for a real pause, not the gap between two keys.
            if let yieldedUntil, yieldedUntil.addingTimeInterval(10) > now(),
               frontmostPID() == targetPID {
                seconds = max(seconds, Self.yieldSeconds)
            }
            let until = now().addingTimeInterval(seconds)
            if pausedUntil.map({ $0 < until }) ?? true { pausedUntil = until }
            // A human keystroke while the activation record is up would land in the target: drop the record first.
            if case .keyDown = e.kind, recordOutstanding() { onAbortRecord() }
        case .dirty:
            onDirty()
        }
    }
}
