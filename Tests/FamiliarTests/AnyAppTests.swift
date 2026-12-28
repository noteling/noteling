import AppKit
import Foundation
import Testing
@testable import Familiar

/// #278 PR 1: `--find`, `--read-page --json` and `--click` for an `--app` that isn't a browser. Made-up windows and
/// stand-in hands, so no test reads a real app or presses anything.
@Suite @MainActor
struct AnyAppTests {
    static let key = String(repeating: "ab", count: 32)
    static let bundle = "com.example.native"
    static let frameA = CGRect(x: 100, y: 100, width: 300, height: 400)

    /// A native window: its own close button, a digit button named by its description, a Clear button, plain text,
    /// a menu item, and a web area inside (as an Electron app has), all under one window.
    static func windowNode(at w: CGRect = frameA, title: String = "Calc") -> FakeNode {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: w.minX + x, y: w.minY + y, width: 40, height: 30) }
        return FakeNode("AXWindow", ["AXTitle": title], frame: w, [
            FakeNode("AXButton", ["AXSubrole": "AXCloseButton", "AXDescription": "close button"], frame: at(4, 4)),
            FakeNode("AXGroup", [:], [
                FakeNode("AXButton", ["AXDescription": "7"], frame: at(10, 100)),
                FakeNode("AXButton", ["AXTitle": "Clear"], frame: at(60, 100)),
                FakeNode("AXStaticText", ["AXValue": "0"], frame: at(10, 40)),
                FakeNode("AXButton", ["AXTitle": "Far away"], frame: CGRect(x: w.maxX + 500, y: w.minY, width: 40, height: 30)),
            ]),
            FakeNode("AXMenuItem", ["AXTitle": "Help"], frame: at(10, 200)),
            FakeNode("AXWebArea", ["AXURL": "https://app.example/inside"], frame: at(0, 300), [
                FakeNode("AXButton", ["AXTitle": "Join"], frame: at(10, 310)),
            ]),
        ])
    }

    static func snapshot(at w: CGRect = frameA, title: String = "Calc", pid: Int32 = 4242, moved: Bool = false) -> PageSnapshot {
        let read = PageWalk.readWindow(window: windowNode(at: w, title: title), viewport: w)
        var page = PageSnapshot(appName: "Native", bundleID: bundle, windowTitle: title, documents: read.documents,
                                elements: read.elements, selectedText: nil, tabs: read.tabs, windowFrame: w,
                                truncated: read.truncated, elapsed: 0.01, windowMoved: moved)
        page.window = WindowKey(pid: pid, role: "AXWindow", subrole: "AXStandardWindow", title: title, identifier: nil)
        page.scale = 2
        return page
    }

    static func prepare(_ page: PageSnapshot, _ name: String) -> HeadlessClick.Report {
        HeadlessClick.decide(page, HeadlessClick.Ask(name: name, role: nil, key: key), front: true).0
    }

    // MARK: - The window reader

    @Test func aNativeWindowIsReadAsElementsInDocumentZero() {
        let read = PageWalk.readWindow(window: Self.windowNode(), viewport: Self.frameA)
        #expect(read.documents.isEmpty && read.tabs.isEmpty && !read.loading && !read.truncated)
        let labels = read.elements.map(\.label)
        #expect(labels.contains("7") && labels.contains("Clear") && labels.contains("close button") && labels.contains("Join"))
        #expect(read.elements.allSatisfy { $0.document == 0 })
        #expect(read.elements.first { $0.label == "close button" }?.subrole == "AXCloseButton")
        #expect(read.elements.first { $0.label == "7" }?.visible == true)
        #expect(read.elements.first { $0.label == "Far away" }?.visible == false)
    }

    /// Web areas inside a native window are groups, not frames: a second web area doesn't open document 1, and a
    /// control drawn outside its web area's frame but inside the window is still on screen.
    @Test func webAreasInANativeWindowAreGroupsNotDocuments() {
        let w = Self.frameA
        let window = FakeNode("AXWindow", ["AXTitle": "Meet"], frame: w, [
            FakeNode("AXWebArea", ["AXURL": "https://app.example/a"], frame: CGRect(x: w.minX, y: w.minY, width: 100, height: 50), [
                FakeNode("AXButton", ["AXTitle": "Spill"], frame: CGRect(x: w.minX + 150, y: w.minY + 150, width: 40, height: 30)),
            ]),
            FakeNode("AXWebArea", ["AXURL": "https://app.example/b"], frame: CGRect(x: w.minX, y: w.minY + 200, width: 300, height: 100), [
                FakeNode("AXButton", ["AXTitle": "Second"], frame: CGRect(x: w.minX + 10, y: w.minY + 210, width: 40, height: 30)),
            ]),
        ])
        let read = PageWalk.readWindow(window: window, viewport: w)
        #expect(read.documents.isEmpty)
        #expect(read.elements.first { $0.label == "Second" }?.document == 0)
        #expect(read.elements.first { $0.label == "Spill" }?.visible == true)
    }

    @Test func theWindowReaderKeepsTheBudget() {
        var budget = PageWalk.Budget()
        budget.elements = 2
        let read = PageWalk.readWindow(window: Self.windowNode(), viewport: Self.frameA, budget: budget)
        #expect(read.truncated && read.elements.count == 2)
    }

    @Test func aBrowserPageReadIsUnchangedByTheSharedWalk() throws {
        let read = try #require(PageWalk.read(window: PageReaderTests.window(), viewport: PageReaderTests.viewport))
        #expect(read.documents.count >= 1 && !read.elements.isEmpty)
        #expect(read.elements.allSatisfy { $0.subrole == nil || $0.subrole != "AXCloseButton" })
    }

    // MARK: - Tokens for a window

    @Test func theWindowTokenCoversProcessAndTitleButNotFrame() throws {
        let base = try #require(Self.prepare(Self.snapshot(), "7").page_token)
        #expect(Self.prepare(Self.snapshot(), "7").page_token == base)
        #expect(Self.prepare(Self.snapshot(at: Self.frameA.offsetBy(dx: 50, dy: 30)), "7").page_token == base)
        #expect(Self.prepare(Self.snapshot(title: "Calc (3)"), "7").page_token != base)
        #expect(Self.prepare(Self.snapshot(pid: 4243), "7").page_token != base)
        var other = Self.snapshot()
        other.window?.identifier = "second"
        #expect(Self.prepare(other, "7").page_token != base)
    }

    @Test func aRetitledOrRelaunchedWindowIsPageChangedOnFire() {
        let r = Self.prepare(Self.snapshot(), "7")
        for later in [Self.snapshot(title: "Calc (3)"), Self.snapshot(pid: 9)] {
            let (fire, hit) = HeadlessClick.decide(later, HeadlessClick.Ask(name: "7", role: nil, key: Self.key, fire: true,
                                                                            expect: (r.page_token!, r.hit_token!)), front: true)
            #expect(fire.exit == 6 && fire.reason == "page_changed" && hit == nil)
        }
    }

    @Test func aWindowReportCarriesNoTitleAndNoAddress() {
        let out = HeadlessClick.json(Self.prepare(Self.snapshot(title: "Secret project"), "7"))
        #expect(!out.contains("Secret project") && !out.contains("app.example"))
        #expect(Self.prepare(Self.snapshot(), "7").host == nil)
    }

    // MARK: - The guard sees subroles

    @Test func theWindowsOwnCloseButtonIsForbiddenBySubrole() {
        let r = Self.prepare(Self.snapshot(), "close button")
        #expect(r.exit == 7 && r.guard == "forbidden" && r.reason == "guard_forbidden")
    }

    @Test func aMenuItemInAWindowIsForbidden() {
        let r = Self.prepare(Self.snapshot(), "Help")
        #expect(r.exit == 7 && r.guard == "forbidden")
    }

    @Test func anOrdinaryNativeButtonIsSafe() {
        let r = Self.prepare(Self.snapshot(), "7")
        #expect(r.ok && r.exit == 0 && r.guard == "safe" && HeadlessClick.isToken(r.hit_token))
    }

    @Test func browserPageVerdictsAndTokensDoNotMove() throws {
        let page = try HeadlessReadTests.readersPage()
        for e in page.elements {
            var bare = e
            bare.subrole = nil
            #expect(HeadlessClick.guardWord(e, inSheet: false).word == HeadlessClick.guardWord(bare, inSheet: false).word)
            if e.subrole == nil {
                let old = HeadlessClick.mac(Self.key, ["hit", e.role, e.kind, NoteAnchor.norm(e.label) ?? "", e.domID ?? "",
                                                       NoteAnchor.norm(e.value) ?? "", HeadlessClick.guardWord(e, inSheet: false).word]
                    .joined(separator: "|"))
                #expect(HeadlessClick.hitToken(e, key: Self.key) == old)
            }
        }
        #expect(HeadlessClick.pageToken(HeadlessClickTests.shop(), key: Self.key)
            == HeadlessClick.mac(Self.key, "page|" + HeadlessClickTests.shop().key!.description))
    }

    @Test func theSubroleIsInTheHitToken() {
        var e = HeadlessReadTests.element("AXButton", "Go", CGRect(x: 0, y: 0, width: 9, height: 9))
        let plain = HeadlessClick.hitToken(e, key: Self.key)
        e.subrole = "AXToggle"
        #expect(HeadlessClick.hitToken(e, key: Self.key) != plain)
    }

    // MARK: - --find / --read-page --json for a native --app

    @Test func warmAXRequiresANativeTarget() {
        for extra in [[], ["--app", "com.google.Chrome"]] {
            let (code, _, told) = runRead(["--find", "7", "--warm-ax"] + extra, windows: [])
            #expect(code == 2 && told.holds == 0 && told.reads == 0)
        }
    }

    @Test func warmAXRestoresBothEvenWhenWindowMissing() {
        var trace = [String]()
        var browser = HeadlessReadTests.browser(HeadlessReadTests.Told(), pages: [nil])
        browser.nativeFlags = { _ in
            var flags = NativeFlags(get: { trace.append($0); return false },
                                    set: { trace.append("\($0)=\($1)"); return true })
            flags.webArea = { trace.append("look"); return true }
            return flags
        }
        var t: TimeInterval = 100
        browser.now = { t }
        browser.wait = { trace.append("wait=\($0)"); t += $0 }
        browser.readWindow = { _ in trace.append("read"); return nil }
        let args = ["--find", "7", "--app", Self.bundle]
        _ = HeadlessRead.run(args, browser: browser) { _ in }
        #expect(trace == ["read"])
        trace.removeAll()
        let code = HeadlessRead.run(args + ["--warm-ax"], browser: browser) { _ in trace.append("report") }
        let m = "AXManualAccessibility", e = "AXEnhancedUserInterface"
        #expect(code == 3)
        #expect(trace == ["look", m, e, m+"=true", e+"=true", "look", "wait=0.25", "look", "wait=0.25", "look", "read", e+"=false", m+"=false", "report"])
    }

    @Test func warmAXWaitsWhenOnlyOneFlagIsOff() {
        let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"
        for off in [manual, enhanced] {
            var trace = [String]()
            var flags = NativeFlags(get: { $0 != off }, set: { name, value in
                trace.append("\(name)=\(value)")
                return true
            })
            var t: TimeInterval = 100
            flags.webArea = { true }
            let (_, status) = flags.read(wait: { trace.append("wait=\($0)"); t += $0 }, now: { t },
                                         window: { trace.append("read"); return nil })
            #expect(trace == [off+"=true", "wait=0.25", "wait=0.25", "read", off+"=false"])
            #expect(status == (off == manual ? ["restored", "already_on"] : ["already_on", "restored"]))
        }
    }

    @Test func warmAXLeavesUnknownAndAlreadyOnAlone() {
        var writes = 0
        let flags = NativeFlags(get: { $0 == "AXManualAccessibility" ? nil : true },
                                set: { _, _ in writes += 1; return true })
        let (_, status) = flags.read(wait: { _ in writes += 1 }, window: { nil })
        #expect(writes == 0)
        #expect(status == ["unknown", "already_on"])
    }

    @Test func warmAXReportsFailedSetAndFailedRestore() {
        var calls = [Bool]()
        var flags = NativeFlags(get: { _ in false }, set: { key, value in
            calls.append(value)
            return key == "AXManualAccessibility" && value
        })
        var t: TimeInterval = 100
        flags.webArea = { true }
        let (_, status) = flags.read(wait: { t += $0 }, now: { t }, window: { nil })
        #expect(calls == [true, true, false, false])
        #expect(status == ["restore_failed", "set_and_restore_failed"])
    }

    func runRead(_ args: [String], app: Bool = true, windows: [PageSnapshot?]) -> (Int32, HeadlessRead.Report, HeadlessReadTests.Told) {
        let told = HeadlessReadTests.Told()
        var out: [String] = []
        let code = HeadlessRead.run(args, browser: HeadlessReadTests.browser(told, app: app, pages: [HeadlessReadTests.shop],
                                                                            windows: windows)) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessRead.Report.self, from: Data(out[0].utf8))
        return (code, report, told)
    }

    @Test func findInANativeAppReadsItsWindowAndHoldsNothing() {
        let (code, r, told) = runRead(["--find", "7", "--app", Self.bundle, "--json"], windows: [Self.snapshot()])
        #expect(code == 0 && r.find?.match == "exact" && r.find?.unique == true)
        #expect(told.windowReads == 1 && told.reads == 0 && told.holds == 0 && told.settles == 1)
        #expect(r.page?.surface == "window" && r.page?.site == "none" && r.page?.documents == 0 && r.page?.tabs == 0)
        #expect(r.page?.window == [100, 100, 300, 400] && r.page?.scale == 2 && r.page?.loading == false)
    }

    @Test func aBrowserReadSaysNothingNewAboutWindows() {
        let (code, r, told) = runRead(["--read-page", "--json", "--app", "com.google.Chrome"], windows: [Self.snapshot()])
        #expect(code == 0 && told.windowReads == 0 && told.reads >= 1)
        #expect(r.page?.surface == nil && r.page?.window == nil && r.page?.scale == nil)
        let out = HeadlessRead.json(r)
        #expect(!out.contains("surface") && !out.contains("scale"))
    }

    @Test func aNativeAppNotRunningOrWithNoWindowIsNoAppWindow() {
        for (app, windows) in [(false, [Self.snapshot()] as [PageSnapshot?]), (true, [nil])] {
            let (code, r, told) = runRead(["--read-page", "--json", "--app", Self.bundle], app: app, windows: windows)
            #expect(code == 3 && r.reason == "no_app_window" && r.bundle == Self.bundle && told.settles == 1)
        }
    }

    @Test func aTruncatedWindowReadIsPartial() {
        var page = Self.snapshot()
        page.truncated = true
        #expect(runRead(["--find", "Nothing", "--app", Self.bundle], windows: [page]).0 == 5)
    }

    // MARK: - --click in a native window

    final class Log {
        var pressed = 0, spent = 0, resolvedAt: [CGRect] = []
        /// What the press checked and pressed, and what `--prepare` reported.
        var picked: [LivePress.Seen] = [], prepared: HeadlessClick.Report?
    }

    /// A window laid out as `layout` at press time: what is under a point is the one control whose frame holds it.
    static func pressAgainst(_ layout: PageSnapshot?, log: Log) -> (NSRunningApplication, PageElement) -> LivePress.Resolved {
        { _, hit in
            guard let frame = hit.frame else { return .failed(.noFrame, nil) }
            log.resolvedAt.append(frame)
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let chain = (layout?.elements ?? []).filter { $0.frame?.contains(point) == true }.map {
                LivePress.Seen(role: $0.role, title: $0.label, description: nil, enabled: $0.enabled, pressable: $0.kind == "button")
            }
            guard let i = LivePress.pick(chain, for: hit) else { return .failed(.noPressable, nil) }
            return .pressing { log.pressed += 1; log.picked.append(chain[i]); return true }
        }
    }

    func runClick(prepareOn: PageSnapshot, fireReads: [PageSnapshot?], layout: PageSnapshot?, name: String = "7")
        -> (Int32, HeadlessClick.Report, Log, HeadlessReadTests.Told) {
        let told = HeadlessReadTests.Told()
        let log = Log()
        let r = Self.prepare(prepareOn, name)
        log.prepared = r
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [nil], windows: fireReads),
                                        isFront: { _ in true }, spend: { _ in log.spent += 1; return true },
                                        resolve: Self.pressAgainst(layout, log: log), idle: { 999 })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", name, "--app", Self.bundle, "--fire", "--json", "--token", Self.key,
                                      "--expect", (r.page_token ?? "") + "," + (r.hit_token ?? ""),
                                      "--named-approval", name], hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, log, told)
    }

    @Test func aNativeButtonIsPressedOnceThroughTheWindowReader() {
        let page = Self.snapshot()
        let (code, r, log, told) = runClick(prepareOn: page, fireReads: [page, page], layout: page)
        #expect(code == 0 && r.ok && r.pressed == true && r.changed == false && log.pressed == 1 && log.spent == 1)
        #expect(told.reads == 0 && told.holds == 0 && told.windowReads == 2 && told.settles == 1)
    }

    @Test func aNativePrepareNeedsNoBrowser() {
        let told = HeadlessReadTests.Told()
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [nil], windows: [Self.snapshot()]),
                                        isFront: { _ in true }, spend: { _ in true }, resolve: { _, _ in .failed(.noPressable, nil) })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", "7", "--app", Self.bundle, "--prepare", "--json", "--token", Self.key],
                                     hands: hands) { out.append($0) }
        #expect(code == 0 && told.holds == 0 && told.reads == 0)
    }

    @Test func aNativeAppWithNoWindowIsNoAppWindowOnClick() {
        let told = HeadlessReadTests.Told()
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [Self.snapshot()], windows: [nil]),
                                        isFront: { _ in true }, spend: { _ in true }, resolve: { _, _ in .failed(.noPressable, nil) })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", "7", "--app", Self.bundle, "--prepare", "--json", "--token", Self.key],
                                     hands: hands) { out.append($0) }
        let r = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        #expect(code == 3 && r.reason == "no_app_window" && told.settles == 1)
    }

    /// The window moved between `--prepare` and `--fire`: fire reads it afresh, so the same control is re-found where it
    /// now is and pressed (AXPress doesn't depend on position; the frame isn't in the tokens).
    @Test func aWindowMovedBetweenPrepareAndFireIsReFoundWhereItNowIs() {
        let moved = Self.snapshot(at: Self.frameA.offsetBy(dx: 200, dy: 50))
        let (code, r, log, _) = runClick(prepareOn: Self.snapshot(), fireReads: [moved, moved], layout: moved)
        #expect(code == 0 && r.pressed == true && log.pressed == 1)
        // The same control: same role and name, in the same window (same page token), at its new frame.
        #expect(log.picked == [LivePress.Seen(role: "AXButton", title: "7", description: nil, enabled: true, pressable: true)])
        #expect(r.page_token != nil && r.page_token == log.prepared?.page_token && r.hit_token == log.prepared?.hit_token)
        let newFrame = moved.elements.first { $0.label == "7" }?.frame
        #expect(newFrame != nil && newFrame != Self.snapshot().elements.first { $0.label == "7" }?.frame)
        #expect(log.resolvedAt == [newFrame!])
    }

    /// The window changed after fire's read, before the press: the press looks at the old centre and finds another
    /// control, nothing, or the same control now disabled, and refuses: exit 6 "control_changed", nothing pressed.
    @Test func aWindowMovedUnderThePressIsControlChangedAndNotPressed() {
        let page = Self.snapshot()
        var disabled = page
        disabled.elements = disabled.elements.map { var e = $0; if e.label == "7" { e.enabled = false }; return e }
        let layouts = [Self.snapshot(at: Self.frameA.offsetBy(dx: -50, dy: 0)),   // Clear now under 7's old centre
                       Self.snapshot(at: Self.frameA.offsetBy(dx: 1_000, dy: 0)), // nothing there at all
                       disabled]                                                  // the same 7, now disabled
        for later in layouts {
            let (code, r, log, _) = runClick(prepareOn: page, fireReads: [page], layout: later)
            #expect(code == 6 && r.reason == "control_changed" && r.pressed == false && log.pressed == 0)
        }
    }

    /// The window moved during fire's read and again on the re-read: its controls' places aren't known, so nothing is
    /// spent or pressed.
    @Test func aWindowStillMovingDuringFiresReadIsNotPressed() {
        let page = Self.snapshot()
        let (code, r, log, _) = runClick(prepareOn: page, fireReads: [Self.snapshot(moved: true)], layout: page)
        // Told apart from a changed control in the logs; same exit.
        #expect(code == 6 && r.reason == "window_moved" && r.pressed != true && log.spent == 0 && log.pressed == 0 && log.resolvedAt.isEmpty)
    }

    @Test func aBrowserPageThatMovedDuringItsReadIsDecidedAsBefore() {
        var page = HeadlessClickTests.shop()
        page.windowMoved = true
        let r = HeadlessClickTests.prepare(HeadlessClickTests.shop())
        let (fire, hit) = HeadlessClickTests.fire(page, expect: (r.page_token!, r.hit_token!))
        #expect(fire.ok && hit != nil)
    }

    // MARK: - The press's own check (LivePress.pick)

    static let seven = HeadlessReadTests.element("AXButton", "7", CGRect(x: 0, y: 0, width: 9, height: 9))
    nonisolated static func seen(_ role: String?, _ title: String?, description: String? = nil, enabled: Bool? = true, pressable: Bool) -> LivePress.Seen {
        LivePress.Seen(role: role, title: title, description: description, enabled: enabled, pressable: pressable)
    }

    @Test func thePressClimbsFromTheTextToItsButton() {
        let chain = [Self.seen("AXStaticText", nil, pressable: false), Self.seen("AXButton", nil, description: "7", pressable: true)]
        #expect(LivePress.pick(chain, for: Self.seven) == 1)
    }

    @Test(arguments: [
        [AnyAppTests.seen("AXButton", "8", pressable: true)],                              // another control
        [AnyAppTests.seen("AXCheckBox", "7", pressable: true)],                            // another role
        [AnyAppTests.seen("AXButton", "7", enabled: false, pressable: true)],              // disabled
        [AnyAppTests.seen("AXGroup", nil, pressable: false)],                              // nothing pressable
        [],                                                                    // nothing under the point
        Array(repeating: AnyAppTests.seen("AXGroup", nil, pressable: false), count: 13) + [AnyAppTests.seen("AXButton", "7", pressable: true)],
    ])
    func thePressRefuses(chain: [LivePress.Seen]) {
        #expect(LivePress.pick(chain, for: Self.seven) == nil)
    }

    @Test func anUnknownEnabledStateStillPresses() {
        #expect(LivePress.pick([Self.seen("AXButton", "7", enabled: nil, pressable: true)], for: Self.seven) == 0)
    }

    @Test func aNativeAppIsNoLongerAUsageMistake() {
        let told = HeadlessReadTests.Told()
        var out: [String] = []
        let code = HeadlessRead.run(["--read-page", "--json", "--app", "com.apple.calculator"],
                                    browser: HeadlessReadTests.browser(told, pages: [nil], windows: [Self.snapshot()])) { out.append($0) }
        #expect(code == 0 && !out[0].contains("isn't one"))
    }
}
