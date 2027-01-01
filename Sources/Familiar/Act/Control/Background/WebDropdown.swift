import AppKit
import ApplicationServices

/// Chooses an option in a web page's dropdown (a `<select>`) in the background (#483): opens the list, reads the names,
/// presses the option and closes the list. In Chrome that takes the keyboard from the person for about half a second and
/// a key pressed then is lost, so it runs only after a pause of theirs and stops if they come back before the press.
/// Nothing is tried a second time and an old choice is never set back.
@MainActor
struct WebDropdown<Element> {
    static var role: String { "AXPopUpButton" }

    /// The names of an open list; `usable` is nil when that can't be read.
    struct Option { let element: Element; let name: String; let usable: Bool? }

    enum Outcome: Equatable {
        case chosen(personCame: Bool)
        /// Nothing was chosen.
        case notOpened, unreadable, notThere, twice, greyedOut, closed, personCame, personClicked, stopped
        /// The option was pressed; what the dropdown shows now, nil when it can't be told.
        case unclear(shows: String?, personCame: Bool)
        /// The list didn't close, whether or not the option was pressed.
        case stillOpen(pressed: Bool)

        /// For the log: never an option's name or other text of the page.
        var logged: String {
            func and(_ came: Bool) -> String { came ? " person_came" : "" }
            return switch self {
            case .chosen(let came): "chosen" + and(came)
            case .notOpened: "not_opened"
            case .unreadable: "unreadable"
            case .notThere: "no_option"
            case .twice: "twice"
            case .greyedOut: "greyed_out"
            case .closed: "closed"
            case .personCame: "person_came"
            case .personClicked: "person_clicked"
            case .stopped: "stopped"
            case .unclear(let shows, let came): (shows == nil ? "unclear" : "shows_other") + and(came)
            case .stillOpen(let pressed): pressed ? "still_open pressed" : "still_open"
            }
        }
    }

    /// Whether the list is open; nil when that can't be read.
    var isOpen: (Element) -> Bool?
    var options: (Element) -> [Option]
    var optionCount: (Element) -> Int
    var open: (Element) -> Void
    var press: (Element) -> Void
    var escape: () -> Void
    /// What the dropdown shows, looked up afresh on the page.
    var shows: () -> String?
    /// Whether the person used the keyboard or a mouse button since that time.
    var personCameSince: (Date) -> Bool
    var isStopped: () -> Bool
    /// Whether the person has clicked in the dropdown's window since the list was asked for.
    var personClicked: () -> Bool = { false }
    /// The list was asked for and hasn't opened: it still can, on a page that was busy (`LateList`).
    var mayOpenLate: () -> Void = {}
    var now: () -> Date = { Date() }
    var pause: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    static var openLimit: TimeInterval { 5 }
    static var readLimit: TimeInterval { 1 }
    static var closeLimit: TimeInterval { 2 }
    static var resultLimit: TimeInterval { 2 }
    private static var step: TimeInterval { 0.01 }

    func choose(_ name: String, in dropdown: Element) async -> Outcome {
        if isStopped() { return .stopped }
        let began = now()
        open(dropdown)
        _ = await wait(Self.openLimit, until: { isOpen(dropdown) == true || isStopped() })
        guard isOpen(dropdown) == true else {
            mayOpenLate()
            return isStopped() ? .stopped : .notOpened
        }
        // They may have clicked the dropdown themselves meanwhile; that click can be reported a moment after the list opens.
        if personCameSince(began) { await pause(0.05) }
        if personClicked() { return .personClicked }
        let failure = await pressOption(name, in: dropdown, since: began)
        if failure == nil { _ = await wait(0.15, until: { isOpen(dropdown) == false }) }
        // Only to a list that is still open: elsewhere on a page Escape could close something of the page's.
        if isOpen(dropdown) == true { escape() }
        guard await wait(Self.closeLimit, until: { isOpen(dropdown) == false }) else { return .stillOpen(pressed: failure == nil) }
        if let failure { return failure }
        var last: String?
        let done = await wait(Self.resultLimit, until: { last = shows(); return last == name })
        let came = personCameSince(began)
        return done ? .chosen(personCame: came) : .unclear(shows: last, personCame: came)
    }

    /// Nil once the option was pressed; otherwise why nothing was.
    private func pressOption(_ name: String, in dropdown: Element, since began: Date) async -> Outcome? {
        if personCameSince(began) { return .personCame }
        var read: [Option] = []
        // A long list can still be filling: the same number of options twice in a row.
        let settled = await wait(Self.readLimit, until: {
            read = options(dropdown)
            return !read.isEmpty && optionCount(dropdown) == read.count
        })
        guard settled else { return .unreadable }
        let named = read.filter { $0.name == name }
        guard let option = named.first else { return .notThere }
        guard named.count == 1 else { return .twice }
        guard let usable = option.usable else { return .unreadable }
        guard usable else { return .greyedOut }
        if isStopped() { return .stopped }
        guard isOpen(dropdown) == true else { return .closed }
        // Last, with nothing between it and the press.
        if personCameSince(began) { return .personCame }
        press(option.element)
        return nil
    }

    /// The dropdown that was used, on the page as it is now: itself, or the only one like it, which the page may have
    /// drawn in its place. Walks from the top like find_on_screen. On a page too long to be read to its end "the only
    /// one" proves nothing, so there only the used one itself counts. Nil when it can't be told.
    static func current(of used: Element, under root: Element, children: (Element) -> [Element], isDropdown: (Element) -> Bool,
                        fits: (Element) -> Bool, same: (Element, Element) -> Bool) -> Element? {
        var fitting: [Element] = [], stack = [root], seen = 0
        while seen < 3000, let node = stack.popLast() {   // the limit first: a node taken off at the limit would be missed
            seen += 1
            if isDropdown(node) {
                if fits(node) { fitting.append(node) }
                continue
            }
            stack += children(node).reversed()
        }
        return fitting.first { same($0, used) } ?? (stack.isEmpty && fitting.count == 1 ? fitting.first : nil)
    }

    private func wait(_ limit: TimeInterval, until done: () -> Bool) async -> Bool {
        let end = now().addingTimeInterval(limit)
        while !done() {
            if now() >= end { return false }
            await pause(Self.step)
        }
        return true
    }
}

extension WebDropdown where Element == AXUIElement {
    static func live(pid: pid_t, shows: @escaping () -> String?, personCameSince: @escaping (Date) -> Bool, isStopped: @escaping () -> Bool) -> Self {
        Self(isOpen: isExpanded,
             options: { items($0).map { Option(element: $0, name: name($0), usable: flag($0, kAXEnabledAttribute)) } },
             optionCount: { items($0).count },
             open: { _ = AXUIElementPerformAction($0, kAXPressAction as CFString) },
             press: { _ = AXUIElementPerformAction($0, kAXPressAction as CFString) },
             escape: { PidEvents.press(pid: pid, code: 53, flags: []) },
             shows: shows, personCameSince: personCameSince, isStopped: isStopped)
    }

    /// The dropdown's own options, wherever they are below it (a group of options has its own level).
    private static func items(_ dropdown: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = [], stack = AX.children(dropdown), seen = 0
        while seen < 3000, let el = stack.popLast() {
            seen += 1
            if AX.string(el, kAXRoleAttribute) == "AXMenuItem" { out.append(el) }
            stack += AX.children(el)
        }
        return stack.isEmpty ? out : []   // too much to read: the name could be there twice
    }

    private static func isExpanded(_ el: AXUIElement) -> Bool? {
        var v: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(el, kAXExpandedAttribute as CFString, &v)
        // The page has taken the dropdown away, and its list with it.
        if error == .invalidUIElement { return false }
        return error == .success ? (v as? NSNumber)?.boolValue : nil
    }

    private static func name(_ el: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].lazy.compactMap { AX.string(el, $0) }.first { !$0.isEmpty } ?? ""
    }

    private static func flag(_ el: AXUIElement, _ attribute: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.boolValue
    }
}
