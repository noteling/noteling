import AppKit

/// Hints on the page in front, shown once the page holds still and following it: a small tag at each control someone
/// left a hint on, and the whole hint when the mouse comes to it. No model and no pixels: the page's own Accessibility
/// tree says where its controls are, and is read again when the page is scrolled, clicked or typed in, when its window
/// moves, and while a page is still settling after it came or was reloaded; a fresh page's marks go on only when two
/// looks a second apart put them in the same place. The pen's own stickers take over while it is up.
@MainActor
final class HintsController {
    struct Mark: Equatable {
        let note: StickyNote
        /// The control, in global coordinates.
        let frame: NSRect
    }

    /// What a read of the page in front found: the marks, the page's address as the page itself gives it, and how
    /// many hints have nothing on the page to stick to (yet: a page still loading has none of its controls).
    struct Reading {
        var marks: [Mark]
        var pageURL: String? = nil
        var missing: Int = 0
        /// The hints with nothing on the page to stick to, so the log can say what each looked for.
        var notFound: [StickyNote] = []
        /// The page said it was still loading: its controls may not all be there yet, or where they will be.
        var loading = false
        /// The hints a click on the page would show (`WandController.showing`); nil, the marks' own.
        var shown: [StickyNote]? = nil
        /// Where this read found the page's things, to tell later reads how far the page moved.
        var reference: PageReference? = nil
        /// The window moved while the page was read (`PageSnapshot.windowMoved`).
        var windowMoved = false
    }

    /// Hints show by themselves (Settings, and Noteling's menu).
    var enabled = true
    /// Whether panels go on the screen and events are listened to; tests keep both off.
    var shows = true
    /// The pen is up, or the hints are shown by hand: nothing is drawn twice.
    var suppressed: () -> Bool = { false }
    /// Reads the page in front and places the hints on it, given where the page's things were when its marks last
    /// showed steady (nil while it settles). The app reads the browser's page, or the window's Accessibility tree,
    /// off the main thread; tests hand in a page of their own.
    var reader: (ScreenContext, [StickyNote], PageReference?) async -> Reading? = HintsController.readFront
    /// Holds the browser's page trees on while hints are on its page: once as they arrive, let go as they leave. The app
    /// wires the browsers; nothing is held by default.
    var browserHold = BrowserHold.none
    /// Tells when the scene's window moves or changes size, so the marks drawn where it was go at once. The app wires
    /// the windows; nothing is watched by default.
    var windowWatch = WindowWatch.none
    /// The scene's front window: its frame, the element with the focus, and the window itself. The app asks the
    /// Accessibility tree; tests hand in their own.
    var front: (_ bundleID: String) -> (frame: NSRect?, focus: AXUIElement?, window: AXUIElement?) = HintsController.front
    /// Runs work on the main queue after a pause; tests run it on a clock of their own.
    var later: (_ delay: TimeInterval, _ work: DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// Told how many marks were placed of how many hints, each time the page is read.
    var onPlaced: ((_ placed: Int, _ of: Int) -> Void)?
    /// Told, after each read of the page, the hints a click on it would show, for the bubble's glance; with hints
    /// off, after one look of its own when a page with hints comes.
    var onShown: ((_ shown: [StickyNote]) -> Void)?

    private(set) var scene: ScreenContext?
    private(set) var notes: [StickyNote] = []
    private(set) var marks: [Mark] = []
    private(set) var hovered: String?
    private var panels: [HintsPanel] = []
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var heartbeat: Timer?
    private var pending: DispatchWorkItem?
    private(set) var current: Task<Void, Never>?
    /// The browser held for the page hints are on, to let go of as they leave.
    private(set) var heldBrowser: pid_t?
    /// Whether any hint is kept for a page (not an app's window): a browser come to the front without its page's
    /// address is held only then. Firefox gives the address only once told someone listens.
    var hasPageNotes: () -> Bool = { false }
    /// The address-less browser window held for, until its address comes or it goes.
    private(set) var waitingForAddress: ScreenContext?
    private var again = false
    private var generation = 0
    private var touched = false
    private var retries = 0
    /// While a fresh page is still settling, the marks of the last look, not yet shown; nil once the page held still.
    /// A page just come, or loading again where it had finished, holds its marks until two looks agree.
    private var settling: [Mark]?
    /// Where the page's things were when its marks last showed steady: a later read leaves out a hint only guessed at
    /// its spot in the window once the page moved since. The pen reads it too, for the same page.
    private(set) var reference: PageReference?
    /// The last reading said the page was still loading.
    private var loading = false
    /// How many marks the last report said were placed; nil before the first.
    private var reported: Int?
    private var lastHover = Date.distantPast
    /// The watch on the scene's window, while hints are on its page.
    private var watching: WindowWatch.Watching?
    /// While the window moves: the one look once it has held still. Reads till then change nothing.
    private var moving: DispatchWorkItem?
    private var windowFrame: NSRect?
    private var focus: AXUIElement?

    /// After the last turn of the wheel, before the page is read again.
    static let settle: TimeInterval = 0.25
    /// After a click or a key, which may have changed the page.
    static let afterInput: TimeInterval = 0.6
    /// How often the page is read again when something happened to it, or its window moved.
    static let heartbeatSeconds: TimeInterval = 3
    /// What the scene's window is watched for: either leaves the marks where the window was.
    static let windowNotifications = [kAXWindowMovedNotification as String, kAXWindowResizedNotification as String]
    /// A page still settling is looked at again, a few times: one still loading, one whose controls aren't all there
    /// yet, one on which the marks moved since the last look (a page laying itself out after a reload or in a new
    /// tab). A fresh page's marks go on only once two looks agree, or when these looks run out. Every touch of the
    /// page starts the looks over.
    static let retryDelays: [TimeInterval] = [1, 2, 4]
    var retryDelays = HintsController.retryDelays

    var isShowing: Bool { scene != nil }

    /// A page or window came to the front with hints on it: read it and mark them. Nothing comes up when there are
    /// none, or when hints are off. The same page with a new title keeps its marks and reads again.
    func arrive(_ scene: ScreenContext, notes: [StickyNote]) {
        if let old = self.scene, old.bundleID == scene.bundleID, let url = old.url, url == scene.url {
            self.scene = scene
            update(notes: notes)
            return
        }
        // A browser held while it had no address yet: the same browser's next scene decides what becomes of that hold.
        var carried: pid_t?? = nil
        if let waiting = waitingForAddress, waiting.bundleID == scene.bundleID {
            carried = .some(heldBrowser)
            heldBrowser = nil
        }
        leave()
        guard !notes.isEmpty else {
            if enabled, scene.url?.isEmpty != false, ContextWatcher.browserBundles.contains(scene.bundleID), carried != nil || hasPageNotes() {
                // No address yet: held, once for the visit, so the browser builds the page's tree and says where it is.
                heldBrowser = carried ?? browserHold.hold(scene.bundleID)
                waitingForAddress = scene
            } else if let held = carried ?? nil {
                browserHold.release(held)
            }
            return
        }
        guard enabled else {
            if let held = carried ?? nil { browserHold.release(held) }
            look(scene, notes: notes)
            return
        }
        self.scene = scene
        self.notes = notes
        // Once for the page, before its first read. Held afresh even after an address-less hold: that one may have gone
        // to nothing, or to another copy of the browser whose window was in front, so it is let go only after this.
        heldBrowser = browserHold.hold(scene.bundleID)
        if let held = carried ?? nil { browserHold.release(held) }
        retries = 0
        reported = nil
        settling = []   // nothing shown until two looks agree
        listen()
        read()
    }

    /// The page is gone, or hints are off: every mark goes, and nothing is listened to.
    func leave() {
        generation += 1
        pending?.cancel(); pending = nil
        current?.cancel(); current = nil
        again = false
        heartbeat?.invalidate(); heartbeat = nil
        watching?.stop(); watching = nil
        moving?.cancel(); moving = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer); NotificationCenter.default.removeObserver(observer) }
        observers = []
        scene = nil
        waitingForAddress = nil
        notes = []
        marks = []
        hovered = nil
        windowFrame = nil
        focus = nil
        settling = nil
        reference = nil
        loading = false
        for panel in panels { panel.orderOut(nil) }
        panels = []
        if let pid = heldBrowser { heldBrowser = nil; browserHold.release(pid) }
    }

    /// The scene in front and its hints, whatever changed: the page, a hint kept or removed, the team's tools updated.
    func sync(_ scene: ScreenContext?, notes: [StickyNote]) {
        guard let scene else { leave(); return }
        if isShowing { update(notes: notes) } else { arrive(scene, notes: notes) }
    }

    /// The hints on this page changed: read the page again with them; none left, and the marks go.
    func update(notes: [StickyNote]) {
        guard scene != nil else { return }
        if notes.isEmpty { leave(); return }
        self.notes = notes
        retries = 0
        read()
    }

    /// The pen came up, or the hints were shown by hand: the marks step aside until `resume`.
    func withdraw() {
        guard !marks.isEmpty else { return }
        marks = []
        hovered = nil
        draw()
    }

    /// The pen was put down, or the hints shown by hand went: the marks come back.
    func resume() { if scene != nil { read() } }

    /// Hints turned on or off, in Settings or Noteling's menu.
    func setEnabled(_ on: Bool, scene: ScreenContext?, notes: [StickyNote]) {
        enabled = on
        leave()
        if let scene { arrive(scene, notes: notes) }   // off: one look, for the glance
    }

    /// Hints off: one read of the page, nothing marked on it, so the bubble's glance still counts what a click would
    /// show. A page left meanwhile drops it.
    private func look(_ scene: ScreenContext, notes: [StickyNote]) {
        let generation = generation
        let held = browserHold.hold(scene.bundleID)   // for this one read only; let go even if the page is left meanwhile
        let hold = browserHold
        current = Task { [weak self] in
            let reading = await self?.reader(scene, notes, nil)
            if let held { hold.release(held) }
            guard let self else { return }
            guard !Task.isCancelled, generation == self.generation else { return }
            self.current = nil
            self.onShown?(reading.map { $0.shown ?? $0.marks.map(\.note) } ?? [])
        }
    }

    // MARK: reading the page

    /// Reads the page now, or again once the read under way is done.
    func read() {
        guard scene != nil else { return }
        if current != nil { again = true; return }
        let generation = generation
        touched = false
        current = Task { [weak self] in
            guard let self, let scene = self.scene else { return }
            let reading = await self.reader(scene, self.notes, self.settling == nil ? self.reference : nil)
            guard !Task.isCancelled, generation == self.generation else { return }
            self.current = nil
            self.took(reading)
            if self.again { self.again = false; self.read() }
        }
    }

    /// Waits for the read under way, and the one asked for meanwhile; for tests.
    func settle() async {
        while let task = current { await task.value }
    }

    private func took(_ reading: Reading?) {
        guard let scene else { return }
        // The page moved on under the marks: they go, and the watcher brings the next page's.
        if let url = reading?.pageURL, let here = scene.url, let a = PageKey.of(url), let b = PageKey.of(here), a != b {
            Log.info("hints: the page moved on to \(a); the marks for \(b) go")
            leave()
            return
        }
        // The window is moving: the look once it holds still shows the marks.
        if moving != nil {
            touched = true
            return
        }
        // The window moved while the page was read: where its things are against the window isn't known, so this
        // read changes nothing, not the marks, the log or the reference. Read again soon while the retries last; the
        // heartbeat reads once the window holds still.
        if reading?.windowMoved == true {
            touched = true
            if retries < retryDelays.count {
                retries += 1
                schedule(after: Self.settle)
            }
            return
        }
        let marks = reading?.marks ?? []
        let loading = reading?.loading == true
        onShown?(reading?.shown ?? marks.map(\.note))
        if reported != marks.count {
            onPlaced?(marks.count, notes.count)
            let place = scene.url.flatMap(PageKey.of)?.description ?? scene.appName
            if let line = WandController.shortfall(reading?.notFound ?? [], of: notes.count, on: place) { Log.info(line) }
            reported = marks.count
        }
        // A page loading again where it had finished is a new document, a reload or another page at the address:
        // its marks are held like a fresh page's.
        if settling == nil, loading, !self.loading { settling = []; reference = nil }
        self.loading = loading
        // While the page settles its marks aren't steady yet: each look's page is the reference, the one the marks
        // show steady on is kept.
        if settling != nil || reference == nil, let taken = reading?.reference { reference = taken }
        let before = settling ?? self.marks   // the last look: the one held while the page settles, else the one shown
        let moved = marks != before
        if let previous = settling {
            // A fresh page: a mark goes on once it is where the last look had it; all of them, where the last look
            // had them, once the looks run out.
            let steady = marks.filter { previous.contains($0) }
            if retries >= retryDelays.count || (!marks.isEmpty && steady.count == marks.count) {
                settling = nil
                show(marks)
            } else {
                settling = marks
                show(steady)
            }
        } else {
            show(marks)
        }
        // A page still settling is looked at again in a moment, a few times: some hint has nothing to stick to yet,
        // the page says it is still loading, the marks moved since the last look, or they are held until they stay.
        let missing = reading?.missing ?? notes.count
        if settling != nil || missing > 0 || loading || moved, retries < retryDelays.count {
            let delay = retryDelays[retries]
            retries += 1
            schedule(after: delay)
        }
    }

    /// These marks on the screen, when they are not the ones there.
    private func show(_ marks: [Mark]) {
        guard marks != self.marks else { return }
        self.marks = marks
        if let hovered, !marks.contains(where: { $0.note.id == hovered }) { self.hovered = nil }
        draw()
    }

    /// Something happened to the page (a key, a click, the wheel, a Space change, another element with the focus):
    /// it is read again, and gets its few looks to settle over again.
    func touch() {
        touched = true
        retries = 0
    }

    /// A read of the page after a pause, replacing one already waiting.
    func schedule(after delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.read()
        }
        pending = work
        later(delay, work)
    }

    // MARK: following the page

    private func listen() {
        watchWindow()
        guard shows else { return }
        // The marks can't follow a page as it scrolls: they go at the first turn of the wheel and are back once it settles.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.touch()
                self?.schedule(after: Self.afterInput)
            }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hover(at: NSEvent.mouseLocation) }
        }) { monitors.append(monitor) }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.touch()
                self?.schedule(after: 0.5)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        })
        let timer = Timer(timeInterval: Self.heartbeatSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.beat() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    private func scrolled() {
        touch()
        if !marks.isEmpty {   // stale at once: off until the page settles
            marks = []
            hovered = nil
            draw()
        }
        schedule(after: Self.settle)
    }

    /// Watches the scene's window for moves and size changes, in place of any window watched before.
    private func watchWindow() {
        watching?.stop(); watching = nil
        guard let scene else { return }
        watching = windowWatch.start(scene.bundleID, Self.windowNotifications) { [weak self] name in self?.windowChanged(name) }
    }

    /// The scene's window moved or changed size (a notification's name). The marks are where the window was: they go at
    /// once, a read under way is dropped, and one look comes once the window has held still for a moment; a move comes
    /// as many notifications, each putting that look off again. Nothing else asks the window: this runs on the main
    /// thread for every notification.
    func windowChanged(_ name: String) {
        guard scene != nil else { return }
        touch()
        if moving == nil {
            let rect = marks.map(\.frame).reduce(NSRect.null) { $0.union($1) }
            Log.info("hints: \(name.hasPrefix("AX") ? String(name.dropFirst(2)) : name), " + (marks.isEmpty
                ? "no marks up"
                : "\(marks.count) off at (\(Int(rect.minX)),\(Int(rect.minY))) \(Int(rect.width))x\(Int(rect.height))"))
        }
        if !marks.isEmpty {
            marks = []
            hovered = nil
            draw()
        }
        current?.cancel(); current = nil; again = false   // it read the page where the window was
        pending?.cancel(); pending = nil
        moving?.cancel()
        let look = DispatchWorkItem { [weak self] in
            self?.moving = nil
            self?.read()
        }
        moving = look
        later(Self.settle, look)
    }

    /// Every few seconds: the page is read again if anything happened to it, its window moved, or another element
    /// has the focus, as when a reload brings a new document: the keystroke or click that asked for it was seen, but
    /// the page it brought may have come after the look that followed, and then nothing else would look again.
    func beat() {
        guard let scene else { return }
        let front = front(scene.bundleID)
        let moved = windowFrame != nil && front.frame != windowFrame
        // The window moved since the last beat and nothing said so: the marks are where it was, off before the read.
        if moved, !marks.isEmpty {
            marks = []
            hovered = nil
            draw()
        }
        // Another of the app's windows in front: that one is watched.
        if let watched = watching?.window(), let now = front.window, !CFEqual(watched, now) { watchWindow() }
        if let was = focus, let now = front.focus, !CFEqual(was, now) { touch() }
        windowFrame = front.frame
        focus = front.focus
        if touched || moved { read() }
    }

    private func screensChanged() {
        for panel in panels { panel.orderOut(nil) }
        panels = []
        draw()
    }

    /// The scene's front window's frame and the element with the focus, by a few attributes rather than a walk of
    /// the page: enough to notice the window moved, or that another document came.
    nonisolated static func front(_ bundleID: String) -> (frame: NSRect?, focus: AXUIElement?, window: AXUIElement?) {
        guard let app = RunningApp.named(bundleID) else { return (nil, nil, nil) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        let window = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute)
        let frame = window.flatMap { ScreenHitTester.axFrame(of: $0, primaryMaxY: NSScreen.screens.first?.frame.maxY ?? 0) }
        return (frame, AX.element(axApp, kAXFocusedUIElementAttribute), window)
    }

    // MARK: the mouse

    /// The pointer moved: the hint under it opens, the one it left closes.
    func hover(at point: NSPoint) {
        guard !marks.isEmpty else { return }
        let now = Date()
        guard now.timeIntervalSince(lastHover) > 0.03 else { return }
        lastHover = now
        let open = hovered.flatMap { id in openFrame(of: id).map { (id: id, frame: $0) } }
        let id = Self.pick(marks, open: open, at: point)
        guard id != hovered else { return }
        hovered = id
        for panel in panels { panel.hintsView?.setHovered(id) }
    }

    /// The mark under the pointer: the one whose control or tag is there, and one already open stays open while the
    /// pointer is on the hint itself, so it can be read.
    static func pick(_ marks: [Mark], open: (id: String, frame: NSRect)?, at point: NSPoint) -> String? {
        if let open, open.frame.contains(point) { return open.id }
        return marks.first { $0.frame.insetBy(dx: -4, dy: -4).contains(point) || tag(on: $0.frame).contains(point) }?.note.id
    }

    /// Where a mark's tag sits on the screen.
    static func tag(on control: NSRect) -> NSRect {
        StickerLayer.tagFrame(control: control, in: NSRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
    }

    private func openFrame(of id: String) -> NSRect? {
        for panel in panels { if let frame = panel.hintsView?.openFrame(of: id) { return frame } }
        return nil
    }

    // MARK: drawing

    private func draw() {
        guard shows else { return }
        if marks.isEmpty || suppressed() {
            for panel in panels { panel.orderOut(nil) }
            panels = []
            return
        }
        if panels.isEmpty { panels = NSScreen.screens.map { HintsPanel(screen: $0) } }
        for panel in panels {
            panel.hintsView?.show(marks.filter { $0.frame.intersects(panel.frame) }, hovered: hovered)
            panel.orderFrontRegardless()
        }
    }

    // MARK: the app's reader

    /// The page in the browser in front, read off the main thread, or any other app's window from its Accessibility
    /// tree; the hints placed on it as the pen places them.
    static func readFront(_ scene: ScreenContext, _ notes: [StickyNote], _ reference: PageReference?) async -> Reading? {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let bundle = scene.bundleID
        if ContextWatcher.browserBundles.contains(bundle) {
            guard let page = await Task.detached(priority: .utility, operation: { PageReader.read(bundleID: bundle) }).value else { return nil }
            var placed = WandController.place(notes, page: page, primaryMaxY: primaryMaxY, since: reference)
            // A page read only in part: what the live page has under the spot of a named hint the read never reached.
            let candidates = WandController.rescueCandidates(placed, page: page)
            if !candidates.isEmpty {
                let hits = await Task.detached(priority: .utility, operation: { WandController.rescueHits(candidates, bundleID: bundle) }).value
                placed = WandController.rescued(placed, candidates: candidates, hits: hits, page: page, primaryMaxY: primaryMaxY, since: reference)
                if let line = WandController.rescueLog(candidates, hits: hits, result: placed) { Log.info(line) }
            }
            var (reading, marks) = Self.reading(placed, page: page, primaryMaxY: primaryMaxY)
            if marks.contains(where: \.predicted) {
                // A hint on a control with no name, placed by where the control should be: the live page says what is there.
                marks = await Task.detached(priority: .utility, operation: { WandController.snapped(marks, bundleID: bundle, primaryMaxY: primaryMaxY) }).value
                reading.marks = marks.map { Mark(note: $0.note, frame: $0.frame) }
            }
            return reading
        }
        let scan = await Task.detached(priority: .utility, operation: { AXScan.frontmostWindow() }).value
        guard scan.bundleID == bundle else { return nil }
        return Self.reading(notes, scan: scan)
    }

    /// A browser's page as read, with the hints placed on it as the pen places them, before a mark placed by where
    /// its control should be is checked on the live page; and the pen's marks, to check.
    static func reading(_ notes: [StickyNote], page: PageSnapshot, primaryMaxY: CGFloat,
                        since reference: PageReference? = nil) -> (Reading, [WandController.PlacedNote]) {
        reading(WandController.place(notes, page: page, primaryMaxY: primaryMaxY, since: reference), page: page, primaryMaxY: primaryMaxY)
    }

    /// A browser's page as read, with the hints as placed on it; and the pen's marks, to check.
    static func reading(_ placed: WandController.Placement, page: PageSnapshot, primaryMaxY: CGFloat) -> (Reading, [WandController.PlacedNote]) {
        let window = page.windowFrame.map { NSRect(x: $0.minX, y: primaryMaxY - $0.maxY, width: $0.width, height: $0.height) }
        let shown = WandController.showing(placed: placed.placed.map(\.note), unplaced: placed.missing + placed.below,
                                           below: Set(placed.below.map(\.id)), window: window)
        return (Reading(marks: placed.placed.map { Mark(note: $0.note, frame: $0.frame) }, pageURL: page.url, missing: placed.missing.count,
                        notFound: placed.missing, loading: page.loading, shown: shown, reference: PageReference.of(page),
                        windowMoved: page.windowMoved), placed.placed)
    }

    /// Another app's window from its Accessibility tree, with the hints placed on it as the pen places them.
    static func reading(_ notes: [StickyNote], scan: AXScan.Result) -> Reading {
        let placed = WandController.place(notes, scan: scan)
        let notFound = notes.filter { note in !placed.contains { $0.note.id == note.id } }
        let shown = WandController.showing(placed: placed.map(\.note), unplaced: notFound, window: scan.windowFrame)
        return Reading(marks: placed.map { Mark(note: $0.note, frame: $0.frame) }, pageURL: nil, missing: notFound.count, notFound: notFound, shown: shown)
    }
}

/// A see-through panel over one screen, letting every click through to the apps underneath, drawing the marks.
final class HintsPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        sharingType = .none   // hints and colleagues' names: never in a screen share, whatever the bubble's setting
        contentView = HintsView(frame: NSRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var hintsView: HintsView? { contentView as? HintsView }
}

/// The marks on one screen: a tag on each control with a hint, the hint itself open where the pointer is.
final class HintsView: NSView {
    private var stickers: [StickerLayer] = []
    private let scale: CGFloat

    init(frame: NSRect, scale: CGFloat) {
        self.scale = scale
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ marks: [HintsController.Mark], hovered: String?) {
        stickers.forEach { $0.layer.removeFromSuperlayer() }
        stickers = marks.map { mark in
            let sticker = StickerLayer(note: mark.note, frame: mark.frame, scale: scale)
            sticker.mode = mark.note.id == hovered ? .open : .tag
            layer?.addSublayer(sticker.layer)
            layout(sticker)
            return sticker
        }
    }

    func setHovered(_ id: String?) {
        for sticker in stickers {
            let mode: StickerLayer.Mode = sticker.note.id == id ? .open : .tag
            if sticker.mode != mode { sticker.mode = mode; layout(sticker) }
        }
    }

    /// The open hint's frame on the screen, so it stays open while the pointer is on it.
    func openFrame(of id: String) -> NSRect? {
        stickers.first { $0.note.id == id && $0.isOpen }.map { global($0.layer.frame) }
    }

    private func layout(_ sticker: StickerLayer) { sticker.layout(control: local(sticker.frame), in: bounds) }

    private func local(_ global: NSRect) -> NSRect {
        guard let w = window else { return global }
        return NSRect(x: global.minX - w.frame.minX, y: global.minY - w.frame.minY, width: global.width, height: global.height)
    }

    private func global(_ local: NSRect) -> NSRect {
        guard let w = window else { return local }
        return NSRect(x: local.minX + w.frame.minX, y: local.minY + w.frame.minY, width: local.width, height: local.height)
    }
}
