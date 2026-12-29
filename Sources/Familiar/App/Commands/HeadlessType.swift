import AppKit
import ApplicationServices
import Foundation

// MARK: - --type (#278 PR 2)

/// `--type TEXT --into NAME [--role R] [--app BUNDLE] --json --token T --prepare [--submit]` and
/// `--type TEXT --into NAME ... --json --token T --fire --expect PAGE,HIT [--submit --named-approval NAME]
/// [--require-front] [--quiet-for SECONDS]`: set the whole value of exactly one named field (replace, never append) through
/// Accessibility, at most once, then read it back and compare. No keystrokes type the text, nothing is activated and the
/// app need not be in front. `--submit` then posts Return once to the app, a confirm-class action like a Send button:
/// it needs `--named-approval` equal to the field's name, checked before anything is typed.
///
/// The field is found as `--click` finds a control (exact name, exactly one, visible, enabled) and must be a text
/// field, text area, search field or combo box (else exit 8 "not_a_field"). A password field, or one whose name looks
/// like a secret, is forbidden (exit 7) by `IrreversibleGuard.classifyType`. The text is never echoed: the report
/// carries `typed_chars` (Unicode scalars), `had_value` (the field wasn't empty before) and, with `--submit`,
/// `submitted` (Return posted; not proof anything was sent).
///
/// Its hit token is a click's under its own prefix, so a click's tokens never fire a type. `--quiet-for` is checked
/// before the spend (exit 10, token unspent), after re-finding the field (exit 6 "user_active_after_spend", nothing
/// typed) and, with `--submit`, once more just before Return (exit 6 "user_active_before_submit": typed, not submitted).
extension HeadlessClick {
    /// The field, found again live: whether it held anything, and the three things `--type` does to it.
    struct LiveField {
        /// The field wasn't empty before the type. Only this boolean leaves; never what was in it.
        var hadValue: Bool
        /// Focus the field, set its whole value to the text, read it back; `matched` only when it reads back exactly.
        var set: (String) -> LiveType.ReadBack
        /// The app's focused element is still this field, and it still isn't a password field.
        var focused: () -> Bool
        /// Post Return (key down and up) to the app's process.
        var submit: () -> Bool
    }

    /// The roles `--into` can name: what a person types into.
    static func isField(_ e: PageElement) -> Bool { PageWalk.editable.contains(e.role) }

    /// What `classifyType` is told: a password field by subrole or kind, or a field named like a secret (the same
    /// names whose values the page read already withholds).
    static func isSecureField(_ e: PageElement) -> Bool {
        AX.isPasswordField(role: e.role, subrole: e.subrole) || e.kind == "password field" || SecretWords.looksSecret(e.label)
    }

    static func typeGuard(_ e: PageElement) -> IrreversibleGuard.Classification {
        IrreversibleGuard.classifyType(into: IrreversibleGuard.ElementInfo(
            role: e.role, subrole: e.subrole, title: e.label, description: nil, domID: e.domID, value: nil,
            isSecure: isSecureField(e)))
    }

    /// A click's hit token under the type's own prefix: a named click's tokens never fire a type, nor the reverse.
    static func typeHitToken(_ e: PageElement, key: String, roleOnly: Bool = false) -> String {
        mac(key, (roleOnly ? "type-hit|role-only|count=1|" : "type-hit|") + hitToken(e, key: key))
    }

    /// `--type --role R` with no `--into` (#287): the one unnamed field of role R.
    static func roleOnly(_ ask: Ask) -> Bool { ask.name.isEmpty && NoteAnchor.norm(ask.role) != nil }

    /// Everything `--type --prepare` reports, and for `--fire` whether it may type: the report so far and the one field
    /// (nil when it must not). Pure.
    static func decideType(_ page: PageSnapshot, _ ask: Ask, front: Bool) -> (Report, PageElement?) {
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
        if ask.fire, page.window != nil, page.windowMoved { return refuse(Exit.pageChanged.rawValue, "window_moved") }
        var roleHits: [PageElement] = []
        if roleOnly(ask) {
            // #287: no --into. Every element of the role across the whole read counts, named or not, on screen or not;
            // only exactly one, unnamed, is typed into. Never the first of several.
            let all = page.elements.filter { HeadlessRead.roleFits(ask.role, $0) }
            let fields = all.filter(isField)
            let of = fields.isEmpty ? all : fields
            roleHits = of
            report.find = HeadlessRead.Found(
                name: "", role: ask.role, match: of.isEmpty ? "none" : "exact", count: of.count, unique: of.count == 1,
                visible: of.filter(\.visible).count,
                hits: of.map { e in HeadlessRead.Hit(role: e.role, kind: e.kind, label: e.label, visible: e.visible,
                                                     enabled: e.enabled,
                                                     frame: e.frame.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }) })
            if page.truncated || page.loading { return refuse(HeadlessRead.Exit.partial.rawValue, "partial") }
            if fields.isEmpty, !all.isEmpty {
                return refuse(ask.fire ? Exit.pageChanged.rawValue : Exit.notUniqueOrNotExact.rawValue,
                              ask.fire ? "control_changed" : "not_a_field")
            }
            if of.isEmpty {
                return refuse(ask.fire ? Exit.pageChanged.rawValue : HeadlessRead.Exit.notFound.rawValue,
                              ask.fire ? "control_changed" : "not_found")
            }
            if of.count > 1 {
                return refuse(ask.fire ? Exit.pageChanged.rawValue : Exit.notUniqueOrNotExact.rawValue,
                              ask.fire ? "control_changed" : "not_unique")
            }
            if isField(of[0]), NoteAnchor.norm(of[0].label) != nil {
                if ask.fire { return refuse(Exit.pageChanged.rawValue, "control_changed") }
                report.error = "That field has a name: use --into NAME."
                return refuse(Exit.notUniqueOrNotExact.rawValue, "named_field")
            }
        }
        var hits = roleOnly(ask) ? roleHits : exact(ask.name, role: ask.role, in: page)
        if !roleOnly(ask) {
            let found = HeadlessRead.find(ask.name, role: ask.role, in: page)
            report.find = found.match == "exact" ? found
                : HeadlessRead.Found(name: ask.name, role: ask.role, match: found.match, count: found.count,
                                     unique: found.unique, visible: found.visible, hits: [])
            // #287: a web field's `<label>` is an exact hit of its own beside the field. Only fields are counted, so
            // "Password" finds the one field; two fields of the name are still not unique. `report.find` keeps every hit.
            let fields = hits.filter(isField)
            if fields.isEmpty, !hits.isEmpty { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_a_field") }
            hits = fields
        }
        if hits.isEmpty {
            if report.find?.match == "alike" { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_exact") }
            return refuse((page.loading || page.truncated ? HeadlessRead.Exit.partial : HeadlessRead.Exit.notFound).rawValue,
                          "not_found")
        }
        if hits.count > 1 { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_unique") }
        let hit = hits[0]
        if !hit.visible { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_visible") }
        if !hit.enabled { return refuse(Exit.notUniqueOrNotExact.rawValue, "disabled") }
        if !isField(hit) { return refuse(Exit.notUniqueOrNotExact.rawValue, "not_a_field") }
        if case .forbidden = typeGuard(hit) {
            report.guard = "forbidden"
            return refuse(Exit.guardRefused.rawValue, "guard_forbidden")
        }
        let hitToken = typeHitToken(hit, key: ask.key, roleOnly: roleOnly(ask))
        report.page_token = pageToken
        report.hit_token = hitToken
        if page.sheet != nil {
            return refuse(ask.fire ? Exit.pageChanged.rawValue : Exit.guardRefused.rawValue, "sheet_open")
        }
        report.guard = ask.submit ? "confirm" : "safe"
        guard ask.fire else {
            report.ok = true
            return (report, nil)
        }
        if let expect = ask.expect, expect.hit != hitToken { return refuse(Exit.pageChanged.rawValue, "control_changed") }
        if ask.submit,
           NoteAnchor.norm(ask.namedApproval) == nil || NoteAnchor.norm(ask.namedApproval) != NoteAnchor.norm(hit.label) {
            return refuse(Exit.guardRefused.rawValue, "guard_confirm")
        }
        if ask.requireFront && !front { return refuse(Exit.notFront.rawValue, "not_front") }
        report.ok = true
        return (report, hit)
    }

    // MARK: Arguments

    static func askType(_ args: [String]) -> Result<Ask, Usage> {
        let v = HeadlessRead.value
        let text = v("--type", args), into = v("--into", args), role = v("--role", args), token = v("--token", args)
        let app = v("--app", args), expect = v("--expect", args), named = v("--named-approval", args)
        let quiet = v("--quiet-for", args)
        for case .some(nil) in [text, into, role, token, app, expect, named, quiet] {
            return .failure(Usage(message: "A flag is missing its value (text starting with -- can't be typed)."))
        }
        if args.contains("--click") || args.contains("--click-at") {
            return .failure(Usage(message: "Give one of --click, --click-at and --type."))
        }
        guard let text = text ?? nil, !text.isEmpty else { return .failure(Usage(message: "--type needs the text to type.")) }
        let name: String
        if let into {
            guard let into, NoteAnchor.norm(into) != nil else {
                return .failure(Usage(message: "--type needs --into NAME: the field's exact name."))
            }
            name = into
        } else {
            guard NoteAnchor.norm(role ?? nil) != nil else {
                return .failure(Usage(message: "--type needs --into NAME, or --role R for the one unnamed field of that role."))
            }
            name = ""
        }
        guard !args.contains("--resolve-check") else { return .failure(Usage(message: resolveCheckNamedOnly)) }
        let prepare = args.contains("--prepare"), fire = args.contains("--fire")
        guard prepare != fire else { return .failure(Usage(message: "Give exactly one of --prepare and --fire.")) }
        guard args.contains("--json") else { return .failure(Usage(message: "--type speaks JSON only: add --json.")) }
        guard let key = token ?? nil, isToken(key) else { return .failure(Usage(message: "--token takes 64 lowercase hex characters.")) }
        var ask = Ask(name: name, role: role ?? nil, key: key, fire: fire, namedApproval: named ?? nil,
                      requireFront: args.contains("--require-front"))
        ask.text = text
        ask.submit = args.contains("--submit")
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

    static func runType(_ args: [String], hands: Hands = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        let browser = hands.browser
        defer { browser.settle() }
        var bound: pid_t?
        func out(_ report: Report) -> Int32 {
            var report = report
            if report.pid == nil { report.pid = bound }
            say(json(report)); return report.exit
        }
        let ask: Ask
        switch askType(args) {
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
        let page: PageSnapshot?
        let running: NSRunningApplication?
        switch HeadlessRead.bind(app: app, pid: pid, browser: browser) {
        case .refused(let r): return out(refusal(r))
        case .copy(let copy, let pid): running = copy; if app != nil { bound = pid }
        }
        if let running { page = native ? browser.readWindow(running) : ReadPageCommand.read(running, with: browser) } else { page = nil }
        guard let running, let page else {
            if native {
                return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue,
                                  error: "No window of that app answered Accessibility.", reason: "no_app_window"))
            }
            return out(Report(ok: false, exit: HeadlessRead.Exit.noWindow.rawValue, error: "No browser window with a page was found."))
        }
        var (report, hit) = decideType(page, ask, front: hands.isFront(running))
        guard ask.fire, let hit, let text = ask.text else { return out(report) }
        func stop(_ exit: Exit, _ reason: String) -> Int32 {
            report.ok = false; report.exit = exit.rawValue; report.reason = reason
            if report.typed == nil { report.typed = false }
            if ask.submit { report.submitted = false }
            return out(report)
        }
        if let quiet = ask.quietFor, hands.idle() < quiet { return stop(.userActive, "user_active") }
        guard hands.spend(ask.key) else { return stop(.pageChanged, "token_used") }
        guard let field = hands.field(running, hit) else { return stop(.pageChanged, "control_changed") }
        if let quiet = ask.quietFor, hands.idle() < quiet { return stop(.pageChanged, "user_active_after_spend") }
        report.had_value = field.hadValue
        let readBack = field.set(text)
        if readBack.first != nil {
            report.readback_first = readBack.first
            report.readback_polls = readBack.polls
            report.readback_ms = readBack.waitedMs
        }
        guard readBack.matched else { return stop(.pageChanged, "value_not_set") }
        report.typed = true
        report.typed_chars = text.unicodeScalars.count
        if ask.submit {
            // Last mile: the person, then the focus, just before Return.
            if let quiet = ask.quietFor, hands.idle() < quiet { return stop(.pageChanged, "user_active_before_submit") }
            guard field.focused() else { return stop(.pageChanged, "focus_moved") }
            guard field.submit() else { return stop(.pageChanged, "not_submitted") }
            report.submitted = true
        }
        report.ok = true
        return out(report)
    }
}

/// The one type: re-find the field at the hit's centre through Accessibility, climb to the editable element, check it is
/// still the same, settable, enabled field and not a password field, then set its value and read it back.
enum LiveType {
    /// One element on the way up from what is under the hit's centre, as the type checks it.
    struct Seen: Equatable {
        var role: String?
        var subrole: String?
        var title: String?
        var description: String?
        var placeholder: String?
        /// Nil when the element doesn't say.
        var enabled: Bool?
        /// Its value can be set through Accessibility.
        var settable: Bool
    }

    /// Pure: of the chain from the element under the hit's centre up through its ancestors, the index of the field to
    /// type into, or nil when it must not be typed into: the first editable element within `LivePress.climb`, and only
    /// when its role and name (title, else description, else placeholder, as the page read names it) are the hit's,
    /// it isn't a password field, isn't disabled and its value is settable.
    static func pick(_ chain: [Seen], for hit: PageElement) -> Int? {
        guard let i = chain.prefix(LivePress.climb).firstIndex(where: { $0.role.map(PageWalk.editable.contains) == true })
        else { return nil }
        let el = chain[i]
        guard el.role == hit.role, !AX.isPasswordField(role: el.role, subrole: el.subrole), el.enabled != false, el.settable else { return nil }
        let label = [el.title, el.description, el.placeholder]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard NoteAnchor.norm(label) == NoteAnchor.norm(hit.label) else { return nil }
        return i
    }

    /// The value read back is exactly the text, compared in UTF-16 (as Accessibility counts), with no normalisation.
    static func matches(_ actual: String?, _ expected: String) -> Bool {
        guard let actual else { return false }
        return actual.utf16.elementsEqual(expected.utf16)
    }

    /// How long a read-back may wait for the field's Accessibility value to catch up, and how often it looks.
    static let readBackFor: TimeInterval = 1.0
    static let readBackEvery: TimeInterval = 0.05

    /// What the read-back saw, for profiling (debug-level report fields, never the text): whether the first read
    /// already matched, how many later reads it took and how long it waited. `first` is nil when the value couldn't
    /// even be set, so nothing was read back.
    struct ReadBack: Equatable {
        var matched: Bool
        var first: Bool?
        var polls: Int = 0
        var waitedMs: Int = 0
        static let refused = ReadBack(matched: false, first: nil)
    }

    /// The read-back: the value matches now, or within `readBackFor`, looking every `readBackEvery`. A browser takes
    /// the value at once (the page's own input handler sees it) but its Accessibility value catches up a moment later,
    /// so one immediate read said value_not_set although the text was typed (#291). A field that matches
    /// at once never waits; one that still doesn't match at the cap is not set.
    static func settles(_ expected: String, read: () -> String?, wait: (TimeInterval) -> Void,
                        now: () -> TimeInterval = Timing.now) -> ReadBack {
        if matches(read(), expected) { return ReadBack(matched: true, first: true) }
        // Whole polls, not a sum of 0.05 s steps: a float sum drifts and blurs the cap by one poll.
        let cap = Int((readBackFor / readBackEvery).rounded())
        // Measured from the end of the first read to the end of the last: the waits and the later reads (0.10.42; until
        // then it was polls x 50 ms, which left out the reads and any oversleep).
        let start = now()
        func ms() -> Int { Timing.ms(now() - start) }
        var polls = 0
        while polls < cap {
            wait(readBackEvery)
            polls += 1
            if matches(read(), expected) { return ReadBack(matched: true, first: false, polls: polls, waitedMs: ms()) }
        }
        return ReadBack(matched: false, first: false, polls: polls, waitedMs: ms())
    }

    static func resolve(_ app: NSRunningApplication, _ hit: PageElement) -> HeadlessClick.LiveField? {
        guard let frame = hit.frame else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(axApp, Float(frame.midX), Float(frame.midY), &found) == .success,
              var el = found else { return nil }
        var chain: [Seen] = [], elements: [AXUIElement] = []
        while chain.count < LivePress.climb {
            let role = AX.string(el, kAXRoleAttribute)
            var enabled: CFTypeRef?
            let known = AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &enabled) == .success
            var settable = DarwinBoolean(false)
            let canSet = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            chain.append(Seen(role: role, subrole: AX.string(el, kAXSubroleAttribute), title: AX.string(el, kAXTitleAttribute),
                              description: AX.string(el, kAXDescriptionAttribute),
                              placeholder: AX.string(el, kAXPlaceholderValueAttribute),
                              enabled: known ? enabled as? Bool : nil, settable: canSet))
            elements.append(el)
            if role.map(PageWalk.editable.contains) == true { break }
            guard let parent = AX.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        guard let i = pick(chain, for: hit) else { return nil }
        let target = elements[i]
        let pid = app.processIdentifier
        let hadValue = !(AX.string(target, kAXValueAttribute) ?? "").isEmpty
        return HeadlessClick.LiveField(
            hadValue: hadValue,
            set: { text in
                AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                guard AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, text as CFString) == .success
                else { return .refused }
                return settles(text, read: { AX.string(target, kAXValueAttribute) },
                               wait: { Thread.sleep(forTimeInterval: $0) })
            },
            focused: {
                guard let now = AX.element(axApp, kAXFocusedUIElementAttribute), CFEqual(now, target) else { return false }
                return !AX.isPasswordField(target)
            },
            submit: { postReturn(to: pid) })
    }

    /// Return: virtual key 36.
    static func postReturn(to pid: pid_t) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else { return false }
        #if DEBUG
        RealInputCheck.beforeSending("LiveType.postReturn")
        #endif
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
