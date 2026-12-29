import FamiliarContracts

/// What the model says it leaves undone when it gives up on a background task (`task_ending`), for the task's card.
struct TaskEnding: Equatable {
    static let longest = 200
    let stoppedAt: String
    let next: String

    /// Nil unless both lines say something. Each is kept to one short line.
    init?(stoppedAt: String?, next: String?) {
        guard let stoppedAt = Self.line(stoppedAt), let next = Self.line(next) else { return nil }
        self.stoppedAt = stoppedAt
        self.next = next
    }

    /// The model's words as one short line; nil when there are none.
    static func line(_ words: String?) -> String? {
        let line = String((words ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(longest))
        return line.isEmpty ? nil : line
    }
}

/// A step a guard refused or the person declined.
struct TaskRefusal: Equatable {
    /// For the task's card, in the person's words.
    let line: String
    /// What was refused, when the task may still be finished another way; nil when the refusal stands whatever happens
    /// next: the person's no, or a password field.
    var step: String? = nil
    var byPerson = false
}

/// What this request was refused, and whether anything has worked since the last refusal.
struct TaskRefusals {
    private(set) var steps: [String] = []
    private(set) var byPerson = false
    /// One of them can't be got around: the person's no, or a password field.
    private(set) var stand = false
    /// A step after the last refusal was confirmed.
    var worked = false
    /// Something went out that only a look at the window can confirm (a sent message, an opened link).
    var lookOwed = false

    mutating func add(_ refusal: TaskRefusal) {
        if let step = refusal.step { if !steps.contains(step) { steps.append(step) } } else { stand = true }
        byPerson = byPerson || refusal.byPerson
        worked = false
        lookOwed = false
    }
}

/// How a background task that didn't finish is handed back (#306): where it stopped, in the person's words (no codes),
/// and whether one tap may continue it. A refusal (a guard, or the person saying no) is never offered Keep going: a
/// one-tap resume would undo their no. A typed follow-up still continues, since the turn's history is kept.
struct TaskHandback: Equatable {
    let stoppedAt: String
    let canKeepGoing: Bool
    /// The model's own line on where it stopped, when `stoppedAt` is Noteling's (a refusal, a failed step, a limit).
    var also: String? = nil
    /// What to do next, when the model said.
    var next: String? = nil

    /// How a task's reply files: the person's Stop first, then a refusal, then a latched failure, the step limit or a
    /// timeout (handed back), then the model's own report that it gave up (`left`, #428), else a result. That report
    /// never changes an earlier one of these; it only adds its lines. `otherWay` is the card's line when the task was
    /// finished by another route after the refusals: a result, but only at an ordinary end with nothing else left undone.
    static func end(ended: TurnEnd?, stopped: Bool, refusedBy: String?,
                    left: TaskEnding? = nil, otherWay: String? = nil) -> (outcome: BackgroundTaskOutcome, handback: TaskHandback?) {
        if stopped { return (.stopped, nil) }
        func back(_ line: String, keepGoing: Bool) -> TaskHandback {
            TaskHandback(stoppedAt: line, canKeepGoing: keepGoing, also: left?.stoppedAt, next: left?.next)
        }
        if refusedBy != nil, let otherWay, ended?.kind == .answer, onlyRefused(ended) {
            return (.completed, TaskHandback(stoppedAt: otherWay, canKeepGoing: false))
        }
        if let refusedBy { return (.failed, back(refusedBy, keepGoing: false)) }
        if let step = ended?.latchedBy { return (.handedBack, back("\(plainStep(step)) didn't work, so it stopped there.", keepGoing: true)) }
        switch ended?.kind {
        case .toolLimit: return (.handedBack, back("It used all \(ended?.cap ?? 0) steps it gets at a time.", keepGoing: true))
        case .timeout: return (.handedBack, back("It ran out of time.", keepGoing: true))
        default: break
        }
        guard let left else { return (.completed, nil) }
        return (.handedBack, TaskHandback(stoppedAt: left.stoppedAt, canKeepGoing: true, next: left.next))
    }

    /// No computer action failed, and a refused one kept none from running that could have changed something.
    private static func onlyRefused(_ ended: TurnEnd?) -> Bool {
        ended?.latchedBy == nil || (ended?.latchedByRefusal == true && ended?.blockedAction == nil)
    }

    /// The person declined an ask-first approval.
    static func refusal(declined label: String) -> TaskRefusal {
        TaskRefusal(line: "You said no to “\(label)”, so it wasn't done.", byPerson: true)
    }

    /// A guard refused the step outright. The guard's reason, without its accessibility codes in parentheses.
    static func refusal(forbidden why: String) -> TaskRefusal {
        let plain = why.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
        return TaskRefusal(line: "It stopped at something Noteling never does on its own: \(plain).",
                           step: why == IrreversibleGuard.passwordReason ? nil : plain)
    }

    /// The card's line for a task finished by another route: what was refused, then the model's words for the route.
    static func otherWay(refused steps: [String], how: String) -> String {
        "\(steps.count == 1 ? "One step was" : "Some steps were") refused: \(steps.joined(separator: "; ")). \(how)"
    }

    /// A computer step's name as the person would say it.
    static func plainStep(_ name: String) -> String {
        switch name {
        case "left_click", "right_click", "double_click", "triple_click", "middle_click", "click_element", "click": return "A click"
        case "type", "type_text": return "Typing"
        case "key", "hold_key": return "A key press"
        case "scroll": return "Scrolling"
        case "left_click_drag", "drag": return "A drag"
        case "screenshot", "zoom": return "Looking at the screen"
        case "send_message": return "Sending the message"
        case "do_steps": return "A few steps in a row"
        case "set_value": return "Filling in a field"
        default: return "A step"
        }
    }
}
