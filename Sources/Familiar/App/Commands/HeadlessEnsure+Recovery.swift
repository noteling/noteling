import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

extension HeadlessEnsure {
    // MARK: - Recovery

    /// A meeting window `recover` may leave, and the records that let it in.
    struct Candidate {
        var copy: Copy; var window: Window; var slots: [String]
        /// Seconds since the oldest unbound baseline that let this window in; nil when a bound record vouches for it.
        var since: TimeInterval?
    }

    /// The meeting windows Noteling's own records let in: a bound record's exact window (same pid, start time, id and
    /// AX identity), or, for a baseline that never bound and is at most `recoverWindow` old, a meeting window that wasn't
    /// there at that baseline on a copy that was (or started after it). Left records count for nothing.
    /// With `preflight`, the same records let in Zoom's test microphone / camera dialog instead: any such window on a
    /// bound record's copy that wasn't there at its baseline, or one an unbound baseline lets in as above.
    static func candidates(_ records: [String: EnsureBindings.Record], windows: [(Copy, [Window])], now: Date,
                           secret: String, preflight: Bool = false) -> [Candidate] {
        var found: [Candidate] = []
        func add(_ copy: Copy, _ w: Window, _ slot: String, since: TimeInterval?) {
            if let i = found.firstIndex(where: { $0.copy == copy && $0.window.id == w.id }) {
                found[i].slots.append(slot)
                if let old = found[i].since, let since { found[i].since = max(old, since) } else { found[i].since = nil }
            } else { found.append(Candidate(copy: copy, window: w, slots: [slot], since: since)) }
        }
        for (slot, r) in records.sorted(by: { $0.key < $1.key }) where r.left != true {
            if let pid = r.pid, let wid = r.window {
                for (copy, wins) in windows where copy.pid == pid && ms(copy.started) == r.started {
                    if preflight {
                        for w in wins where isPreflight(w) && r.ids?.contains(w.id) != true { add(copy, w, slot, since: nil) }
                        continue
                    }
                    // #410: or that same window after its toolbar hid. Only a bound record vouches for it.
                    for w in wins where w.id == wid && (isMeetingWindow(w) || controlsHidden(w))
                        && identity(w, secret: secret) == r.identity { add(copy, w, slot, since: nil) }
                }
                continue
            }
            let age = now.timeIntervalSince1970 - Double(r.at) / 1000
            guard let ids = r.ids, age >= 0, age <= recoverWindow else { continue }
            for (copy, wins) in windows {
                let atBaseline = r.copies?.contains("\(copy.pid)_\(ms(copy.started))") == true
                guard atBaseline || copy.started * 1000 > Double(r.at) else { continue }
                for w in wins where (preflight ? isPreflight(w) : isMeetingWindow(w)) && !ids.contains(w.id) { add(copy, w, slot, since: age) }
            }
        }
        return found
    }

    /// Visible controls a leave sheet may offer instead of an exact "Leave meeting": "End", "End meeting for all",
    /// "Assign and leave" and the like. Counted before and after the close press, so a host's toolbar "End" isn't a sheet.
    /// The toolbar's own "Leave" is none of them: it may come back into view after that press (#410).
    static func otherLeaves(_ w: Window) -> Int {
        w.elements.filter { e in e.kind != "text" && e.visible && !labelMatches(e.label, [Zoom.leave]) && NoteAnchor.norm(e.label).map {
            $0 != Zoom.leaveConfirm && ($0 == "end" || denied($0) || $0.split(separator: " ").contains("leave"))
        } == true }.count
    }

    static func recover(_ ask: Ask, copies: [Copy], secret: String, hands: Hands) -> Report {
        var report = Report(ok: false, exit: 0)
        func fail(_ exit: Int32, _ reason: String?, _ error: String?) -> Report {
            report.ok = false; report.exit = exit; report.reason = reason; report.error = error
            return report
        }
        let started = hands.now(), end = started.addingTimeInterval(ask.deadline)
        let windows = copies.map { ($0, allWindows(hands, $0)) }
        let read = EnsureBindings.locked(hands.store) { EnsureBindings.read(hands.store, secret: secret) }
        guard let read else { return fail(HeadlessRead.Exit.usage.rawValue, "no_store", "Noteling's ensure binding file can't be locked.") }
        guard case .records(let records) = read else { return fail(Exit.bindingLost.rawValue, "binding_invalid", nil) }
        let found = candidates(records, windows: windows, now: started, secret: secret)
        let dialogs = candidates(records, windows: windows, now: started, secret: secret, preflight: true)
        let anyMeeting = windows.contains { $0.1.contains(where: isMeeting) }
        func noMeeting() -> Report {
            // Quill 12-17 (#298 r7): finding no meeting is not a readback that one was left; a missed window looks
            // the same. Say what was seen, in counts, and never "left".
            report.seen = seen(copies: copies.count, copies.flatMap { allWindows(hands, $0) }, helpers: helpers(copies, hands))
            return fail(HeadlessRead.Exit.noWindow.rawValue, "no_meeting", nil)
        }
        guard !found.isEmpty || !dialogs.isEmpty else {
            if anyMeeting { return fail(HeadlessRead.Exit.noWindow.rawValue, "no_candidate", nil) }
            report.pressed = false
            return noMeeting()
        }
        // Two candidates, two dialogs, or another meeting window on the candidate's copy: no guess.
        guard dialogs.count <= 1 else { return fail(Exit.ambiguous.rawValue, "two_preflight", nil) }
        guard found.count <= 1 else { return fail(Exit.ambiguous.rawValue, "two_meetings", nil) }
        if let m = found.first, let d = dialogs.first, m.copy != d.copy { return fail(Exit.ambiguous.rawValue, "two_meetings", nil) }
        let copy = (found.first ?? dialogs[0]).copy
        if let only = found.first {
            // #410: hidden buttons alone don't say a meeting is on; Zoom's running helpers do.
            if controlsHidden(only.window), (hands.helpers(copy) ?? 0) == 0 { report.pressed = false; return noMeeting() }
            let others = windows.first { $0.0 == copy }?.1.filter { isMeetingWindow($0) && $0.id != only.window.id } ?? []
            guard others.isEmpty else { return fail(Exit.ambiguous.rawValue, "two_meetings", nil) }
        }
        // Quill D2: a window only an unbound baseline vouches for is a guess about whose meeting it is; make none once a
        // person has touched the Mac since that baseline (or when that can't be read). A bound record skips this.
        func userActive(_ c: Candidate) -> Bool {
            guard let since = c.since else { return false }
            guard let idle = hands.idle(), idle >= since else { return true }
            return false
        }
        if (found + dialogs).contains(where: userActive) { return fail(HeadlessClick.Exit.userActive.rawValue, "user_active", nil) }

        /// The Leave route for this meeting window (a Leave control, or nil for its close button), or why there is none
        /// (Quill D1, D3).
        enum Route { case press(PageElement?), refused(Report) }
        func route(_ w: Window) -> Route {
            // Quill D1: recovery may AXPress a Leave that is present but hidden (no posted input); mute/unmute never.
            let leave = present(w, Zoom.leave)
            guard leave.count <= 1 else { return .refused(fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "not_unique", nil)) }
            if let control = leave.first {
                guard control.enabled else { return .refused(fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "disabled", nil)) }
                guard !denied(control.label) else { return .refused(fail(HeadlessClick.Exit.guardRefused.rawValue, "denied", nil)) }
                return .press(control)
            }
            // Quill D3: no Leave at all, so the window's own close button, last; never in full screen.
            guard w.closable else { return .refused(fail(HeadlessRead.Exit.notFound.rawValue, "no_control", nil)) }
            guard !w.fullScreen else { return .refused(fail(HeadlessRead.Exit.notFound.rawValue, "full_screen", nil)) }
            return .press(nil)
        }

        // #298 generic path: a dialog with no single exact Close/Cancel is cleared by the look-and-act loop, shown only
        // that dialog; then recover runs once more from the top without the loop (Leave stays on D1-D3).
        func generic(_ dialog: Window) -> Report? {
            guard let g = hands.generic else { return nil }
            let o = genericLoop(g, copy: copy, hands: hands, started: started,
                                goal: "close this Zoom dialog, so the program can leave the meeting under it", key: ask.key,
                                refuse: joins,
                                pick: { ws in ws.first { $0.id == dialog.id && isPreflight($0) } },
                                readback: { ws in ws.contains(where: isPreflight) ? .notYet("preflight") : .reached("dialog_gone") })
            guard o.exit == EnsureGeneric.Exit.cleared.rawValue else {
                report.path = "generic"; report.steps = o.steps; report.detail = o.detail; report.blocker = o.blocker
                return fail(o.exit, o.reason, nil)
            }
            let strict = strictAfterLoop(hands, spent: o.spent, key: ask.key)
            var again = recover(ask, copies: strict.copies(), secret: secret, hands: strict)
            again.path = "generic"; again.steps = o.steps
            return again
        }

        var spent = false
        var target = found.first
        if let dialog = dialogs.first {
            // Zoom's test microphone / camera dialog first (#298 r7, shape a guess): its one exact Close or Cancel, then a
            // readback that it's gone, and only then the Leave route. A known meeting's route is checked before the
            // dialog is touched, so a refusal there spends and presses nothing.
            let dismiss = dismissers(dialog.window)
            guard !dismiss.isEmpty else { return generic(dialog.window) ?? fail(HeadlessRead.Exit.notFound.rawValue, "no_dismiss", nil) }
            guard dismiss.count == 1, let control = dismiss.first else {
                return generic(dialog.window) ?? fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "not_unique", nil)
            }
            guard control.enabled else { return fail(HeadlessClick.Exit.notUniqueOrNotExact.rawValue, "disabled", nil) }
            if let only = target, case .refused(let refusal) = route(only.window) { return refusal }
            report.pressed = false
            guard hands.spend(ask.key) else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "token_used", nil) }
            spent = true
            guard hands.alive(copy), hands.copies().contains(copy) else { return fail(Exit.bindingLost.rawValue, "binding_lost", nil) }
            let now = allWindows(hands, copy)
            guard let w = now.first(where: { $0.id == dialog.window.id }), isPreflight(w),
                  identity(w, secret: secret) == identity(dialog.window, secret: secret), dismissers(w).count == 1 else {
                return fail(Exit.bindingLost.rawValue, "binding_lost", nil)
            }
            guard hands.now() < end else { return fail(Exit.unknownOutcome.rawValue, "deadline", nil) }
            guard let press = hands.press(copy, w.id, control), press() else {
                return fail(HeadlessClick.Exit.pageChanged.rawValue, "control_changed", nil)
            }
            report.pressed = true
            var gone = false
            while hands.now() < end {
                hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
                guard hands.alive(copy) else { return fail(Exit.unknownOutcome.rawValue, "app_gone", nil) }
                // #368: gone only when no window is unknown; one that stopped matching is not a readback that it went.
                let seen = anyLayer(hands, copy)
                if seen.unknown == 0, !seen.windows.contains(where: isPreflight) { gone = true; break }
            }
            guard gone else { return fail(Exit.unknownOutcome.rawValue, "preflight_stayed", nil) }
            // Which meeting is under it, by the same records; none is no_meeting, never left.
            let after = allWindows(hands, copy)
            let again = candidates(records, windows: [(copy, after)], now: started, secret: secret)
            guard after.contains(where: isMeetingWindow) || !again.isEmpty else { return noMeeting() }
            guard again.count == 1, let only = again.first,
                  after.filter(isMeetingWindow).map(\.id) == (controlsHidden(only.window) ? [] : [only.window.id]),
                  target.map({ $0.window.id == only.window.id }) ?? true else {
                return fail(Exit.ambiguous.rawValue, "two_meetings", nil)
            }
            if userActive(only) { return fail(HeadlessClick.Exit.userActive.rawValue, "user_active", nil) }
            target = only
        }
        guard let only = target else { return fail(HeadlessRead.Exit.noWindow.rawValue, "no_candidate", nil) }
        let bound = only.window
        report.state_before = audio(bound)?.rawValue
        let control: PageElement?
        switch route(bound) {
        case .refused(let refusal): return refusal
        case .press(let c): control = c
        }
        return pressToLeave(ask, copy: copy, bound: bound, control: control, slots: only.slots, spent: spent, end: end,
                            secret: secret, hands: hands, report: report)
    }

    /// The one leaving press and its readback, shared by `recover` and by `left` on a bound window whose toolbar hid
    /// (#410): `control` is that window's Leave, or nil for its own close button. After it, only the exact "Leave
    /// meeting", else the sheet's Cancel and `denied`. `slots` are marked left once the readback holds.
    static func pressToLeave(_ ask: Ask, copy: Copy, bound: Window, control: PageElement?, slots: [String], spent: Bool,
                             end: Date, secret: String, hands: Hands, report start: Report) -> Report {
        var report = start
        func fail(_ exit: Int32, _ reason: String?, _ error: String?) -> Report {
            report.ok = false; report.exit = exit; report.reason = reason; report.error = error
            return report
        }
        let hidden = controlsHidden(bound)
        let byClose = control == nil

        if !spent {
            report.pressed = false
            guard hands.spend(ask.key) else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "token_used", nil) }
        }
        // Continuity just before the press: the same copy, the same window, still the only meeting on it, no dialog.
        guard hands.alive(copy), hands.copies().contains(copy) else { return fail(Exit.bindingLost.rawValue, "binding_lost", nil) }
        let now = allWindows(hands, copy)
        guard now.filter(isMeetingWindow).map(\.id) == (hidden ? [] : [bound.id]), !now.contains(where: isPreflight),
              let w = now.first(where: { $0.id == bound.id }), !hidden || (controlsHidden(w) && (hands.helpers(copy) ?? 0) > 0),
              identity(w, secret: secret) == identity(bound, secret: secret),
              byClose ? (present(w, Zoom.leave).isEmpty && w.closable && !w.fullScreen) : present(w, Zoom.leave).count == 1 else {
            return fail(Exit.bindingLost.rawValue, "binding_lost", nil)
        }
        guard hands.now() < end else { return fail(Exit.unknownOutcome.rawValue, "deadline", nil) }
        let nowAll = leftScan(hands, copy).windows
        let before = Set(nowAll.map(\.id))
        var leaving = LeftReadback(boundID: bound.id, before: before)
        let cancelsBefore = nowAll.reduce(0) { $0 + controls($1, "cancel").count }
        let othersBefore = nowAll.reduce(0) { $0 + otherLeaves($1) }
        let press = control.map { hands.press(copy, bound.id, $0) } ?? hands.close(copy, bound.id)
        guard let press, press() else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "control_changed", nil) }
        report.pressed = true

        while hands.now() < end {
            hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
            guard hands.alive(copy) else { return fail(Exit.unknownOutcome.rawValue, "app_gone", nil) }
            let scan = leftScan(hands, copy), wins = scan.windows
            note(scan, in: &report)
            // #367: left only when (a), (b) and (c) hold (LeftReadback), as on the bound path.
            if leaving.left(scan, now: hands.now(), independentClear: independentClear(hands, copy)) {
                _ = EnsureBindings.locked(hands.store) { () -> Bool in
                    guard case .records(var records) = EnsureBindings.read(hands.store, secret: secret) else { return false }
                    for slot in slots { records[slot]?.left = true }
                    return EnsureBindings.write(records, to: hands.store, secret: secret)
                }
                report.ok = true; report.exit = 0; report.state_after = State.left.rawValue
                return report
            }
            guard hands.now() < end else { break }
            // The one exact "Leave meeting", in the bound window or a new one, pressed once.
            if let (wid, c) = leaving.toPress(wins) {
                leaving.pressed(hands.press(copy, wid, c)?() ?? false)
                continue
            }
            if byClose, !leaving.confirmTried {
                // After the close press: one exact "Leave meeting", else the sheet's Cancel and denied; nothing else.
                let sheetWins = wins.filter { $0.id == bound.id || !before.contains($0.id) }
                let confirm = leaving.confirms(wins)
                let others = wins.reduce(0) { $0 + otherLeaves($1) }
                let cancels = sheetWins.flatMap { w in controls(w, "cancel").map { (w.id, $0) } }
                if cancels.count > cancelsBefore || (others > othersBefore && confirm.isEmpty) {
                    if cancelsBefore == 0, cancels.count == 1, let (wid, c) = cancels.first, c.enabled,
                       let press = hands.press(copy, wid, c) { _ = press() }
                    return fail(HeadlessClick.Exit.guardRefused.rawValue, "denied", nil)
                }
            }
        }
        return fail(Exit.unknownOutcome.rawValue, "no_left_signal", nil)
    }
}
