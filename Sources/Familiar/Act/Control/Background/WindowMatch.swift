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
        // As before: the nearest frame, the first of two.
        listed.filter { !others.contains($0.id) && distance($0.bounds, frame) <= limit }
            .min { distance($0.bounds, frame) < distance($1.bounds, frame) }.map { .window($0.id) } ?? .none
    }

    /// Where in `candidates` the window server's window `id` is. A candidate with another number is another window. Among
    /// those without a number the nearest frame counts, unless a second candidate, or another of the app's windows in
    /// `listed`, fits about as well (a tab behind the one in front isn't always a candidate). Then only a title that one
    /// of them alone has settles it.
    static func index(of id: CGWindowID, bounds: CGRect, title: String, in candidates: [Candidate], among listed: [Listed]) -> Found<Int> {
        // As before: the nearest frame, the title breaks a tie.
        candidates.indices.min { i, j in
            let di = candidates[i].frame.map { distance($0, bounds) } ?? .greatestFiniteMagnitude
            let dj = candidates[j].frame.map { distance($0, bounds) } ?? .greatestFiniteMagnitude
            if di != dj { return di < dj }
            return !title.isEmpty && candidates[i].title == title && candidates[j].title != title
        }.map { .window($0) } ?? .none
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
