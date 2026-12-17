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
    }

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
        var press: (IrreversibleGuard.ElementInfo) -> Bool
        var readback: () -> Readback
    }

    static func run(bound: Owner, limits: Limits = Limits(), hands: Hands) -> Outcome {
        Outcome(exit: Exit.stuck.rawValue, reason: "generic_stuck", steps: [], saw: [])
    }
}
