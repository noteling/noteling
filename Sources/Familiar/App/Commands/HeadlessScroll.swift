import AppKit
import ApplicationServices

/// One AX action at most. An AX return code is not evidence of visibility.
enum HeadlessScroll {
    struct Report: Encodable {
        var exit: Int32 = 23
        var reason = "not_visible"
        var method = "none"
        var before_visible: Bool?
        var after_visible: Bool?
        var count: Int?
        var unique = false
        var json: String {
            String(decoding: try! JSONEncoder().encode(self), as: UTF8.self)
        }
    }

    static func live(_ args: [String]) -> Report {
        var browser = HeadlessRead.Browser.live
        var nodes = [Int: AXUIElement]()
        let budget = PageWalk.Budget(capture: { nodes[$0] = $1 })
        browser.read = { PageReader.read($0, budget: budget) }
        browser.readWindow = { PageReader.readWindow($0, budget: budget) }
        return run(args, browser: browser, lock: EnsureActLock.file(for: EnsureBindings.file)) { index in
            guard let element = nodes[index] else { return false }
            return AXUIElementPerformAction(element, "AXScrollToVisible" as CFString) == .success
        }
    }

    static func run(_ args: [String], browser: HeadlessRead.Browser, lock: URL,
                    act: (_ index: Int) -> Bool) -> Report {
        let usage = Report(exit: 2, reason: "usage")
        var options = [String: String]()
        for i in stride(from: 0, to: args.count, by: 2) {
            let flag = args[i]
            guard ["--scroll-to-visible", "--role", "--app", "--pid"].contains(flag),
                  options[flag] == nil, i + 1 < args.count, !args[i + 1].hasPrefix("--"),
                  NoteAnchor.norm(args[i + 1]) != nil else { return usage }
            options[flag] = args[i + 1]
        }
        let app = options["--app"], role = options["--role"]
        guard let name = options["--scroll-to-visible"],
              case .pid(let pid) = HeadlessRead.pidArgument(args, app: app) else { return usage }

        guard case .held(let fd) = EnsureActLock.take(lock) else { return Report(exit: 20, reason: "ensure_busy") }
        defer { EnsureActLock.release(fd) }
        defer { browser.settle() }
        var report = Report()
        guard browser.trusted(), case .copy(let running?, _) = HeadlessRead.bind(app: app, pid: pid, browser: browser)
        else { return report }

        func read() -> PageSnapshot? {
            let page = HeadlessRead.isNative(app) ? browser.readWindow(running) : ReadPageCommand.readHeld(running, with: browser).page
            guard let page, !page.truncated, !page.loading, !page.windowMoved, page.sheet == nil,
                  let frame = page.windowFrame, !frame.isEmpty else { return nil }
            return page
        }

        func match(_ page: PageSnapshot) -> Int? {
            let indices = HeadlessRead.matches(name, role: role, in: page).indices
            report.count = indices.count
            report.unique = indices.count == 1
            return report.unique ? indices.first : nil
        }

        guard let first = read(), let index = match(first) else { return report }
        let original = first.elements[index]
        report.before_visible = original.visible
        let info = IrreversibleGuard.ElementInfo(role: original.role, subrole: original.subrole, title: original.label,
                                                  description: nil, domID: original.domID, value: original.value)
        guard case .safe = IrreversibleGuard.classifyPress(info, inSheet: false, declared: [], warningNoteLabels: [], ensure: true)
        else { return Report(exit: 19, reason: "never_do_refused") }
        if !original.visible {
            if act(index) { report.method = "element" }
            browser.wait(0.5)
        }
        report.count = nil
        report.unique = false
        guard let next = read(), next.window == first.window, next.documents.map(\.url) == first.documents.map(\.url),
              let found = match(next) else { return report }
        let current = next.elements[found]
        guard current.role == original.role, current.label == original.label, current.domID == original.domID,
              current.document == original.document else { return report }
        report.after_visible = current.visible
        if current.visible {
            report.exit = 0
            report.reason = "visible"
        }
        return report
    }
}
