import AppKit
import Foundation
import Testing
@testable import Familiar

/// The bubble's glance counts and lists the hints a click on the page shows: those on their controls, and those down
/// the window's right edge, as many as fit there. Not every hint kept for the page: one that a click then doesn't show
/// would tell the person something that isn't there. Hints past the edge's few say nothing in ordinary use.
@Suite @MainActor
struct GlanceShownTests {
    static let url = "https://portal.example.test/submission?id=7"
    /// The browser window, in Accessibility's top-left coordinates, on a screen 1,000 high.
    nonisolated static let window = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    static let top: CGFloat = 1_000

    static func hint(_ id: String, _ label: String) -> StickyNote {
        var anchor = NoteStore.sceneAnchor(bundleID: "com.google.Chrome", windowTitle: "Portal", url: url)
        anchor.role = "AXButton"
        anchor.label = label
        return StickyNote(id: id, anchor: anchor, kind: "tip", text: "Hint on \(label)", by: "Yang", at: "2026-11-30", confirmed: "2026-11-30")
    }

    static func button(_ label: String, y: CGFloat, visible: Bool = true) -> PageElement {
        PageElement(kind: "thing", role: "AXButton", label: label, frame: CGRect(x: 100, y: y, width: 120, height: 30),
                    visible: visible, enabled: true, document: 0)
    }

    static func page(_ elements: [PageElement], window: CGRect? = GlanceShownTests.window) -> PageSnapshot {
        PageSnapshot(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Portal",
                     documents: [PageDocument(url: url, frame: Self.window)],
                     elements: elements, selectedText: nil, windowFrame: window, truncated: false, elapsed: 0)
    }

    static let submitAndSave = page([button("Submit", y: 200), button("Save", y: 260)])

    /// The click's own result on the same page: tags on their controls, stickers down the edge.
    static func click(_ notes: [StickyNote], on page: PageSnapshot) -> (tags: [String], edge: [String]) {
        let placed = WandController.place(notes, page: page, primaryMaxY: top)
        let window = page.windowFrame.map { NSRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
        let unplaced = placed.missing + placed.below
        let edge = window.map { WandController.atEdge(unplaced, of: $0, below: Set(placed.below.map(\.id))) } ?? []
        return (placed.placed.map(\.note.id), edge.map(\.note.id))
    }

    // MARK: - What the glance counts

    @Test func aHintWhoseControlIsNotOnThePageIsCountedAsTheClickShowsItAtTheEdge() {
        let notes = [Self.hint("a", "Submit"), Self.hint("b", "Save"), Self.hint("c", "Import from spreadsheet")]
        let (reading, _) = HintsController.reading(notes, page: Self.submitAndSave, primaryMaxY: Self.top)
        // A click shows two tags and one "Not on your screen" sticker: the glance says three, and lists those three.
        let click = Self.click(notes, on: Self.submitAndSave)
        #expect(click.tags == ["a", "b"] && click.edge == ["c"])
        #expect(reading.shown?.map(\.id) == ["a", "b", "c"])
        #expect(reading.marks.map(\.note.id) == ["a", "b"])
        #expect(NotesBadge.summary(reading.shown ?? []).hasPrefix("3 hints here:"))
    }

    @Test func pastTheEdgesFewTheGlanceCountsNoMoreThanAClickShows() {
        let away = (1...5).map { Self.hint("m\($0)", "Missing \($0)") }
        let notes = [Self.hint("a", "Submit")] + away
        let (reading, _) = HintsController.reading(notes, page: Self.submitAndSave, primaryMaxY: Self.top)
        let click = Self.click(notes, on: Self.submitAndSave)
        #expect(click.tags == ["a"] && click.edge == ["m1", "m2", "m3"])
        // Six kept for the page; a click shows four: the glance says four, never six.
        #expect(reading.shown?.map(\.id) == ["a", "m1", "m2", "m3"])
        #expect(NotesBadge.summary(reading.shown ?? []).hasPrefix("4 hints here:"))
    }

    @Test func aHintFurtherDownThePageIsCountedAsItsStickerShowsIt() {
        let page = Self.page([Self.button("Submit", y: 200), Self.button("Archive", y: 1_400, visible: false)])
        let notes = [Self.hint("a", "Submit"), Self.hint("b", "Archive")]
        let (reading, _) = HintsController.reading(notes, page: page, primaryMaxY: Self.top)
        #expect(Self.click(notes, on: page).edge == ["b"])
        #expect(reading.shown?.map(\.id) == ["a", "b"])
    }

    @Test func aShortWindowHoldsFewerStickersAndTheGlanceFewerHints() {
        let short = Self.page([Self.button("Submit", y: 20)], window: CGRect(x: 0, y: 0, width: 800, height: 220))
        let notes = [Self.hint("a", "Submit")] + (1...3).map { Self.hint("m\($0)", "Missing \($0)") }
        let (reading, _) = HintsController.reading(notes, page: short, primaryMaxY: Self.top)
        let click = Self.click(notes, on: short)
        #expect(click.edge.count < 3)
        #expect(reading.shown?.map(\.id) == click.tags + click.edge)
    }

    @Test func withNoWindowToStickToTheGlanceCountsOnlyWhatIsOnItsControl() {
        let notes = [Self.hint("a", "Submit"), Self.hint("c", "Import from spreadsheet")]
        let (reading, _) = HintsController.reading(notes, page: Self.page([Self.button("Submit", y: 200)], window: nil), primaryMaxY: Self.top)
        #expect(reading.shown?.map(\.id) == ["a"])
    }

    @Test func anotherAppsWindowIsCountedTheSameWay() {
        let scan = AXScan.Result(bundleID: "com.example.app", windowFrame: NSRect(x: 0, y: 200, width: 1_000, height: 800),
                                 items: [AXScan.Item(role: "AXButton", label: "Submit", frame: NSRect(x: 100, y: 700, width: 120, height: 30))])
        let notes = [Self.hint("a", "Submit")] + (1...4).map { Self.hint("m\($0)", "Missing \($0)") }
        let reading = HintsController.reading(notes, scan: scan)
        #expect(reading.shown?.map(\.id) == ["a", "m1", "m2", "m3"])
        #expect(reading.marks.map(\.note.id) == ["a"])
    }

    // MARK: - When the glance is told

    private func scene() -> ScreenContext {
        ScreenContext(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Portal", url: Self.url, focused: nil, timestamp: Date())
    }

    private func controller(enabled: Bool, reads: @escaping () -> Void = {}) -> HintsController {
        let hints = HintsController()
        hints.shows = false
        hints.enabled = enabled
        hints.retryDelays = []
        hints.reader = { _, notes, _ in
            reads()
            return HintsController.reading(notes, page: Self.submitAndSave, primaryMaxY: Self.top).0
        }
        return hints
    }

    @Test func withHintsOnTheGlanceIsToldWhatTheReadFound() async {
        let hints = controller(enabled: true)
        var told: [[String]] = []
        hints.onShown = { told.append($0.map(\.id)) }
        let notes = [Self.hint("a", "Submit")] + (1...5).map { Self.hint("m\($0)", "Missing \($0)") }
        hints.arrive(scene(), notes: notes)
        #expect(told.isEmpty)   // nothing before the page is read
        await hints.settle()
        #expect(told.last == ["a", "m1", "m2", "m3"])
        #expect(hints.marks.map(\.note.id) == ["a"])
    }

    @Test func withHintsOffTheGlanceStillComesAfterOneLookAndNothingIsMarked() async {
        var reads = 0
        let hints = controller(enabled: false) { reads += 1 }
        var told: [[String]] = []
        hints.onShown = { told.append($0.map(\.id)) }
        hints.arrive(scene(), notes: [Self.hint("a", "Submit"), Self.hint("b", "Save"), Self.hint("c", "Import from spreadsheet")])
        #expect(told.isEmpty)
        await hints.settle()
        #expect(told == [["a", "b", "c"]])
        #expect(reads == 1)
        #expect(hints.marks.isEmpty && !hints.isShowing)
        // Turned off on a page with hints: one more look, for the glance; on again, the marks come.
        hints.setEnabled(false, scene: scene(), notes: [Self.hint("a", "Submit")])
        await hints.settle()
        #expect(told.last == ["a"] && hints.marks.isEmpty)
        hints.setEnabled(true, scene: scene(), notes: [Self.hint("a", "Submit")])
        await hints.settle()
        #expect(hints.marks.map(\.note.id) == ["a"])
    }

    @Test func aPageLeftBeforeItsLookIsBackTellsTheGlanceNothing() async {
        let hints = controller(enabled: false)
        var told: [[String]] = []
        hints.onShown = { told.append($0.map(\.id)) }
        hints.arrive(scene(), notes: [Self.hint("a", "Submit")])
        hints.leave()
        for _ in 0..<5 { await Task.yield() }
        await hints.settle()
        #expect(told.isEmpty)
    }

    @Test func noHintsOnThePageMeansNoLook() async {
        var reads = 0
        let hints = controller(enabled: false) { reads += 1 }
        hints.arrive(scene(), notes: [])
        await hints.settle()
        #expect(reads == 0)
    }
}
