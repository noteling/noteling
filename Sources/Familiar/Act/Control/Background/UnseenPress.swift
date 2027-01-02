import AppKit

/// What a box or a dropdown shows, as Accessibility has it.
enum Shown: Equatable {
    case ticked, notTicked, partlyTicked, text(String)

    var words: String {
        switch self {
        case .ticked: return "ticked"
        case .notTicked: return "not ticked"
        case .partlyTicked: return "partly ticked"
        case .text(let s): return "showing “\(s.prefix(60))”"
        }
    }

    /// Controls whose value is their tick.
    static let tickRoles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch"]

    /// Nil for any other control. `value` is asked for only when the role has a state to tell.
    static func read(role: String?, subrole: () -> String?, names: () -> [String], value: () -> String?) -> Shown? {
        switch role {
        case let role? where tickRoles.contains(role):
            guard subrole() != "AXTabButton" else { return nil }
            switch value() {
            case "1": return .ticked
            case "0": return .notTicked
            case "2": return .partlyTicked
            default: return nil
            }
        case "AXPopUpButton":
            guard let v = value(), !v.isEmpty, ScreenText.safeValue(v, role: role, subrole: subrole(), names: names()) else { return nil }
            return .text(v)
        default: return nil
        }
    }

    /// On a hidden page Accessibility can be behind too. What reads as before the press proves nothing; without a reading
    /// from before, only "ticked" is taken as news.
    func mayBeOld(since was: Shown?) -> Bool {
        if let was { return self == was }
        return self != .ticked && self != .partlyTicked
    }
}

/// A press, click or key whose result couldn't be seen (#487).
struct UnseenPress {
    /// Nil for a key (nobody knows what it changed) and after a scroll.
    var point: CGPoint?
    var frame: CGRect?
    var element: AXUIElement?
    var was: Shown?
    let window: CGWindowID
    let windowFrame: CGRect
    let title: String
    /// When Noteling stopped looking for the result.
    let noted = Date()
    /// The next press there was held back; the one after it goes through.
    var wasHeld = false

    /// The page it was sent to is still there, as far as its window tells.
    func isIn(_ target: TargetWindow) -> Bool {
        window == target.cgWindowID && windowFrame == target.frameCG && title == target.title
    }

    func isAt(_ p: CGPoint?, frame other: CGRect?, element el: AXUIElement?) -> Bool {
        if let element, let el, CFEqual(element, el) { return true }
        guard let point else { return false }
        if other?.contains(point) == true { return true }
        guard let p else { return false }
        return frame?.contains(p) == true || hypot(p.x - point.x, p.y - point.y) <= 6
    }
}
