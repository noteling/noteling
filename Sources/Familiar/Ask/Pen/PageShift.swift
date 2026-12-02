import CoreGraphics

/// Where a page's own things were when its hints were last shown steady: the page's key and the top of each thing on
/// it (its document, not a frame inside) that the page names once only. A later read of the same page says how far
/// the page moved since by where those things are now, whatever moved it: the wheel, a key, the scroll bar.
struct PageReference: Equatable {
    var key: PageKey
    /// By role and name, the top of each such thing below the top of its window (Accessibility's top-left
    /// coordinates), so dragging the window isn't a move of the page.
    var tops: [String: CGFloat]
    /// Whether the page was at its top when the reference was taken (`atTop`); nil when that isn't known.
    var atTop: Bool? = nil

    /// At least this many things of the page found again before a move is told; fewer, and how far it moved is unknown.
    static let fewest = 3
    /// A page that moved by more than this since its reference has moved: a spot kept in the window no longer says
    /// where a control is on it.
    static let movedBy: CGFloat = 8

    /// The page's reference as this read has it; nil for a page with no key, no window, or too few things named once.
    static func of(_ page: PageSnapshot) -> PageReference? {
        guard let key = page.key else { return nil }
        let tops = tops(of: page)
        return tops.count >= fewest ? PageReference(key: key, tops: tops, atTop: atTop(page)) : nil
    }

    /// Whether the page is at its top: fewer than `fewest` named things of its own document with their top on or
    /// above the top edge of the part of it in view. Chrome puts a thing scrolled above the view on that edge, others
    /// above it. Nil with no window or no frame for the page's document: where its top is isn't known.
    static func atTop(_ page: PageSnapshot) -> Bool? {
        guard let window = page.windowFrame, let frame = page.documents.first?.frame else { return nil }
        let area = window.intersection(frame)
        guard !area.isNull, !area.isEmpty else { return nil }
        let above = page.elements.filter { element in
            guard element.document == 0, element.label?.isEmpty == false, let f = element.frame, f.width > 0, f.height > 0 else { return false }
            return f.minY <= area.minY + edgeTolerance
        }
        return above.count < fewest
    }

    /// Whether a hint guessed at its spot in the window may be drawn there: where the page is now is where it was
    /// when the hint was kept. A hint kept partway down the page never is: how far down isn't known. With the page's
    /// reference taken at its top (or with its top unknown), as #179 has it: drawn unless the page moved since. With
    /// none (a fresh page still settling, the pen with hints off), or one taken with the page scrolled (it arrived
    /// so): drawn only when the page is at its top now, or where its top is isn't known. A hint kept before the pen
    /// knew, or when its look didn't say (`atTop` nil), goes as it did before: drawn unless the page moved since its
    /// reference (none: drawn).
    static func guessHolds(kept: Bool?, now: () -> Bool?, reference: PageReference?, moved: () -> Bool) -> Bool {
        if kept == false { return false }
        guard kept != nil else { return reference == nil || !moved() }
        if let reference, reference.atTop != false { return !moved() }
        return now() != false
    }

    /// How a thing of the page is known again: its role and its name.
    static func name(_ role: String, _ label: String) -> String { role + "\u{1F}" + label }

    /// The things of the page's document named once on it, by role and name, with their tops below the window's top;
    /// none for a page with no window. A thing whose top is on the top or bottom edge of the part of the page in view
    /// is left out: Chrome puts a thing out of view there, so it stays put when the page moves (#190). With no frame
    /// for the page's document, no edge is known and every thing counts.
    static func tops(of page: PageSnapshot) -> [String: CGFloat] {
        guard let window = page.windowFrame else { return [:] }
        let area = page.documents.first?.frame.map { window.intersection($0) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
        // Every copy of a name counts toward its being named twice, on an edge or not; only then are the ones on an
        // edge left out, so a name whose one copy is on an edge isn't counted either.
        var tops: [String: CGFloat] = [:], twice: Set<String> = [], edged: Set<String> = []
        for element in page.elements where element.document == 0 {
            guard let label = element.label, !label.isEmpty, let frame = element.frame else { continue }
            let name = name(element.role, label)
            if tops[name] != nil || twice.contains(name) { tops[name] = nil; twice.insert(name); continue }
            tops[name] = frame.minY - window.minY
            if let area, onEdge(frame.minY, of: area) { edged.insert(name) }
        }
        return tops.filter { !edged.contains($0.key) }
    }

    /// How near a top must be to an edge of the part of the page in view to count as on it.
    static let edgeTolerance: CGFloat = 0.5

    /// A top on the top or bottom edge of the part of the page in view.
    static func onEdge(_ top: CGFloat, of area: CGRect) -> Bool {
        abs(top - area.minY) <= edgeTolerance || abs(top - area.maxY) <= edgeTolerance
    }

    /// How far the page scrolled down since the reference (up is negative): the middle of how far each thing found
    /// again moved, so a header that stays put doesn't count. Nil when fewer than `fewest` are found again.
    static func shift(from reference: PageReference, to page: PageSnapshot) -> CGFloat? {
        let now = tops(of: page)
        let moves = reference.tops.compactMap { name, then in now[name].map { then - $0 } }.sorted()
        guard moves.count >= fewest else { return nil }
        return moves[moves.count / 2]
    }

    /// The page moved since the reference, or how far is unknown.
    static func moved(from reference: PageReference, to page: PageSnapshot) -> Bool {
        guard let shift = shift(from: reference, to: page) else { return true }
        return abs(shift) > movedBy
    }
}
