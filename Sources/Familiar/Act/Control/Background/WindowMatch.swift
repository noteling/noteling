import ApplicationServices

/// Which of the window server's windows an Accessibility window is, and the other way round. Both must name the same
/// window: the picture and clicks at a point go by the server's number, presses and keys by the element. The frame alone
/// can't tell two windows of the same size and place apart (#458).
enum WindowMatch {
    enum Found<Window: Equatable>: Equatable {
        case window(Window), none
        /// Two or more fit about equally well.
        case unclear
    }

    /// A window as the window server lists it. `title` is empty without permission to record the screen.
    struct Listed {
        let id: CGWindowID
        let bounds: CGRect
        var title = ""
        var onScreen = true
    }

    /// A window or sheet as Accessibility lists it. `number` is nil when macOS didn't give it.
    struct Candidate { let number: CGWindowID?; let frame: CGRect?; let title: String }

    /// How much two frames may differ (`distance`) and still look like the same place.
    static let near: CGFloat = 8

    /// The number of the window with this frame. macOS's own answer counts when it is one of `listed`, the app's windows.
    /// Without one the nearest frame does, unless a second window fits about as well. Of those, `inFront` takes the only
    /// one on screen: the tabs behind the one in front share its frame but aren't on screen.
    static func number(known: CGWindowID?, frame: CGRect, among listed: [Listed], except others: Set<CGWindowID> = [],
                       within limit: CGFloat = .infinity, inFront: Bool = false) -> Found<CGWindowID> {
        if let known, listed.contains(where: { $0.id == known }) { return others.contains(known) ? .none : .window(known) }
        let nearest = listed.filter { !others.contains($0.id) }.map { (window: $0, off: distance($0.bounds, frame)) }
            .filter { $0.off <= limit }.sorted { $0.off < $1.off }
        guard let first = nearest.first else { return .none }
        let fits = nearest.filter { $0.off - first.off <= near }
        if fits.count == 1 { return .window(first.window.id) }
        let seen = fits.filter(\.window.onScreen)
        return inFront && seen.count == 1 ? .window(seen[0].window.id) : .unclear
    }

    /// Where in `candidates` the window server's window `id` is. A candidate with another number is another window. Among
    /// those without a number the nearest frame counts, unless a second candidate, or another of the app's windows in
    /// `listed`, fits about as well (a tab behind the one in front isn't always a candidate). Then only a title that one
    /// of them alone has settles it.
    static func index(of id: CGWindowID, bounds: CGRect, title: String, in candidates: [Candidate], among listed: [Listed]) -> Found<Int> {
        if let i = candidates.firstIndex(where: { $0.number == id }) { return .window(i) }
        let nearest = candidates.indices.filter { candidates[$0].number == nil }
            .map { i in (i: i, off: candidates[i].frame.map { distance($0, bounds) } ?? .greatestFiniteMagnitude) }
            .sorted { $0.off < $1.off }
        guard let first = nearest.first else { return .none }
        let fits = nearest.filter { $0.off - first.off <= near }
        let taken = Set(candidates.compactMap(\.number) + [id])
        let rivals = listed.filter { other in
            !taken.contains(other.id) && fits.contains { fit in
                candidates[fit.i].frame.map { distance($0, other.bounds) <= fit.off + near } ?? false
            }
        }
        if fits.count == 1, rivals.isEmpty { return .window(first.i) }
        let named = fits.filter { !title.isEmpty && candidates[$0.i].title == title }
        return named.count == 1 && !rivals.contains { $0.title == title } ? .window(named[0].i) : .unclear
    }

    /// A window with a row of tabs, as Accessibility lists it: only the tab in front is a window there, the others are buttons.
    struct Tabbed {
        struct Tab { let title: String; let selected: Bool }
        let frame: CGRect?
        let tabs: [Tab]
    }

    /// Whether `window`, which isn't among the app's Accessibility windows, is a tab behind another one (#462): off
    /// screen, as large as a window with tabs, and one of its tabs that isn't in front has the same title. The place says
    /// nothing: moving the window leaves the tabs behind where they were. A window on another Space is no Accessibility
    /// window either and can have the same size and title, so there may be no more such windows in `listed` than tabs
    /// behind with that title; `shown` are the Accessibility windows' numbers. Without a title (no permission to record
    /// the screen) there is no telling.
    static func isTabBehind(_ window: Listed, in tabbed: [Tabbed], among listed: [Listed], shown: Set<CGWindowID>) -> Bool {
        guard !window.onScreen, !window.title.isEmpty else { return false }
        func behind(_ front: Tabbed) -> Int { front.tabs.filter { !$0.selected && $0.title == window.title }.count }
        let sameSize = tabbed.contains { front in
            behind(front) > 0 && front.frame.map { abs($0.width - window.bounds.width) + abs($0.height - window.bounds.height) <= near } ?? false
        }
        let alike = listed.filter { !$0.onScreen && $0.title == window.title && !shown.contains($0.id) }
        return sameSize && alike.count <= tabbed.map(behind).reduce(0, +)
    }

    /// How the row of tabs macOS puts on a window is read, so it can be tested without an app: a tab group right under the
    /// window, with a button for each tab. A tab that doesn't say whether it is in front counts as in front.
    struct TabReading<Element> {
        let children: (Element) -> [Element]
        let role: (Element) -> String?
        let title: (Element) -> String?
        let selected: (Element) -> Bool?

        func tabs(on window: Element) -> [Tabbed.Tab] {
            children(window).filter { role($0) == kAXTabGroupRole }.flatMap(children).filter { role($0) == kAXRadioButtonRole }
                .map { .init(title: title($0) ?? "", selected: selected($0) ?? true) }
        }
    }

    /// How an element's place in its app is read, so the rule can be tested without an app.
    struct ElementReading<Element> {
        let window: (Element) -> Element?
        let parent: (Element) -> Element?
        let role: (Element) -> String?
        let same: (Element, Element) -> Bool

        /// Whether an element the app found at a point belongs to `target`. One in another window doesn't, nor in a sheet
        /// on another. A menu hangs on the app and says no window: it counts, as it is in front of them all.
        func contains(_ element: Element, in target: Element) -> Bool {
            let its = window(element)
            if let its, same(its, target) { return true }
            var node = element
            for _ in 0..<128 {
                if same(node, target) { return true }
                let kind = role(node)
                if kind == kAXApplicationRole { return its == nil }
                guard kind != kAXWindowRole, let up = parent(node) else { return false }
                node = up
            }
            return false
        }
    }

    static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    /// macOS's own answer for a window or sheet. A private call, looked up at run time like the SkyLight ones; nil when
    /// it is missing or doesn't know.
    static func number(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let ask, ask(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    private typealias Ask = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let ask: Ask? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: Ask.self) }
}
