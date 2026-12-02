import FamiliarContracts
import AppKit
import ApplicationServices
import QuartzCore

/// One thing that happened while Noteling was watching. Written to `events.json` as it goes.
struct WatchEvent: Codable {
    var index: Int
    var t: Double            // seconds since the recording started
    var kind: String         // click | scene | typed | key | note
    var app: String?
    var title: String?
    var url: String?
    var role: String?        // the clicked element's role (e.g. "button"); for a typed event whose text was withheld, why
    var label: String?       // the element's name as shown on screen, or the field typed into
    var value: String?
    var crop: String?        // NNN-crop.jpg, around the click
    var full: String?        // NNN-full.jpg, the whole display
    var text: String?        // typed text, or a note
    // A click's control, so it can be found again to show someone the way (see `ShowPath`): its Accessibility role,
    // the page's own id for it, and its frame as fractions of its window (x, y, w, h, top-left origin).
    var axRole: String?
    var domID: String?
    var rect: [Double]?

    static let notRecorded = "not recorded"

    /// The label the wand would show: `button “Submit”`, `text field “Cost Center” = “…”`.
    var elementLabel: String {
        var s = role ?? "something"
        if let l = label, !l.isEmpty { s += " “\(l)”" }
        if let v = value, !v.isEmpty, v != label { s += " = “\(v.prefix(80))”" }
        return s
    }
}

struct WatchMeta: Codable {
    var startedAt: String
    var endedAt: String?
    var clicks: Int = 0
    var frames: Int = 0
    var hosts: [String] = []
    var titles: [String] = []
    var apps: [String] = []
    var bundles: [String] = []
    var purpose: String?
    var context: String?
}

/// A finished (or loaded) recording: the folder plus what is in it.
struct Recording {
    let dir: URL
    var events: [WatchEvent]
    var meta: WatchMeta

    static func load(_ dir: URL) throws -> Recording {
        let dec = JSONDecoder()
        let events = try dec.decode([WatchEvent].self, from: Data(contentsOf: dir.appendingPathComponent("events.json")))
        let meta = try dec.decode(WatchMeta.self, from: Data(contentsOf: dir.appendingPathComponent("meta.json")))
        return Recording(dir: dir, events: events, meta: meta)
    }

    func saveMeta() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFiles.write(enc.encode(meta), to: dir.appendingPathComponent("meta.json"))
    }
}

/// Recordings hold screenshots and typed text, so they get the same file modes as config.json and secrets.json:
/// folders 0700, files 0600, whatever the umask says.
enum PrivateFiles {
    static func makeDir(_ url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        }
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// "Watch me": a passive recorder. Global click and key monitors (never intercepting), a screenshot crop around
/// every click outside Noteling's own windows, a full frame whenever the scene changes, typed text per form field
/// (never for password fields, terminals, or fields it cannot identify), all written to
/// `~/.noteling/recordings/<stamp>/` as it happens.
@MainActor
final class WatchRecorder {
    static let maxEvents = 400
    static let maxTypedChars = 200
    static let cropMaxLongEdge = 1200
    static let retentionDays = 7             // unfinished recordings older than this are swept at the next start

    /// Anything typed here may be a sudo / ssh / gpg password: text is never recorded in these apps.
    static let terminalBundles: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp", "co.zeit.hyper", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "com.mitchellh.ghostty",
    ]
    /// Form fields whose typed text is recorded. A text area counts only in a browser (a web form's multi-line field);
    /// in editors, chat apps and the like typing is noted but the text withheld.
    static let recordedRoles: Set<String> = ["AXTextField", "AXComboBox", "AXSearchField"]
    /// Field names that mean the value is a secret, whatever the subrole says (`SecretWords`).
    nonisolated static func looksSecret(_ s: String?) -> Bool { SecretWords.looksSecret(s) }

    /// What the keystrokes are going into: a named form field, or something whose text must not be written down.
    enum Field: Equatable {
        case text(label: String)
        case hidden(why: String)      // "password field", "terminal", "unknown field", "text area" …
    }

    var config: Config
    let watcher: ContextWatcher
    var hotkeyLabel = "⌃⌥Space"
    var onClickCount: ((Int) -> Void)?
    /// The caption was clicked to fix its last step: the app picks up the pen to point at what was meant.
    var onFixRequest: (() -> Void)?

    private(set) var isRecording = false
    private(set) var dir: URL?
    private var session = 0                  // bumped per session; queued captures check it before writing
    private var events: [WatchEvent] = []
    private var meta = WatchMeta(startedAt: "")
    private var startedAt = Date()
    private var lastFullScene: ScreenContext?
    private var lastScene: ScreenContext?
    private var sampled: (at: Date, ctx: ScreenContext?)?
    private var restoreWatcherInterval = false
    private var monitors: [Any] = []
    private let hud = WatchHUD()
    /// Clicks the person pointed at with the pen after they were kept, by event.
    private var fixedEvents: Set<Int> = []
    private var pollTimer: Timer?
    private var captureChain: Task<Void, Never>?
    private var typing: (field: Field, text: String)?
    /// Browsers whose page trees the recording turned on, so their clicks carry the control's name; off again after.
    private let heldBrowsers: RecordingHolds
    private var focusedCache: (at: Date, field: Field)?

    private static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f }()
    private static let iso = ISO8601DateFormatter()

    init(config: Config, watcher: ContextWatcher, browsers: WatchBrowsers = .live) {
        self.config = config
        self.watcher = watcher
        heldBrowsers = RecordingHolds(browsers: browsers)
        hud.onFix = { [weak self] in self?.onFixRequest?() }
    }

    var clickCount: Int { meta.clicks }

    // MARK: session

    func start() throws {
        guard !isRecording else { return }
        sweepOldRecordings()
        try beginSession(dir: config.resolvedRecordingsDir.appendingPathComponent(Self.stamp.string(from: Date())))
        isRecording = true
        if watcher.isRunning, config.watcherIntervalSeconds > 1 {   // notice a navigation within a second, not two
            watcher.start(interval: 1)
            restoreWatcherInterval = true
        }
        heldBrowsers.begin()
        installMonitors()
        showHUD()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pollScene() } }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        pollScene()   // the starting screen
        Log.info("watch: recording into \(dir!.path)")
    }

    /// Stops and returns what was recorded. Waits briefly for a capture still queued for the last click, so the
    /// Submit/Save crop is in the recording. The folder stays on disk until the recording is kept or discarded.
    func stop(purpose: String?) async -> Recording {
        flushTyping()
        tearDown()
        if let chain = captureChain {
            captureChain = nil
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await chain.value }
                g.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                await g.next()
                g.cancelAll()
            }
        }
        if let purpose, !purpose.isEmpty { append(WatchEvent(index: 0, t: 0, kind: "note", text: purpose)) }
        return endSession(purpose: purpose)
    }

    /// Stops without keeping anything (quit mid-recording): monitors off, queued captures dropped, folder removed.
    func abandon() {
        guard isRecording else { return }
        tearDown()
        captureChain?.cancel(); captureChain = nil
        session += 1
        if let dir { try? FileManager.default.removeItem(at: dir) }
        Log.info("watch: abandoned")
    }

    private func tearDown() {
        isRecording = false
        pollTimer?.invalidate(); pollTimer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        hud.hide()
        heldBrowsers.end()
        if restoreWatcherInterval {
            restoreWatcherInterval = false
            if watcher.isRunning { watcher.start(interval: config.watcherIntervalSeconds) }
        }
    }

    /// For testing without a person: 3 full frames a second apart and 3 crops around the mouse, from the current screen.
    func recordSynthetic(into target: URL) async throws -> Recording {
        guard !isRecording else { throw ClaudeError(message: "already recording") }
        try beginSession(dir: target)
        isRecording = true
        defer { isRecording = false }
        let s = session
        let mouse = NSEvent.mouseLocation
        let ctx = watcher.sample() ?? watcher.current
        let hit = ScreenHitTester.hitTest(at: mouse)
        let fakes = [("button", "Synthetic click 1"), ("text field", "Synthetic field"), ("link", "Synthetic link")]
        for i in 0..<3 {
            noteScene(ctx)
            let sceneIndex = append(WatchEvent(index: 0, t: elapsed, kind: "scene", app: ctx?.appName, title: ctx?.windowTitle, url: ctx?.url)) ?? 0
            await captureFull(session: s, eventIndex: sceneIndex, at: mouse)
            var click = WatchEvent(index: 0, t: elapsed, kind: "click", app: hit.windowOwner ?? ctx?.appName, title: hit.windowTitle ?? ctx?.windowTitle, url: ctx?.url)
            if i == 0, let e = hit.element {
                click.role = Self.prettyRole(e.role); click.label = e.title?.isEmpty == false ? e.title : e.description
                click.value = Self.safeValue(e, bundle: hit.ownerBundleID ?? ctx?.bundleID)
            } else {
                click.role = fakes[i].0; click.label = fakes[i].1
            }
            meta.clicks += 1
            let clickIndex = append(click) ?? 0
            await captureCrop(session: s, eventIndex: clickIndex, at: mouse)
            if i == 1 {
                append(WatchEvent(index: 0, t: elapsed, kind: "typed", app: ctx?.appName, title: ctx?.windowTitle, url: ctx?.url, role: "text field", label: "Synthetic field", text: "hello from the synthetic recorder"))
                if var key = Self.keyEvent(code: 36, field: .text(label: "Synthetic field")) {
                    key.t = elapsed; key.app = ctx?.appName; key.title = ctx?.windowTitle; key.url = ctx?.url
                    append(key)
                }
            }
            if i < 2 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        return endSession(purpose: nil)
    }

    private func beginSession(dir: URL) throws {
        try PrivateFiles.makeDir(dir)
        self.dir = dir
        session += 1
        events.removeAll()
        startedAt = Date()
        meta = WatchMeta(startedAt: Self.iso.string(from: startedAt))
        lastFullScene = nil; lastScene = nil; sampled = nil; typing = nil; focusedCache = nil
        fixedEvents = []
        try saveMeta()
        try saveEvents()
    }

    private func endSession(purpose: String?) -> Recording {
        meta.endedAt = Self.iso.string(from: Date())
        if let purpose, !purpose.isEmpty { meta.purpose = purpose }
        try? saveMeta()
        try? saveEvents()
        Log.info("watch: stopped, \(events.count) events, \(meta.clicks) clicks, \(meta.frames) frames")
        return Recording(dir: dir!, events: events, meta: meta)
    }

    /// Recordings left behind by a crash (no endedAt, or never kept/discarded) do not pile up forever.
    private func sweepOldRecordings() {
        let fm = FileManager.default
        let root = config.resolvedRecordingsDir
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        let cutoff = Date().addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        for n in names {
            let u = root.appendingPathComponent(n)
            guard let attrs = try? fm.attributesOfItem(atPath: u.path), let m = attrs[.modificationDate] as? Date, m < cutoff else { continue }
            try? fm.removeItem(at: u)
            Log.info("watch: swept old recording \(n)")
        }
    }

    private var elapsed: Double { (Date().timeIntervalSince(startedAt) * 10).rounded() / 10 }

    // MARK: events

    /// Appends with the next index, records where it happened, writes events.json. Returns the index, or nil when the
    /// recording is full and the event was dropped.
    @discardableResult
    private func append(_ e: WatchEvent) -> Int? {
        guard events.count < Self.maxEvents else { return nil }
        var ev = e
        ev.index = events.count + 1
        if ev.t == 0 { ev.t = elapsed }
        events.append(ev)
        remember(url: ev.url, title: ev.title, app: ev.app)
        try? saveEvents()
        return ev.index
    }

    private func remember(url: String?, title: String?, app: String?) {
        if let h = Self.host(of: url), !meta.hosts.contains(h) { meta.hosts.append(h) }
        if let t = title, !t.isEmpty, !meta.titles.contains(t), meta.titles.count < 40 { meta.titles.append(t) }
        if let a = app, !a.isEmpty, !meta.apps.contains(a) { meta.apps.append(a) }
    }

    private func noteScene(_ ctx: ScreenContext?) {
        guard let ctx else { return }
        if !meta.bundles.contains(ctx.bundleID) { meta.bundles.append(ctx.bundleID) }
        remember(url: ctx.url, title: ctx.windowTitle, app: ctx.appName)
    }

    nonisolated static func host(of url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        if let u = URL(string: url), let h = u.host, !h.isEmpty {
            return u.port.map { "\(h):\($0)" } ?? h
        }
        let s = url.replacingOccurrences(of: "^[a-z]+://", with: "", options: .regularExpression)
        let h = s.split(separator: "/").first.map(String.init) ?? s
        return h.isEmpty ? nil : h
    }

    static func short(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s.count > 120 ? String(s.prefix(120)) + "…" : s
    }

    nonisolated static func prettyRole(_ ax: String) -> String {
        ax.replacingOccurrences(of: "AX", with: "")
            .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    }

    /// A glimpse of a clicked control's value, or nothing when it could be a secret or a document: secure fields,
    /// anything named like a password/token, text areas and web areas (their value is the content), and terminals.
    static func safeValue(_ el: AXElementInfo, bundle: String?) -> String? {
        if el.subrole == "AXSecureTextField" { return nil }
        if el.role == "AXTextArea" || el.role == "AXWebArea" || el.role == "AXScrollArea" { return nil }
        if looksSecret(el.title) || looksSecret(el.description) || looksSecret(el.placeholder) { return nil }
        if let bundle, terminalBundles.contains(bundle) { return nil }
        return short(el.value)
    }

    private func saveEvents() throws {
        guard let dir else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        try PrivateFiles.write(enc.encode(events), to: dir.appendingPathComponent("events.json"))
    }

    private func saveMeta() throws {
        guard let dir else { return }
        try Recording(dir: dir, events: [], meta: meta).saveMeta()
    }

    private func update(session s: Int, _ index: Int, _ change: (inout WatchEvent) -> Void) {
        guard s == session, let i = events.firstIndex(where: { $0.index == index }) else { return }
        change(&events[i])
        try? saveEvents()
    }

    // MARK: monitors

    private func installMonitors() {
        let clicks: (NSEvent) -> Void = { [weak self] e in
            guard let self, self.isRecording else { return }
            if let w = e.window, NSApp.windows.contains(w) { return }
            self.handleClick(at: NSEvent.mouseLocation)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: clicks) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { e in clicks(e); return e }) { monitors.append(l) }
        // Without Accessibility the focused field cannot be identified, so no keystroke would ever be written down:
        // do not listen for them at all.
        guard Permissions.accessibilityGranted else { Log.info("watch: no Accessibility, typed text is not recorded"); return }
        let keys: (NSEvent) -> Void = { [weak self] e in
            guard let self, self.isRecording else { return }
            if let w = e.window, NSApp.windows.contains(w) { return }   // typed into our own pad
            self.handleKey(e)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in keys(e); return e }) { monitors.append(l) }
    }

    /// Whether a click landed on one of Noteling's own windows. One that lets clicks through, such as the border and
    /// the caption while it offers nothing, isn't where the click went.
    private func isOwnWindow(_ p: NSPoint) -> Bool {
        NSApp.windows.contains { w in w.isVisible && !w.ignoresMouseEvents && w.frame.contains(p) }
    }

    /// The watcher's view when it runs (at 1 s while recording); otherwise our own sample, at most once a second.
    private func currentContext() -> ScreenContext? {
        if watcher.isRunning { return watcher.current }
        if let s = sampled, Date().timeIntervalSince(s.at) < 1 { return s.ctx }
        let c = watcher.sample()
        sampled = (Date(), c)
        return c
    }

    private func handleClick(at p: NSPoint) {
        guard isRecording, !isOwnWindow(p) else { return }
        focusedCache = nil          // focus moves with a click: the next keystroke re-samples the field
        flushTyping()
        guard events.count < Self.maxEvents else { return }
        let target = ScreenHitTester.hitTest(at: p)
        let ctx = currentContext()
        var e = WatchEvent(index: 0, t: elapsed, kind: "click",
                           app: target.windowOwner ?? ctx?.appName, title: target.windowTitle ?? ctx?.windowTitle, url: ctx?.url)
        if let el = target.element {
            e.role = Self.prettyRole(el.role)
            e.label = el.title?.isEmpty == false ? el.title : el.description
            e.value = Self.safeValue(el, bundle: target.ownerBundleID ?? ctx?.bundleID)
        }
        // The text inside a button stands for the button: the control a person would say they clicked, and what the
        // way shown later looks for.
        let bundle = target.ownerBundleID ?? ctx?.bundleID
        let control = ShowFinder.control(at: p)
        if let control { Self.keep(control, in: &e, hit: target.element, bundle: bundle, window: target.windowFrame) }
        guard let index = append(e) else { return }
        meta.clicks += 1
        let n = meta.clicks
        onClickCount?(n)
        // A click on a named control is kept as it is: shown at once. One that found nothing, or nothing with a name,
        // gets a second look once the page has caught up, and is shown as it ends up.
        let sure = control.map { $0.name != nil || $0.domID != nil } ?? false
        if sure { settled(index, control: control, at: p) }
        let wantFull = lastFullScene.map { l in ctx.map { !$0.sameScene(as: l) } ?? false } ?? true || n % 8 == 0
        if wantFull { lastFullScene = ctx }
        let s = session
        // The page clicked on, read now rather than taken from the watcher's last sample, which can be up to a second
        // old: a second look is kept only on this page (see `secondLook(first:clicked:at:control:pageNow:hasWindow:)`).
        let clickedAt = Date()
        let page = sure ? nil : watcher.sample()
        enqueue { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, self.session == s else { return }
            if !sure { self.lookAgain(at: p, for: index, first: control, hit: target, bundle: bundle, page: page, clickedAt: clickedAt) }
            await self.captureCrop(session: s, eventIndex: index, at: p, alsoFull: wantFull)
        }
    }

    /// The steps kept so far, one per click, as the caption shows them.
    var captured: [CapturedStep] {
        events.filter { $0.kind == "click" }.enumerated().map { CapturedStep.of($1, number: $0 + 1, fixed: fixedEvents.contains($1.index)) }
    }

    /// A click's step is what it will be: the caption says so, and a flash rings what was kept where it was clicked.
    private func settled(_ index: Int, control: ShowFinder.Control?, at p: NSPoint) {
        guard isRecording, let step = captured.first(where: { $0.event == index }) else { return }
        hud.update(steps: captured, hotkey: hotkeyLabel)
        hud.flash(step, frame: control?.frame, at: p)
    }

    /// What a click's control adds to its event: the role and name a person would use, the page's own id for it and
    /// where it was in its window; and, in a browser, that a click on the browser's own toolbar or a bubble of its was
    /// not on the page (no address), so the way looks for it there.
    private static func keep(_ control: ShowFinder.Control, in e: inout WatchEvent, hit: AXElementInfo?, bundle: String?, window: NSRect?) {
        if e.label?.isEmpty != false || control.role != hit?.role {
            e.role = prettyRole(control.role)
            if let name = control.name, !looksSecret(name) { e.label = name }
        }
        e.axRole = control.role
        e.domID = ShowFinder.isControlID(control.domID) ? control.domID : nil
        if let window { e.rect = NoteAnchor.fractions(of: control.frame, in: window) }
        if !control.inPage, ContextWatcher.browserBundles.contains(bundle ?? "") { e.url = nil }
    }

    /// A second look at a click that found no control at once, or none with a name. An item that had just appeared
    /// (a menu's, after the click that opened it) is unknown to the browser's hit test for a moment and known the next
    /// time it is asked, and a page's tree may name a thing a moment after it is drawn, so the click is asked about
    /// again once the tree has caught up, provided the page is still the one clicked on: a click that went somewhere
    /// has nothing left under it. What the second look finds is kept only when it says better what was clicked (see
    /// `secondLook(_:betterThan:)`). If there is still nothing, the spot is kept (a rect without a size), so the step
    /// can be found by the control there next time, and the log says so. A picked click is never dropped in silence.
    private func lookAgain(at p: NSPoint, for index: Int, first: ShowFinder.Control?, hit: ScreenHit, bundle: String?,
                           page: ScreenContext?, clickedAt: Date) {
        guard isRecording else { return }
        var final = first
        switch Self.secondLook(first: first, clicked: page, at: clickedAt, control: { ShowFinder.control(at: p) },
                               pageNow: { [watcher] in watcher.sample() }, hasWindow: hit.windowFrame != nil) {
        case .keep(let second):
            update(session: session, index) { Self.keep(second, in: &$0, hit: hit.element, bundle: bundle, window: hit.windowFrame) }
            Log.info("watch: click \(index) resolved on a second look: \(Self.prettyRole(second.role)) “\(second.name ?? "")”")
            final = second
        case .spot:
            if let window = hit.windowFrame { update(session: session, index) { $0.rect = Self.spot(p, in: window) } }
            Log.info("watch: click \(index) resolved to nothing at (\(Int(p.x)), \(Int(p.y))); kept the spot")
        case .asFirst:
            break
        case .pageChanged:
            Log.info("watch: click \(index) went to another page before a second look; kept what the click found")
        }
        settled(index, control: final, at: p)
    }

    /// What a second look at a click does to its step.
    enum SecondLookOutcome {
        case keep(ShowFinder.Control)   // what the second look found says better what was clicked
        case spot                       // still nothing: the spot is kept
        case asFirst                    // the first look stands
        case pageChanged                // the click went somewhere: the first look stands, and nothing from there is kept
    }

    /// A second look at a click that found no control at once, or none with a name. The control under the click is
    /// asked for again, and then the page: what it found is kept only if the page is still the one clicked on, read
    /// after the click, since a menu item that goes to another page leaves that page's control under the spot, and a
    /// control from another page was never clicked. When the page is another, or can't be told, what the first look
    /// found stands (its name or its place, if it had one; else the step is missed, for the pen to fix).
    nonisolated static func secondLook(first: ShowFinder.Control?, clicked: ScreenContext?, at clickedAt: Date,
                                       control: () -> ShowFinder.Control?, pageNow: () -> ScreenContext?,
                                       hasWindow: Bool) -> SecondLookOutcome {
        let second = control()
        guard onClickedPage(clicked, now: pageNow(), since: clickedAt) else { return .pageChanged }
        if secondLook(second, betterThan: first), let second { return .keep(second) }
        if first == nil, hasWindow { return .spot }
        return .asFirst
    }

    /// Whether a view of the screen shows the page a click was on: the same app, window title and address, in a view
    /// taken after the click (an older one can't say where the click went).
    nonisolated static func onClickedPage(_ clicked: ScreenContext?, now: ScreenContext?, since clickedAt: Date) -> Bool {
        guard let clicked, let now, now.timestamp >= clickedAt else { return false }
        return now.sameScene(as: clicked)
    }

    /// Whether a second look at a click, once the page has caught up, says better what was clicked than the first:
    /// something where the first found nothing, or a named control where the first found only a thing without a name,
    /// provided it is that thing, inside it or around it. A menu that opened over the spot is not what was clicked,
    /// so a named control elsewhere never replaces what the click found.
    nonisolated static func secondLook(_ second: ShowFinder.Control?, betterThan first: ShowFinder.Control?) -> Bool {
        guard let second else { return false }
        guard let first else { return true }
        guard first.name == nil, first.domID == nil, second.name != nil else { return false }
        return first.frame.insetBy(dx: -2, dy: -2).contains(second.frame) || second.frame.insetBy(dx: -2, dy: -2).contains(first.frame)
    }

    // MARK: fixing a step with the pen

    /// The border and the caption step aside while the pen, which has its own, points at a step.
    func setHUDHidden(_ hidden: Bool) {
        guard isRecording else { return }
        hud.setHidden(hidden)
    }

    /// What the pen would keep for the last step if it pointed here: the control, as a click's would be found, and
    /// the words to show beside it. Asks the app under the pen, past the pen's own overlay.
    func pointing(at p: NSPoint) -> (frame: NSRect, label: String)? {
        let hit = ScreenHitTester.hitTest(at: p)
        guard let pid = hit.ownerPID, let control = ShowFinder.control(at: p, app: pid) else { return nil }
        return (control.frame, control.name ?? "? a \(Self.prettyRole(control.role)) with no name")
    }

    /// The last click's step becomes what the pen pointed at: its kind, name, the page's id for it and its place, as
    /// a click on it would have kept them. The page it was on stays the page it was clicked on. Returns false when
    /// there is no click to fix or nothing under the pen.
    @discardableResult
    func fixLastStep(at p: NSPoint) -> Bool {
        guard isRecording, let last = events.last(where: { $0.kind == "click" }) else { return false }
        let hit = ScreenHitTester.hitTest(at: p)
        guard let pid = hit.ownerPID, let control = ShowFinder.control(at: p, app: pid) else {
            Log.info("watch: the pen found nothing to keep for click \(last.index)")
            return false
        }
        let bundle = hit.ownerBundleID ?? currentContext()?.bundleID
        let page = currentContext()?.url
        update(session: session, last.index) { Self.pointed(control, in: &$0, bundle: bundle, window: hit.windowFrame, page: page) }
        fixedEvents.insert(last.index)
        Log.info("watch: click \(last.index) fixed with the pen: \(Self.prettyRole(control.role)) “\(control.name ?? "")”")
        settled(last.index, control: control, at: p)
        return true
    }

    /// What a step fixed with the pen keeps: the control pointed at, in place of whatever the click found. A value
    /// glimpsed from the clicked control is dropped, since it was another's. The page stays the one clicked on, unless
    /// the control is in the browser's own part of the window (no page) or the click had none and this one is on `page`.
    nonisolated static func pointed(_ control: ShowFinder.Control, in e: inout WatchEvent, bundle: String?, window: NSRect?, page: String?) {
        e.role = prettyRole(control.role)
        e.axRole = control.role
        e.label = control.name.flatMap { looksSecret($0) ? nil : $0 }
        e.value = nil
        e.domID = ShowFinder.isControlID(control.domID) ? control.domID : nil
        e.rect = window.map { NoteAnchor.fractions(of: control.frame, in: $0) }
        let browser = ContextWatcher.browserBundles.contains(bundle ?? "")
        if browser, !control.inPage { e.url = nil } else if browser, e.url == nil { e.url = page }
    }

    /// Where a click was, as fractions of its window and with no size: see `ShowStep.rect`.
    nonisolated static func spot(_ p: NSPoint, in window: NSRect) -> [Double] {
        NoteAnchor.fractions(of: NSRect(origin: p, size: .zero), in: window)
    }

    private func pollScene() {
        guard isRecording else { return }
        heldBrowsers.poll()   // a browser opened or brought up after Start
        guard let ctx = currentContext() else { return }
        if let last = lastScene, last.sameScene(as: ctx) { return }
        lastScene = ctx
        lastFullScene = ctx
        noteScene(ctx)
        guard let index = append(WatchEvent(index: 0, t: elapsed, kind: "scene", app: ctx.appName, title: ctx.windowTitle, url: ctx.url)) else { return }
        let s = session
        enqueue { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)   // let the page draw
            guard let self, self.session == s else { return }
            await self.captureFull(session: s, eventIndex: index, at: NSEvent.mouseLocation)
        }
    }

    /// Captures run one after another so two screenshots never overlap.
    private func enqueue(_ work: @escaping () async -> Void) {
        let previous = captureChain
        captureChain = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: captures

    private func captureCrop(session s: Int, eventIndex: Int, at p: NSPoint, alsoFull: Bool = false) async {
        guard let dir else { return }
        do {
            let raw = try await ScreenCapture.captureDisplay(containing: p)
            guard s == session else { return }
            let ip = raw.imagePoint(p)
            let size = CGSize(width: CGFloat(config.watchCropWidth) * raw.pixelsPerPoint, height: CGFloat(config.watchCropHeight) * raw.pixelsPerPoint)
            let stem = String(format: "%03d", eventIndex)
            if let c = ScreenCapture.crop(raw.image, around: ip, size: size),
               let data = ScreenCapture.jpeg(ScreenCapture.downscale(c, maxLongEdge: Self.cropMaxLongEdge), quality: 0.8) {
                try PrivateFiles.write(data, to: dir.appendingPathComponent("\(stem)-crop.jpg"))
                update(session: s, eventIndex) { $0.crop = "\(stem)-crop.jpg" }
            }
            if alsoFull { writeFull(session: s, raw.image, stem: stem, eventIndex: eventIndex) }
        } catch {
            Log.info("watch: capture failed: \(error.localizedDescription)")
        }
    }

    private func captureFull(session s: Int, eventIndex: Int, at p: NSPoint) async {
        do {
            let raw = try await ScreenCapture.captureDisplay(containing: p)
            writeFull(session: s, raw.image, stem: String(format: "%03d", eventIndex), eventIndex: eventIndex)
        } catch {
            Log.info("watch: capture failed: \(error.localizedDescription)")
        }
    }

    private func writeFull(session s: Int, _ image: CGImage, stem: String, eventIndex: Int) {
        guard s == session, let dir,
              let data = ScreenCapture.jpeg(ScreenCapture.downscale(image, maxLongEdge: config.maxImageLongEdge), quality: 0.8) else { return }
        do {
            try PrivateFiles.write(data, to: dir.appendingPathComponent("\(stem)-full.jpg"))
            meta.frames += 1
            update(session: s, eventIndex) { $0.full = "\(stem)-full.jpg" }
            try? saveMeta()
        } catch { Log.info("watch: write failed: \(error.localizedDescription)") }
    }

    // MARK: typing

    private func handleKey(_ e: NSEvent) {
        guard events.count < Self.maxEvents else { return }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return }   // shortcuts are not text
        switch Int(e.keyCode) {
        case 36, 76, 48, 53:                             // Return, keypad Enter, Tab, Esc: what was typed is committed or left
            let field = typing?.field ?? focusedCache?.field
            flushTyping()
            if var key = Self.keyEvent(code: Int(e.keyCode), field: field) {
                let ctx = currentContext()
                key.t = elapsed; key.app = ctx?.appName; key.title = ctx?.windowTitle; key.url = ctx?.url
                append(key)
            }
            return
        case 51:                                         // Backspace
            if var t = typing { t.text = String(t.text.dropLast()); typing = t }
            return
        default: break
        }
        guard let chars = e.characters, !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return }
        // The first keystroke of a run always asks Accessibility which field has focus; only the following keystrokes
        // of the same run reuse that answer, and only briefly.
        let field: Field
        if typing != nil, let c = focusedCache, Date().timeIntervalSince(c.at) < 0.8 { field = c.field }
        else { field = focusedField() }
        if let t = typing, t.field != field { flushTyping() }
        focusedCache = (Date(), field)
        if typing == nil { typing = (field, "") }
        if var t = typing, case .text = t.field, t.text.count < Self.maxTypedChars { t.text += chars; typing = t }
    }

    /// The keys that commit or leave what was typed, as an event of their own, so a write-up can tell "typed 123,
    /// pressed Enter" from "typed 123, clicked elsewhere" and say which unblocks the next control: Return and keypad
    /// Enter, Tab, Escape. Nothing typed is in it, only the key and the field's name when the field is one whose text
    /// is recorded.
    nonisolated static func keyEvent(code: Int, field: Field?) -> WatchEvent? {
        let name: String
        switch code {
        case 36, 76: name = "Enter"
        case 48: name = "Tab"
        case 53: name = "Escape"
        default: return nil
        }
        var e = WatchEvent(index: 0, t: 0, kind: "key", text: name)
        switch field {
        case .text(let label): e.role = "text field"; e.label = label
        case .hidden(let why): e.role = why
        case nil: break
        }
        return e
    }

    private func flushTyping() {
        focusedCache = nil
        guard let t = typing else { return }
        typing = nil
        let ctx = currentContext()
        switch t.field {
        case .hidden(let why):
            append(WatchEvent(index: 0, t: elapsed, kind: "typed", app: ctx?.appName, title: ctx?.windowTitle, url: ctx?.url, role: why, value: WatchEvent.notRecorded))
        case .text(let label):
            if !t.text.trimmingCharacters(in: .whitespaces).isEmpty {
                append(WatchEvent(index: 0, t: elapsed, kind: "typed", app: ctx?.appName, title: ctx?.windowTitle, url: ctx?.url, role: "text field", label: label, text: String(t.text.prefix(Self.maxTypedChars))))
            }
        }
    }

    /// The element with keyboard focus system-wide, as "role “name”" when its text may be recorded. Fails closed: a
    /// terminal, a secure or secret-looking field, anything that is not a form field, or an element Accessibility
    /// cannot resolve all come back hidden.
    private func focusedField() -> Field {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if Self.terminalBundles.contains(bundle) { return .hidden(why: "terminal") }
        guard Permissions.accessibilityGranted else { return .hidden(why: "unknown field") }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.2)
        guard let el = AX.element(sys, kAXFocusedUIElementAttribute) else { return .hidden(why: "unknown field") }
        let title = AX.string(el, kAXTitleAttribute), desc = AX.string(el, kAXDescriptionAttribute), placeholder = AX.string(el, kAXPlaceholderValueAttribute)
        let named = [title, desc, placeholder].contains { $0?.isEmpty == false }
        return Self.field(bundle: bundle, role: AX.string(el, kAXRoleAttribute) ?? "", subrole: AX.string(el, kAXSubroleAttribute),
                          title: title, description: desc, placeholder: placeholder,
                          parentTitle: named ? nil : AX.element(el, kAXParentAttribute).flatMap { AX.string($0, kAXTitleAttribute) })
    }

    /// The decision behind `focusedField`, apart from Accessibility so it can be tested: whether text typed into this
    /// element may be written down, and under what name. Anything that might be a secret comes back hidden.
    static func field(bundle: String, role: String, subrole: String?, title: String?, description: String?,
                      placeholder: String?, parentTitle: String?) -> Field {
        if terminalBundles.contains(bundle) { return .hidden(why: "terminal") }
        if subrole == kAXSecureTextFieldSubrole || subrole == "AXSecureTextField" { return .hidden(why: "password field") }
        let name = [title, description, placeholder].compactMap { $0 }.first { !$0.isEmpty } ?? parentTitle
        if looksSecret(title) || looksSecret(description) || looksSecret(placeholder) || looksSecret(name) {
            return .hidden(why: "password field")
        }
        let formField = recordedRoles.contains(role) || (role == "AXTextArea" && ContextWatcher.browserBundles.contains(bundle))
        guard formField else { return .hidden(why: role.isEmpty ? "unknown field" : prettyRole(role)) }
        let r = prettyRole(role)
        return .text(label: (name?.isEmpty == false) ? "\(r) “\(name!.prefix(60))”" : r)
    }

    // MARK: HUD

    private func showHUD() { hud.show(hotkey: hotkeyLabel) }
}
