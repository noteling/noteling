import AppKit
import Foundation

/// `--read-page [--full]`: what the page reader sees in the browser window nearest the front, said for a person.
/// Chrome, Edge and Brave build a page's accessibility tree only while an assistive app says it is listening, so the
/// browser is held on before reading (as `--find-step` does) and let go before the process exits; without that, a
/// Chromium page read from Terminal with no screen reader running came back empty.
enum ReadPageCommand {
    /// What `run` touches outside itself, so a test can stand in for the browser and count what it was told.
    /// `--read-page --json` and `--find` (HeadlessRead) go through the same seam.
    struct Browser {
        /// Without Accessibility nothing can be read, so nothing is held or waited for.
        var trusted: () -> Bool
        /// The browser with the window nearest the front, or `bundle`'s running copy when one is named.
        var app: (_ bundle: String?) -> NSRunningApplication?
        /// Says an assistive app is listening; true when this call newly holds the browser.
        var hold: (NSRunningApplication) -> Bool
        /// Tells a held browser again. A read never does now (see `readHeld`); kept so a test can count that it isn't.
        var nudge: (NSRunningApplication) -> Void
        var read: (NSRunningApplication) -> PageSnapshot?
        /// Takes back every hold at once: nothing is left running to do it later.
        var settle: () -> Void
        var wait: (TimeInterval) -> Void
        /// Reads a native app's focused window (an `--app` that isn't a browser).
        var readWindow: (NSRunningApplication) -> PageSnapshot? = { PageReader.readWindow($0) }
        /// Headless `--app` (#281): every process with the bundle id, for `RunningApp.pick`. Nil (a stand-in that lists
        /// nothing) leaves the copy to `app`, as before #281; the live browser always lists.
        var candidates: ((_ bundle: String) -> [RunningApp.Candidate])? = nil
        /// The running copy with this pid, once `pick` has settled on it.
        var copy: (pid_t) -> NSRunningApplication? = { NSRunningApplication(processIdentifier: $0) }
        /// A native window read can still need a Chromium tree without being a browser page.
        var needsWindowHold: (NSRunningApplication) -> Bool = { _ in false }
        /// The timing lines' clock and where they go (Timing): a test hands in its own.
        var now: () -> TimeInterval = Timing.now
        var note: (String) -> Void = Timing.line

        /// BrowserAccessibility is the main actor's; `run` runs off it, so the main run loop must be running.
        private static func onMain<T>(_ work: @MainActor () -> T) -> T {
            Thread.isMainThread ? MainActor.assumeIsolated(work) : DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
        }

        static let live = Browser(
            trusted: { Permissions.accessibilityGranted },
            app: { bundle in
                guard let bundle else { return PageReader.frontBrowser() }
                return RunningApp.named(bundle)
            },
            hold: { app in onMain { BrowserAccessibility.hold(app) } },
            nudge: { app in onMain { BrowserAccessibility.nudge(app) } },
            read: { PageReader.read($0) },
            settle: { Timing.line("settle"); onMain { BrowserAccessibility.settle() } },
            wait: { Thread.sleep(forTimeInterval: $0) },
            candidates: RunningApp.candidates,
            needsWindowHold: BrowserAccessibility.needs)
    }

    /// The site, as the counts name it: never the host itself.
    static func site(_ page: PageSnapshot) -> String {
        let host = page.key?.host ?? ""
        return host.isEmpty ? "none" : host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") ? "local"
            : host.contains("service-now") || page.key?.path.hasSuffix(".do") == true ? "servicenow" : "other"
    }

    /// How long a browser held just now gets to build its page: up to five seconds, as `--find-step` looks.
    static let buildTries = 10, buildPause: TimeInterval = 0.5

    /// The page in `app`, holding a Chromium browser's page tree on first. A browser held only now may still show an
    /// empty page for a moment; it is read again meanwhile, but not told again: telling Chrome again while it builds
    /// set it building over from the start, so a fresh Chrome's first page never came (glance C, 2026-12-01).
    static func read(_ app: NSRunningApplication, with browser: Browser) -> PageSnapshot? {
        readHeld(app, with: browser).page
    }

    /// `read`, and whether this call newly held the browser (`fresh`): false when its page tree was already on, so
    /// the page was read once with no time to build.
    static func readHeld(_ app: NSRunningApplication, with browser: Browser) -> (page: PageSnapshot?, fresh: Bool) {
        let fresh = browser.hold(app)
        let start = browser.now()
        var attempts = 0
        // One timing line per read: when it began after the hold, how long it took, its inner walks and what it found.
        func attempt() -> PageSnapshot? {
            attempts += 1
            let began = browser.now()
            let page = browser.read(app)
            let found = page.map { "walks=\($0.walks) elements=\($0.elements.count)" } ?? "page=none"
            browser.note("attempt n=\(attempts) fresh=\(fresh) at_ms=\(Timing.ms(began - start))"
                         + " read_ms=\(Timing.ms(browser.now() - began)) \(found)")
            return page
        }
        var page = attempt()
        if fresh {
            for _ in 0..<buildTries where page?.elements.isEmpty != false {
                browser.wait(buildPause)
                page = attempt()
            }
        }
        browser.note("read fresh=\(fresh) attempts=\(attempts) total_ms=\(Timing.ms(browser.now() - start))")
        return (page, fresh)
    }

    /// What `--read-page` prints for `page`. By default only counts, so a check run by anyone, or by an agent, never
    /// copies what a page says or which company's site it is; `--full` prints the page.
    static func lines(_ page: PageSnapshot?, full: Bool) -> [String] {
        guard let page else {
            return ["No browser window with a page was found, or Accessibility permission isn't granted to the app running this."]
        }
        var out: [String] = []
        if full {
            out.append(page.text(limit: 60_000))
        } else {
            let kinds = Dictionary(grouping: page.elements, by: \.kind).mapValues(\.count).sorted { $0.key < $1.key }
            out.append("\(page.appName): \(page.documents.count) document(s), \(page.tabs.count) tab(s), site: \(site(page))"
                       + (page.sheet != nil ? ", a sheet is open" : ""))
            out.append(kinds.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
            out.append("with the page's own id: \(page.elements.filter { $0.domID != nil }.count)")
        }
        let visible = page.elements.filter(\.visible).count
        out.append("\(page.elements.count) things read (\(visible) on screen) in \(Int(page.elapsed * 1_000)) ms"
                   + (page.truncated ? ", stopped at the budget" : ""))
        return out
    }

    /// Reads and prints; always exits 0, as it always has. Every way out lets the browser go.
    static func run(_ args: [String], browser: Browser = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        defer { browser.settle() }
        let page = !browser.trusted() ? nil : browser.app(nil).flatMap { read($0, with: browser) }
        lines(page, full: args.contains("--full")).forEach(say)
        return 0
    }
}
