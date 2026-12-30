import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

/// `--ensure baseline --profile zoom --json` and
/// `--ensure muted|unmuted|left|audio_joined --profile zoom --json --token T --baseline B [--number-stdin] [--deadline SECONDS]`
/// and `--ensure audio --profile zoom --json --baseline B` (read only, 0.10.44, #302)
/// and `--ensure video --profile zoom --json --baseline B` (read only, #410)
/// (0.10.43): one meeting control brought to a known state in one call, said done only when the new state was read
/// back in the same meeting window. At most one press per call (`left`: "Leave", then its confirm step "Leave meeting"
/// in the same call), under the token's one-use rule like `--click`. Nothing is retried.
///
/// Which meeting: `--ensure baseline`, run before the caller launches Zoom, measures that no Zoom copy has a meeting
/// window and returns a baseline token B, the only token any call prints. B is HMAC-SHA256 under a key Noteling keeps
/// to itself (`EnsureKey`), never the caller's T, so a caller can't make one. Every later call passes the same B.
/// Noteling keeps what B is bound to in its own binding file (`EnsureBindings`, keyed by an HMAC of B, never B): the
/// first call accepts only a meeting window that is new against the baseline and appeared within `baselineFresh`
/// seconds of it, and records the pid, its start time, the window's CGWindowID and its AX role, subrole and
/// identifier; never the title, which Zoom changes. Later calls check that record, with no time limit. A changed id is
/// exit 11: Zoom may give the meeting window a new id on full screen or a view switch (unverified), which then fails
/// safe as binding_lost. A confirmed `left` marks the record left, and any later call with that B is exit 11.
///
/// Once the bound window is resolved, every report names it by numbers only: `pid`, `pid_started` (ms, as the
/// binding stores it) and `window_id`, on success and on any refusal after that point, never before it.
/// Two `ok: true` reports also come without them: the F2 joined read on `audio` (the bound window lost its toolbar
/// labels) and the already-left `left`. Absent fields therefore don't mean a refusal.
///
/// The meeting number, when given, comes on stdin, is compared as digits only, and never appears in the report, a
/// token or a log. Exits: HeadlessRead's 0-5 and HeadlessClick's 6-8, plus 11 binding_lost, 12 ambiguous,
/// 13 unknown_outcome (pressed, no positive readback by the deadline; never success), 14 number_mismatch,
/// 20 ensure_busy (another acting call holds the act lock; nothing was read, pressed, spent or bound),
/// 21 mic_only_refused (`--mic-only`, Quill 12-17 M1-M6: the strict mic press couldn't be made safely; reason is one of
/// not_bound, binding_left, preflight, not_recognized, deadline_before_press; nothing was pressed).
///
/// `--mic-only` (only with `--ensure muted|unmuted`): the one press is the asked mic control on the same verified
/// session. No first bind, never the generic loop, never a join; the deadline counts from the call's start.
///
/// UNVERIFIED: every Zoom label below, the meeting-window marks, the "Meeting ID" text and the "left" signal are
/// assumptions until a consented live probe. No release says this works on Zoom before one.
enum HeadlessEnsure {
    // MARK: - Running

    /// Whether this call may press anything: every state but `baseline` and the read-only `audio` and `video`.
    static func acts(_ ask: Ask) -> Bool { ask.recover || (!ask.baseline && !ask.state.readOnly) }

    static func run(_ args: [String], hands: Hands = .live, stdin: () -> String? = { readLine(strippingNewline: true) },
                    print say: (String) -> Void = { print($0) }) -> Int32 {
        let callStart = hands.now()
        var report = Report(ok: false, exit: 0)
        func out() -> Int32 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            say((try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"exit\":2}")
            return report.exit
        }
        // #347: once the call has looked at the windows, every refusal reports what it saw, in counts (Quill 19:12Z 12-17).
        var seeing: (() -> Seen)?
        func fail(_ exit: Int32, _ reason: String?, error: String? = nil) -> Int32 {
            report.ok = false; report.exit = exit; report.reason = reason; report.error = error
            if report.seen == nil, let seeing { report.seen = seeing() }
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
        // Single flight (Quill event-fec43d4c): a call that may act holds the act lock from before its first look until
        // it returns, readback included. A held lock refuses at once: no wait, no look, no press, no binding change.
        var actLock: Int32 = -1
        defer { if actLock >= 0 { EnsureActLock.release(actLock) } }
        if acts(ask) && !hands.actLockHeld {
            switch EnsureActLock.take(EnsureActLock.file(for: hands.store)) {
            case .held(let fd): actLock = fd
            case .busy: return fail(Exit.busy.rawValue, "ensure_busy")
            case .unavailable:
                return fail(HeadlessRead.Exit.usage.rawValue, "no_store", error: "Noteling's ensure lock file can't be opened.")
            }
        }
        let copies = hands.copies()

        if ask.baseline {
            let all = copies.flatMap { allWindows(hands, $0) }
            if all.contains(where: { isMeeting($0) || isPrompt($0) || isPreflight($0) }) {
                return fail(Exit.ambiguous.rawValue, "meeting_open")
            }
            let at = hands.now()
            let token = baselineToken(at, copies: copies, ids: all.map(\.id), secret: secret)
            let saved = EnsureBindings.locked(hands.store) { () -> Bool in
                guard case .records(var records) = EnsureBindings.read(hands.store, secret: secret) else { return false }
                records = EnsureBindings.pruned(records, now: at, alive: hands.alive)
                // The copies and windows at the baseline stay in Noteling's record too, so `recover` can tell a new
                // meeting window without the caller's B.
                records[EnsureBindings.slot(token, secret: secret)] = EnsureBindings.Record(
                    at: Int64(ms(at.timeIntervalSince1970)) ?? 0, ids: all.map(\.id).sorted(),
                    copies: copies.map { "\($0.pid)_\(ms($0.started))" })
                return EnsureBindings.write(records, to: hands.store, secret: secret)
            }
            guard saved == true else {
                return fail(HeadlessRead.Exit.usage.rawValue, "no_store", error: "Noteling's ensure binding file can't be read or written.")
            }
            report.ok = true
            report.baseline = token
            return out()
        }

        if ask.recover {
            report = recover(ask, copies: copies, secret: secret, hands: hands)
            return out()
        }

        guard let token = ask.baselineToken else { return fail(Exit.ambiguous.rawValue, "no_baseline") }
        guard !copies.isEmpty else { return fail(HeadlessRead.Exit.noWindow.rawValue, "no_app") }
        guard copies.count == 1, let copy = copies.first else { return fail(Exit.ambiguous.rawValue, "two_copies") }
        let started = hands.now()
        // `--mic-only` (M4): a hard deadline from the call's own start, the lock and the first reads included.
        let end = (ask.micOnly ? callStart : started).addingTimeInterval(ask.deadline)
        func micOnlyRefused(_ reason: String) -> Int32 { fail(Exit.micOnlyRefused.rawValue, reason) }
        var want: String?
        if ask.numberStdin {
            let d = digits(stdin())
            guard !d.isEmpty else { return fail(HeadlessRead.Exit.usage.rawValue, nil, error: "--number-stdin read no digits.") }
            want = d
        }

        // #298 generic path (Quill scope r2, event-c8ef4d31): on not_recognized or a dialog with no known route, look →
        // one press → strict reread (EnsureGeneric). Only the strict path presses the asked control: on cleared it runs
        // once more, without the loop. nil when the loop doesn't apply (no generic hands, or the read-only `audio`).
        // `onlyNew` (#347, the unbound miss): the model is shown only the one window new against B that is no meeting,
        // never a baseline window (Zoom's home window) and no `ws.first` fallback; two or more such windows show nothing.
        func generic(onlyNew: Bool = false) -> Int32? {
            guard let g = hands.generic, !ask.state.readOnly, !ask.micOnly else { return nil }
            let known = parseBaseline(token, secret: secret)?.ids ?? []
            func newOne(_ ws: [Window]) -> Window? {
                let fresh = ws.filter { !isMeeting($0) && !known.contains($0.id) }
                return fresh.count == 1 ? fresh.first : nil
            }
            let o = genericLoop(g, copy: copy, hands: hands, started: started, goal: genericGoal(ask.state), key: ask.key,
                                refuse: ensureRefuse(ask.state),
                                // The blocker: a pre-join dialog, else a window neither a meeting nor there at the baseline.
                                pick: { ws in
                                    if onlyNew { return newOne(ws) }
                                    return ws.first(where: isPreflight) ?? ws.first(where: { !isMeeting($0) && !known.contains($0.id) }) ?? ws.first
                                },
                                readback: { ws in
                                    if ws.contains(where: isPreflight) { return .notYet("preflight") }
                                    return ws.contains(where: isMeetingWindow) ? .reached("recognized") : .notYet("not_recognized")
                                })
            guard o.exit == EnsureGeneric.Exit.cleared.rawValue else {
                report.path = "generic"; report.steps = o.steps; report.detail = o.detail; report.blocker = o.blocker
                return fail(o.exit, o.reason)
            }
            let strict = strictAfterLoop(hands, spent: o.spent, key: ask.key)
            var printed = ""
            let code = run(args, hands: strict, stdin: { want }, print: { printed += $0 })
            guard var again = try? JSONDecoder().decode(Report.self, from: Data(printed.utf8)) else { say(printed); return code }
            again.path = "generic"; again.steps = o.steps
            report = again
            return out()
        }

        // Bind: which meeting window this call is about, from Noteling's record for B, under the file's lock so two
        // calls can't both make the first bind.
        var wins = allWindows(hands, copy)
        var meetings = wins.filter(isMeetingWindow)
        seeing = { seen(copies: copies.count, wins, helpers: helpers(copies, hands)) }
        enum Bound { case window(Window), failed(Int32, String), alreadyLeft(UInt32), unrecognized(Window?), none }
        let slot = EnsureBindings.slot(token, secret: secret)
        let resolved = EnsureBindings.locked(hands.store) { () -> Bound in
            guard case .records(var records) = EnsureBindings.read(hands.store, secret: secret) else {
                return .failed(Exit.bindingLost.rawValue, "binding_invalid")
            }
            guard let base = parseBaseline(token, secret: secret) else { return .failed(Exit.ambiguous.rawValue, "no_baseline") }
            guard let record = records[slot] else { return .failed(Exit.bindingLost.rawValue, "binding_missing") }
            if record.left == true {
                return .failed(ask.micOnly ? Exit.micOnlyRefused.rawValue : Exit.bindingLost.rawValue, "binding_left")
            }
            func number(_ w: Window, _ stored: String?) -> Bound? {
                guard let want else { return nil }
                if let stored { return EnsureBindings.numberMac(want, secret: secret) == stored ? nil : .failed(Exit.numberMismatch.rawValue, "number_mismatch") }
                guard let shown = shownNumber(w) else { return .failed(Exit.numberMismatch.rawValue, "number_not_shown") }
                return shown == want ? nil : .failed(Exit.numberMismatch.rawValue, "number_mismatch")
            }
            guard let pid = record.pid, let wid = record.window else {
                // `--mic-only` (M3) never makes the first bind: the session must already be verified.
                if ask.micOnly { return .failed(Exit.micOnlyRefused.rawValue, "not_bound") }
                // The first bind of an unbound B: only here does the baseline's age count.
                let age = started.timeIntervalSince1970 - base.at
                guard age >= 0, age <= baselineFresh else { return .failed(Exit.ambiguous.rawValue, "baseline_stale") }
                guard !meetings.isEmpty else { return .none }
                guard meetings.count == 1, let w = meetings.first else { return .failed(Exit.ambiguous.rawValue, "two_meetings") }
                guard !base.ids.contains(w.id) else { return .failed(Exit.ambiguous.rawValue, "not_new") }
                if let bad = number(w, nil) { return bad }
                guard hands.alive(copy) else { return .failed(HeadlessRead.Exit.noWindow.rawValue, "no_app") }
                var bound = record
                bound.pid = copy.pid; bound.started = ms(copy.started); bound.window = w.id
                bound.identity = identity(w, secret: secret)
                bound.number = want.map { EnsureBindings.numberMac($0, secret: secret) }
                records = EnsureBindings.pruned(records, now: started, alive: hands.alive)
                records[slot] = bound
                guard EnsureBindings.write(records, to: hands.store, secret: secret) else {
                    return .failed(HeadlessRead.Exit.usage.rawValue, "no_store")
                }
                return .window(w)
            }
            guard pid == copy.pid, record.started == ms(copy.started), hands.alive(copy) else {
                return .failed(Exit.bindingLost.rawValue, "pid_changed")
            }
            // The bound window by its own marks: a change of its shape is the identity check's window_changed below.
            guard let w = wins.first(where: { $0.id == wid }), isMeeting(w) else {
                // #298 r7: the bound window is still there but shows no mark the recognizer knows. That is no readback
                // of anything, least of all of left (left = the bound window gone, Quill 12-16): keep the binding.
                if let w = wins.first(where: { $0.id == wid }), meetings.isEmpty {
                    // The same window, unchanged and of the same meeting: its tiles may still show joined audio (F2).
                    let same = identity(w, secret: secret) == record.identity && number(w, record.number) == nil
                    return .unrecognized(same ? w : nil)
                }
                // Gone already: maybe left. The tombstone is written only after the full readback below (#367).
                if ask.state == .left && meetings.isEmpty { return .alreadyLeft(wid) }
                return .failed(Exit.bindingLost.rawValue, "window_gone")
            }
            guard identity(w, secret: secret) == record.identity else { return .failed(Exit.bindingLost.rawValue, "window_changed") }
            guard meetings.count == 1 else { return .failed(Exit.bindingLost.rawValue, "competing_window") }
            if let bad = number(w, record.number) { return bad }
            return .window(w)
        }
        // #410: one look at the camera's state in the bound window; nothing is pressed, opened or waited for.
        func video(_ w: Window) -> Int32 {
            let read = videoState(w, among: wins, item: hands.videoItem(copy), helpers: hands.helpers(copy))
            report.pid = copy.pid; report.pid_started = Int64(ms(copy.started)); report.window_id = w.id
            report.binding = want == nil ? "token-only" : "verified number"
            report.ok = true; report.pressed = false; report.video_state = read.state.rawValue; report.video_detail = read.detail
            return out()
        }
        let bound: Window
        switch resolved {
        case nil: return fail(HeadlessRead.Exit.usage.rawValue, "no_store", error: "Noteling's ensure binding file can't be locked.")
        case .failed(let exit, let reason)?: return fail(exit, reason)
        case .none?:
            // No meeting window: say what was seen, in counts, and what it most likely was.
            let new = wins.filter { w in parseBaseline(token, secret: secret).map { !$0.ids.contains(w.id) } ?? true }
            report.seen = seen(copies: copies.count, wins, helpers: helpers(copies, hands))
            // Zoom's test microphone / camera dialog: its own state, never no_meeting (#298 r7).
            if new.contains(where: isPreflight) { return generic() ?? fail(HeadlessRead.Exit.noWindow.rawValue, "preflight") }
            if new.filter(isPrompt).count == 1 {
                report.audio_state = AudioState.notJoined.name
                return fail(HeadlessRead.Exit.noWindow.rawValue, "audio_prompt_only")
            }
            if new.contains(where: \.truncated) { return fail(HeadlessRead.Exit.noWindow.rawValue, "read_truncated") }
            // #347 (the #335 f2 miss; Quill 19:12Z 12-17): the meeting helpers are up and a window is new against B, yet
            // none is recognized. Exactly one new window: not_recognized, and the generic path looks at that window
            // only. Two or more (a cold start: the home window and a panel are both new): refuse, nothing pressed. No
            // helpers (or unreadable): Zoom has no meeting in progress, so still no_meeting.
            if (report.seen?.helpers ?? 0) > 0, !new.isEmpty {
                guard new.count == 1, let only = new.first, !isPrompt(only) else {
                    return fail(HeadlessRead.Exit.noWindow.rawValue, "not_recognized")
                }
                return generic(onlyNew: true) ?? fail(HeadlessRead.Exit.noWindow.rawValue, "not_recognized")
            }
            return fail(HeadlessRead.Exit.noWindow.rawValue, "no_meeting")
        case .unrecognized(let same)?:
            report.seen = seen(copies: copies.count, wins, helpers: helpers(copies, hands))
            // #410: the bound window without its labels: the camera is read from Zoom's Meeting menu alone.
            if let w = same, ask.state == .video, !wins.contains(where: isPreflight) { return video(w) }
            // #410 (Quill 12-27): the bound window after its buttons hid. Nothing there says whose microphone a tile shows,
            // and a menu label can be out of date, so mute and unmute press nothing and claim nothing, "already" included.
            if let w = same, ask.state == .muted || ask.state == .unmuted, controlsHidden(w), !wins.contains(where: isPreflight) {
                report.pid = copy.pid; report.pid_started = Int64(ms(copy.started)); report.window_id = w.id
                report.binding = want == nil ? "token-only" : "verified number"
                return fail(Exit.ambiguous.rawValue, "hidden_mic_unconfirmed")
            }
            if ask.micOnly { return micOnlyRefused("not_recognized") }
            // F2 (Quill 12-17): the bound window lost its toolbar labels, yet one tile shows computer audio. That is
            // joined, read only: nothing pressed, no model call, and no microphone state (#410).
            if let w = same, ask.state == .audio || ask.state == .audio_joined, !wins.contains(where: isPreflight),
               case .joined(let state) = audioState(w, prompts: wins.filter { $0.id != w.id && isPrompt($0) }.count) {
                report.binding = want == nil ? "token-only" : "verified number"
                report.audio_state = AudioState.joined(state).name
                report.ok = true; report.pressed = false
                report.state_before = state?.rawValue; report.state_after = state?.rawValue
                return out()
            }
            // #410: the bound window after its toolbar hid, with Zoom's meeting helpers running: leave by the window's own
            // close button, as `recover` does, then the exact "Leave meeting". Never in full screen.
            if let w = same, ask.state == .left, controlsHidden(w), (report.seen?.helpers ?? 0) > 0,
               !wins.contains(where: isPreflight) {
                report.pid = copy.pid; report.pid_started = Int64(ms(copy.started)); report.window_id = w.id
                report.binding = want == nil ? "token-only" : "verified number"
                report.state_before = audio(w)?.rawValue
                guard w.closable else { return fail(HeadlessRead.Exit.notFound.rawValue, "no_control") }
                guard !w.fullScreen else { return fail(HeadlessRead.Exit.notFound.rawValue, "full_screen") }
                report = pressToLeave(ask, copy: copy, bound: w, control: nil, slots: [slot], spent: false, end: end,
                                      secret: secret, hands: hands, report: report)
                return out()
            }
            if let code = generic() { return code }
            if wins.contains(where: isPreflight) { return fail(HeadlessRead.Exit.noWindow.rawValue, "preflight") }
            return fail(HeadlessRead.Exit.noWindow.rawValue, "not_recognized")
        case .alreadyLeft(let wid)?:
            // #367: nothing pressed, so (a) holds only while no confirm shows; (b) and (c) as after a press.
            report.pressed = false
            var leaving = LeftReadback(boundID: wid, before: Set(leftScan(hands, copy).windows.map(\.id)))
            while true {
                guard hands.alive(copy) else { return fail(Exit.unknownOutcome.rawValue, "app_gone") }
                let scan = leftScan(hands, copy)
                note(scan, in: &report)
                if leaving.left(scan, now: hands.now(), independentClear: independentClear(hands, copy)) {
                    _ = EnsureBindings.locked(hands.store) { () -> Bool in
                        guard case .records(var records) = EnsureBindings.read(hands.store, secret: secret) else { return false }
                        records[slot]?.left = true
                        return EnsureBindings.write(records, to: hands.store, secret: secret)
                    }
                    report.ok = true; report.state_before = "left"; report.state_after = "left"
                    return out()
                }
                guard hands.now() < end else { break }
                hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
            }
            return fail(Exit.unknownOutcome.rawValue, "no_left_signal")
        case .window(let w)?:
            bound = w
            // From here on every report names the bound window, in numbers only (Quill 12-18, bind_speech proof). Here
            // the copy's pid and start time equal the binding's: the bind lock just checked them, or wrote them.
            report.pid = copy.pid; report.pid_started = Int64(ms(copy.started)); report.window_id = w.id
        }
        // The dialog over the bound meeting: nothing is read or pressed through it (`recover` dismisses it).
        if wins.contains(where: isPreflight) {
            report.seen = seen(copies: copies.count, wins, helpers: helpers(copies, hands))
            if ask.micOnly { return micOnlyRefused("preflight") }
            return generic() ?? fail(HeadlessRead.Exit.noWindow.rawValue, "preflight")
        }
        report.binding = want == nil ? "token-only" : "verified number"
        if ask.state == .video { return video(bound) }
        let before = audio(bound)
        report.state_before = before?.rawValue

        // What to press first.
        let label: Set<String>
        switch ask.state {
        case .audio, .audio_joined:
            let read = audioState(bound, prompts: wins.filter { $0.id != bound.id && isPrompt($0) }.count)
            report.audio_state = read.name
            if case .joined(let state) = read {
                report.ok = true; report.pressed = false; report.state_after = state?.rawValue
                return out()
            }
            if ask.state == .audio {
                report.ok = true; report.pressed = false
                return out()
            }
            guard read == .notJoined else { return fail(Exit.ambiguous.rawValue, "state_unknown") }
            report.state_before = "not_joined"
            label = [Zoom.joinAudio]
        case .muted, .unmuted:
            // The window is still recognized, but it has no mic control and only a tile shows computer audio (#410).
            if audioState(bound) == .joined(nil) { return fail(Exit.ambiguous.rawValue, "hidden_mic_unconfirmed") }
            guard let before else { return fail(Exit.ambiguous.rawValue, "state_unknown") }
            if before == ask.state {
                report.ok = true; report.pressed = false; report.state_after = before.rawValue
                return out()
            }
            label = ask.state == .muted ? Zoom.mute : Zoom.unmute
        case .left:
            label = [Zoom.leave]
        case .video: return video(bound)
        }
        let found = controls(bound, label)
        // Only a hidden copy is there (the toolbar auto-hidden): never pressed, and nothing moves the mouse to show it.
        if found.isEmpty, present(bound, label).count == 1 { return fail(Exit.ambiguous.rawValue, "controls_hidden") }
        guard !found.isEmpty else { return fail(HeadlessRead.Exit.notFound.rawValue, "no_control") }
        guard found.count == 1, let control = found.first else { return fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "not_unique") }
        guard control.enabled else { return fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "disabled") }
        guard !denied(control.label) else { return fail(HeadlessClick.Exit.guardRefused.rawValue, "denied") }
        if ask.micOnly && hands.now() >= end { return micOnlyRefused("deadline_before_press") }

        report.pressed = false
        guard hands.spend(ask.key) else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "token_used") }

        // Continuity, again, just before the press.
        func continuous() -> Window? {
            guard hands.alive(copy), hands.copies() == [copy] else { return nil }
            wins = allWindows(hands, copy)
            meetings = wins.filter(isMeetingWindow)
            guard meetings.count == 1, let w = meetings.first, w.id == bound.id,
                  identity(w, secret: secret) == identity(bound, secret: secret) else { return nil }
            return w
        }
        guard let now = continuous(), controls(now, label).count == 1 else { return fail(Exit.bindingLost.rawValue, "binding_lost") }
        // Audio joined on its own since the read: "Join Audio" is no longer the press that was decided.
        if ask.state == .audio_joined, audioState(now) != .notJoined { return fail(Exit.ambiguous.rawValue, "state_changed") }
        guard hands.now() < end else {
            return ask.micOnly ? micOnlyRefused("deadline_before_press") : fail(Exit.unknownOutcome.rawValue, "deadline")
        }
        var leaving = LeftReadback(boundID: bound.id,
                                   before: ask.state == .left ? Set(leftScan(hands, copy).windows.map(\.id)) : [])
        guard let press = hands.press(copy, bound.id, control), press() else {
            return fail(HeadlessClick.Exit.pageChanged.rawValue, "control_changed")
        }
        report.pressed = true

        // Readback until the deadline; never pressed again except the confirm step of `left`.
        var joinedOnly = false      // audio_joined: the last look showed joined audio but no mic control yet
        while hands.now() < end {
            hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
            switch ask.state {
            case .audio, .audio_joined:
                if let w = allWindows(hands, copy).first(where: { $0.id == bound.id }), case .joined(let state) = audioState(w) {
                    joinedOnly = state == nil
                    if let state {
                        report.ok = true; report.exit = 0; report.audio_state = "joined"; report.state_after = state.rawValue
                        return out()
                    }
                } else { joinedOnly = false }
            case .muted, .unmuted:
                if let w = allWindows(hands, copy).first(where: { $0.id == bound.id }), audio(w) == ask.state {
                    report.ok = true; report.exit = 0; report.state_after = ask.state.rawValue
                    return out()
                }
            case .video: break
            case .left:
                guard hands.alive(copy) else { return fail(Exit.unknownOutcome.rawValue, "app_gone") }
                let scan = leftScan(hands, copy), all = scan.windows
                note(scan, in: &report)
                // #367: left only when (a), (b) and (c) hold (LeftReadback); one clear poll or marks lost is not left.
                if leaving.left(scan, now: hands.now(), independentClear: independentClear(hands, copy)) {
                    // Left: B's record stays as a tombstone, so B can never bind or reach another meeting.
                    _ = EnsureBindings.locked(hands.store) { () -> Bool in
                        guard case .records(var records) = EnsureBindings.read(hands.store, secret: secret) else { return false }
                        records[slot]?.left = true
                        return EnsureBindings.write(records, to: hands.store, secret: secret)
                    }
                    report.ok = true; report.exit = 0; report.state_after = State.left.rawValue
                    return out()
                }
                // The confirm, in the bound window or a new one (r7 f4: a popover of its own), pressed once.
                if hands.now() < end, let (wid, c) = leaving.toPress(all) {
                    leaving.pressed(hands.press(copy, wid, c)?() ?? false)
                }
            }
        }
        if joinedOnly {
            report.ok = true; report.exit = 0; report.audio_state = "joined"
            return out()
        }
        return fail(Exit.unknownOutcome.rawValue, ask.state == .left ? "no_left_signal" : "no_readback")
    }
}
