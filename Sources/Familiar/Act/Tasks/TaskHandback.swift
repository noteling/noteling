import FamiliarContracts

/// What the model says it leaves undone when it gives up on a background task (`task_ending`), for the task's card.
struct TaskEnding: Equatable {
    static let longest = 200
    let stoppedAt: String
    let next: String
}

/// How a background task that didn't finish is handed back (#306): where it stopped, in the person's words (no codes),
/// and whether one tap may continue it. A refusal (a guard, or the person saying no) is never offered Keep going: a
/// one-tap resume would undo their no. A typed follow-up still continues, since the turn's history is kept.
struct TaskHandback: Equatable {
    let stoppedAt: String
    let canKeepGoing: Bool

    /// How a task's reply files: the person's Stop first, then a refusal, then a latched failure, the step limit or a
    /// timeout (handed back), else a result.
    static func end(ended: TurnEnd?, stopped: Bool, refusedBy: String?) -> (outcome: BackgroundTaskOutcome, handback: TaskHandback?) {
        if stopped { return (.stopped, nil) }
        if let refusedBy { return (.failed, TaskHandback(stoppedAt: refusedBy, canKeepGoing: false)) }
        guard let ended else { return (.completed, nil) }
        if let step = ended.latchedBy {
            return (.handedBack, TaskHandback(stoppedAt: "\(plainStep(step)) didn't work, so it stopped there.", canKeepGoing: true))
        }
        switch ended.kind {
        case .toolLimit: return (.handedBack, TaskHandback(stoppedAt: "It used all \(ended.cap) steps it gets at a time.", canKeepGoing: true))
        case .timeout: return (.handedBack, TaskHandback(stoppedAt: "It ran out of time.", canKeepGoing: true))
        default: return (.completed, nil)
        }
    }

    /// The person declined an ask-first approval.
    static func refusal(declined label: String) -> String { "You said no to “\(label)”, so it wasn't done." }

    /// A guard refused the step outright. The guard's reason, without its accessibility codes in parentheses.
    static func refusal(forbidden why: String) -> String {
        let plain = why.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
        return "It stopped at something Noteling never does on its own: \(plain)."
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
