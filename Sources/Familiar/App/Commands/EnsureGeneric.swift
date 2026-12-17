import Foundation

/// #298 generic path (Quill scope r2, rulings event-b865e0fa): when the strict reader doesn't know what Zoom shows,
/// `--ensure` and `recover` clear the blocker by look → one press → strict reread. The loop only clears blockers:
/// Leave and mute stay with the strict D1-D3 path (the never-do list refuses them here). Success comes only from the
/// strict readback, never from the model.
enum EnsureGeneric {
    /// The ruled exit numbers. `--ensure` itself uses 11-14 and the session 15.
    enum Exit: Int32 { case cleared = 0, stuck = 16, needsPerson = 17, needsText = 18, neverDo = 19 }

    struct Limits: Equatable {
        var presses = 4
        var wall: TimeInterval = 60
        var calls = 16
    }

    /// Who owns the front window: its pid and its app's bundle id (CGWindowList + NSRunningApplication, no title).
    struct Owner: Codable, Equatable {
        var pid: Int32
        var bundle: String?
    }

    /// One step on stdout: the control's own label (never model text), the strict reread, the front window's owner.
    struct Step: Codable, Equatable {
        var pressed: String?
        var readback: String?
        var owner: Owner?
    }

    /// What one model turn chose.
    enum Move: Equatable {
        case press(IrreversibleGuard.ElementInfo, inSheet: Bool)
        /// Only a name, passcode or meeting-ID field is in the way: nothing is typed.
        case needsText
        /// The model stopped, or said it was done; neither is success.
        case giveUp
        /// The answer was not one of the allowed JSON shapes, or named no listed control: costs the call, presses nothing.
        case bad
        /// The turn itself can't go on (`no_ax_controls`, `ambiguous_target`): 16 with that detail, no model text.
        case stuck(String)
    }

    /// What the press hand did: pressed, the AXPress failed, or the control was missing or not unique at press time.
    enum PressResult: Equatable { case pressed, failed, ambiguous }

    struct Turn: Equatable {
        var move: Move
        /// Tool calls the turn used.
        var calls: Int
        /// The model's free description of what it saw: stderr only, never on stdout.
        var saw: String? = nil
    }

    /// The strict reader's verdict after a press.
    enum Readback: Equatable {
        case reached(String)
        case notYet(String)
        var state: String { switch self { case .reached(let s), .notYet(let s): return s } }
    }

    struct Outcome: Equatable {
        var exit: Int32
        var reason: String
        var steps: [Step]
        /// Why it stopped, for 16 (`no_ax_controls`, `ambiguous_target`, `bad_answers`); nil otherwise.
        var detail: String? = nil
        /// For stderr only.
        var saw: [String]
    }

    struct Hands {
        var now: () -> Date
        /// A person is using this Mac (the same rule as the strict path's user_active).
        var userActive: () -> Bool
        var frontOwner: () -> Owner?
        /// One look-and-choose turn, given the tool calls and the time left.
        var turn: (_ callsLeft: Int, _ deadline: Date) -> Turn
        /// Presses the chosen control in the bound Zoom copy; true when the AXPress went through.
        var press: (IrreversibleGuard.ElementInfo) -> PressResult
        var readback: () -> Readback
    }

    /// One on-screen window from CGWindowList, front to back: owner pid, layer and alpha only (never a title).
    struct WindowEntry: Equatable {
        var pid: Int32
        var layer: Int
        var alpha: Double = 1
    }

    /// Apps whose windows are OS prompts only a person answers (permission, Keychain/authorization, "open this app?").
    static let promptBundles: Set<String> = ["com.apple.UserNotificationCenter", "com.apple.SecurityAgent",
                                             "com.apple.coreservices.uiagent", "com.apple.LocalAuthentication.UIAgent",
                                             "com.apple.accessibility.universalAccessAuthWarn"]

    /// The owner of what is in front: any OS prompt app's window on screen, at any level, comes first; otherwise the
    /// first visible window from the front at a normal level (0 up to, not including, the Dock's 20), skipping
    /// Noteling's own windows (its character floats above everything).
    static func frontOwner(_ windows: [WindowEntry], ownBundle: String?, bundleOf: (Int32) -> String?) -> Owner? {
        let visible = windows.filter { $0.alpha > 0 }
        if let prompt = visible.first(where: { bundleOf($0.pid).map(promptBundles.contains) == true }) {
            return Owner(pid: prompt.pid, bundle: bundleOf(prompt.pid))
        }
        for w in visible where w.layer >= 0 && w.layer < 20 {
            let bundle = bundleOf(w.pid)
            if let own = ownBundle, !own.isEmpty, bundle == own { continue }
            return Owner(pid: w.pid, bundle: bundle)
        }
        return nil
    }

    /// The front window belongs to the bound Zoom app: the same pid, or another process of the same app (Zoom draws
    /// some sheets from a helper). Anything else, or no owner read at all, is for a person.
    static func isBoundApp(_ owner: Owner?, bound: Owner) -> Bool {
        guard let owner else { return false }
        if owner.pid == bound.pid { return true }
        guard let mine = bound.bundle, !mine.isEmpty else { return false }
        return owner.bundle == mine
    }

    /// Look → one press → strict reread, within `limits`. user_active is checked before each turn and before each
    /// press, and so is the front window's owner. A press past a bound is never made.
    static func run(bound: Owner, limits: Limits = Limits(), hands: Hands) -> Outcome {
        let start = hands.now()
        let deadline = start.addingTimeInterval(limits.wall)
        var steps: [Step] = []
        var saw: [String] = []
        var calls = 0
        func end(_ exit: Exit, _ reason: String) -> Outcome { Outcome(exit: exit.rawValue, reason: reason, steps: steps, saw: saw) }
        func userActive() -> Outcome {
            Outcome(exit: HeadlessClick.Exit.userActive.rawValue, reason: "user_active", steps: steps, saw: saw)
        }
        func overBounds() -> Bool { calls > limits.calls || hands.now() > deadline }
        while true {
            if steps.count >= limits.presses || calls >= limits.calls || hands.now() >= deadline { return end(.stuck, "generic_stuck") }
            if hands.userActive() { return userActive() }
            let before = hands.frontOwner()
            guard isBoundApp(before, bound: bound) else {
                steps.append(Step(pressed: nil, readback: nil, owner: before))
                return end(.needsPerson, "needs_person")
            }
            let turn = hands.turn(limits.calls - calls, deadline)
            calls += turn.calls
            if let s = turn.saw, !s.isEmpty { saw.append(s) }
            switch turn.move {
            case .giveUp, .bad, .stuck:
                return end(.stuck, "generic_stuck")
            case .needsText:
                return end(.needsText, "needs_text")
            case .press(let info, let inSheet):
                if overBounds() { return end(.stuck, "generic_stuck") }
                if case .forbidden = IrreversibleGuard.classifyPress(info, inSheet: inSheet, declared: [], warningNoteLabels: [], ensure: true) {
                    steps.append(Step(pressed: nil, readback: nil, owner: before))
                    return end(.neverDo, "never_do_refused")
                }
                if hands.userActive() { return userActive() }
                let now = hands.frontOwner()
                guard isBoundApp(now, bound: bound) else {
                    steps.append(Step(pressed: nil, readback: nil, owner: now))
                    return end(.needsPerson, "needs_person")
                }
                let pressed = hands.press(info) == .pressed
                let back = hands.readback()
                steps.append(Step(pressed: pressed ? info.label : nil, readback: back.state, owner: now))
                if case .reached = back { return end(.cleared, "generic_cleared") }
            }
        }
    }

    // MARK: the model turn (Quill event-c8ef4d31): one plain call, no tools; the model only names an index.

    /// One pressable control as the model sees it, numbered from 1 in the prompt.
    struct Control: Equatable {
        var info: IrreversibleGuard.ElementInfo
        var inSheet: Bool
    }

    /// One read of the bound copy's front window: its pressable controls and its static text (untrusted, model only).
    struct Snapshot: Equatable {
        var controls: [Control]
        var text: String
    }

    enum Answer: Equatable { case press(Int), needsText, giveUp, bad }

    static let textCap = 2048
    static let controlCap = 40
    static let labelCap = 80

    /// The pressable controls and the static text of one strict-reader window. STUB.
    static func snapshot(_ window: HeadlessEnsure.Window) -> Snapshot { Snapshot(controls: [], text: "") }

    /// The one prompt: goal, numbered controls, capped window text marked as data, and the only allowed answers. STUB.
    static func prompt(_ snap: Snapshot, goal: String) -> String { "" }

    /// The model's answer: exactly one allowed JSON shape, with a 1-based index into `count` controls. STUB.
    static func parse(_ raw: String?, count: Int) -> Answer { .giveUp }

    /// The `Hands.turn` made from a fresh look and one model call. STUB.
    static func modelTurn(goal: String, look: @escaping () -> Snapshot,
                          ask: @escaping (_ prompt: String, _ deadline: Date) -> String?) -> (Int, Date) -> Turn {
        { _, _ in Turn(move: .giveUp, calls: 1) }
    }
}
