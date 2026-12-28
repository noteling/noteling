import AppKit
import ApplicationServices

/// What `--read-page --json` and `--find` tell a program reading the front browser page, or with `--app` naming an app
/// that isn't a browser, that app's focused window: one JSON object, and an exit code it can act on. By default only counts and the control asked for: an agent's run never copies what a page says
/// unless `--full` asks for it.
enum HeadlessRead {
    /// 0 read or found (for `--find`: at least one hit in the read, on screen or not; see `Found.visible`), 1 not found, 2 a usage mistake, 3 no browser window with a page (or, for a native `--app`, no window of it), 4 Accessibility not granted,
    /// 5 read only in part (the page still loading, or the walk stopped at its budget).
    /// `ambiguous` (12, as `--ensure`'s): more than one copy of the `--app` is running and no `--pid` named one (#281).
    enum Exit: Int32 { case ok = 0, notFound = 1, usage = 2, noWindow = 3, noPermission = 4, partial = 5, ambiguous = 12 }

    /// The counts `--read-page` has always printed, as fields.
    struct Counts: Codable, Equatable {
        var app: String
        var bundle: String
        var site: String
        var documents: Int
        var tabs: Int
        var sheetOpen: Bool
        var kinds: [String: Int]
        var withPageID: Int
        var elements: Int
        var onScreen: Int
        var loading: Bool
        var truncated: Bool
        var ms: Int
        /// How many things on the page have the `--contains` words in their name or value; nil without `--contains`.
        var contains: Int?
        /// "window" when a native app's window was read (an `--app` that isn't a browser); absent for a browser page.
        var surface: String? = nil
        /// That window's frame, [x, y, w, h] in points from the top-left of the main screen; native windows only.
        var window: [Double]? = nil
        /// The backing scale of the screen the window is on; native windows only.
        var scale: Double? = nil
    }

    /// A control `--find` met: its role, its name and its state. Nothing around it.
    struct Hit: Codable, Equatable {
        var role: String
        var kind: String
        var label: String?
        /// This hit is on screen now: it has a size and meets the visible part of the page (`PageElement.visible`). A page can carry hidden copies of a control
        /// (carousels, closed menus), so a hit can be in the read and still not be on screen.
        var visible: Bool
        var enabled: Bool
        var frame: [Double]?
        /// A checkbox's state (`PageElement.checked`); left out when unknown.
        var checked: Bool? = nil
    }

    /// The page as the hint rules see a control's name: the same name ("exact"), the same control on another page of
    /// the kind ("alike", as `NoteAnchor.alike`), or none. Exact wins over alike, as in `WandController.place`.
    /// An alike hit's `label` is the control's own name on this page, so it can carry words beyond the name asked
    /// ("Add to cart – Bananas" for "Add to cart"): page words, even without `--full`.
    struct Found: Codable, Equatable {
        var name: String
        var role: String?
        var match: String          // "exact" | "alike" | "none"
        var count: Int
        var unique: Bool
        /// How many of the hits are on screen (`Hit.visible`). `--find` exits 0 when `count` > 0 even if this is 0:
        /// exit 0 means "matched in the read", not "matched on screen". A caller that needs an on-screen control
        /// checks this (or each hit's `visible`).
        var visible: Int
        var hits: [Hit]
    }

    struct Report: Codable, Equatable {
        var ok: Bool
        var exit: Int32
        var error: String?
        var page: Counts?
        var find: Found?
        /// The page's text, only with `--full`.
        var text: String?
        /// Exit 3 only: "no_browser_window" (no on-screen browser window was found, or `--app`'s browser isn't
        /// running), "page_not_read" (a browser was found, but no window answered Accessibility in time or no page
        /// was built under it) or "no_app_window" (a native `--app` isn't running, or no window of it answered).
        var reason: String?
        /// With "page_not_read": the browser's bundle id, and whether this call turned its page tree on (false: it was
        /// already on, so the page was read once with no time to build).
        var bundle: String?
        var heldNow: Bool?
        /// Only for --warm-ax: manual then enhanced, including restore outcome.
        var warmAX: [String]?
        /// Only for --warm-ax, and then always present ([] when every restore succeeded or nothing was written): each
        /// flag this call could not confirm off, with the raw AXError of its restore. A caller must not call
        /// --warm-ax on that pid again in the run (#393 r2).
        var unresolvedRestores: [TargetWindow.UnresolvedRestore]?
        /// Only for --warm-ax, once an app is bound (#422): whether a web area was there before any flag was written
        /// (so without this call's help), whether one was there at the last look before the read, and how long this call
        /// waited after writing. webArea false after about 5,000 ms: none came. false at 0 with no flag written: looked
        /// once, nothing to wait for. false in between: the app quit.
        var webAreaBefore: Bool?
        var webArea: Bool?
        var webAreaWaitMs: Int?
        /// With `--app`: the pid of the copy this call bound to (#281), so a caller can check it is its own copy.
        var pid: Int32?
        /// "app_ambiguous" (exit 12) only: the pids of the copies a person could use, ascending; pass one as `--pid`.
        var pids: [Int32]?
        /// "app_ambiguous" and "pid_mismatch" only: false, nothing was pressed or typed. A caller tells a refusal by
        /// `reason`, never by exit code alone (`--ensure` also exits 12, for `two_copies`, `two_meetings`, `meeting_open`,
        /// `no_baseline`, `baseline_stale`, `not_new`, `state_unknown` and `state_changed`).
        var pressed: Bool?
    }

    // MARK: - Which copy of the `--app` (#281)

    /// `--pid N`: N, nil when absent, or the usage report refusing it. It needs `--app` (it picks one copy of that app).
    enum PidArgument { case pid(pid_t?), refused(Report) }

    static func pidArgument(_ args: [String], app: String?) -> PidArgument {
        let given = value(after: "--pid", in: args)
        guard case .some(let text) = given else { return .pid(nil) }
        func usage(_ message: String) -> PidArgument { .refused(Report(ok: false, exit: Exit.usage.rawValue, error: message)) }
        guard let text else { return usage("A flag is missing its value.") }
        guard let pid = pid_t(text), pid > 0 else { return usage("--pid takes a process id: a whole number above 0.") }
        guard app != nil else { return usage("--pid goes with --app: it names one running copy of that app.") }
        return .pid(pid)
    }

    /// The copy a headless command reads: the browser nearest the front with no `--app`; with one, the copy `--pid`
    /// names or the only one a person could use. Two or more and no `--pid` is refused (exit 12, "app_ambiguous", with
    /// their pids), never guessed; a `--pid` that isn't such a copy is refused (exit 2, "pid_mismatch").
    /// `pid`: the one `pick` settled on, reported as is (with no listing, the copy's own).
    enum Bound { case copy(NSRunningApplication?, pid: pid_t?), refused(Report) }

    static func bind(app: String?, pid: pid_t?, browser: Browser) -> Bound {
        guard let app else { return .copy(browser.app(nil), pid: nil) }
        guard let candidates = browser.candidates else {
            let copy = browser.app(app)
            return .copy(copy, pid: copy?.processIdentifier)
        }
        switch RunningApp.pick(candidates(app), pid: pid) {
        case .none: return .copy(nil, pid: nil)
        case .one(let pid):
            let copy = browser.copy(pid)
            return .copy(copy, pid: copy == nil ? nil : pid)
        case .ambiguous(let pids):
            return .refused(Report(ok: false, exit: Exit.ambiguous.rawValue,
                                   error: "More than one copy of \(app) is running and one may be the person's own; I won't guess. Give --pid with one of pids.",
                                   reason: "app_ambiguous", pids: pids, pressed: false))
        case .pidMismatch:
            return .refused(Report(ok: false, exit: Exit.usage.rawValue,
                                   error: "--pid \(pid ?? 0) isn't a running copy of \(app) a person could use (another app's, gone, or background-only).",
                                   reason: "pid_mismatch", pressed: false))
        }
    }

    /// The browser a call found and held, when it found one.
    struct Seen: Equatable { var bundle: String?; var heldNow: Bool }

    static func counts(_ page: PageSnapshot, contains: String? = nil) -> Counts {
        let words = NoteAnchor.norm(contains)
        var counts = Counts(app: page.appName, bundle: page.bundleID, site: ReadPageCommand.site(page), documents: page.documents.count,
                      tabs: page.tabs.count, sheetOpen: page.sheet != nil,
                      kinds: Dictionary(grouping: page.elements, by: \.kind).mapValues(\.count),
                      withPageID: page.elements.filter { $0.domID != nil }.count,
                      elements: page.elements.count, onScreen: page.elements.filter(\.visible).count,
                      loading: page.loading, truncated: page.truncated, ms: Int(page.elapsed * 1_000),
                      contains: words.map { w in page.elements.filter {
                          (NoteAnchor.norm($0.label)?.contains(w) ?? false) || (NoteAnchor.norm($0.value)?.contains(w) ?? false)
                      }.count })
        if page.window != nil {
            counts.surface = "window"
            counts.window = page.windowFrame.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }
            counts.scale = page.scale
        }
        return counts
    }

    /// An `--app` that names something other than a browser: its focused window is read as a native window.
    static func isNative(_ bundle: String?) -> Bool {
        bundle.map { !ContextWatcher.browserBundles.contains($0) } ?? false
    }

    /// What `--role R` takes in `--find` and `--click`: the Accessibility role, exactly ("AXButton"), or the kind word
    /// the page read counts the control under ("button", "link", "checkbox", "text field", "pop-up button"), with
    /// case, spaces and hyphens ignored. "button" is not a pop-up button. With no role, any control will do. Stored
    /// hints keep `NoteAnchor.roleAgrees`.
    static func roleFits(_ role: String?, _ e: PageElement) -> Bool {
        guard let role else { return true }
        if NoteAnchor(role: role).roleAgrees(e.role) { return true }
        func squash(_ s: String) -> String { s.lowercased().filter { $0 != " " && $0 != "-" } }
        let word = squash(role)
        return !word.isEmpty && word == squash(e.kind)
    }

    /// Keep the indices so an action can use the exact same walk, including off-screen matches.
    static func matches(_ name: String, role: String?, in page: PageSnapshot) -> (kind: String, indices: [Int]) {
        let want = NoteAnchor.norm(name)
        let candidates = page.elements.indices.filter { roleFits(role, page.elements[$0]) }
        let exact = candidates.filter { want != nil && NoteAnchor.norm(page.elements[$0].label) == want }
        if !exact.isEmpty { return ("exact", exact) }
        let alike = candidates.filter { NoteAnchor.alike(name, page.elements[$0].label) }
        return (alike.isEmpty ? "none" : "alike", alike)
    }

    static func find(_ name: String, role: String?, in page: PageSnapshot) -> Found {
        let match = matches(name, role: role, in: page)
        let hits = match.indices.map { i in
            let e = page.elements[i]
            return Hit(role: e.role, kind: e.kind, label: e.label, visible: e.visible, enabled: e.enabled,
                frame: e.frame.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }, checked: e.checked)
        }
        return Found(name: name, role: role, match: match.kind,
                     count: hits.count, unique: hits.count == 1, visible: hits.filter(\.visible).count, hits: hits)
    }

    /// The report for a page read (or not), and the exit code a caller acts on.
    static func report(_ page: PageSnapshot?, trusted: Bool, full: Bool = false, contains: String? = nil,
                       find name: String? = nil, role: String? = nil, seen: Seen? = nil, native: String? = nil) -> Report {
        guard trusted else {
            return Report(ok: false, exit: Exit.noPermission.rawValue,
                          error: "Accessibility permission isn't granted to the app running this.")
        }
        guard let page else {
            if let native {
                return Report(ok: false, exit: Exit.noWindow.rawValue, error: "No window of that app answered Accessibility.",
                              reason: "no_app_window", bundle: native)
            }
            var report = Report(ok: false, exit: Exit.noWindow.rawValue, error: "No browser window with a page was found.",
                                reason: seen == nil ? "no_browser_window" : "page_not_read")
            report.bundle = seen?.bundle
            report.heldNow = seen?.heldNow
            return report
        }
        var report = Report(ok: true, exit: Exit.ok.rawValue, page: counts(page, contains: contains))
        if full { report.text = page.text(limit: 60_000) }
        if let name {
            let found = find(name, role: role, in: page)
            report.find = found
            if found.count == 0 { report.ok = false; report.exit = (page.loading || page.truncated ? Exit.partial : Exit.notFound).rawValue }
        } else if page.loading || page.truncated {
            report.exit = Exit.partial.rawValue
        }
        return report
    }

    static func json(_ report: Report) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"exit\":2}"
    }

    /// The value after `flag` in `args`, when there is one and it isn't itself a flag.
    static func value(after flag: String, in args: [String]) -> String?? {
        guard let i = args.firstIndex(of: flag) else { return .none }
        let next = args.index(after: i)
        guard next < args.endIndex, !args[next].hasPrefix("--") else { return .some(nil) }
        return .some(args[next])
    }

    /// The same seam as the human `--read-page`: hold before reading, retry a freshly held empty page, settle on exit.
    typealias Browser = ReadPageCommand.Browser

    /// `--read-page --json [--full] [--contains T] [--app BUNDLE]` and `--find NAME [--role R] [--app BUNDLE]`.
    /// A browser's BUNDLE (or none: the browser nearest the front) reads its page; any other BUNDLE reads that app's
    /// own focused window, falling back to its main window.
    /// R is an Accessibility role ("AXButton") or a kind word ("button", "link", "text field"); see `roleFits`.
    /// Every way out settles the browser, so none is left in enhanced-UI mode after the process exits.
    static func run(_ args: [String], browser: Browser = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        defer { browser.settle() }
        let warm = args.contains("--warm-ax")
        // Under --warm-ax every report says what it left unresolved, [] when nothing (#393 r2).
        func emit(_ report: Report) {
            var r = report
            if warm && r.unresolvedRestores == nil { r.unresolvedRestores = [] }
            say(json(r))
        }
        let contains = value(after: "--contains", in: args), app = value(after: "--app", in: args)
        let find = value(after: "--find", in: args), role = value(after: "--role", in: args)
        for case .some(nil) in [contains, app, find, role] {
            emit(Report(ok: false, exit: Exit.usage.rawValue, error: "A flag is missing its value."))
            return Exit.usage.rawValue
        }
        let pid: pid_t?
        switch pidArgument(args, app: app ?? nil) {
        case .refused(let report): emit(report); return report.exit
        case .pid(let given): pid = given
        }
        let native = isNative(app ?? nil) ? app ?? nil : nil
        guard !warm || native != nil else {
            emit(Report(ok: false, exit: Exit.usage.rawValue, error: "--warm-ax requires a native --app."))
            return Exit.usage.rawValue
        }
        var unresolved: [TargetWindow.UnresolvedRestore]?
        var warmed: NativeFlags.Reading?
        let trusted = browser.trusted()
        var page: PageSnapshot?, seen: Seen?, bound: NSRunningApplication?, boundPid: pid_t?
        if trusted {
            switch bind(app: app ?? nil, pid: pid, browser: browser) {
            case .refused(let report): emit(report); return report.exit
            case .copy(let copy, let pid): bound = copy; boundPid = pid
            }
        }
        if let running = bound {
            if native != nil {
                if warm {
                    let reading = browser.nativeFlags(running).readReporting(wait: browser.wait, now: browser.now) {
                        browser.readWindow(running)
                    }
                    warmed = reading
                    page = reading.page
                    let bundle = running.bundleIdentifier ?? native ?? ""
                    unresolved = reading.unresolved.map { .init(pid: running.processIdentifier, bundle: bundle, flag: $0.flag, error: $0.error) }
                } else {
                    page = browser.readWindow(running)
                }
            } else {
                let held = ReadPageCommand.readHeld(running, with: browser)
                page = held.page
                seen = Seen(bundle: running.bundleIdentifier, heldNow: held.fresh)
            }
        }
        var report = report(page, trusted: trusted, full: args.contains("--full"), contains: contains ?? nil,
                            find: find ?? nil, role: role ?? nil, seen: seen, native: native)
        report.warmAX = warmed?.status
        if warm { report.unresolvedRestores = unresolved ?? [] }
        report.webAreaBefore = warmed?.webAreaBefore
        report.webArea = warmed?.webArea
        report.webAreaWaitMs = warmed?.waitMs
        if app != nil { report.pid = boundPid }
        emit(report)
        return report.exit
    }
}

/// One native window walk only. Snapshot both before changing either; an unreadable flag
/// has no safe restore value. A failed write can be a timed-out reply, so unwind attempts too.
struct NativeFlags {
    var get: (String) -> Bool?
    /// The raw write: the AXError of each set, so a failed restore keeps its real code (#393 r2).
    var write: (String, Bool) -> AXError
    /// Whether a web area is under the window `readWindow` would read now.
    var webArea: () -> Bool = { false }
    /// Whether the app has quit.
    var gone: () -> Bool = { false }

    /// What `readReporting` did: the page, each flag's status, the restores it couldn't confirm, and the wait (#422).
    struct Reading {
        var page: PageSnapshot?
        var status: [String]
        var unresolved: [(flag: String, error: Int32)]
        var webAreaBefore: Bool
        var webArea: Bool
        var waitMs: Int
    }

    init(get: @escaping (String) -> Bool?, write: @escaping (String, Bool) -> AXError) {
        self.get = get
        self.write = write
    }

    /// The Bool form: true is success; false is reported as AXError.failure.
    init(get: @escaping (String) -> Bool?, set: @escaping (String, Bool) -> Bool) {
        self.init(get: get, write: { set($0, $1) ? .success : .failure })
    }

    static func live(_ app: NSRunningApplication) -> NativeFlags {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        var flags = NativeFlags(get: { name in
            var raw: CFTypeRef?
            guard !app.isTerminated,
                  AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == CFBooleanGetTypeID() else { return nil }
            return raw as? Bool
        }, write: { name, on in
            app.isTerminated ? .invalidUIElement
                : AXUIElementSetAttributeValue(element, name as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
        })
        flags.webArea = { PageReader.windowToRead(element).map { TargetWindow.hasWebArea(under: $0, seconds: lookSeconds) } ?? false }
        flags.gone = { app.isTerminated }
        return flags
    }

    /// One look for a web area gives up after this, as the window read does, so an app that has stopped answering
    /// can't keep its flags on for minutes.
    static let lookSeconds = PageWalk.Budget().seconds

    func read(wait: (TimeInterval) -> Void, now: () -> TimeInterval = Timing.now,
              window: () -> PageSnapshot?) -> (PageSnapshot?, [String]) {
        let reading = readReporting(wait: wait, now: now, window: window)
        return (reading.page, reading.status)
    }

    /// After a write the window is never read sooner than this: a web area that was there all along may still be empty.
    static let leastWait: TimeInterval = 0.5

    /// Looks for the web area every 250 ms until `leastWait` has passed and it is there, the app quits, or
    /// `TargetWindow.webAreaWait` has passed; a look under way at the limit may finish. Never writes a flag: writing
    /// Chrome's again restarts its build (#422).
    private func waitForWebArea(wait: (TimeInterval) -> Void, now: () -> TimeInterval) -> (found: Bool, ms: Int) {
        let start = now()
        while !gone() {
            let found = webArea(), waited = now() - start
            if waited >= (found ? Self.leastWait : TargetWindow.webAreaWait) { return (found, Timing.ms(waited)) }
            wait(min(0.25, TargetWindow.webAreaWait - waited))
        }
        return (false, Timing.ms(now() - start))
    }

    /// `read`, plus each flag whose restore can't be confirmed, with its raw AXError, in restore order. An answer of
    /// attributeUnsupported or notImplemented is settled by reading the flag back once (#411); any other error counts.
    func readReporting(wait: (TimeInterval) -> Void, now: () -> TimeInterval = Timing.now,
                       window: () -> PageSnapshot?) -> Reading {
        let names = ["AXManualAccessibility", "AXEnhancedUserInterface"]
        let before = webArea()   // before any write, so true means it was there without this call's help
        let original = names.map(get)
        let off = names.indices.filter { original[$0] == false }
        var status = original.map { $0 == nil ? "unknown" : "already_on" }
        for i in off {
            let r = write(names[i], true)
            status[i] = TargetWindow.warmUpWriteLanded(r, names[i], on: true, get: get) ? "set" : "set_failed"
        }
        // A write that answered an error may still land, so it is waited for too. With nothing written: no wait.
        let waited = off.isEmpty ? (found: before, ms: 0) : waitForWebArea(wait: wait, now: now)
        let page = window()
        var unresolved: [(flag: String, error: Int32)] = []
        for i in off.reversed() {
            let r = write(names[i], false)
            let restored = TargetWindow.warmUpWriteLanded(r, names[i], on: false, get: get)
            if !restored { unresolved.append((names[i], r.rawValue)) }
            if status[i] == "set" {
                status[i] = restored ? "restored" : "restore_failed"
            } else if !restored {
                status[i] = "set_and_restore_failed"
            }
        }
        return Reading(page: page, status: status, unresolved: unresolved, webAreaBefore: before,
                       webArea: waited.found, waitMs: waited.ms)
    }
}
