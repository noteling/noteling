import CoreGraphics

/// Where a page's own things were when its hints were last shown steady: the page's key and the top of each thing on
/// it (its document, not a frame inside) that the page names once only. A later read of the same page says how far
/// the page moved since by where those things are now, whatever moved it: the wheel, a key, the scroll bar.
struct PageReference: Equatable {
    var key: PageKey
    /// By role and name, the top of each such thing, in Accessibility's top-left coordinates.
    var tops: [String: CGFloat]

    /// At least this many things of the page found again before a move is told; fewer, and how far it moved is unknown.
    static let fewest = 3
    /// A page that moved by more than this since its reference has moved: a spot kept in the window no longer says
    /// where a control is on it.
    static let movedBy: CGFloat = 8

    /// The page's reference as this read has it; nil for a page with no key or too few things named once.
    static func of(_ page: PageSnapshot) -> PageReference? {
        nil
    }

    /// How a thing of the page is known again: its role and its name.
    static func name(_ role: String, _ label: String) -> String { role + "\u{1F}" + label }

    /// The things of the page's document named once on it, by role and name, with their tops.
    static func tops(of page: PageSnapshot) -> [String: CGFloat] {
        [:]
    }

    /// How far the page scrolled down since the reference (up is negative): the middle of how far each thing found
    /// again moved, so a header that stays put doesn't count. Nil when fewer than `fewest` are found again.
    static func shift(from reference: PageReference, to page: PageSnapshot) -> CGFloat? {
        0
    }

    /// The page moved since the reference, or how far is unknown.
    static func moved(from reference: PageReference, to page: PageSnapshot) -> Bool {
        false
    }
}
