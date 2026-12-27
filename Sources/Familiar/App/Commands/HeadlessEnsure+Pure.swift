import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

extension HeadlessEnsure {
    // MARK: - Pure pieces

    /// "End meeting for all" and its like: never pressed by `ensure`, whatever was asked.
    static func denied(_ label: String?) -> Bool {
        let words = Set((label ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        return words.contains("end") && (words.contains("all") || words.contains("meeting"))
    }

    /// The visible controls with this label: the only ones `--ensure` presses.
    static func controls(_ w: Window, _ labels: Set<String>) -> [PageElement] {
        w.elements.filter { $0.kind != "text" && $0.visible && labelMatches($0.label, labels) }
    }
    static func controls(_ w: Window, _ label: String) -> [PageElement] { controls(w, [label]) }

    /// The controls with this label whether shown or not: Zoom keeps its meeting toolbar in the tree while it hides it
    /// (assumed, #298 r6), so such a control says what the meeting is but is never pressed.
    static func present(_ w: Window, _ labels: Set<String>) -> [PageElement] {
        w.elements.filter { $0.kind != "text" && labelMatches($0.label, labels) }
    }
    static func present(_ w: Window, _ label: String) -> [PageElement] { present(w, [label]) }

    /// A label matches a set when it is one of them, or one of them followed by " (": Zoom puts the shortcut after the
    /// name ("Mute my audio (⇧⌘A)", #335 r6 f3 F1, Quill 12-17). A longer, different name ("mute my audio options") is
    /// not a match.
    static func labelMatches(_ label: String?, _ labels: Set<String>) -> Bool {
        guard let l = NoteAnchor.norm(label) else { return false }
        return labels.contains(l) || labels.contains { l.hasPrefix($0 + " (") }
    }

    /// The audio-state suffixes of a video tile's label (#335 r6 f3 F2), normalised.
    static let tileSuffixes: [(String, State)] = [(", computer audio muted", .muted), (", computer audio unmuted", .unmuted)]

    /// Muted or unmuted from the window's tiles: only when exactly ONE tile ends with the suffix. Nothing in a label says
    /// whose tile it is, so this only ever shows that computer audio is joined, never that OUR microphone is on or off
    /// (#410). Read-only: never a mark, never a press target.
    static func tileAudio(_ w: Window) -> State? {
        let read = w.tiles.compactMap { t -> State? in
            guard let l = NoteAnchor.norm(t) else { return nil }
            return tileSuffixes.first { l.hasSuffix($0.0) }?.1
        }
        return read.count == 1 ? read[0] : nil
    }

    /// The labels (title, else description) of the AXTabGroups under a window, breadth first within `maxNodes`: Zoom's
    /// video tiles. The page reader skips that role, so this is the only read of them; the labels stay in memory.
    static func tileLabels<N: PageNode>(_ window: N, maxNodes: Int = 1_500) -> [String] {
        var queue = window.children, i = 0, out: [String] = []
        while i < queue.count && i < maxNodes {
            let node = queue[i]; i += 1
            if node.string(kAXRoleAttribute) == "AXTabGroup",
               let label = [node.string(kAXTitleAttribute), node.string(kAXDescriptionAttribute)]
                .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
                out.append(label)
            }
            queue.append(contentsOf: node.children)
        }
        return out
    }

    /// The labels (title, else description) of everything inside a window's AXTabGroups, breadth first within `maxNodes`:
    /// each video tile holds a profile button that keeps its name while the toolbar is hidden (#410, the #335 r6 f3
    /// dump). The labels stay in memory.
    static func tileControls<N: PageNode>(_ window: N, maxNodes: Int = 1_500) -> [String] {
        var queue = window.children.map { ($0, false) }, i = 0, out: [String] = []
        while i < queue.count && i < maxNodes {
            let (node, inTile) = queue[i]; i += 1
            if inTile, let label = [node.string(kAXTitleAttribute), node.string(kAXDescriptionAttribute)]
                .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
                out.append(label)
            }
            let tile = inTile || node.string(kAXRoleAttribute) == "AXTabGroup"
            queue.append(contentsOf: node.children.map { ($0, tile) })
        }
        return out
    }

    /// #410: the shape Zoom's meeting window has once its toolbar hid: a standard window, read whole, with at least one
    /// control and none that is named, except inside its video tiles. Many windows could look like this, so it is never a
    /// mark and never binds; it counts only for a bound record's exact window (pid, start time, id, AX identity).
    static func controlsHidden(_ w: Window) -> Bool {
        guard w.subrole == "AXStandardWindow", !w.truncated, !isMeeting(w), !isPrompt(w), !isPreflight(w) else { return false }
        let inTiles = Set(w.tileControls.compactMap { NoteAnchor.norm($0) })
        let controls = w.elements.filter { $0.kind != "text" }
        return !controls.isEmpty && controls.allSatisfy { e in NoteAnchor.norm(e.label).map(inTiles.contains) ?? true }
    }

    static func isMark(_ e: PageElement) -> Bool { e.kind != "text" && labelMatches(e.label, Zoom.marks) }

    /// A window holding a meeting mark, shown or hidden: a hidden toolbar doesn't make a meeting window anything else.
    static func isMeeting(_ w: Window) -> Bool { w.elements.contains(where: isMark) }

    /// #368 (Quill r1, event-a9c10548): a marked window is a meeting of its own only when meeting-shaped: a standard
    /// window, or one whose subrole couldn't be read (we can't tell, so exit 12 stays). Any other marked window of the
    /// copy (r7 f4's confirm popover, a dialog, a sheet, a panel) is attached to the bound meeting: never a second
    /// meeting, never a continuity break, never pressed through a meeting route; `left` still waits for it to go
    /// (`LeftReadback` counts every marked window).
    static func isMeetingWindow(_ w: Window) -> Bool {
        isMeeting(w) && (w.subrole == nil || w.subrole?.isEmpty == true || w.subrole == "AXStandardWindow")
    }

    /// The audio-join prompt in a window of its own: a visible, enabled prompt control and no meeting mark.
    static func isPrompt(_ w: Window) -> Bool {
        !isMeeting(w) && w.elements.contains { $0.kind != "text" && $0.visible && $0.enabled
            && NoteAnchor.norm($0.label).map(Zoom.promptJoin.contains) == true }
    }

    /// Zoom's pre-join test microphone / camera dialog (shape a guess, #298 r7): a visible preflight control, no meeting
    /// mark and not the audio-join prompt. It may stand in the meeting window's place in the tree or in its own window.
    static func isPreflight(_ w: Window) -> Bool {
        !isMeeting(w) && !isPrompt(w) && w.elements.contains { $0.kind != "text" && $0.visible
            && NoteAnchor.norm($0.label).map(Zoom.preflight.contains) == true }
    }

    /// The dialog's visible "Close" or "Cancel": the only controls `recover` presses to dismiss it.
    static func dismissers(_ w: Window) -> [PageElement] {
        w.elements.filter { $0.kind != "text" && $0.visible && NoteAnchor.norm($0.label).map(Zoom.preflightDismiss.contains) == true }
    }

    /// The copies' meeting helpers in all; nil when any copy's can't be counted.
    static func helpers(_ copies: [Copy], _ hands: Hands) -> Int? {
        copies.reduce(Optional(0)) { sum, copy in sum.flatMap { s in hands.helpers(copy).map { s + $0 } } }
    }

    /// Muted or unmuted, read positively: one control for the other state and none for this one. Read from the visible
    /// controls; only when none of either is visible, from the hidden ones. Never from a tile (#410).
    static func audio(_ w: Window) -> State? {
        func read(_ find: (Window, Set<String>) -> [PageElement]) -> State? {
            let mute = find(w, Zoom.mute).count, unmute = find(w, Zoom.unmute).count
            if unmute == 1 && mute == 0 { return .muted }
            if mute == 1 && unmute == 0 { return .unmuted }
            return nil
        }
        let shown = controls(w, Zoom.mute).count + controls(w, Zoom.unmute).count
        if shown > 0 { return read(controls) }
        return read(present)
    }

    /// Both a "join audio" and a mute/unmute control is unknown, never joined. `prompts` is how many audio-join prompt
    /// windows the copy shows besides `w`: one, with neither a "join audio" nor a mute/unmute control in `w`, is not
    /// joined; a prompt next to a joined read is unknown. With no mic control at all, shown or hidden (the toolbar hid and
    /// took its labels, #335 r6 f3), one tile that shows computer audio is joined without a microphone state.
    static func audioState(_ w: Window, prompts: Int = 0) -> AudioState {
        let join = controls(w, Zoom.joinAudio)
        let mutes = present(w, Zoom.mute).count + present(w, Zoom.unmute).count
        if prompts > 0 {
            return prompts == 1 && join.isEmpty && mutes == 0 ? .notJoined : .unknown
        }
        if join.isEmpty, let state = audio(w) { return .joined(state) }
        if join.isEmpty, mutes == 0, tileAudio(w) != nil { return .joined(nil) }
        if mutes == 0, join.count == 1, join[0].enabled { return .notJoined }
        return .unknown
    }

    /// The counts a no-meeting refusal reports.
    static func seen(copies: Int, _ wins: [Window], helpers: Int? = nil) -> Seen {
        let marks = wins.flatMap { $0.elements.filter(isMark) }
        return Seen(copies: copies, windows: wins.count, truncated: wins.filter(\.truncated).count,
                    marks_visible: marks.filter(\.visible).count, marks_hidden: marks.filter { !$0.visible }.count,
                    prompt_windows: wins.filter(isPrompt).count, preflight_windows: wins.filter(isPreflight).count,
                    helpers: helpers)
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

    /// #298 generic path: EnsureGeneric's loop over one Zoom copy with `--ensure`'s own hands. `pick` chooses the window
    /// shown to the model from the copy's windows (nil: no controls, no call); `readback` is the strict reread.
    static func genericLoop(_ g: Generic, copy: Copy, hands: Hands, started: Date, goal: String, key: String,
                            refuse: @escaping (IrreversibleGuard.ElementInfo) -> Bool = { _ in false },
                            pick: @escaping ([Window]) -> Window?,
                            readback: @escaping ([Window]) -> EnsureGeneric.Readback) -> EnsureGeneric.Outcome {
        var target: UInt32?
        let loop = EnsureGeneric.Hands(
            now: hands.now,
            userActive: {
                // A person touched the Mac since this call began; an unreadable idle counts as a person.
                guard let idle = hands.idle() else { return true }
                return idle <= hands.now().timeIntervalSince(started)
            },
            frontOwner: g.frontOwner,
            turn: EnsureGeneric.modelTurn(goal: goal, look: {
                let w = pick(allWindows(hands, copy))
                target = w?.id
                return w.map(EnsureGeneric.snapshot) ?? EnsureGeneric.Snapshot(controls: [], text: "")
            }, ask: g.ask),
            press: { info in
                // Exact re-find by label in the window that was sent (hands.press refuses none, two or disabled).
                let el = PageElement(kind: PageWalk.kinds[info.role ?? ""] ?? "button", role: info.role ?? "",
                                     label: info.label, visible: true, enabled: true, document: 0)
                guard let id = target, let press = hands.press(copy, id, el) else { return .ambiguous }
                return press() ? .pressed : .failed
            },
            // #368: an AX window that can't be matched or read never lets the strict reread succeed.
            readback: {
                let seen = anyLayer(hands, copy)
                return seen.unknown > 0 ? .notYet("unknown_windows") : readback(seen.windows)
            },
            spend: { hands.spend(key) },
            refuse: refuse)
        return EnsureGeneric.run(bound: EnsureGeneric.Owner(pid: copy.pid, bundle: g.bundle(copy)), limits: g.limits, hands: loop)
    }

    /// The strict rerun after the loop cleared: never a second loop, and the token the loop already spent counts as this
    /// call's one spend (Quill event-a71fdd0d (b)), once. Any other token goes to the real spend.
    static func strictAfterLoop(_ hands: Hands, spent: Bool, key: String) -> Hands {
        var strict = hands
        strict.generic = nil
        strict.actLockHeld = true   // the outer call keeps holding the act lock through the rerun
        guard spent else { return strict }
        var reused = false
        strict.spend = { k in
            if k == key && !reused { reused = true; return true }
            return hands.spend(k)
        }
        return strict
    }

    /// recover's own never-do on top of the guard's (Quill event-a71fdd0d (c)): recover only gets out, so its loop never
    /// presses anything that would join a meeting or its audio.
    static func joins(_ el: IrreversibleGuard.ElementInfo) -> Bool {
        [el.label, el.value ?? "", el.domID ?? ""].contains { $0.range(of: "join", options: .caseInsensitive) != nil }
    }

    /// `--ensure`'s own never-do for its loop (Quill PR #335 r1 (1)): a call for left or muted never joins a meeting,
    /// so its loop refuses any join; only audio_joined and unmuted may join from a pre-join dialog.
    static func ensureRefuse(_ s: State) -> (IrreversibleGuard.ElementInfo) -> Bool {
        switch s {
        case .left, .muted: return joins
        case .audio, .audio_joined, .unmuted, .video: return { _ in false }
        }
    }

    /// What the generic loop's model is told the call is for.
    static func genericGoal(_ s: State) -> String {
        switch s {
        case .left: return "show the Zoom meeting window, so the program can leave the meeting"
        case .audio, .audio_joined: return "show the Zoom meeting window, so the program can join the meeting's audio"
        case .video: return "show the Zoom meeting window"
        case .muted, .unmuted: return "show the Zoom meeting window, so the program can set the microphone"
        }
    }
}
