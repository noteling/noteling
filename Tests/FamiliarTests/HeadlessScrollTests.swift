import AppKit
import Testing
@testable import Familiar

@Suite @MainActor
struct HeadlessScrollTests {
    func target(_ visible: Bool = false, _ label: String = "More entries") -> PageElement {
        HeadlessReadTests.element("AXButton", label, CGRect(x: 10, y: visible ? 50 : 2400, width: 90, height: 32), visible: visible)
    }

    func check(_ pages: [[PageElement]], name: String = "More entries",
               late: Bool = false, busy: Bool = false, partial: Bool = false) -> (HeadlessScroll.Report, [String]) {
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lock) }
        var fd: Int32 = -1
        if busy, case .held(let held) = EnsureActLock.take(lock) { fd = held }
        defer { if fd >= 0 { close(fd) } }
        var elapsed = 0.0
        var reads = 0, actions = [String]()
        let browser = HeadlessRead.Browser(trusted: { true }, app: { _ in .current }, hold: { _ in false },
            nudge: { _ in }, read: { _ in
                var page = HeadlessReadTests.page("https://example.org/", pages[late && elapsed < 0.5 ? 0 : min(reads, pages.count - 1)])
                reads += 1
                page.truncated = partial
                return page
            }, settle: {}, wait: { elapsed += $0; actions.append("wait:\($0)") })
        let r = HeadlessScroll.run(["--scroll-to-visible", name, "--role", "button"], browser: browser, lock: lock) { i in
            actions.append("element" + String(i))
            return true
        }
        if busy { #expect(reads == 0) }
        #expect(!r.json.contains(name))
        #expect(!r.json.contains("example.org"))
        return (r, actions)
    }

    @Test func belowFold() {
        let (r, actions) = check([[target(false, "Earlier"), target()], [target(true)]])
        #expect(actions == ["element1", "wait:0.5"])
        #expect(r.exit == 0 && r.method == "element")
        #expect(r.before_visible == false && r.after_visible == true && r.unique && r.count == 1)
    }

    @Test func lateVisibleAfterSettle() {
        let (r, actions) = check([[target()], [target(true)]], late: true)
        #expect(actions == ["element0", "wait:0.5"])
        #expect(r.exit == 0 && r.method == "element")
    }

    @Test func stillHidden() {
        let (r, actions) = check([[target()]])
        #expect(actions == ["element0", "wait:0.5"])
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

    /// #408: the act lock is held until the browser is let go, and ends with the call, even while a copy of its open file
    /// is still around: after a scroll, after one that showed nothing, and after a refusal.
    @Test(arguments: ["shown", "hidden", "refused"])
    func aCopyOfTheOpenLockFileDoesNotKeepTheLock(ending: String) throws {
        typealias Lock = HeadlessEnsureActLockTests
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lock) }
        let label = ending == "refused" ? "Mute" : "More entries"
        var copy: Int32?, acted = 0, freeAtAct: Bool?, freeAtSettle: Bool?
        let browser = HeadlessRead.Browser(trusted: { true }, app: { _ in .current }, hold: { _ in false },
            nudge: { _ in }, read: { _ in
                if copy == nil { copy = Lock.copyOfOpenLock(lock) }
                return HeadlessReadTests.page("https://example.org/", [target(ending == "shown" && acted > 0, label)])
            }, settle: { freeAtSettle = Lock.free(lock) }, wait: { _ in })
        let r = HeadlessScroll.run(["--scroll-to-visible", label, "--role", "button"], browser: browser, lock: lock) { _ in
            acted += 1
            freeAtAct = Lock.free(lock)
            return true
        }
        let held = try #require(copy, "The call never had the lock file open")
        defer { close(held) }
        #expect(r.exit == ["shown": 0, "hidden": 23, "refused": 19][ending])
        #expect(acted == (ending == "refused" ? 0 : 1) && freeAtAct == (ending == "refused" ? nil : false))
        #expect(freeAtSettle == false)
        #expect(Lock.free(lock))
    }

    @Test func freshUniqueRequired() {
        for page in [[target(), target(true)], []] {
            let (r, actions) = check([[target()], page])
            #expect(actions == ["element0", "wait:0.5"] && r.exit == 23 && !r.unique)
        }
        let (r, actions) = check([[target(true)], [target()]])
        #expect(actions.isEmpty && r.exit == 23)
    }
}
