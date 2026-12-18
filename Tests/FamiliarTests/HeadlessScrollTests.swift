import AppKit
import Testing
@testable import Familiar

@Suite @MainActor
struct HeadlessScrollTests {
    func target(_ visible: Bool = false, _ label: String = "More entries") -> PageElement {
        HeadlessReadTests.element("AXButton", label, CGRect(x: 10, y: visible ? 50 : 2400, width: 90, height: 32), visible: visible)
    }

    func check(_ pages: [[PageElement]], area: Bool = true, name: String = "More entries",
               busy: Bool = false, partial: Bool = false) -> (HeadlessScroll.Report, [String]) {
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lock) }
        var fd: Int32 = -1
        if busy, case .held(let held) = EnsureActLock.take(lock) { fd = held }
        defer { if fd >= 0 { close(fd) } }
        var reads = 0, actions = [String]()
        let browser = HeadlessRead.Browser(trusted: { true }, app: { _ in .current }, hold: { _ in false },
            nudge: { _ in }, read: { _ in
                var page = HeadlessReadTests.page("https://example.org/", pages[min(reads, pages.count - 1)])
                reads += 1
                page.truncated = partial
                return page
            }, settle: {}, wait: { _ in })
        let r = HeadlessScroll.run(["--scroll-to-visible", name, "--role", "button"], browser: browser, lock: lock) { i, fallback in
            actions.append((fallback ? "area" : "element") + String(i))
            return !fallback || area
        }
        if busy { #expect(reads == 0) }
        #expect(!r.json.contains(name))
        #expect(!r.json.contains("example.org"))
        return (r, actions)
    }

    @Test func belowFold() {
        let (r, actions) = check([[target(false, "Earlier"), target()], [target(true)]])
        #expect(actions == ["element1"])
        #expect(r.exit == 0 && r.method == "element")
        #expect(r.before_visible == false && r.after_visible == true && r.unique && r.count == 1)
    }

    @Test func fallbackOnlyAfterStillHidden() {
        let (r, actions) = check([[target()], [target()], [target(true)]])
        #expect(actions == ["element0", "area0"])
        #expect(r.exit == 0 && r.method == "scrollarea")
    }

    @Test func noArea() {
        let (r, actions) = check([[target()]], area: false)
        #expect(actions == ["element0", "area0"])
        #expect(r.exit == 23 && r.reason == "not_visible" && r.after_visible == false)
    }

    @Test func duplicateOrMissing() {
        for page in [[target(), target(true)], []] {
            let (r, actions) = check([page])
            #expect(actions.isEmpty && r.exit == 23 && !r.unique && r.count == page.count)
        }
    }

    @Test func refused() {
        let (busy, a) = check([[target()]], busy: true)
        #expect(a.isEmpty && busy.exit == 20 && busy.reason == "ensure_busy")
        let (never, b) = check([[target(false, "Mute")]], name: "Mute")
        #expect(b.isEmpty && never.exit == 19)
        let (partial, c) = check([[target(true)]], partial: true)
        #expect(c.isEmpty && partial.exit == 23)
    }

    @Test func freshUniqueRequired() {
        for page in [[target(), target(true)], []] {
            let (r, actions) = check([[target()], page])
            #expect(actions == ["element0"] && r.exit == 23 && !r.unique)
        }
        let (r, actions) = check([[target(true)], [target()]])
        #expect(actions.isEmpty && r.exit == 23)
    }

    @Test func nearestAreaOrNone() {
        func area(_ roles: [String]) -> Int? {
            HeadlessScroll.nearestArea(0, parent: { $0 + 1 < roles.count ? $0 + 1 : nil }, role: { roles[$0] })
        }
        #expect(area(["AXButton", "AXGroup", "AXScrollArea", "AXScrollArea"]) == 2)
        #expect(area(["AXButton", "AXGroup", "AXWindow", "AXScrollArea"]) == nil)
        #expect(area(["AXButton", "AXGroup"]) == nil)
    }
}
