import AppKit
import ApplicationServices
import Foundation

/// `--ensure baseline --profile zoom --json` and
/// `--ensure muted|unmuted|left --profile zoom --json --token T (--baseline B | --bind B) [--number-stdin] [--deadline SECONDS]`
/// (0.10.43): one meeting control brought to a known state in one call, said done only when the new state was read
/// back in the same meeting window. At most one press per call (`left`: "Leave", then its confirm step "Leave meeting"
/// in the same call), under the token's one-use rule like `--click`. Nothing is retried.
///
/// Which meeting: `--ensure baseline`, run before the caller launches Zoom, measures that no Zoom copy has a meeting
/// window and returns a baseline token. The first call accepts only a meeting window that is new against that baseline
/// and appeared within `baselineFresh` seconds of it; it returns a bind token, which later calls pass instead. Both
/// tokens are HMAC-SHA256 under a key Noteling keeps to itself (`EnsureKey`), never the caller's T, so a caller can't
/// make one. The bind covers the pid, its start time, the window's CGWindowID and its AX role, subrole and identifier;
/// never the title, which Zoom changes. A changed id is exit 11: Zoom may give the meeting window a new id on full
/// screen or a view switch (unverified), which then fails safe as binding_lost.
///
/// The meeting number, when given, comes on stdin, is compared as digits only, and never appears in the report, a
/// token or a log. Exits: HeadlessRead's 0-5 and HeadlessClick's 6-8, plus 11 binding_lost, 12 ambiguous,
/// 13 unknown_outcome (pressed, no positive readback by the deadline; never success), 14 number_mismatch.
///
/// UNVERIFIED: every Zoom label below, the meeting-window marks, the "Meeting ID" text and the "left" signal are
/// assumptions until a consented live probe. No release says this works on Zoom before one.
enum HeadlessEnsure {
    enum Exit: Int32 { case bindingLost = 11, ambiguous = 12, unknownOutcome = 13, numberMismatch = 14 }

    /// How long after a baseline the first call may still bind a new meeting window.
    static let baselineFresh: TimeInterval = 180

    enum State: String { case muted, unmuted, left }

    /// The Zoom profile (labels unverified).
    enum Zoom {
        static let bundle = "us.zoom.xos"
        static let mute = "mute audio"
        static let unmute = "unmute audio"
        static let leave = "leave"
        static let leaveConfirm = "leave meeting"
        /// A window holding any of these is a meeting window.
        static let marks: Set<String> = [mute, unmute, leave, leaveConfirm, "end meeting for all"]
        static let numberPrefix = "meeting id"
    }

    struct Copy: Equatable { var pid: Int32; var started: Double }

    /// One window of a copy: its window-server id, its AX identity and what is in it.
    struct Window: Equatable {
        var id: UInt32
        var pid: Int32
        var role: String
        var subrole: String?
        var identifier: String?
        var elements: [PageElement]
    }

    struct Report: Codable, Equatable {
        var ok: Bool
        var exit: Int32
        var error: String?
        var reason: String?
        var state_before: String?
        var state_after: String?
        var pressed: Bool?
        /// "verified number" or "token-only".
        var binding: String?
        var bind: String?
        var baseline: String?
    }

    /// What `--ensure` touches, so a test can stand in for each.
    struct Hands {
        var trusted: () -> Bool
        /// The running Zoom copies a person could work in (not background-only).
        var copies: () -> [Copy]
        /// The copy's process is still running, with the same start time.
        var alive: (Copy) -> Bool
        var windows: (Copy) -> [Window]
        /// Re-finds the exact control in that window of that copy and returns just its AXPress; nil when it isn't there.
        var press: (Copy, UInt32, PageElement) -> (() -> Bool)?
        var spend: (String) -> Bool
        /// Noteling's own 64-hex key for baseline and bind tokens.
        var secret: () -> String
        var now: () -> Date
        var wait: (TimeInterval) -> Void

        static let live = Hands(
            trusted: { Permissions.accessibilityGranted },
            copies: { LiveZoom.copies() },
            alive: { LiveZoom.alive($0) },
            windows: { LiveZoom.windows($0) },
            press: { LiveZoom.press($0, $1, $2) },
            spend: { UsedTokens.spend($0) },
            secret: { EnsureKey.hex() ?? "" },
            now: { Date() },
            wait: { Thread.sleep(forTimeInterval: $0) })
    }

    // MARK: - Pure pieces

    /// "End meeting for all" and its like: never pressed by `ensure`, whatever was asked.
    static func denied(_ label: String?) -> Bool {
        let words = Set((label ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        return words.contains("end") && (words.contains("all") || words.contains("meeting"))
    }

    static func controls(_ w: Window, _ label: String) -> [PageElement] {
        w.elements.filter { $0.kind != "text" && $0.visible && NoteAnchor.norm($0.label) == label }
    }

    static func isMeeting(_ w: Window) -> Bool {
        w.elements.contains { $0.kind != "text" && $0.visible && NoteAnchor.norm($0.label).map(Zoom.marks.contains) == true }
    }

    /// Muted or unmuted, read positively: one control for the other state and none for this one.
    static func audio(_ w: Window) -> State? {
        let mute = controls(w, Zoom.mute).count, unmute = controls(w, Zoom.unmute).count
        if unmute == 1 && mute == 0 { return .muted }
        if mute == 1 && unmute == 0 { return .unmuted }
        return nil
    }

    static func digits(_ s: String?) -> String { String((s ?? "").filter(\.isASCII).filter(\.isNumber)) }

    static func shownNumber(_ w: Window) -> String? {
        let found = w.elements.compactMap { e -> String? in
            guard let l = NoteAnchor.norm(e.label), l.hasPrefix(Zoom.numberPrefix) else { return nil }
            let d = digits(l)
            return d.isEmpty ? nil : d
        }
        return Set(found).count == 1 ? found.first : nil
    }

    static func ms(_ t: Double) -> String { String(Int64((t * 1000).rounded())) }

    static func baselineToken(_ at: Date, copies: [Copy], ids: [UInt32], secret: String) -> String {
        let body = ["b1", ms(at.timeIntervalSince1970),
                    copies.map { "\($0.pid)_\(ms($0.started))" }.joined(separator: ","),
                    ids.sorted().map(String.init).joined(separator: ",")].joined(separator: ".")
        return body + "." + HeadlessClick.mac(secret, "ensure-baseline|" + body)
    }

    struct Baseline: Equatable { var at: Double; var ids: Set<UInt32> }

    static func parseBaseline(_ token: String, secret: String) -> Baseline? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == "b1", HeadlessClick.isToken(secret) else { return nil }
        let body = parts[0..<4].joined(separator: ".")
        guard HeadlessClick.mac(secret, "ensure-baseline|" + body) == parts[4], let at = Int64(parts[1]) else { return nil }
        let ids = parts[3].split(separator: ",").compactMap { UInt32($0) }
        return Baseline(at: Double(at) / 1000, ids: Set(ids))
    }

    static func identity(_ w: Window, secret: String) -> String {
        String(HeadlessClick.mac(secret, ["ensure-ident", w.role, w.subrole ?? "", w.identifier ?? ""].joined(separator: "\u{1F}")).prefix(16))
    }

    static func bindToken(_ copy: Copy, _ w: Window, secret: String) -> String {
        let body = ["e1", String(copy.pid), ms(copy.started), String(w.id), identity(w, secret: secret)].joined(separator: ".")
        return body + "." + HeadlessClick.mac(secret, "ensure-bind|" + body)
    }

    struct Bind: Equatable { var pid: Int32; var started: String; var id: UInt32; var identity: String }

    static func parseBind(_ token: String, secret: String) -> Bind? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6, parts[0] == "e1", HeadlessClick.isToken(secret) else { return nil }
        let body = parts[0..<5].joined(separator: ".")
        guard HeadlessClick.mac(secret, "ensure-bind|" + body) == parts[5],
              let pid = Int32(parts[1]), let id = UInt32(parts[3]) else { return nil }
        return Bind(pid: pid, started: parts[2], id: id, identity: parts[4])
    }

    // MARK: - Arguments

    struct Ask: Equatable {
        var baseline = false
        var state: State = .muted
        var key = ""
        var bind: String?
        var baselineToken: String?
        var numberStdin = false
        var deadline: TimeInterval = 2
    }

    static func ask(_ args: [String]) -> Result<Ask, HeadlessClick.Usage> {
        func bad(_ m: String) -> Result<Ask, HeadlessClick.Usage> { .failure(HeadlessClick.Usage(message: m)) }
        if args.contains("--number") { return bad("The meeting number comes on stdin (--number-stdin), never as a flag.") }
        let state = HeadlessRead.value(after: "--ensure", in: args), profile = HeadlessRead.value(after: "--profile", in: args)
        let token = HeadlessRead.value(after: "--token", in: args), bind = HeadlessRead.value(after: "--bind", in: args)
        let base = HeadlessRead.value(after: "--baseline", in: args), deadline = HeadlessRead.value(after: "--deadline", in: args)
        for case .some(nil) in [state, profile, token, bind, base, deadline] { return bad("A flag is missing its value.") }
        guard profile == "zoom" else { return bad("--profile takes zoom.") }
        guard args.contains("--json") else { return bad("--ensure needs --json.") }
        var a = Ask()
        if state == "baseline" { a.baseline = true; return .success(a) }
        guard let s = (state ?? nil).flatMap(State.init(rawValue:)) else { return bad("--ensure takes baseline, muted, unmuted or left.") }
        a.state = s
        guard let key = token ?? nil, HeadlessClick.isToken(key) else { return bad("--token takes 64 lowercase hex characters.") }
        a.key = key
        a.bind = bind ?? nil
        a.baselineToken = base ?? nil
        if a.bind != nil && a.baselineToken != nil { return bad("Give --bind or --baseline, not both.") }
        a.numberStdin = args.contains("--number-stdin")
        a.deadline = s == .left ? 8 : 2
        if let d = deadline ?? nil {
            guard let v = Double(d), v > 0, v <= 30 else { return bad("--deadline takes seconds, more than 0 and at most 30.") }
            a.deadline = v
        }
        return .success(a)
    }

    // MARK: - Running

    static func run(_ args: [String], hands: Hands = .live, stdin: () -> String? = { readLine(strippingNewline: true) },
                    print say: (String) -> Void = { print($0) }) -> Int32 {
        var report = Report(ok: false, exit: 0)
        func out() -> Int32 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            say((try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"exit\":2}")
            return report.exit
        }
        func fail(_ exit: Int32, _ reason: String?, error: String? = nil) -> Int32 {
            report.ok = false; report.exit = exit; report.reason = reason; report.error = error
            return out()
        }
        let ask: Ask
        switch Self.ask(args) {
        case .failure(let usage): return fail(HeadlessRead.Exit.usage.rawValue, nil, error: usage.message)
        case .success(let a): ask = a
        }
        guard hands.trusted() else {
            return fail(HeadlessRead.Exit.noPermission.rawValue, nil, error: "Accessibility permission isn't granted to the app running this.")
        }
        let secret = hands.secret()
        guard HeadlessClick.isToken(secret) else { return fail(HeadlessRead.Exit.usage.rawValue, "no_key", error: "Noteling's ensure key can't be read.") }
        let copies = hands.copies()

        if ask.baseline {
            let all = copies.flatMap { hands.windows($0) }
            if all.contains(where: isMeeting) { return fail(Exit.ambiguous.rawValue, "meeting_open") }
            report.ok = true
            report.baseline = baselineToken(hands.now(), copies: copies, ids: all.map(\.id), secret: secret)
            return out()
        }

        guard !copies.isEmpty else { return fail(HeadlessRead.Exit.noWindow.rawValue, "no_app") }
        guard copies.count == 1, let copy = copies.first else { return fail(Exit.ambiguous.rawValue, "two_copies") }
        let started = hands.now()
        let end = started.addingTimeInterval(ask.deadline)

        // Bind: which meeting window this call is about.
        var wins = hands.windows(copy)
        var meetings = wins.filter(isMeeting)
        let bound: Window
        if let token = ask.bind {
            guard let b = parseBind(token, secret: secret) else { return fail(Exit.bindingLost.rawValue, "binding_invalid") }
            guard b.pid == copy.pid, b.started == ms(copy.started), hands.alive(copy) else { return fail(Exit.bindingLost.rawValue, "pid_changed") }
            guard let w = wins.first(where: { $0.id == b.id }), isMeeting(w) else {
                if ask.state == .left && meetings.isEmpty {
                    report.ok = true; report.pressed = false; report.state_before = "left"; report.state_after = "left"
                    report.bind = token
                    return out()
                }
                return fail(Exit.bindingLost.rawValue, "window_gone")
            }
            guard identity(w, secret: secret) == b.identity else { return fail(Exit.bindingLost.rawValue, "window_changed") }
            guard meetings.count == 1 else { return fail(Exit.bindingLost.rawValue, "competing_window") }
            bound = w
        } else if let token = ask.baselineToken {
            guard let base = parseBaseline(token, secret: secret) else { return fail(Exit.ambiguous.rawValue, "no_baseline") }
            let age = started.timeIntervalSince1970 - base.at
            guard age >= 0, age <= baselineFresh else { return fail(Exit.ambiguous.rawValue, "baseline_stale") }
            guard !meetings.isEmpty else { return fail(HeadlessRead.Exit.noWindow.rawValue, "no_meeting") }
            guard meetings.count == 1, let w = meetings.first else { return fail(Exit.ambiguous.rawValue, "two_meetings") }
            guard !base.ids.contains(w.id) else { return fail(Exit.ambiguous.rawValue, "not_new") }
            bound = w
        } else {
            return fail(Exit.ambiguous.rawValue, "no_baseline")
        }

        if ask.numberStdin {
            let want = digits(stdin())
            guard !want.isEmpty else { return fail(HeadlessRead.Exit.usage.rawValue, nil, error: "--number-stdin read no digits.") }
            guard let shown = shownNumber(bound) else { return fail(Exit.numberMismatch.rawValue, "number_not_shown") }
            guard shown == want else { return fail(Exit.numberMismatch.rawValue, "number_mismatch") }
            report.binding = "verified number"
        } else {
            report.binding = "token-only"
        }
        report.bind = bindToken(copy, bound, secret: secret)
        let before = audio(bound)
        report.state_before = before?.rawValue

        // What to press first.
        let label: String
        switch ask.state {
        case .muted, .unmuted:
            guard let before else { return fail(Exit.ambiguous.rawValue, "state_unknown") }
            if before == ask.state {
                report.ok = true; report.pressed = false; report.state_after = before.rawValue
                return out()
            }
            label = ask.state == .muted ? Zoom.mute : Zoom.unmute
        case .left:
            label = Zoom.leave
        }
        let found = controls(bound, label)
        guard !found.isEmpty else { return fail(HeadlessRead.Exit.notFound.rawValue, "no_control") }
        guard found.count == 1, let control = found.first else { return fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "not_unique") }
        guard control.enabled else { return fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "disabled") }
        guard !denied(control.label) else { return fail(HeadlessClick.Exit.guardRefused.rawValue, "denied") }

        report.pressed = false
        guard hands.spend(ask.key) else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "token_used") }

        // Continuity, again, just before the press.
        func continuous() -> Window? {
            guard hands.alive(copy), hands.copies() == [copy] else { return nil }
            wins = hands.windows(copy)
            meetings = wins.filter(isMeeting)
            guard meetings.count == 1, let w = meetings.first, w.id == bound.id,
                  identity(w, secret: secret) == identity(bound, secret: secret) else { return nil }
            return w
        }
        guard let now = continuous(), controls(now, label).count == 1 else { return fail(Exit.bindingLost.rawValue, "binding_lost") }
        guard hands.now() < end else { return fail(Exit.unknownOutcome.rawValue, "deadline") }
        guard let press = hands.press(copy, bound.id, control), press() else {
            return fail(HeadlessClick.Exit.pageChanged.rawValue, "control_changed")
        }
        report.pressed = true

        // Readback until the deadline; never pressed again except the confirm step of `left`.
        var confirmed = false
        while hands.now() < end {
            hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
            switch ask.state {
            case .muted, .unmuted:
                if let w = hands.windows(copy).first(where: { $0.id == bound.id }), audio(w) == ask.state {
                    report.ok = true; report.exit = 0; report.state_after = ask.state.rawValue
                    return out()
                }
            case .left:
                guard hands.alive(copy) else { return fail(Exit.unknownOutcome.rawValue, "app_gone") }
                let nowWins = hands.windows(copy)
                let w = nowWins.first { $0.id == bound.id && isMeeting($0) }
                if w == nil && !nowWins.contains(where: isMeeting) {
                    report.ok = true; report.exit = 0; report.state_after = State.left.rawValue
                    return out()
                }
                if !confirmed, let w, hands.now() < end {
                    let step = controls(w, Zoom.leaveConfirm)
                    if step.count == 1, let c = step.first, c.enabled, !denied(c.label),
                       let press = hands.press(copy, bound.id, c) {
                        confirmed = true
                        _ = press()
                    }
                }
            }
        }
        return fail(Exit.unknownOutcome.rawValue, ask.state == .left ? "no_left_signal" : "no_readback")
    }
}

/// Noteling's own key for `--ensure` baseline and bind tokens: 32 random bytes, owner-only, made on first use.
enum EnsureKey {
    static var file: URL { Config.dir.appendingPathComponent("ensure-key") }

    static func hex(at file: URL = EnsureKey.file) -> String? {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: file), let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           HeadlessClick.isToken(s) { return s }
        guard !fm.fileExists(atPath: file.path) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let s = bytes.map { String(format: "%02x", $0) }.joined()
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = file.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: Data(s.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        // link(2) fails if another call made the key first; then read theirs.
        if link(tmp.path, file.path) != 0 { try? fm.removeItem(at: tmp); return hex(at: file) }
        try? fm.removeItem(at: tmp)
        return s
    }
}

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
        NSRunningApplication.runningApplications(withBundleIdentifier: HeadlessEnsure.Zoom.bundle)
            .filter { $0.activationPolicy != .prohibited && !$0.isTerminated }
            .compactMap { app in startTime(app.processIdentifier).map { HeadlessEnsure.Copy(pid: app.processIdentifier, started: $0) } }
    }

    static func alive(_ copy: HeadlessEnsure.Copy) -> Bool {
        kill(copy.pid, 0) == 0 && startTime(copy.pid).map { HeadlessEnsure.ms($0) == HeadlessEnsure.ms(copy.started) } == true
    }

    private static func axWindows(_ pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success,
              let list = v as? [AXUIElement] else { return [] }
        return list
    }

    private static func cgWindows(_ pid: pid_t) -> [(id: UInt32, bounds: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0 == 0,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return (id, bounds)
        }
    }

    /// The one window-server window with this frame (within 2 points); nil when none or more than one fits.
    static func windowID(_ frame: CGRect?, in cg: [(id: UInt32, bounds: CGRect)]) -> UInt32? {
        guard let frame else { return nil }
        let fits = cg.filter { abs($0.bounds.minX - frame.minX) <= 2 && abs($0.bounds.minY - frame.minY) <= 2
            && abs($0.bounds.width - frame.width) <= 2 && abs($0.bounds.height - frame.height) <= 2 }
        return fits.count == 1 ? fits[0].id : nil
    }

    static func windows(_ copy: HeadlessEnsure.Copy) -> [HeadlessEnsure.Window] {
        let cg = cgWindows(copy.pid)
        return axWindows(copy.pid).compactMap { window in
            let node = AXPageNode(element: window)
            guard let id = windowID(node.frame, in: cg) else { return nil }
            let held = PageWalk.whileStill(frame: { node.frame }) { viewport in
                PageWalk.readWindow(window: node, viewport: viewport, budget: PageWalk.Budget())
            }
            guard let result = held.result else { return nil }
            return HeadlessEnsure.Window(id: id, pid: copy.pid, role: AX.string(window, kAXRoleAttribute) ?? "",
                                         subrole: AX.string(window, kAXSubroleAttribute),
                                         identifier: AX.string(window, kAXIdentifierAttribute), elements: result.elements)
        }
    }

    /// Walks that window for exactly one enabled control named `element`'s label and returns its AXPress.
    static func press(_ copy: HeadlessEnsure.Copy, _ windowID: UInt32, _ element: PageElement) -> (() -> Bool)? {
        guard let want = NoteAnchor.norm(element.label) else { return nil }
        let cg = cgWindows(copy.pid)
        guard let window = axWindows(copy.pid).first(where: { self.windowID(AXPageNode(element: $0).frame, in: cg) == windowID }) else { return nil }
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
