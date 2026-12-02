import AppKit
import ApplicationServices

/// A hint on a named button or link that a big page's read never reached. The page reader stops at its budget
/// (`PageWalk.Budget`), so on a long shopping page the "Add to cart" in front of the person can be past the end of the
/// read, while hidden carousel copies of it ("Add to cart - <another item>") are inside it: the hint is then told
/// as further down the page, or not found, with its control in view. On such a page only, the live page is asked
/// what is under the hint's spot, and the hint goes on it when that is a control of the hint's role, shown, with the
/// hint's own name, or for a hint on pages of a kind a like name (`NoteAnchor.isLikeElement`) on a page that hasn't
/// moved since the hint was kept as `PageReference.guessHolds` has it. A like name alone can't tell the item's own
/// button from a carousel copy for another item that sits at the spot after a scroll; the hint's own name can.
///
/// In three steps, so that no Accessibility call is made on the main thread and placing stays pure:
/// `rescueCandidates` (pure) picks the hints to look for, `rescueHits` (off the main thread) asks the live page,
/// and `rescued` (pure) puts the hints that pass on their controls. A hint already on its control is never looked
/// for, and a hint that passes none is left as it was.
extension WandController {
    typealias Placement = (placed: [PlacedNote], missing: [StickyNote], below: [StickyNote])

    /// A hint to look for under its spot on the live page.
    struct RescueCandidate: Equatable, Sendable {
        var id: String
        var role: String
        /// The middle of the hint's spot, in Accessibility's top-left screen coordinates.
        var point: CGPoint
        /// The part of the page in view: a control outside it is not shown.
        var area: CGRect
    }

    /// At most this many hints looked for on the live page per read: one Accessibility call (and a short climb) each.
    static let rescueLimit = 3

    /// Where on the screen a hint's spot is, on this window: the middle of the rectangle kept as fractions of the
    /// window it was left in, put to this window, in Accessibility's top-left coordinates. One point, nothing around
    /// it: a control at the spot is the hint's only when the point falls on it.
    nonisolated static func rescuePoint(_ anchor: NoteAnchor, window: CGRect?) -> CGPoint? {
        anchor.spot(in: window).map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// The hints of a read that the live page may say more about: on a page read only in part and done loading, left
    /// further down or not found, on a named control that acts (never text, a heading or a picture, whose words
    /// differ from item to item), with a spot inside the part of the page in view. In the order the read left them,
    /// at most `rescueLimit`.
    static func rescueCandidates(_ result: Placement, page: PageSnapshot) -> [RescueCandidate] {
        guard page.truncated, !page.loading, let window = page.windowFrame else { return [] }
        let area = page.documents.first?.frame.map { window.intersection($0) } ?? window
        guard !area.isNull, !area.isEmpty else { return [] }
        var out: [RescueCandidate] = []
        for note in result.below + result.missing {
            guard out.count < rescueLimit else { break }
            let anchor = note.anchor
            guard let role = anchor.role, NoteAnchor.norm(anchor.label) != nil, !NoteAnchor.isForReading(role),
                  let point = rescuePoint(anchor, window: window), area.contains(point) else { continue }
            out.append(RescueCandidate(id: note.id, role: role, point: point, area: area))
        }
        return out
    }

    /// What the live page has under each candidate's spot: the control of its role there or around it, as the page
    /// reader would list it. Off the main thread: one Accessibility call each, and a few to climb.
    nonisolated static func rescueHits(_ candidates: [RescueCandidate], bundleID: String,
                                       hit: (String, CGPoint, String, CGRect) -> PageElement? = ControlSnap.element) -> [String: PageElement] {
        var hits: [String: PageElement] = [:]
        for candidate in candidates {
            if let element = hit(bundleID, candidate.point, candidate.role, candidate.area) { hits[candidate.id] = element }
        }
        return hits
    }

    /// The read with the candidates the live page answered for on their controls: a control shown, of something to
    /// see, of the hint's own role, named, over the hint's spot, by the hint's own name; or, for a hint on pages of a
    /// kind, by a like name, only where a hint guessed at its spot would be drawn (`PageReference.guessHolds`). A
    /// hint put on its control so is not a guess, and isn't moved again by `snapped`. Every other hint stays as the
    /// read left it.
    static func rescued(_ result: Placement, candidates: [RescueCandidate], hits: [String: PageElement], page: PageSnapshot,
                        primaryMaxY: CGFloat, since reference: PageReference? = nil) -> Placement {
        guard !candidates.isEmpty, !hits.isEmpty else { return result }
        let reference = reference.flatMap { $0.key == page.key ? $0 : nil }
        lazy var moved = reference.map { PageReference.moved(from: $0, to: page) } ?? false
        lazy var atTop = PageReference.atTop(page)
        var out = result
        var taken = 0
        for candidate in candidates {
            guard taken < rescueLimit, let hit = hits[candidate.id], let frame = hit.frame,
                  hit.visible, frame.width > 0, frame.height > 0, frame.contains(candidate.point),
                  hit.role == candidate.role, NoteAnchor.norm(hit.label) != nil,
                  let note = (out.below + out.missing).first(where: { $0.id == candidate.id }) else { continue }
            let anchor = note.anchor
            let exact = anchor.matchesElement(role: hit.role, label: hit.label)
            let like = !exact && anchor.pattern != nil && anchor.isLikeElement(role: hit.role, label: hit.label)
            guard exact || like else { continue }
            if like, !PageReference.guessHolds(kept: anchor.atTop, now: { atTop }, reference: reference, moved: { moved }) { continue }
            out.below.removeAll { $0.id == note.id }
            out.missing.removeAll { $0.id == note.id }
            out.placed.append(PlacedNote(note: note, frame: NSRect(x: frame.minX, y: primaryMaxY - frame.maxY, width: frame.width, height: frame.height),
                                         predicted: false, found: true))
            taken += 1
        }
        return out
    }

    /// The log line for a look at the live page: per candidate its role, the size and place of the control found
    /// there (or the spot when none was), and whether the hint went on it. Never a name or any of the page's words.
    static func rescueLog(_ candidates: [RescueCandidate], hits: [String: PageElement], result: Placement) -> String? {
        guard !candidates.isEmpty else { return nil }
        let placed = Set(result.placed.map(\.note.id))
        let parts = candidates.map { candidate -> String in
            let outcome = placed.contains(candidate.id) ? "rescued" : "not"
            guard let frame = hits[candidate.id]?.frame else {
                return "\(candidate.role) none at (\(Int(candidate.point.x)),\(Int(candidate.point.y))) \(outcome)"
            }
            return "\(candidate.role) \(Int(frame.width))x\(Int(frame.height)) at (\(Int(frame.minX)),\(Int(frame.minY))) \(outcome)"
        }
        return "hints: looked on the live page for \(candidates.count): " + parts.joined(separator: "; ")
    }
}

extension ControlSnap {
    /// The control of `role` at a point on the live page, or around it, as the page reader would list it (its name,
    /// shown or not by `area`): the innermost of that role, climbing at most 8 parents. Off the main thread.
    nonisolated static func element(bundleID: String, at point: CGPoint, role: String, area: CGRect) -> PageElement? {
        guard Permissions.accessibilityGranted,
              let app = RunningApp.named(bundleID) else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(axApp, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return nil }
        for _ in 0..<8 {
            if AX.string(element, kAXRoleAttribute) == role {
                return PageWalk.element(AXPageNode(element: element), role: role, document: 0, visibleArea: area)
            }
            guard let parent = AX.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        return nil
    }
}
