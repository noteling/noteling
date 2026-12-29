import AppKit
import ApplicationServices
import CryptoKit
import Foundation

/// `--click NAME [--role R] [--app BUNDLE] --json --token T --prepare` and
/// `--click NAME ... --json --token T --fire --expect PAGE,HIT [--named-approval NAME] [--require-front] [--quiet-for SECONDS]`:
/// one named control on the front browser page (or, with `--app` naming an app that isn't a browser, in that app's
/// focused window), pressed at most once, for a program that has already had a person
/// approve it (Synthetics' screen_click). `--prepare` presses nothing; `--fire` presses through Accessibility only
/// (AXPress: no coordinates clicked, no activation, no cursor move).
///
/// Only an exact name counts (never the hint rules' "alike"), and only when exactly one control has it, on screen and
/// enabled. No page words leave: the report carries the asked name, counts, the site's host, and two opaque tokens
/// (HMAC-SHA256 under the caller's per-request key T) that `--fire` compares, so a different page or a replaced
/// control is refused without the caller ever learning the page's address or the control's page id.
///
/// `--quiet-for SECONDS` (opt-in, `--fire` only; fractional seconds compared unrounded):
/// check before spending (exit 10, "user_active", token reusable) and after re-finding the control
/// (exit 6, "user_active_after_spend", token spent). The final sample and AXPress are not atomic.
enum HeadlessClick {
    /// HeadlessRead.Exit 0-5, plus: 6 the page or the control changed since `--prepare` (or the token was
    /// spent, including input detected after spend), 7 the irreversible-action guard refused, 8 the name isn't exactly one visible, enabled control,
    /// 9 the browser isn't the frontmost app and `--require-front` was given, 10 the person touched the mouse or
    /// keyboard less than `--quiet-for` seconds ago (nothing pressed, token not spent: fire again later).
    enum Exit: Int32 { case pageChanged = 6, guardRefused = 7, notUniqueOrNotExact = 8, notFront = 9, userActive = 10 }

    struct Report: Codable, Equatable {
        var ok: Bool
        var exit: Int32
        var error: String?
        var reason: String?
        var page: HeadlessRead.Counts?
        var find: HeadlessRead.Found?
        /// The site's host only (never a path or query), so the person approving knows which site is meant.
        var host: String?
        /// "safe", "confirm" or "forbidden", by IrreversibleGuard.
        var `guard`: String?
        var page_token: String?
        var hit_token: String?
        var pressed: Bool?
        var changed: Bool?
        /// `--type`: the field's value was set and read back equal (never the text itself).
        var typed: Bool?
        /// `--type`: how many characters (Unicode scalars) were typed.
        var typed_chars: Int?
        /// `--type`: the field wasn't empty before (never what was in it).
        var had_value: Bool?
        /// `--type --fire`, debug-level (profiling, not for people): the first read-back already matched; how many
        /// later reads (every 50 ms, up to 1 s) it took; and how long it waited. Left out when nothing was read back.
        var readback_first: Bool?
        var readback_polls: Int?
        var readback_ms: Int?
        /// `--type --submit`: Return was posted to the app. Not proof that anything was sent.
        var submitted: Bool?
        /// `--click --fire` on a checkbox: its state read back after the press; left out when unknown or gone.
        var checked: Bool?
        /// With `--app`: the pid of the copy this call bound to (#281).
        var pid: Int32?
        /// "app_ambiguous" (exit 12) only: the pids of the copies a person could use, ascending (#281).
        var pids: [Int32]?
        /// `--click --fire` "control_changed" after the spend only (#331): which step stopped it, as a code
        /// (`LivePress.Stage`), never what was found there. Left out on every other outcome.
        var stage: String?
        /// With `stage` "point_lookup_miss" or "axpress_error": the numeric AXError of that call.
        var ax_status: Int32?
        /// `--click --prepare --resolve-check` (#336) on a prepare that succeeded: what the press's own re-find
        /// (`LivePress.resolve`) gives, read-only: "ok" or a `LivePress.Stage` code. Left out of every other report.
        var resolve_stage: String?
        /// With `resolve_stage` "point_lookup_miss": the numeric AXError of the lookup.
        var resolve_ax_status: Int32?
        /// Only for resolve_stage "role_mismatch": codes about the first pressable, never its AX attributes.
        var resolve_role: LivePress.RoleIssue?
        var resolve_source: LivePress.PressSource?
    }

    /// A `--pid` or `--app` refusal (HeadlessRead.pidArgument / bind) as this command's report.
    static func refusal(_ r: HeadlessRead.Report) -> Report {
        Report(ok: false, exit: r.exit, error: r.error, reason: r.reason, pressed: r.pressed, pids: r.pids)
    }

    // MARK: - Tokens

    static func isToken(_ s: String?) -> Bool {
        guard let s, s.count == 64 else { return false }
        return s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private static func bytes(_ hex: String) -> Data {
        var out = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16) ?? 0)
            i = j
        }
        return out
    }

    static func mac(_ key: String, _ text: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: bytes(key)))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// A browser page's token covers its key (address without credentials). A native window has no address: its token
    /// covers the app, its process, and the window's role, subrole, title and identifier, so another window, a
    /// relaunched app or a retitled window is "page_changed". The window's frame is not in it: AXPress doesn't
    /// depend on where the window is.
    static func pageToken(_ page: PageSnapshot, key: String) -> String? {
        if let w = page.window {
            return mac(key, ["window", page.bundleID, String(w.pid), w.role, w.subrole ?? "", w.title, w.identifier ?? ""]
                .joined(separator: "\u{1F}"))
        }
        return page.key.map { mac(key, "page|" + $0.description) }
    }

    /// Covers everything the irreversible-action guard reads (role, label, value, DOM id) and the guard's own verdict,
    /// so a control whose value gains a confirm word between `--prepare` and `--fire` is "control_changed", never pressed
    /// on the strength of a `--named-approval` given for the safe control.
    /// The subrole is covered too, when the control has one (a control with none hashes as before), and so is a
    /// checkbox's known state (#288), so a box that flipped since `--prepare` is "control_changed", never pressed back.
    static func hitToken(_ e: PageElement, key: String) -> String {
        mac(key, (["hit", e.role, e.kind, NoteAnchor.norm(e.label) ?? "", e.domID ?? "", NoteAnchor.norm(e.value) ?? "",
                   guardWord(e, inSheet: false).word] + (e.subrole.map { ["subrole", $0] } ?? [])
                  + (e.checked.map { ["checked", $0 ? "1" : "0"] } ?? [])).joined(separator: "|"))
    }

    // MARK: - Deciding (pure)

    /// The controls with exactly `name` (and `role`, when given: an Accessibility role or a kind word, as
    /// `HeadlessRead.roleFits` takes it). Never "alike".
    static func exact(_ name: String, role: String?, in page: PageSnapshot) -> [PageElement] {
        guard let want = NoteAnchor.norm(name) else { return [] }
        return page.elements.filter { HeadlessRead.roleFits(role, $0) && NoteAnchor.norm($0.label) == want }
    }

    static func guardWord(_ e: PageElement, inSheet: Bool) -> (word: String, about: String?) {
        let info = IrreversibleGuard.ElementInfo(role: e.role, subrole: e.subrole, title: e.label, description: nil,
                                                 domID: e.domID, value: e.value)
        switch IrreversibleGuard.classifyPress(info, inSheet: inSheet, declared: [], warningNoteLabels: []) {
        case .safe: return ("safe", nil)
        case .confirm(let about): return ("confirm", about)
        case .forbidden(let about): return ("forbidden", about)
        }
    }

    struct Ask: Equatable {
        var name: String
        var role: String?
        var key: String
        var fire = false
        var expect: (page: String, hit: String)? = nil
        var namedApproval: String? = nil
        var requireFront = false
        /// `--quiet-for`: seconds the person's input must have been still before `--fire` presses; nil never reads it.
        var quietFor: TimeInterval? = nil
        /// `--click-at X,Y`: the point in window-capture pixels from the window's top-left; nil for a named click.
        var at: CGPoint? = nil
        /// `--window X,Y,W,H` with `--click-at`: the frame (points) the caller's capture was taken at.
        var window: [Double]? = nil
        /// `--type TEXT`: what to set the field named `name` (`--into`) to; nil for a click. `name` is "" for `--role R` alone (#287).
        var text: String? = nil
        /// `--type ... --submit`: press Return once after a verified type.
        var submit = false
        /// `--click NAME --prepare --resolve-check` (#336): also run the press's re-find, never its press.
        var resolveCheck = false

        static func == (a: Ask, b: Ask) -> Bool {
            a.name == b.name && a.role == b.role && a.key == b.key && a.fire == b.fire && a.expect?.page == b.expect?.page
                && a.expect?.hit == b.expect?.hit && a.namedApproval == b.namedApproval && a.requireFront == b.requireFront
                && a.quietFor == b.quietFor && a.at == b.at && a.window == b.window && a.text == b.text && a.submit == b.submit
                && a.resolveCheck == b.resolveCheck
        }
    }

    /// Everything `--prepare` reports, and for `--fire` whether it may press: the report so far and the one control
    /// to press (nil when it must not). Pure, so every refusal is unit-tested without a browser.
    static func decide(_ page: PageSnapshot, _ ask: Ask, front: Bool) -> (Report, PageElement?) {
        var report = Report(ok: false, exit: HeadlessRead.Exit.ok.rawValue, page: HeadlessRead.counts(page),
                            host: page.key?.host)
        func refuse(_ exit: Int32, _ reason: String) -> (Report, PageElement?) {
            report.ok = false; report.exit = exit; report.reason = reason
            return (report, nil)
        }
        guard let pageToken = pageToken(page, key: ask.key) else {
            return refuse(HeadlessRead.Exit.noWindow.rawValue, "no_page")
        }
        if ask.fire, let expect = ask.expect, expect.page != pageToken { return refuse(Exit.pageChanged.rawValue, "page_changed") }
        // A native window that moved while it was read, and again while it was read once more: where its controls are
        // isn't known from this read, and the press re-finds the control by where it is. Nothing is spent. Same exit as
        // control_changed; its own reason so the logs tell a moving window from a changed control.
        if ask.fire, page.window != nil, page.windowMoved { return refuse(Exit.pageChanged.rawValue, "window_moved") }
        let hits = exact(ask.name, role: ask.role, in: page)
        let found = HeadlessRead.find(ask.name, role: ask.role, in: page)
        // An alike hit's label is the control's own name on this page (page words): report counts only.
        report.find = found.match == "exact" ? found
            : HeadlessRead.Found(name: ask.name, role: ask.role, match: found.match, count: found.count,
                                 unique: found.unique, visible: found.visible, hits: [])
        if hits.isEmpty {
            if found.match == "alike" { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_exact") }
            return refuse((page.loading || page.truncated ? HeadlessRead.Exit.partial : HeadlessRead.Exit.notFound).rawValue,
                          "not_found")
        }
        if hits.count > 1 { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_unique") }
        let hit = hits[0]
        if !hit.visible { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_visible") }
        if !hit.enabled { return refuse(Exit.notUniqueOrNotExact.rawValue, "disabled") }
        let hitToken = hitToken(hit, key: ask.key)
        report.page_token = pageToken
        report.hit_token = hitToken
        if page.sheet != nil {
            return refuse(ask.fire ? Exit.pageChanged.rawValue : Exit.guardRefused.rawValue, "sheet_open")
        }
        let verdict = guardWord(hit, inSheet: false)
        report.guard = verdict.word
        if verdict.word == "forbidden" { return refuse(Exit.guardRefused.rawValue, "guard_forbidden") }
        guard ask.fire else {
            report.ok = true
            return (report, nil)
        }
        if let expect = ask.expect, expect.hit != hitToken { return refuse(Exit.pageChanged.rawValue, "control_changed") }
        if verdict.word == "confirm",
           NoteAnchor.norm(ask.namedApproval) == nil || NoteAnchor.norm(ask.namedApproval) != NoteAnchor.norm(hit.label) {
            return refuse(Exit.guardRefused.rawValue, "guard_confirm")
        }
        if ask.requireFront && !front { return refuse(Exit.notFront.rawValue, "not_front") }
        report.ok = true
        return (report, hit)
    }

    // MARK: - Arguments

    struct Usage: Error, Equatable { var message: String }

    static let resolveCheckNamedOnly = "--resolve-check goes with --click NAME --prepare only."

    /// Drop any press without calling it. Only a lookup miss carries an AXError.
    static func resolveCheck(_ resolved: LivePress.Resolved, into report: inout Report) {
        switch resolved {
        case .press: report.resolve_stage = "ok"
        case .failed(let stage, let status, let mismatch):
            report.resolve_stage = stage.rawValue
            if stage == .pointLookupMiss { report.resolve_ax_status = status }
            if stage == .roleMismatch {
                report.resolve_role = mismatch?.issue
                report.resolve_source = mismatch?.source
            }
        }
    }

    static func ask(_ args: [String]) -> Result<Ask, Usage> {
        let v = HeadlessRead.value
        let name = v("--click", args), role = v("--role", args), token = v("--token", args), app = v("--app", args)
        let expect = v("--expect", args), named = v("--named-approval", args), quiet = v("--quiet-for", args)
        for case .some(nil) in [name, role, token, app, expect, named, quiet] { return .failure(Usage(message: "A flag is missing its value.")) }
        guard let name = name ?? nil, NoteAnchor.norm(name) != nil else { return .failure(Usage(message: "--click needs a control's name.")) }
        let prepare = args.contains("--prepare"), fire = args.contains("--fire")
        guard prepare != fire else { return .failure(Usage(message: "Give exactly one of --prepare and --fire.")) }
        guard args.contains("--json") else { return .failure(Usage(message: "--click speaks JSON only: add --json.")) }
        guard let key = token ?? nil, isToken(key) else { return .failure(Usage(message: "--token takes 64 lowercase hex characters.")) }
        var ask = Ask(name: name, role: role ?? nil, key: key, fire: fire, namedApproval: named ?? nil,
                      requireFront: args.contains("--require-front"))
        if args.contains("--resolve-check") {
            guard !fire else { return .failure(Usage(message: "--resolve-check goes with --prepare only.")) }
            ask.resolveCheck = true
        }
        if fire {
            let parts = (expect ?? nil)?.split(separator: ",").map(String.init) ?? []
            guard parts.count == 2, parts.allSatisfy({ isToken($0) }) else {
                return .failure(Usage(message: "--fire needs --expect PAGE,HIT: the two tokens --prepare gave."))
            }
            ask.expect = (parts[0], parts[1])
            if let quiet = quiet ?? nil {
                guard let seconds = TimeInterval(quiet), seconds.isFinite, seconds > 0 else {
                    return .failure(Usage(message: "--quiet-for takes a positive number of seconds."))
                }
                ask.quietFor = seconds
            }
        } else if expect != nil {
            return .failure(Usage(message: "--expect goes with --fire only."))
        } else if quiet != nil {
            return .failure(Usage(message: "--quiet-for goes with --fire only."))
        }
        return .success(ask)
    }

    // MARK: - Running

    /// What `--click` touches beyond the page read, so a test can stand in for each.
    struct Hands {
        var browser: HeadlessRead.Browser
        /// The browser is the frontmost app.
        var isFront: (NSRunningApplication) -> Bool
        /// Marks a token's key used; false when it already was (a token presses at most once).
        var spend: (String) -> Bool
        /// Re-finds the control in `app`, re-checks it is still that control and enabled, and returns just the AXPress
        /// (its AXError, 0 on success), or the stage that stopped it (#331).
        var resolve: (NSRunningApplication, PageElement) -> LivePress.Resolved
        /// Seconds since the person last touched the mouse or keyboard (any event, whole session).
        var idle: () -> TimeInterval = { HeadlessClick.liveIdle() }
        /// `--click-at`: what is at a point (screen points, top-left) in the app's window, and the press of it.
        var hitTest: (NSRunningApplication, PageSnapshot, CGPoint) -> (Probe, (() -> Bool)?) = { LiveHit.probe($0, $1, $2) }
        /// `--click-at`: the backing scale of the screen showing most of a frame, for a browser page's read.
        var scale: (CGRect) -> Double? = { PageReader.scale(of: $0) }
        /// `--type`: re-finds the field in `app` and checks it is still that field, settable and not secure; nil when not.
        var field: (NSRunningApplication, PageElement) -> LiveField? = { LiveType.resolve($0, $1) }

        static let live = Hands(
            browser: .live,
            isFront: { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0.processIdentifier },
            spend: { UsedTokens.spend($0) },
            resolve: LivePress.resolve,
            idle: { HeadlessClick.liveIdle() })
    }

    /// The same reading ComputerControl.waitForPause makes before it borrows the mouse.
    static func liveIdle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static func json(_ report: Report) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"exit\":2}"
    }

    static func run(_ args: [String], hands: Hands = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        let browser = hands.browser
        defer { browser.settle() }
        var bound: pid_t?
        func out(_ report: Report) -> Int32 {
            var report = report
            if report.pid == nil { report.pid = bound }
            say(json(report)); return report.exit
        }
        let ask: Ask
        switch Self.ask(args) {
        case .failure(let usage): return out(Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue, error: usage.message))
        case .success(let a): ask = a
        }
        let app = HeadlessRead.value(after: "--app", in: args) ?? nil
        let pid: pid_t?
        switch HeadlessRead.pidArgument(args, app: app) {
        case .refused(let r): return out(refusal(r))
        case .pid(let given): pid = given
        }
        let native = HeadlessRead.isNative(app)
        guard browser.trusted() else {
            return out(Report(ok: false, exit: HeadlessRead.Exit.noPermission.rawValue,
                              error: "Accessibility permission isn't granted to the app running this."))
        }
        // A browser's page as ever; any other app's own focused window, with nothing held.
        let read: (NSRunningApplication) -> PageSnapshot? = native ? browser.readWindow : { browser.read($0) }
        let page: PageSnapshot?
        let running: NSRunningApplication?
        switch HeadlessRead.bind(app: app, pid: pid, browser: browser) {
        case .refused(let r): return out(refusal(r))
        case .copy(let copy, let pid): running = copy; if app != nil { bound = pid }
        }
        if let running { page = native ? read(running) : ReadPageCommand.read(running, with: browser) } else { page = nil }
        guard let running, let page else {
            if native {
                return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue,
                                  error: "No window of that app answered Accessibility.", reason: "no_app_window"))
            }
            return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue, error: "No browser window with a page was found."))
        }
        var (report, hit) = decide(page, ask, front: hands.isFront(running))
        if !ask.fire, ask.resolveCheck, report.ok {
            let hits = exact(ask.name, role: ask.role, in: page)
            if hits.count == 1 { resolveCheck(hands.resolve(running, hits[0]), into: &report) }
        }
        guard ask.fire, let hit else { return out(report) }
        // Yield before spending when possible so the caller can try again once the person is idle.
        if let quiet = ask.quietFor, hands.idle() < quiet {
            report.ok = false; report.exit = Exit.userActive.rawValue; report.reason = "user_active"; report.pressed = false
            return out(report)
        }
        guard hands.spend(ask.key) else {
            report.ok = false; report.exit = Exit.pageChanged.rawValue; report.reason = "token_used"; report.pressed = false
            return out(report)
        }
        func stopped(_ reason: String) -> Int32 {
            report.ok = false; report.exit = Exit.pageChanged.rawValue; report.reason = reason; report.pressed = false
            return out(report)
        }
        let press: () -> Int32
        switch hands.resolve(running, hit) {
        case .failed(let stage, let status, _):
            report.stage = stage.rawValue; report.ax_status = status
            return stopped("control_changed")
        case .press(let p): press = p
        }
        // AX lookups can block. Sample again after validation, leaving only the action itself.
        if let quiet = ask.quietFor, hands.idle() < quiet { return stopped("user_active_after_spend") }
        let status = press()
        guard status == AXError.success.rawValue else {
            report.stage = LivePress.Stage.axpressError.rawValue; report.ax_status = status
            return stopped("control_changed")
        }
        report.pressed = true
        browser.wait(0.5)
        if let after = read(running) {
            let again = exact(ask.name, role: ask.role, in: after)
            if again.count == 1 { report.checked = again[0].checked }
            let before = (report.page_token, report.hit_token)
            let now = (pageToken(after, key: ask.key),
                       exact(ask.name, role: ask.role, in: after).map { hitToken($0, key: ask.key) })
            report.changed = now.0 != before.0 || now.1 != [before.1].compactMap { $0 }
                || exact(ask.name, role: ask.role, in: after).first.map { $0.enabled != hit.enabled || $0.value != hit.value } == true
        }
        return out(report)
    }
}

// MARK: - --click-at (#283)

/// `--click-at X,Y [--app BUNDLE] [--window X,Y,W,H] --json --token T --prepare` and
/// `--click-at X,Y ... --json --token T --fire --expect PAGE,HIT [--named-approval NAME] [--require-front] [--quiet-for SECONDS]`:
/// the control at a point of a window capture (pixels from the window's top-left; divided by `scale` for points),
/// found by an Accessibility hit-test at that point and pressed at most once under the same guards as a named click.
/// Its page token also covers the window's frame, so a window moved since `--prepare` is exit 6 "window_moved".
/// The report names what it hit (clipped to 80 characters, left out when it looks like a secret; never a value).
extension HeadlessClick {
    /// What a hit-test at a point found: nothing, an element with nothing pressable up its chain, an element of
    /// another window or app (something on top of the window), or the pressable control.
    enum Probe: Equatable { case nothing, notPressable, otherWindow, hit(PageElement) }

    /// Capture pixels from the window's top-left, as screen points (Accessibility's top-left coordinates). Nil when
    /// the read has no window frame or no usable scale.
    static func point(_ page: PageSnapshot, at: CGPoint) -> CGPoint? {
        guard let frame = page.windowFrame, let scale = page.scale, scale > 0, scale.isFinite else { return nil }
        return CGPoint(x: frame.minX + at.x / scale, y: frame.minY + at.y / scale)
    }

    /// Two halves of 32 hex characters: the window (or page) as a named click's page token sees it, and the window's
    /// frame. So fire can say which changed: "page_changed" or "window_moved". Neither half equals a named click's token.
    static func atPageToken(_ page: PageSnapshot, key: String) -> String? {
        guard let base = pageToken(page, key: key), let f = page.windowFrame else { return nil }
        let frame = [f.minX, f.minY, f.width, f.height].map { String(format: "%.1f", Double($0)) }.joined(separator: ",")
        return String(mac(key, "at|" + base).prefix(32)) + String(mac(key, "at-frame|" + frame).prefix(32))
    }

    /// A named click's hit token, under its own prefix: a named click's tokens never fire a `--click-at`.
    static func atHitToken(_ e: PageElement, key: String) -> String { mac(key, "at-hit|" + hitToken(e, key: key)) }

    /// The hit's name as the report may carry it: clipped to 80 characters; nil for a secure field or a name that
    /// looks like a secret. Also what `--named-approval` must equal, so a withheld name can't be approved.
    static func shownName(_ e: PageElement) -> String? {
        guard let label = e.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
              !AX.isPasswordField(role: e.role, subrole: e.subrole), e.kind != "password field",
              !SecretWords.looksSecret(label), !PageWalk.looksLikeSecretValue(label) else { return nil }
        return String(label.prefix(80))
    }

    /// Everything `--click-at --prepare` reports, and for `--fire` whether it may press. `probe` is what the hit-test
    /// at the point found (nil: not probed, as for a point outside the window). Pure.
    static func decideAt(_ page: PageSnapshot, _ ask: Ask, probe: Probe?, front: Bool) -> (Report, PageElement?) {
        var counts = HeadlessRead.counts(page)
        if counts.window == nil, let f = page.windowFrame {
            counts.window = [f.minX, f.minY, f.width, f.height].map(Double.init)
            counts.scale = page.scale
        }
        var report = Report(ok: false, exit: HeadlessRead.Exit.ok.rawValue, page: counts, host: page.key?.host)
        func refuse(_ exit: Int32, _ reason: String) -> (Report, PageElement?) {
            report.ok = false; report.exit = exit; report.reason = reason
            return (report, nil)
        }
        guard let at = ask.at, let pageToken = atPageToken(page, key: ask.key), let frame = page.windowFrame,
              let p = point(page, at: at) else {
            return refuse(HeadlessRead.Exit.noWindow.rawValue, "no_page")
        }
        if ask.fire, let expect = ask.expect, expect.page != pageToken {
            return refuse(Exit.pageChanged.rawValue, expect.page.prefix(32) != pageToken.prefix(32) ? "page_changed" : "window_moved")
        }
        // Where the point is depends on where the window is: one still moving, or not where the caller's capture
        // saw it (to within a point), is refused before anything is hit-tested or spent.
        if page.windowMoved { return refuse(Exit.pageChanged.rawValue, "window_moved") }
        if let seen = ask.window {
            let now = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
            if zip(seen, now).contains(where: { abs($0 - $1) > 1 }) { return refuse(Exit.pageChanged.rawValue, "window_moved") }
        }
        guard frame.contains(p) else { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_in_window") }
        report.find = HeadlessRead.Found(name: "", role: nil, match: "none", count: 0, unique: false, visible: 0, hits: [])
        let hit: PageElement
        switch probe {
        case .none, .some(.nothing): return refuse(HeadlessRead.Exit.notFound.rawValue, "no_element")
        case .some(.notPressable): return refuse(Exit.notUniqueOrNotExact.rawValue, "not_pressable")
        case .some(.otherWindow): return refuse(Exit.notUniqueOrNotExact.rawValue, "not_in_window")
        case .some(.hit(let e)): hit = e
        }
        let shown = shownName(hit)
        report.find = HeadlessRead.Found(name: shown ?? "", role: hit.role, match: "point", count: 1, unique: true, visible: 1,
                                         hits: [HeadlessRead.Hit(role: hit.role, kind: hit.kind, label: shown, visible: true,
                                                                 enabled: hit.enabled,
                                                                 frame: hit.frame.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) })])
        if !hit.enabled { return refuse(Exit.notUniqueOrNotExact.rawValue, "disabled") }
        let atHit = atHitToken(hit, key: ask.key)
        report.page_token = pageToken
        report.hit_token = atHit
        if page.sheet != nil {
            return refuse(ask.fire ? Exit.pageChanged.rawValue : Exit.guardRefused.rawValue, "sheet_open")
        }
        let verdict = guardWord(hit, inSheet: false)
        report.guard = verdict.word
        if verdict.word == "forbidden" { return refuse(Exit.guardRefused.rawValue, "guard_forbidden") }
        guard ask.fire else {
            report.ok = true
            return (report, nil)
        }
        if let expect = ask.expect, expect.hit != atHit { return refuse(Exit.pageChanged.rawValue, "control_changed") }
        if verdict.word == "confirm",
           NoteAnchor.norm(ask.namedApproval) == nil || NoteAnchor.norm(ask.namedApproval) != NoteAnchor.norm(shown) {
            return refuse(Exit.guardRefused.rawValue, "guard_confirm")
        }
        if ask.requireFront && !front { return refuse(Exit.notFront.rawValue, "not_front") }
        report.ok = true
        return (report, hit)
    }

    // MARK: Arguments

    static func numbers(_ text: String, count: Int) -> [Double]? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == count, parts.allSatisfy({ $0?.isFinite == true }) else { return nil }
        return parts.compactMap { $0 }
    }

    static func askAt(_ args: [String]) -> Result<Ask, Usage> {
        let v = HeadlessRead.value
        let at = v("--click-at", args), token = v("--token", args), app = v("--app", args), window = v("--window", args)
        let expect = v("--expect", args), named = v("--named-approval", args), quiet = v("--quiet-for", args)
        for case .some(nil) in [at, token, app, window, expect, named, quiet] { return .failure(Usage(message: "A flag is missing its value.")) }
        if args.contains("--click") { return .failure(Usage(message: "Give one of --click and --click-at.")) }
        if args.contains("--role") { return .failure(Usage(message: "--role goes with --click only.")) }
        guard let xy = (at ?? nil).flatMap({ numbers($0, count: 2) }), xy.allSatisfy({ $0 >= 0 }) else {
            return .failure(Usage(message: "--click-at takes X,Y: window-capture pixels from the window's top-left."))
        }
        let prepare = args.contains("--prepare"), fire = args.contains("--fire")
        guard prepare != fire else { return .failure(Usage(message: "Give exactly one of --prepare and --fire.")) }
        guard !args.contains("--resolve-check") else { return .failure(Usage(message: resolveCheckNamedOnly)) }
        guard args.contains("--json") else { return .failure(Usage(message: "--click-at speaks JSON only: add --json.")) }
        guard let key = token ?? nil, isToken(key) else { return .failure(Usage(message: "--token takes 64 lowercase hex characters.")) }
        var ask = Ask(name: "", role: nil, key: key, fire: fire, namedApproval: named ?? nil, requireFront: args.contains("--require-front"))
        ask.at = CGPoint(x: xy[0], y: xy[1])
        if let window = window ?? nil {
            guard let w = numbers(window, count: 4), w[2] > 0, w[3] > 0 else {
                return .failure(Usage(message: "--window takes X,Y,W,H in points, as --read-page reported the window."))
            }
            ask.window = w
        }
        if fire {
            let parts = (expect ?? nil)?.split(separator: ",").map(String.init) ?? []
            guard parts.count == 2, parts.allSatisfy({ isToken($0) }) else {
                return .failure(Usage(message: "--fire needs --expect PAGE,HIT: the two tokens --prepare gave."))
            }
            ask.expect = (parts[0], parts[1])
            if let quiet = quiet ?? nil {
                guard let seconds = TimeInterval(quiet), seconds.isFinite, seconds > 0 else {
                    return .failure(Usage(message: "--quiet-for takes a positive number of seconds."))
                }
                ask.quietFor = seconds
            }
        } else if expect != nil {
            return .failure(Usage(message: "--expect goes with --fire only."))
        } else if quiet != nil {
            return .failure(Usage(message: "--quiet-for goes with --fire only."))
        }
        return .success(ask)
    }

    // MARK: Running

    static func runAt(_ args: [String], hands: Hands = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        let browser = hands.browser
        defer { browser.settle() }
        var bound: pid_t?
        func out(_ report: Report) -> Int32 {
            var report = report
            if report.pid == nil { report.pid = bound }
            say(json(report)); return report.exit
        }
        let ask: Ask
        switch askAt(args) {
        case .failure(let usage): return out(Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue, error: usage.message))
        case .success(let a): ask = a
        }
        let app = HeadlessRead.value(after: "--app", in: args) ?? nil
        let pid: pid_t?
        switch HeadlessRead.pidArgument(args, app: app) {
        case .refused(let r): return out(refusal(r))
        case .pid(let given): pid = given
        }
        let native = HeadlessRead.isNative(app)
        guard browser.trusted() else {
            return out(Report(ok: false, exit: HeadlessRead.Exit.noPermission.rawValue,
                              error: "Accessibility permission isn't granted to the app running this."))
        }
        func read(_ running: NSRunningApplication, first: Bool) -> PageSnapshot? {
            var page = native ? browser.readWindow(running)
                : first ? ReadPageCommand.read(running, with: browser) : browser.read(running)
            if page?.scale == nil, let f = page?.windowFrame { page?.scale = hands.scale(f) }
            return page
        }
        let running: NSRunningApplication?
        switch HeadlessRead.bind(app: app, pid: pid, browser: browser) {
        case .refused(let r): return out(refusal(r))
        case .copy(let copy, let pid): running = copy; if app != nil { bound = pid }
        }
        guard let running, let page = read(running, first: true) else {
            if native {
                return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue,
                                  error: "No window of that app answered Accessibility.", reason: "no_app_window"))
            }
            return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue, error: "No browser window with a page was found."))
        }
        // Hit-test only a point inside the window: outside it, whatever is there isn't this window's.
        func probe(_ page: PageSnapshot) -> (Probe, (() -> Bool)?)? {
            guard let at = ask.at, let p = point(page, at: at), page.windowFrame?.contains(p) == true else { return nil }
            return hands.hitTest(running, page, p)
        }
        let first = probe(page)
        var (report, hit) = decideAt(page, ask, probe: first?.0, front: hands.isFront(running))
        guard ask.fire, hit != nil else { return out(report) }
        if let quiet = ask.quietFor, hands.idle() < quiet {
            report.ok = false; report.exit = Exit.userActive.rawValue; report.reason = "user_active"; report.pressed = false
            return out(report)
        }
        guard hands.spend(ask.key) else {
            report.ok = false; report.exit = Exit.pageChanged.rawValue; report.reason = "token_used"; report.pressed = false
            return out(report)
        }
        func stopped(_ reason: String) -> Int32 {
            report.ok = false; report.exit = Exit.pageChanged.rawValue; report.reason = reason; report.pressed = false
            return out(report)
        }
        // Hit-test once more past the spend: the same control must still be at the point, and its press is the one used.
        guard let again = probe(page), case .hit(let now) = again.0,
              atHitToken(now, key: ask.key) == report.hit_token, now.enabled,
              let press = again.1 else { return stopped("control_changed") }
        if let quiet = ask.quietFor, hands.idle() < quiet { return stopped("user_active_after_spend") }
        guard press() else { return stopped("control_changed") }
        report.pressed = true
        browser.wait(0.5)
        if let after = read(running, first: false) {
            let look = probe(after)?.0
            var nowHit: String?
            if case .hit(let e) = look { nowHit = atHitToken(e, key: ask.key) }
            report.changed = atPageToken(after, key: ask.key) != report.page_token || nowHit != report.hit_token
        }
        return out(report)
    }
}

/// `--click-at`'s hit-test: the topmost element at a point, system-wide (what a click there would meet), which must
/// be the app's and in the window that was read; then the first pressable element up from it, as `LivePress` climbs.
enum LiveHit {
    static func probe(_ app: NSRunningApplication, _ page: PageSnapshot, _ p: CGPoint) -> (HeadlessClick.Probe, (() -> Bool)?) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success, var el = found else {
            return (.nothing, nil)
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, pid == app.processIdentifier else { return (.otherWindow, nil) }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        if let window = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute),
           let its = AX.element(el, kAXWindowAttribute), !CFEqual(window, its) {
            return (.otherWindow, nil)
        }
        for _ in 0..<LivePress.climb {
            if LivePress.actions(el).contains(kAXPressAction) {
                let node = AXPageNode(element: el)
                let role = node.string(kAXRoleAttribute) ?? ""
                let e = PageWalk.element(node, role: role, document: 0, visibleArea: page.windowFrame)
                    ?? PageElement(kind: "control", role: role,
                                   label: [node.string(kAXTitleAttribute), node.string(kAXDescriptionAttribute)]
                                       .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                                       .map { String($0.prefix(200)) },
                                   frame: node.frame, visible: true, enabled: node.flag(kAXEnabledAttribute) ?? true,
                                   document: 0, subrole: node.string(kAXSubroleAttribute))
                let target = el
                return (.hit(e), { AXUIElementPerformAction(target, kAXPressAction as CFString) == .success })
            }
            guard let parent = AX.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        return (.notPressable, nil)
    }
}

/// Keys of tokens `--fire` has pressed under, kept as one-way hashes, owner-only, for a week. Spending is one
/// read-modify-write under an exclusive flock on a sibling lock file, and a file that exists but can't be read or
/// decoded refuses (fail closed) rather than counting as "nothing used".
enum UsedTokens {
    static var file: URL { Config.dir.appendingPathComponent("click-used.json") }

    static func spend(_ key: String, at file: URL = UsedTokens.file, now: Date = Date()) -> Bool {
        let id = HeadlessClick.mac(key, "used")
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockPath = file.appendingPathExtension("lock").path
        let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return false }
        defer { flock(fd, LOCK_UN) }
        var used: [String: Double] = [:]
        if fm.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file),
                  let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else { return false }
            used = decoded
        }
        used = used.filter { now.timeIntervalSince1970 - $0.value < 7 * 86_400 }
        guard used[id] == nil else { return false }
        used[id] = now.timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(used) else { return false }
        let tmp = file.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, file.path) == 0
        else { try? fm.removeItem(at: tmp); return false }
        return true
    }
}

/// The one press: re-find the element at the hit's centre through Accessibility (no click there), climb to the
/// pressable control, check it is still the same control and enabled, then AXPress it.
enum LivePress {
    static func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let list = names as? [String] else { return [] }
        return list
    }

    /// One element on the way up from what is under the hit's centre, as the press checks it.
    struct Seen: Equatable {
        var role: String?
        var title: String?
        var description: String?
        /// Nil when the element doesn't say.
        var enabled: Bool?
        var pressable: Bool
    }

    /// How many elements up from the one under the point the press looks for a pressable control.
    static let climb = 13

    /// Which step of the press stopped it (#331), for the report's `stage`. Codes only: never what was found.
    enum Stage: String, Error, Equatable {
        case noFrame = "no_frame"
        case pointLookupMiss = "point_lookup_miss"
        case noPressable = "no_pressable"
        case roleMismatch = "role_mismatch"
        case nameMismatch = "name_mismatch"
        case disabled
        case axpressError = "axpress_error"
    }

    enum RoleIssue: String, Codable { case unavailable, differing }
    enum PressSource: String, Codable { case direct, ancestor }

    struct RoleMismatch {
        let issue: RoleIssue
        let source: PressSource
    }

    /// What re-finding the control gave: its AXPress (returning the AXError, 0 on success), or the stage that
    /// stopped it with the AXError of that call when there was one.
    enum Resolved {
        case press(() -> Int32)
        case failed(Stage, Int32?, RoleMismatch? = nil)

        /// A press that only says whether it worked (stand-ins): false is kAXErrorFailure.
        static func pressing(_ press: @escaping () -> Bool) -> Resolved {
            .press { press() ? AXError.success.rawValue : AXError.failure.rawValue }
        }
    }

    private struct Refusal: Error {
        let stage: Stage
        var mismatch: RoleMismatch?
    }

    /// Pure: of the chain from the element under the hit's centre up through its ancestors, the index of the control
    /// to press, or the stage that rules it out: the first pressable element within `climb`, and only when its role
    /// and name (title, else description) are the hit's and it isn't disabled. A window that moved, or another
    /// control now at that point, fails here and is never pressed ("control_changed").
    private static func inspect(_ chain: [Seen], for hit: PageElement) -> Result<Int, Refusal> {
        guard let i = chain.prefix(climb).firstIndex(where: \.pressable) else { return .failure(Refusal(stage: .noPressable)) }
        let el = chain[i]
        guard el.role == hit.role else {
            let mismatch = RoleMismatch(issue: el.role == nil ? .unavailable : .differing,
                                        source: i == 0 ? .direct : .ancestor)
            return .failure(Refusal(stage: .roleMismatch, mismatch: mismatch))
        }
        let label = [el.title, el.description].compactMap { $0 }.first { !$0.isEmpty }
        guard NoteAnchor.norm(label) == NoteAnchor.norm(hit.label) else { return .failure(Refusal(stage: .nameMismatch)) }
        guard el.enabled != false else { return .failure(Refusal(stage: .disabled)) }
        return .success(i)
    }

    static func check(_ chain: [Seen], for hit: PageElement) -> Result<Int, Stage> {
        inspect(chain, for: hit).mapError(\.stage)
    }

    /// `check`'s index, or nil when the control must not be pressed.
    static func pick(_ chain: [Seen], for hit: PageElement) -> Int? { try? check(chain, for: hit).get() }

    static func resolve(_ app: NSRunningApplication, _ hit: PageElement) -> Resolved {
        guard let frame = hit.frame else { return .failed(.noFrame, nil) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var found: AXUIElement?
        let lookup = AXUIElementCopyElementAtPosition(axApp, Float(frame.midX), Float(frame.midY), &found)
        guard lookup == .success, var el = found else { return .failed(.pointLookupMiss, lookup.rawValue) }
        var chain: [Seen] = [], elements: [AXUIElement] = []
        while chain.count < climb {
            let pressable = actions(el).contains(kAXPressAction)
            var enabled: CFTypeRef?
            let known = AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &enabled) == .success
            chain.append(Seen(role: AX.string(el, kAXRoleAttribute), title: AX.string(el, kAXTitleAttribute),
                              description: AX.string(el, kAXDescriptionAttribute), enabled: known ? enabled as? Bool : nil,
                              pressable: pressable))
            elements.append(el)
            if pressable { break }
            guard let parent = AX.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        return resolveCandidate(chain, for: hit) { i in
            let target = elements[i]
            return { AXUIElementPerformAction(target, kAXPressAction as CFString).rawValue }
        }
    }

    static func resolveCandidate(_ chain: [Seen], for hit: PageElement, makePress: (Int) -> () -> Int32) -> Resolved {
        switch inspect(chain, for: hit) {
        case .failure(let refusal): return .failed(refusal.stage, nil, refusal.mismatch)
        case .success(let i): return .press(makePress(i))
        }
    }
}
