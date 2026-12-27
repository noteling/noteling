import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

extension HeadlessEnsure {
    enum Exit: Int32 { case bindingLost = 11, ambiguous = 12, unknownOutcome = 13, numberMismatch = 14, busy = 20,
                       micOnlyRefused = 21 }

    /// How long after a baseline the first call may still bind a new meeting window.
    static let baselineFresh: TimeInterval = 180

    /// How long after a baseline that never bound `--ensure recover` may still take a new meeting window for that
    /// baseline's (Quill D2, 12-17: 2 h, and only while nobody has touched the Mac since that baseline). A bound
    /// baseline's window is recovered at any age.
    static let recoverWindow: TimeInterval = 2 * 3600

    enum State: String { case muted, unmuted, left, audio, audio_joined, video
        /// Only looks: no token, no act lock, no press.
        var readOnly: Bool { self == .audio || self == .video }
    }

    /// What `--ensure video` reads (#410). Unknown is never off.
    enum VideoState: String { case on, off, unknown }

    /// What `--ensure audio` reads (#302): audio not yet joined (one visible, enabled "join audio" control and no
    /// mute/unmute control), joined (muted or unmuted, read by `audio`), or anything else.
    /// joined(nil): computer audio is joined, and nothing says for certain whether our microphone is on.
    enum AudioState: Equatable { case notJoined, joined(State?), unknown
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
        /// The names of the controls inside those tiles (each has a profile button): the ones that stay named while the
        /// toolbar is hidden (#410). Never shown, logged or reported: they hold participants' names.
        var tileControls: [String] = []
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
        /// Only from `--ensure video`: on, off or unknown.
        var video_state: String?
        /// Why it is unknown: no_item, disagree, menu_only, windows, read_truncated or no_helpers.
        var video_detail: String?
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
        /// #410: whether the one video item of the copy's own Meeting menu says the camera is on, read without opening the
        /// menu; nil when there isn't exactly one.
        var videoItem: (Copy) -> Bool? = { _ in nil }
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
            anyLayer: { LiveZoom.anyLayer($0) },
            videoItem: { LiveZoom.menuBar($0).flatMap { HeadlessEnsure.videoItem(in: $0) } })
    }
}
