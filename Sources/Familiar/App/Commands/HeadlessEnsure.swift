import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

/// `--ensure baseline --profile zoom --json` and
/// `--ensure muted|unmuted|left|audio_joined --profile zoom --json --token T --baseline B [--number-stdin] [--deadline SECONDS]`
/// and `--ensure audio --profile zoom --json --baseline B` (read only, 0.10.44, #302)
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
    enum Exit: Int32 { case bindingLost = 11, ambiguous = 12, unknownOutcome = 13, numberMismatch = 14, busy = 20,
                       micOnlyRefused = 21 }

    /// How long after a baseline the first call may still bind a new meeting window.
    static let baselineFresh: TimeInterval = 180

    /// How long after a baseline that never bound `--ensure recover` may still take a new meeting window for that
    /// baseline's (Quill D2, 12-17: 2 h, and only while nobody has touched the Mac since that baseline). A bound
    /// baseline's window is recovered at any age.
    static let recoverWindow: TimeInterval = 2 * 3600

    enum State: String { case muted, unmuted, left, audio, audio_joined }

    /// What `--ensure audio` reads (#302): audio not yet joined (one visible, enabled "join audio" control and no
    /// mute/unmute control), joined (muted or unmuted, read by `audio`), or anything else.
    enum AudioState: Equatable { case notJoined, joined(State), unknown
        var name: String {
            switch self { case .notJoined: "not_joined"; case .joined: "joined"; case .unknown: "unknown" }
        }
    }

    /// The Zoom profile (labels unverified).
    enum Zoom {
        static let bundle = "us.zoom.xos"
        /// The mic control's labels, normalised. "mute my audio" / "unmute my audio": the live read of #335 r6 f3
        /// (Zoom 12-17, "Mute my audio" seen; "Unmute my audio" by symmetry, unverified). "mute audio" / "unmute audio":
        /// the earlier guess, kept.
        static let mute: Set<String> = ["mute audio", "mute my audio"]
        static let unmute: Set<String> = ["unmute audio", "unmute my audio"]
        static let leave = "leave"
        static let leaveConfirm = "leave meeting"
        static let joinAudio = "join audio"
        /// A window holding any of these is a meeting window.
        static let marks: Set<String> = mute.union(unmute).union([leave, leaveConfirm, joinAudio, "end meeting for all"])
        static let numberPrefix = "meeting id"
        /// The audio-join prompt when Zoom shows it in a window of its own (labels unverified).
        static let promptJoin: Set<String> = ["join with computer audio", "join audio by computer"]
        /// Zoom's pre-join test microphone / camera dialog (#298 r7). Labels and shape are a GUESS from David's account
        /// of r7, unverified until a consented live read.
        static let preflight: Set<String> = ["test microphone", "test camera", "test speaker", "test speaker and microphone",
                                             "join with video", "join without video"]
        /// The only controls that ever dismiss that dialog: never a join button.
        static let preflightDismiss: Set<String> = ["close", "cancel"]
    }

    /// What the app profile (`--profile`, only zoom today) says beyond its labels.
    struct Profile {
        /// #367 (Quill 12-18): a sign outside the window list that the app has left the meeting. `left` (exit 0) needs it
        /// on top of a clear window readback; a profile with none can never print exit 0 `left`, only no_left_signal.
        enum IndependentClear {
            /// The copy has no meeting helper process left (`Hands.helpers` reads 0; unreadable is not clear).
            case meetingHelpersGone
        }
        var independentClear: IndependentClear?

        /// Zoom: its meeting helpers (aomhost, CptHost as children of that copy) are gone.
        static let zoom = Profile(independentClear: .meetingHelpersGone)
    }

    /// #367 (Quill 12-18): the `left` readback, shared by the bound path, the already-left route and `recover`.
    /// Exit 0 `left` needs (a) the confirm resolved: the exact "Leave meeting" pressed once, or none ever seen;
    /// (b) the bound window id gone and no meeting or pre-join window on two consecutive polls at least
    /// `clearSpan` apart; (c) the profile's independent clear. Anything else at the deadline is no_left_signal.
    struct LeftReadback {
        static let clearSpan: TimeInterval = 0.3
        let boundID: UInt32
        /// The window ids there just before the press: a confirm is looked for only in the bound window or a new one.
        let before: Set<UInt32>
        /// An exact "Leave meeting" was ever seen in the bound window or a new one.
        private(set) var confirmSeen = false
        /// The confirm's one press was made (whatever it returned); never a second.
        private(set) var confirmTried = false
        /// That press reported success.
        private(set) var confirmed = false
        /// When the current run of clear polls began.
        private(set) var clearSince: Date? = nil

        init(boundID: UInt32, before: Set<UInt32>) { self.boundID = boundID; self.before = before }

        /// The visible exact confirms in the bound window or a window new since the press, with their window ids.
        func confirms(_ all: [Window]) -> [(UInt32, PageElement)] {
            all.filter { $0.id == boundID || !before.contains($0.id) }
                .flatMap { w in controls(w, Zoom.leaveConfirm).map { (w.id, $0) } }
        }

        /// The one confirm to press now, if any: exactly one, enabled, not denied, and not pressed before.
        mutating func toPress(_ all: [Window]) -> (UInt32, PageElement)? {
            let found = confirms(all)
            if !found.isEmpty { confirmSeen = true }
            guard !confirmTried, found.count == 1, let (wid, c) = found.first, c.enabled, !denied(c.label) else { return nil }
            return (wid, c)
        }

        mutating func pressed(_ ok: Bool) { confirmTried = true; confirmed = ok }

        /// One poll: true only when (a), (b) and (c) all hold. Any window of the copy that couldn't be matched to exactly
        /// one window-server window, or couldn't be read, counts as unknown and keeps (b) from holding (Quill 12-18
        /// ruling 2): it may be the meeting or its confirm.
        mutating func left(_ scan: LeftScan, now: Date, independentClear: Bool) -> Bool {
            let all = scan.windows
            if !confirms(all).isEmpty { confirmSeen = true }
            let windowsClear = scan.unknown == 0
                && !all.contains { $0.id == boundID } && !all.contains(where: isMeeting) && !all.contains(where: isPreflight)
            guard windowsClear else { clearSince = nil; return false }
            guard let since = clearSince else { clearSince = now; return false }
            guard now.timeIntervalSince(since) >= Self.clearSpan else { return false }
            return (confirmed || !confirmSeen) && independentClear
        }
    }

    /// The profile's independent clear for this copy, read now; false when the profile has none or it can't be read.
    static func independentClear(_ hands: Hands, _ copy: Copy) -> Bool {
        switch hands.profile.independentClear {
        case nil: return false
        case .meetingHelpersGone?: return hands.helpers(copy) == 0
        }
    }

    /// What a `left` readback sees of one copy (#367, Quill 12-18 ruling 2): its windows matched to a window-server
    /// window on any layer, and how many of its AX windows couldn't be matched to exactly one or couldn't be read.
    struct LeftScan: Equatable {
        var windows: [Window]
        var unknown: Int
    }

    /// The copy's `left` scan: the hands' own when they have one (live: every layer, one pass), else the window list
    /// with nothing unknown.
    static func leftScan(_ hands: Hands, _ copy: Copy) -> LeftScan {
        hands.scan?(copy) ?? LeftScan(windows: hands.windows(copy), unknown: 0)
    }

    /// #368: what every other path sees of one copy: each AX window matched on layer 0 as before, else to the one
    /// window-server window on any layer (a dialog or panel off layer 0), plus the count matched to neither or unread.
    /// The hands' own when they have one, else the window list with nothing unknown.
    static func anyLayer(_ hands: Hands, _ copy: Copy) -> LeftScan {
        hands.anyLayer?(copy) ?? LeftScan(windows: hands.windows(copy), unknown: 0)
    }

    /// #368: the copy's windows on any layer (`anyLayer`), for reads where the unknown count changes nothing.
    static func allWindows(_ hands: Hands, _ copy: Copy) -> [Window] { anyLayer(hands, copy).windows }

    /// Numbers only for the report: the scan's window layers (sorted) and its unknown count (Quill 12-18 ruling 3).
    static func note(_ scan: LeftScan, in report: inout Report) {
        report.window_layers = scan.windows.map(\.layer).sorted()
        report.unknown_windows = scan.unknown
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
        /// The read of this window ran out of budget before the whole window was read.
        var truncated = false
        /// The window is in full screen, or that couldn't be read: `recover` never presses its close button then.
        var fullScreen = false
        /// The window has its own title-bar close button (AXCloseButton) that takes AXPress.
        var closable = false
        /// Which of `elements` is the window's AXDefaultButton (the one Return presses); nil when it has none or it
        /// couldn't be matched to exactly one read button.
        var defaultIndex: Int? = nil
        /// The labels of the window's video tiles (AXTabGroup), read only to tell muted from unmuted when the toolbar is
        /// hidden (#335 r6 f3 F2). Never shown, logged or reported: they hold participants' names.
        var tiles: [String] = []
        /// The window-server layer of the window this one matched (0 for an ordinary window; #367).
        var layer = 0
    }

    /// What a refusal that found no meeting window saw, in counts only: never a label, title or id.
    struct Seen: Codable, Equatable {
        var copies: Int
        var windows: Int
        var truncated: Int
        var marks_visible: Int
        var marks_hidden: Int
        var prompt_windows: Int
        /// Windows showing Zoom's pre-join test microphone / camera dialog (#298 r7; its shape is a guess).
        var preflight_windows: Int? = nil
        /// The copies' running meeting helper processes (aomhost, CptHost; names from r7, unverified); nil when they
        /// can't be counted. A count only: no readback waits on it (Quill 12-17 ruling 3).
        var helpers: Int? = nil
    }

    struct Report: Codable, Equatable {
        var ok: Bool
        var exit: Int32
        var error: String?
        var reason: String?
        var state_before: String?
        var state_after: String?
        /// Only from `--ensure audio` and `audio_joined`: not_joined, joined or unknown.
        var audio_state: String?
        var pressed: Bool?
        /// "verified number" or "token-only".
        var binding: String?
        /// Only from `--ensure baseline`: no other call prints a token.
        var baseline: String?
        /// Only on a refusal that found no meeting window.
        var seen: Seen?
        /// #298 generic path: "generic" when the look-and-act loop ran in this call; nil on the strict path alone.
        var path: String?
        /// The generic loop's steps: the control's own AX label, the strict reread, the front window's owner.
        var steps: [EnsureGeneric.Step]?
        /// Why the generic loop stopped at 16 (no_ax_controls, ambiguous_target, bad_answers).
        var detail: String?
        /// What stopped the call that only a person can clear: `system_prompt` for an OS prompt in front (F3).
        var blocker: String?
        /// The bound meeting window, from the moment this call resolved it against B's binding (or made the first
        /// bind): its copy's pid, that process's start time in ms (the value the binding stores) and its CGWindowID.
        /// Set on success and on every refusal or failure after that point, so a caller can prove the meeting didn't
        /// change from the bind through the readback. nil on `baseline` and `recover`, and on every exit before the
        /// window was resolved (not_bound, ensure_busy, binding_lost reasons, baseline_stale, no_meeting, ...).
        /// Numbers only: never a title, label or meeting number.
        var pid: Int32?
        var pid_started: Int64?
        var window_id: UInt32?
        /// Only from a `left` readback (#367): the layers of the copy's windows at its last poll, sorted, and how many of
        /// its AX windows matched no single window-server window or couldn't be read. Numbers only: no title or id.
        var window_layers: [Int]?
        var unknown_windows: Int?
    }

    /// #298 generic path hands (Quill event-c8ef4d31): nil runs the strict path only, as every test that doesn't set it.
    struct Generic {
        var frontOwner: () -> EnsureGeneric.Owner?
        /// The bundle id of the copy's app, so a Zoom helper's sheet counts as Zoom.
        var bundle: (Copy) -> String?
        /// One plain no-tools model call on the tracked CLI child path, killed at the deadline; nil on any failure.
        var ask: (_ prompt: String, _ deadline: Date) -> String?
        var limits = EnsureGeneric.Limits()

        static let live = Generic(
            frontOwner: { LiveZoom.frontOwner() },
            bundle: { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier },
            ask: { prompt, deadline in
                ClaudeCodeClient(config: Config.load()).oneShot(prompt: prompt, system: EnsureGeneric.system,
                                                               timeout: max(1, deadline.timeIntervalSinceNow))
            })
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
        /// Noteling's own 64-hex key for baseline tokens and the binding file.
        var secret: () -> String
        /// The binding file (`EnsureBindings.file`); its lock is the same path plus `.lock`.
        var store: URL
        var now: () -> Date
        var wait: (TimeInterval) -> Void
        /// Seconds since a person last touched this Mac (IOHIDSystem's HIDIdleTime); nil when it can't be read.
        var idle: () -> TimeInterval? = { nil }
        /// This call already holds the act lock: only the strict rerun after a cleared loop, inside the same call.
        var actLockHeld = false
        /// How many meeting helper processes this copy has running; nil when that can't be read.
        var helpers: (Copy) -> Int? = { _ in nil }
        /// That window's own title-bar close button's AXPress; nil when it has none.
        var close: (Copy, UInt32) -> (() -> Bool)? = { _, _ in nil }
        var generic: Generic? = nil
        /// #367: the `left` readback's view of the copy: its windows on every layer (r7 f4's Leave confirm popover was
        /// off layer 0, inferred) plus the count it couldn't match or read. nil: the window list with nothing unknown.
        /// Read only by the `left` readback, so no other path changes.
        var scan: ((Copy) -> LeftScan)? = nil
        /// #368: every path but the `left` readback: layer 0 first, as before, else any layer; nil: the window list.
        var anyLayer: ((Copy) -> LeftScan)? = nil
        /// The app profile in use (`--profile zoom`).
        var profile: Profile = .zoom

        static let live = Hands(
            trusted: { Permissions.accessibilityGranted },
            copies: { LiveZoom.copies() },
            alive: { LiveZoom.alive($0) },
            windows: { LiveZoom.windows($0) },
            press: { LiveZoom.press($0, $1, $2) },
            spend: { UsedTokens.spend($0) },
            secret: { EnsureKey.hex() ?? "" },
            store: EnsureBindings.file,
            now: { Date() },
            wait: { Thread.sleep(forTimeInterval: $0) },
            idle: { LiveZoom.hidIdle() },
            helpers: { LiveZoom.helpers($0) },
            close: { LiveZoom.close($0, $1) },
            generic: .live,
            scan: { LiveZoom.scan($0) },
            anyLayer: { LiveZoom.anyLayer($0) })
    }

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

    /// Muted or unmuted from the window's tiles: only when exactly ONE tile ends with the suffix (Quill 12-17: other
    /// participants' tiles can carry it too, and reading someone else's is worse than reading nothing). Read-only: never
    /// a mark, never a press target.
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
    /// controls; only when none of either is visible, from the hidden ones.
    static func audio(_ w: Window) -> State? {
        func read(_ find: (Window, Set<String>) -> [PageElement]) -> State? {
            let mute = find(w, Zoom.mute).count, unmute = find(w, Zoom.unmute).count
            if unmute == 1 && mute == 0 { return .muted }
            if mute == 1 && unmute == 0 { return .unmuted }
            return nil
        }
        let shown = controls(w, Zoom.mute).count + controls(w, Zoom.unmute).count
        if shown > 0 { return read(controls) }
        // No mic control at all, shown or hidden (the toolbar hid and took its labels, #335 r6 f3): the one tile.
        if present(w, Zoom.mute).isEmpty && present(w, Zoom.unmute).isEmpty { return tileAudio(w) }
        return read(present)
    }

    /// Both a "join audio" and a mute/unmute control is unknown, never joined. `prompts` is how many audio-join prompt
    /// windows the copy shows besides `w`: one, with neither a "join audio" nor a mute/unmute control in `w`, is not
    /// joined; a prompt next to a joined read is unknown.
    static func audioState(_ w: Window, prompts: Int = 0) -> AudioState {
        let join = controls(w, Zoom.joinAudio)
        let mutes = present(w, Zoom.mute).count + present(w, Zoom.unmute).count
        if prompts > 0 {
            return prompts == 1 && join.isEmpty && mutes == 0 ? .notJoined : .unknown
        }
        if join.isEmpty, let state = audio(w) { return .joined(state) }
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
        case .audio, .audio_joined, .unmuted: return { _ in false }
        }
    }

    /// What the generic loop's model is told the call is for.
    static func genericGoal(_ s: State) -> String {
        switch s {
        case .left: return "show the Zoom meeting window, so the program can leave the meeting"
        case .audio, .audio_joined: return "show the Zoom meeting window, so the program can join the meeting's audio"
        case .muted, .unmuted: return "show the Zoom meeting window, so the program can set the microphone"
        }
    }

    // MARK: - Arguments

    struct Ask: Equatable {
        var baseline = false
        var recover = false
        var state: State = .muted
        var key = ""
        var baselineToken: String?
        var numberStdin = false
        var deadline: TimeInterval = 2
        /// `--mic-only`: strict mic press on an already bound session only (Quill 12-17 M1-M6).
        var micOnly = false
    }

    static func ask(_ args: [String]) -> Result<Ask, HeadlessClick.Usage> {
        func bad(_ m: String) -> Result<Ask, HeadlessClick.Usage> { .failure(HeadlessClick.Usage(message: m)) }
        if args.contains("--number") { return bad("The meeting number comes on stdin (--number-stdin), never as a flag.") }
        if args.contains("--bind") { return bad("There is no --bind: pass the same --baseline B on every call.") }
        let state = HeadlessRead.value(after: "--ensure", in: args), profile = HeadlessRead.value(after: "--profile", in: args)
        let token = HeadlessRead.value(after: "--token", in: args)
        let base = HeadlessRead.value(after: "--baseline", in: args), deadline = HeadlessRead.value(after: "--deadline", in: args)
        for case .some(nil) in [state, profile, token, base, deadline] { return bad("A flag is missing its value.") }
        guard profile == "zoom" else { return bad("--profile takes zoom.") }
        guard args.contains("--json") else { return bad("--ensure needs --json.") }
        var a = Ask()
        a.micOnly = args.contains("--mic-only")
        let micOnlyMisused = HeadlessClick.Usage(message: "--mic-only goes only with --ensure muted or unmuted.")
        if a.micOnly && (state == "baseline" || state == "recover") { return .failure(micOnlyMisused) }
        if state == "baseline" { a.baseline = true; return .success(a) }
        if state == "recover" {
            // Recovery works from Noteling's records alone: no baseline, no number, only a fresh one-use token.
            guard base == nil, !args.contains("--number-stdin") else { return bad("--ensure recover takes no --baseline and no number.") }
            guard let key = token ?? nil, HeadlessClick.isToken(key) else { return bad("--token takes 64 lowercase hex characters.") }
            a.recover = true; a.key = key; a.deadline = 8
            if let d = deadline ?? nil {
                guard let v = Double(d), v > 0, v <= 30 else { return bad("--deadline takes seconds, more than 0 and at most 30.") }
                a.deadline = v
            }
            return .success(a)
        }
        guard let s = (state ?? nil).flatMap(State.init(rawValue:)) else {
            return bad("--ensure takes baseline, muted, unmuted, left, audio, audio_joined or recover.")
        }
        a.state = s
        guard !a.micOnly || s == .muted || s == .unmuted else { return .failure(micOnlyMisused) }
        // `audio` only reads, so it spends nothing and needs no token; one given is checked but never spent.
        if s != .audio || token != nil {
            guard let key = token ?? nil, HeadlessClick.isToken(key) else { return bad("--token takes 64 lowercase hex characters.") }
            a.key = key
        }
        a.baselineToken = base ?? nil
        a.numberStdin = args.contains("--number-stdin")
        a.deadline = s == .left ? 8 : s == .audio_joined ? 5 : 2
        if let d = deadline ?? nil {
            guard let v = Double(d), v > 0, v <= 30 else { return bad("--deadline takes seconds, more than 0 and at most 30.") }
            a.deadline = v
        }
        return .success(a)
    }

    // MARK: - Running

    /// Whether this call may press anything: every state but `baseline` and the read-only `audio`.
    static func acts(_ ask: Ask) -> Bool { ask.recover || (!ask.baseline && ask.state != .audio) }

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
        defer { if actLock >= 0 { close(actLock) } }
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
            guard let g = hands.generic, ask.state != .audio, !ask.micOnly else { return nil }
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
                    // The same window, unchanged and of the same meeting: its tiles may still say muted or unmuted (F2).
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
            if ask.micOnly { return micOnlyRefused("not_recognized") }
            // F2 (Quill 12-17): the bound window lost its toolbar labels, yet one tile says the computer audio is muted
            // or unmuted. That is joined, read only: nothing pressed, no model call.
            if let w = same, ask.state == .audio || ask.state == .audio_joined, !wins.contains(where: isPreflight),
               case .joined(let state) = audioState(w, prompts: wins.filter { $0.id != w.id && isPrompt($0) }.count) {
                report.binding = want == nil ? "token-only" : "verified number"
                report.audio_state = AudioState.joined(state).name
                report.ok = true; report.pressed = false
                report.state_before = state.rawValue; report.state_after = state.rawValue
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
        let before = audio(bound)
        report.state_before = before?.rawValue

        // What to press first.
        let label: Set<String>
        switch ask.state {
        case .audio, .audio_joined:
            let read = audioState(bound, prompts: wins.filter { $0.id != bound.id && isPrompt($0) }.count)
            report.audio_state = read.name
            if case .joined(let state) = read {
                report.ok = true; report.pressed = false; report.state_after = state.rawValue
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
            guard let before else { return fail(Exit.ambiguous.rawValue, "state_unknown") }
            if before == ask.state {
                report.ok = true; report.pressed = false; report.state_after = before.rawValue
                return out()
            }
            // Read from the tile only (no mic control, shown or hidden): never pressed through, as with a hidden one.
            if present(bound, Zoom.mute.union(Zoom.unmute)).isEmpty { return fail(Exit.ambiguous.rawValue, "controls_hidden") }
            label = ask.state == .muted ? Zoom.mute : Zoom.unmute
        case .left:
            label = [Zoom.leave]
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
        while hands.now() < end {
            hands.wait(min(0.1, end.timeIntervalSince(hands.now())))
            switch ask.state {
            case .audio, .audio_joined:
                if let w = allWindows(hands, copy).first(where: { $0.id == bound.id }), case .joined(let state) = audioState(w) {
                    report.ok = true; report.exit = 0; report.audio_state = "joined"; report.state_after = state.rawValue
                    return out()
                }
            case .muted, .unmuted:
                if let w = allWindows(hands, copy).first(where: { $0.id == bound.id }), audio(w) == ask.state {
                    report.ok = true; report.exit = 0; report.state_after = ask.state.rawValue
                    return out()
                }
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
        return fail(Exit.unknownOutcome.rawValue, ask.state == .left ? "no_left_signal" : "no_readback")
    }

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
                    for w in wins where w.id == wid && isMeetingWindow(w) && identity(w, secret: secret) == r.identity { add(copy, w, slot, since: nil) }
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
    static func otherLeaves(_ w: Window) -> Int {
        w.elements.filter { e in e.kind != "text" && e.visible && NoteAnchor.norm(e.label).map {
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
            guard after.contains(where: isMeetingWindow) else { return noMeeting() }
            let again = candidates(records, windows: [(copy, after)], now: started, secret: secret)
            guard again.count == 1, after.filter(isMeetingWindow).count == 1, let only = again.first,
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
        let byClose = control == nil

        if !spent {
            report.pressed = false
            guard hands.spend(ask.key) else { return fail(HeadlessClick.Exit.pageChanged.rawValue, "token_used", nil) }
        }
        // Continuity just before the press: the same copy, the same window, still the only meeting on it, no dialog.
        guard hands.alive(copy), hands.copies().contains(copy) else { return fail(Exit.bindingLost.rawValue, "binding_lost", nil) }
        let now = allWindows(hands, copy)
        guard now.filter(isMeetingWindow).map(\.id) == [bound.id], !now.contains(where: isPreflight),
              let w = now.first(where: { $0.id == bound.id }),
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
                    for slot in only.slots { records[slot]?.left = true }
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

/// The single-flight act lock beside the binding file (`<file>.act-lock`): an exclusive flock taken without waiting.
/// It is never unlocked by hand; closing the descriptor, or the process dying, frees it.
enum EnsureActLock {
    enum Taken: Equatable { case held(Int32), busy, unavailable }

    static func file(for store: URL) -> URL { store.appendingPathExtension("act-lock") }

    static func take(_ file: URL) -> Taken {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            return busy ? .busy : .unavailable
        }
        return .held(fd)
    }
}

/// What each baseline token B is bound to, kept by Noteling between separate `--ensure` calls (0.10.43, Quill's
/// one-token ruling): one owner-only JSON file in the data folder, written whole through a temp file and rename(2),
/// with every read-and-write under an flock on `<file>.lock`. A record is filed under HMAC(ensure-key, B), never B, and
/// holds the baseline time, then the bound pid, start time, CGWindowID and AX identity, an HMAC of the meeting number
/// when one was verified, and `left` once the meeting was left (a tombstone). The whole file carries an HMAC under the
/// same key: a file that can't be read, doesn't parse or fails it is never repaired or rebound; every later call is
/// exit 11 and a baseline is refused until someone removes it.
enum EnsureBindings {
    static var file: URL { Config.dir.appendingPathComponent("ensure-bindings.json") }

    /// A tombstone or a never-bound record is dropped this long after its baseline (well past `baselineFresh`); a bound
    /// one only when its copy is no longer running, too.
    static let keep: TimeInterval = 86_400

    struct Record: Codable, Equatable {
        var at: Int64
        /// The baseline's window ids and copies ("pid_startms"), for `recover`; nil in records from before 0.10.49.
        var ids: [UInt32]? = nil
        var copies: [String]? = nil
        var pid: Int32?
        var started: String?
        var window: UInt32?
        var identity: String?
        var number: String?
        var left: Bool?
    }

    struct Stored: Codable { var v: Int; var records: [String: Record]; var mac: String }

    enum Read: Equatable { case records([String: Record]), invalid }

    static func slot(_ baseline: String, secret: String) -> String { HeadlessClick.mac(secret, "ensure-slot|" + baseline) }

    static func numberMac(_ digits: String, secret: String) -> String { HeadlessClick.mac(secret, "ensure-number|" + digits) }

    private static func body(_ records: [String: Record]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(records)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func seal(_ records: [String: Record], secret: String) -> String? {
        body(records).map { HeadlessClick.mac(secret, "ensure-bindings|" + $0) }
    }

    /// No file is no records; anything else that doesn't verify is `.invalid`.
    static func read(_ file: URL, secret: String) -> Read {
        guard FileManager.default.fileExists(atPath: file.path) else { return .records([:]) }
        guard HeadlessClick.isToken(secret), let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.v == 1,
              let mac = seal(stored.records, secret: secret), mac == stored.mac else { return .invalid }
        return .records(stored.records)
    }

    static func write(_ records: [String: Record], to file: URL, secret: String) -> Bool {
        guard let mac = seal(records, secret: secret),
              let data = try? JSONEncoder().encode(Stored(v: 1, records: records, mac: mac)) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = file.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, file.path) == 0 else { try? fm.removeItem(at: tmp); return false }
        return true
    }

    /// Runs `body` holding the file's exclusive lock; nil when the lock can't be had.
    static func locked<T>(_ file: URL, _ body: () -> T) -> T? {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    static func pruned(_ records: [String: Record], now: Date, alive: (HeadlessEnsure.Copy) -> Bool) -> [String: Record] {
        records.filter { _, r in
            guard now.timeIntervalSince1970 - Double(r.at) / 1000 > keep else { return true }
            guard r.left != true, let pid = r.pid, let started = r.started.flatMap(Double.init) else { return false }
            return alive(HeadlessEnsure.Copy(pid: pid, started: started / 1000))
        }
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
        RunningApp.all(HeadlessEnsure.Zoom.bundle)
            .compactMap { app in startTime(app.processIdentifier).map { HeadlessEnsure.Copy(pid: app.processIdentifier, started: $0) } }
    }

    static func alive(_ copy: HeadlessEnsure.Copy) -> Bool {
        kill(copy.pid, 0) == 0 && startTime(copy.pid).map { HeadlessEnsure.ms($0) == HeadlessEnsure.ms(copy.started) } == true
    }

    /// Zoom's meeting helper processes (names from #298 r6/r7, unverified).
    static let helperNames: Set<String> = ["aomhost", "CptHost"]

    /// How many helper processes this copy has as its direct children; nil when they can't be listed, or when a
    /// child that is still there can't be named (#371: it might be a helper, so the count is unreadable, not lower).
    static func helpers(_ copy: HeadlessEnsure.Copy) -> Int? {
        guard alive(copy) else { return nil }
        var pids = [pid_t](repeating: 0, count: 1024)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(copy.pid), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes >= 0 else { return nil }
        let n = min(Int(bytes) / MemoryLayout<pid_t>.stride, pids.count)
        return countHelpers(Array(pids.prefix(n)), read: readChild)
    }

    /// What reading one child's name gave: its name, gone (it exited after the listing), or there but unnamed.
    enum ChildRead: Equatable { case named(String), gone, unreadable }

    /// The helpers among these children. A child gone since the listing is skipped; one still there whose name
    /// couldn't be read makes the whole count nil (#371, Quill 12-18 ruling 1).
    static func countHelpers(_ pids: [pid_t], read: (pid_t) -> ChildRead) -> Int? {
        var count = 0
        for pid in pids where pid > 0 {
            switch read(pid) {
            case .named(let name): if helperNames.contains(name) { count += 1 }
            case .gone: continue
            case .unreadable: return nil
            }
        }
        return count
    }

    /// The name read's outcome from `proc_name` (nil when it failed) and, after a failure, `kill(pid, 0)` and its
    /// errno: only ESRCH (no such process) is gone; the process still there (0) or not ours to signal (EPERM), or any
    /// other error, is unreadable.
    static func classify(name: String?, kill result: Int32, errno code: Int32) -> ChildRead {
        if let name { return .named(name) }
        return result != 0 && code == ESRCH ? .gone : .unreadable
    }

    private static func readChild(_ pid: pid_t) -> ChildRead {
        var name = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &name, UInt32(name.count)) > 0 { return classify(name: String(cString: name), kill: 0, errno: 0) }
        let result = kill(pid, 0)
        return classify(name: nil, kill: result, errno: result == 0 ? 0 : errno)
    }

    private static func axWindows(_ pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success,
              let list = v as? [AXUIElement] else { return [] }
        return list
    }

    /// One window-server window of a copy: its id, frame and layer.
    struct CGWin: Equatable { var id: UInt32; var bounds: CGRect; var layer: Int }

    /// The copy's window-server windows on every layer (#367: a popover or panel is off layer 0).
    private static func cgAll(_ pid: pid_t) -> [CGWin] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return CGWin(id: id, bounds: bounds, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// The copy's window-server windows on layer 0: the only ones every path but the `left` scan matches.
    private static func cgWindows(_ pid: pid_t) -> [(id: UInt32, bounds: CGRect)] {
        cgAll(pid).filter { $0.layer == 0 }.map { ($0.id, $0.bounds) }
    }

    /// #367 (Quill 12-18 ruling 2): the one window-server window on any layer with this frame (within 2 points, the
    /// unique-frame rule of `windowID`); nil when none or more than one fits, which the `left` scan counts as unknown.
    static func match(_ frame: CGRect?, in cg: [CGWin]) -> CGWin? {
        guard let frame else { return nil }
        let fits = cg.filter { abs($0.bounds.minX - frame.minX) <= 2 && abs($0.bounds.minY - frame.minY) <= 2
            && abs($0.bounds.width - frame.width) <= 2 && abs($0.bounds.height - frame.height) <= 2 }
        return fits.count == 1 ? fits[0] : nil
    }

    /// #298 generic path: the owner of what is in front (EnsureGeneric.frontOwner), from the on-screen window list,
    /// front to back. Reads owner pid, layer and alpha only: never a title, never an AX read of another app.
    static func frontOwner() -> EnsureGeneric.Owner? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let entries: [EnsureGeneric.WindowEntry] = list.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            return EnsureGeneric.WindowEntry(pid: pid, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                             alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
        return EnsureGeneric.frontOwner(entries, ownBundle: Bundle.main.bundleIdentifier,
                                        bundleOf: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
    }

    /// The one window-server window with this frame (within 2 points); nil when none or more than one fits.
    static func windowID(_ frame: CGRect?, in cg: [(id: UInt32, bounds: CGRect)]) -> UInt32? {
        guard let frame else { return nil }
        let fits = cg.filter { abs($0.bounds.minX - frame.minX) <= 2 && abs($0.bounds.minY - frame.minY) <= 2
            && abs($0.bounds.width - frame.width) <= 2 && abs($0.bounds.height - frame.height) <= 2 }
        return fits.count == 1 ? fits[0].id : nil
    }

    static func windows(_ copy: HeadlessEnsure.Copy) -> [HeadlessEnsure.Window] { read(copy, cgWindows(copy.pid)) }

    /// #368: the one window-server window for this frame: the one on layer 0 as `windowID` finds it, else the one on any
    /// layer as `match` finds it (a dialog or panel off layer 0); nil when neither finds exactly one. Every window the
    /// layer-0 list found is still found the same way.
    static func matchAnyLayer(_ frame: CGRect?, in cg: [CGWin]) -> CGWin? {
        let zero = cg.filter { $0.layer == 0 }
        if let id = windowID(frame, in: zero.map { ($0.id, $0.bounds) }) { return zero.first { $0.id == id } }
        return match(frame, in: cg)
    }

    /// #368: every path's view of the copy but the `left` readback's, in one pass: each AX window matched by
    /// `matchAnyLayer` (its layer recorded), and the count matched to none or unread (an unreadable list counts as one).
    static func anyLayer(_ copy: HeadlessEnsure.Copy) -> HeadlessEnsure.LeftScan {
        let axApp = AXUIElementCreateApplication(copy.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v)
        guard status == .success || status == .noValue else { return HeadlessEnsure.LeftScan(windows: [], unknown: 1) }
        let ax = (v as? [AXUIElement]) ?? []
        let cg = cgAll(copy.pid)
        var windows: [HeadlessEnsure.Window] = [], unknown = 0
        for window in ax {
            guard let hit = matchAnyLayer(AXPageNode(element: window).frame, in: cg),
                  var w = readOne(copy, window, hit.id) else { unknown += 1; continue }
            w.layer = hit.layer
            windows.append(w)
        }
        return HeadlessEnsure.LeftScan(windows: windows, unknown: unknown)
    }

    /// #367: the `left` readback's scan, in one pass: every AX window of the copy matched to exactly one window-server
    /// window on any layer (its layer recorded), and the count that matched none or several, or couldn't be read (an
    /// unreadable window list counts as one). r7 f4's Leave confirm (a 248x121 popover) matched no layer-0 window, so
    /// `windows` never returned it (inferred: its layer wasn't read).
    static func scan(_ copy: HeadlessEnsure.Copy) -> HeadlessEnsure.LeftScan {
        let axApp = AXUIElementCreateApplication(copy.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var v: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v)
        guard status == .success || status == .noValue else { return HeadlessEnsure.LeftScan(windows: [], unknown: 1) }
        let ax = (v as? [AXUIElement]) ?? []
        let cg = cgAll(copy.pid)
        var windows: [HeadlessEnsure.Window] = [], unknown = 0
        for window in ax {
            guard let hit = match(AXPageNode(element: window).frame, in: cg),
                  var w = readOne(copy, window, hit.id) else { unknown += 1; continue }
            w.layer = hit.layer
            windows.append(w)
        }
        return HeadlessEnsure.LeftScan(windows: windows, unknown: unknown)
    }

    /// The AX window with this window-server id: matched on layer 0 first, else on any layer as the `left` scan
    /// matches (a popover or panel, #367).
    private static func axWindow(_ pid: pid_t, _ windowID: UInt32) -> AXUIElement? {
        let ax = axWindows(pid)
        let cg0 = cgWindows(pid)
        if let w = ax.first(where: { self.windowID(AXPageNode(element: $0).frame, in: cg0) == windowID }) { return w }
        let all = cgAll(pid)
        return ax.first { match(AXPageNode(element: $0).frame, in: all)?.id == windowID }
    }

    private static func read(_ copy: HeadlessEnsure.Copy, _ cg: [(id: UInt32, bounds: CGRect)]) -> [HeadlessEnsure.Window] {
        axWindows(copy.pid).compactMap { window in
            windowID(AXPageNode(element: window).frame, in: cg).flatMap { readOne(copy, window, $0) }
        }
    }

    /// One AX window read as a `Window` with this window-server id; nil when the read didn't hold still.
    private static func readOne(_ copy: HeadlessEnsure.Copy, _ window: AXUIElement, _ id: UInt32) -> HeadlessEnsure.Window? {
        let node = AXPageNode(element: window)
        let held = PageWalk.whileStill(frame: { node.frame }) { viewport in
            PageWalk.readWindow(window: node, viewport: viewport, budget: PageWalk.Budget())
        }
        guard let result = held.result else { return nil }
        return HeadlessEnsure.Window(id: id, pid: copy.pid, role: AX.string(window, kAXRoleAttribute) ?? "",
                                     subrole: AX.string(window, kAXSubroleAttribute),
                                     identifier: AX.string(window, kAXIdentifierAttribute), elements: result.elements,
                                     truncated: result.truncated, fullScreen: fullScreen(window),
                                     closable: closeButton(window) != nil,
                                     defaultIndex: defaultIndex(AX.element(window, kAXDefaultButtonAttribute).flatMap { AXPageNode(element: $0).frame },
                                                                in: result.elements),
                                     tiles: HeadlessEnsure.tileLabels(node))
    }

    /// Which read element is the window's default button: the one button whose frame is the AXDefaultButton's (within 2
    /// points); nil when the window has none, or none or more than one button fits.
    static func defaultIndex(_ frame: CGRect?, in elements: [PageElement]) -> Int? {
        guard let frame else { return nil }
        let fits = elements.indices.filter { i in
            guard elements[i].role == "AXButton", let f = elements[i].frame else { return false }
            return abs(f.minX - frame.minX) <= 2 && abs(f.minY - frame.minY) <= 2
                && abs(f.width - frame.width) <= 2 && abs(f.height - frame.height) <= 2
        }
        return fits.count == 1 ? fits[0] : nil
    }

    /// AXFullScreen; unreadable counts as full screen, so the close button is never pressed on a guess.
    static func fullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success, let on = value as? Bool else { return true }
        return on
    }

    /// The window's own title-bar close button, when it has one that takes AXPress.
    static func closeButton(_ window: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let button = value as! AXUIElement
        return LivePress.actions(button).contains(kAXPressAction as String) ? button : nil
    }

    /// That window's close button's AXPress (no posted input); nil when it has none.
    static func close(_ copy: HeadlessEnsure.Copy, _ windowID: UInt32) -> (() -> Bool)? {
        let cg = cgWindows(copy.pid)
        guard let window = axWindows(copy.pid).first(where: { self.windowID(AXPageNode(element: $0).frame, in: cg) == windowID }),
              !fullScreen(window), let button = closeButton(window) else { return nil }
        return { AXUIElementPerformAction(button, kAXPressAction as CFString) == .success }
    }

    /// IOHIDSystem's HIDIdleTime in seconds: how long since a person (or posted input) last touched this Mac.
    static func hidIdle() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return nil }
        return value.doubleValue / 1_000_000_000
    }

    /// Walks that window for exactly one enabled control named `element`'s label and returns its AXPress.
    static func press(_ copy: HeadlessEnsure.Copy, _ windowID: UInt32, _ element: PageElement) -> (() -> Bool)? {
        guard let want = NoteAnchor.norm(element.label) else { return nil }
        guard let window = axWindow(copy.pid, windowID) else { return nil }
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
