import AppKit
import Foundation
import Testing
@testable import Familiar

/// #283 `--click-at X,Y`: the control at a point of a window capture, pressed at most once under `--click`'s guards.
/// Made-up windows and made-up hit-tests, so no test reads a real app or presses anything.
@Suite @MainActor
struct ClickAtTests {
    static let key = AnyAppTests.key
    /// The window is at (100,100) in points with scale 2, so capture pixel (X,Y) is point (100 + X/2, 100 + Y/2).
    static let window = AnyAppTests.snapshot()
    static let clear = PageElement(kind: "button", role: "AXButton", label: "Clear",
                                   frame: CGRect(x: 160, y: 200, width: 40, height: 30), visible: true, enabled: true, document: 0)
    /// Capture pixels over Clear's centre: point (180, 215).
    static let overClear = CGPoint(x: 160, y: 230)

    static func ask(_ at: CGPoint = overClear, fire: Bool = false, expect: (String, String)? = nil, named: String? = nil,
                    window: [Double]? = nil, requireFront: Bool = false) -> HeadlessClick.Ask {
        var a = HeadlessClick.Ask(name: "", role: nil, key: key, fire: fire, expect: expect, namedApproval: named,
                                  requireFront: requireFront)
        a.at = at
        a.window = window
        return a
    }

    static func prepare(_ page: PageSnapshot = window, _ probe: HeadlessClick.Probe? = .hit(clear),
                        at: CGPoint = overClear, window: [Double]? = nil) -> HeadlessClick.Report {
        HeadlessClick.decideAt(page, ask(at, window: window), probe: probe, front: true).0
    }

    static func tokens(_ page: PageSnapshot = window, _ probe: HeadlessClick.Probe = .hit(clear)) -> (String, String) {
        let r = prepare(page, probe)
        return (r.page_token!, r.hit_token!)
    }

    static func fire(_ page: PageSnapshot = window, _ probe: HeadlessClick.Probe? = .hit(clear), expect: (String, String),
                     named: String? = nil, front: Bool = true, requireFront: Bool = false,
                     window: [Double]? = nil) -> (HeadlessClick.Report, PageElement?) {
        HeadlessClick.decideAt(page, ask(fire: true, expect: expect, named: named, window: window, requireFront: requireFront),
                               probe: probe, front: front)
    }

    // MARK: - Where the point is

    @Test func capturePixelsBecomePointsFromTheWindowsTopLeft() {
        #expect(HeadlessClick.point(Self.window, at: Self.overClear) == CGPoint(x: 180, y: 215))
        var one = Self.window
        one.scale = 1
        #expect(HeadlessClick.point(one, at: CGPoint(x: 10, y: 20)) == CGPoint(x: 110, y: 120))
        var unknown = Self.window
        unknown.scale = nil
        #expect(HeadlessClick.point(unknown, at: Self.overClear) == nil)
        unknown = Self.window
        unknown.windowFrame = nil
        #expect(HeadlessClick.point(unknown, at: Self.overClear) == nil)
    }

    @Test func aPointOutsideTheWindowIsNotInWindowWhateverIsThere() {
        // 300x400 points at scale 2 is 600x800 pixels: (601, 10) is past the right edge.
        let r = Self.prepare(Self.window, .hit(Self.clear), at: CGPoint(x: 601, y: 10))
        #expect(r.exit == 8 && r.reason == "not_in_window" && r.hit_token == nil)
    }

    // MARK: - Prepare

    @Test func prepareReportsTheHitTokensWindowAndScaleButNoValue() {
        var valued = Self.clear
        valued.value = "a typed secret-ish value"
        let r = Self.prepare(Self.window, .hit(valued))
        #expect(r.ok && r.exit == 0 && r.guard == "safe" && r.pressed == nil)
        #expect(HeadlessClick.isToken(r.page_token) && HeadlessClick.isToken(r.hit_token))
        #expect(r.find?.match == "point" && r.find?.count == 1 && r.find?.hits.first?.label == "Clear")
        #expect(r.find?.hits.first?.role == "AXButton" && r.find?.hits.first?.frame == [160, 200, 40, 30])
        #expect(r.page?.window == [100, 100, 300, 400] && r.page?.scale == 2)
        #expect(!HeadlessClick.json(r).contains("typed"))
    }

    @Test func aBrowserPageReportsItsWindowAndScaleToo() {
        var page = HeadlessReadTests.page("https://shop.example/ip/milk/1", [HeadlessClickTests.cart])
        page.scale = 2
        let cart = HeadlessClickTests.cart
        let r = HeadlessClick.decideAt(page, Self.ask(CGPoint(x: 2 * (cart.frame!.midX - page.windowFrame!.minX),
                                                                y: 2 * (cart.frame!.midY - page.windowFrame!.minY))),
                                       probe: .hit(cart), front: true).0
        #expect(r.ok && r.page?.window != nil && r.page?.scale == 2 && r.host == "shop.example")
        #expect(!HeadlessClick.json(r).contains("milk"))
    }

    @Test func theHitsNameIsClippedAndSecretsAreLeftOut() {
        var long = Self.clear
        long.label = String(repeating: "Long name ", count: 20)
        #expect(Self.prepare(Self.window, .hit(long)).find?.hits.first?.label?.count == 80)
        var secret = Self.clear
        secret.label = "Password"
        let r = Self.prepare(Self.window, .hit(secret))
        #expect(r.find?.hits.first?.label == nil && !HeadlessClick.json(r).contains("Password"))
        var key = Self.clear
        key.label = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789"
        #expect(Self.prepare(Self.window, .hit(key)).find?.hits.first?.label == nil)
        var secure = Self.clear
        secure.subrole = "AXSecureTextField"
        secure.label = "Field"
        #expect(Self.prepare(Self.window, .hit(secure)).find?.hits.first?.label == nil)
    }

    @Test func nothingAtThePointIsNoElement() {
        let r = Self.prepare(Self.window, HeadlessClick.Probe.nothing)
        #expect(r.exit == 1 && r.reason == "no_element" && r.hit_token == nil && r.find?.hits.isEmpty != false)
    }

    @Test func nothingPressableIsNotPressable() {
        let r = Self.prepare(Self.window, .notPressable)
        #expect(r.exit == 8 && r.reason == "not_pressable" && r.hit_token == nil)
    }

    @Test func anotherWindowOrAppOnTopIsNotInWindow() {
        let r = Self.prepare(Self.window, .otherWindow)
        #expect(r.exit == 8 && r.reason == "not_in_window" && r.hit_token == nil)
    }

    @Test func aDisabledHitIsRefused() {
        var off = Self.clear
        off.enabled = false
        let r = Self.prepare(Self.window, .hit(off))
        #expect(r.exit == 8 && r.reason == "disabled")
    }

    @Test func theGuardRunsOnTheHitWithItsSubrole() {
        let close = PageElement(kind: "button", role: "AXButton", label: "close button", frame: CGRect(x: 104, y: 104, width: 40, height: 30),
                                visible: true, enabled: true, document: 0, subrole: "AXCloseButton")
        let r = Self.prepare(Self.window, .hit(close), at: CGPoint(x: 10, y: 10))
        #expect(r.exit == 7 && r.reason == "guard_forbidden" && r.guard == "forbidden")
        let menu = PageElement(kind: "menu item", role: "AXMenuItem", label: "Help", frame: Self.clear.frame, visible: true,
                               enabled: true, document: 0)
        #expect(Self.prepare(Self.window, .hit(menu)).exit == 7)
        var sheet = Self.window
        sheet.sheet = "Save"
        #expect(Self.prepare(sheet).exit == 7 && Self.prepare(sheet).reason == "sheet_open")
    }

    @Test func aWindowStillMovingOrNotWhereTheCallerSawItIsWindowMoved() {
        let moving = Self.prepare(AnyAppTests.snapshot(moved: true))
        #expect(moving.exit == 6 && moving.reason == "window_moved")
        #expect(Self.prepare(window: [100, 100, 300, 400]).ok)
        #expect(Self.prepare(window: [100.5, 99.5, 300, 400]).ok)
        let elsewhere = Self.prepare(window: [140, 100, 300, 400])
        #expect(elsewhere.exit == 6 && elsewhere.reason == "window_moved" && elsewhere.hit_token == nil)
        #expect(Self.prepare(window: [100, 100, 300, 420]).reason == "window_moved")
    }

    // MARK: - Fire

    @Test func fireOnTheSameWindowAndHitMayPress() {
        let (r, hit) = Self.fire(expect: Self.tokens())
        #expect(r.ok && r.exit == 0 && hit?.label == "Clear")
    }

    @Test func aWindowMovedSincePrepareIsWindowMovedNotPressed() {
        let t = Self.tokens()
        let moved = AnyAppTests.snapshot(at: AnyAppTests.frameA.offsetBy(dx: 30, dy: 0))
        let (r, hit) = Self.fire(moved, expect: t)
        #expect(r.exit == 6 && r.reason == "window_moved" && hit == nil)
    }

    @Test func anotherWindowOrARelaunchedAppIsPageChanged() {
        let t = Self.tokens()
        let other = Self.fire(AnyAppTests.snapshot(title: "Other"), expect: t)
        #expect(other.0.exit == 6 && other.0.reason == "page_changed" && other.1 == nil)
        let relaunched = Self.fire(AnyAppTests.snapshot(pid: 9999), expect: t)
        #expect(relaunched.0.exit == 6 && relaunched.0.reason == "page_changed")
    }

    @Test func anotherControlAtThePointIsControlChanged() {
        let t = Self.tokens()
        var seven = Self.clear
        seven.label = "7"
        let (r, hit) = Self.fire(Self.window, .hit(seven), expect: t)
        #expect(r.exit == 6 && r.reason == "control_changed" && hit == nil)
        #expect(Self.fire(Self.window, HeadlessClick.Probe.nothing, expect: t).0.reason == "no_element")
        #expect(Self.fire(Self.window, .otherWindow, expect: t).0.reason == "not_in_window")
    }

    @Test func aConfirmHitNeedsItsOwnNameApprovedAndAnUnnamedOneNeverIs() {
        let buy = PageElement(kind: "button", role: "AXButton", label: "Buy now", frame: Self.clear.frame, visible: true,
                              enabled: true, document: 0)
        let t = Self.tokens(Self.window, .hit(buy))
        #expect(Self.prepare(Self.window, .hit(buy)).guard == "confirm")
        #expect(Self.fire(Self.window, .hit(buy), expect: t).0.reason == "guard_confirm")
        #expect(Self.fire(Self.window, .hit(buy), expect: t, named: "Clear").0.exit == 7)
        #expect(Self.fire(Self.window, .hit(buy), expect: t, named: "buy NOW").0.exit == 0)
        // A confirm-class control whose name is withheld (it looks like a secret) can't be approved by name.
        var hidden = buy
        hidden.label = "Pay with password"
        hidden.value = "Place order"
        let th = Self.tokens(Self.window, .hit(hidden))
        #expect(Self.fire(Self.window, .hit(hidden), expect: th, named: "Pay with password").0.exit == 7)
        var unnamed = buy
        unnamed.label = nil
        unnamed.value = "Place order"
        let tu = Self.tokens(Self.window, .hit(unnamed))
        #expect(Self.fire(Self.window, .hit(unnamed), expect: tu, named: "Buy now").0.exit == 7)
    }

    @Test func fireNeedsTheAppInFrontWhenAsked() {
        let t = Self.tokens()
        #expect(Self.fire(expect: t, front: false, requireFront: true).0.exit == 9)
        #expect(Self.fire(expect: t, front: false).0.exit == 0)
    }

    @Test func theClickAtPageTokenIsNotTheNamedClicksPageToken() {
        // A named click's tokens must never fire a --click-at, or the reverse: the frame half differs.
        let named = AnyAppTests.prepare(Self.window, "Clear")
        let at = Self.prepare()
        #expect(named.page_token != at.page_token)
        // Neither half gives away (or is) the named click's token.
        #expect(named.page_token!.prefix(32) != at.page_token!.prefix(32))
        #expect(named.hit_token != at.hit_token && at.hit_token == HeadlessClick.atHitToken(Self.clear, key: Self.key))
        #expect(HeadlessClick.atHitToken(Self.clear, key: Self.key) != HeadlessClick.hitToken(Self.clear, key: Self.key))
    }

    @Test func namedClickVerdictsAreUnchanged() {
        // The frame is still not in a named click's page token: a moved window presses the same named control.
        let t = AnyAppTests.prepare(Self.window, "Clear")
        let moved = AnyAppTests.snapshot(at: AnyAppTests.frameA.offsetBy(dx: 30, dy: 0))
        let r = HeadlessClick.decide(moved, HeadlessClick.Ask(name: "Clear", role: nil, key: Self.key, fire: true,
                                                              expect: (t.page_token!, t.hit_token!), namedApproval: "Clear"),
                                     front: true)
        #expect(r.0.ok && r.1?.label == "Clear")
    }

    // MARK: - Arguments

    static let base = ["--click-at", "160,230", "--app", AnyAppTests.bundle, "--json", "--token", key]

    @Test(arguments: [
        ["--click-at", "160,230", "--app", AnyAppTests.bundle, "--json", "--token", key],              // neither form
        base + ["--prepare", "--fire"],
        ["--click-at", "160,230", "--prepare", "--token", key],                                       // no --json
        ["--click-at", "--prepare", "--json", "--token", key],                                        // no point
        ["--click-at", "160", "--prepare", "--json", "--token", key],
        ["--click-at", "160,230,4", "--prepare", "--json", "--token", key],
        ["--click-at", "-1,230", "--prepare", "--json", "--token", key],
        ["--click-at", "nan,230", "--prepare", "--json", "--token", key],
        ["--click-at", "inf,230", "--prepare", "--json", "--token", key],
        ["--click-at", "a,b", "--prepare", "--json", "--token", key],
        base + ["--prepare", "--window", "1,2,3"],
        base + ["--prepare", "--window", "1,2,0,4"],
        base + ["--prepare", "--window", "1,2,3,nan"],
        base + ["--prepare", "--role", "button"],
        base + ["--prepare", "--click", "Clear"],
        base + ["--fire"],
        base + ["--fire", "--expect", "x,y"],
        base + ["--prepare", "--expect", key + "," + key],
        base + ["--prepare", "--quiet-for", "2"],
    ])
    func usageMistakesExitTwoAndPressNothing(args: [String]) {
        let told = HeadlessReadTests.Told()
        let n = Counter()
        var out: [String] = []
        #expect(HeadlessClick.runAt(args, hands: Self.hands(told, n)) { out.append($0) } == 2)
        #expect(n.pressed == 0 && n.probes == 0 && told.settles == 1 && out.count == 1)
    }

    @Test func theArgumentsParse() throws {
        let a = try HeadlessClick.askAt(Self.base + ["--prepare", "--window", "100,100,300,400"]).get()
        #expect(a.at == CGPoint(x: 160, y: 230) && a.window == [100, 100, 300, 400] && !a.fire)
        let f = try HeadlessClick.askAt(Self.base + ["--fire", "--expect", Self.key + "," + Self.key, "--named-approval", "Clear",
                                                     "--require-front", "--quiet-for", "0.5"]).get()
        #expect(f.fire && f.expect?.page == Self.key && f.namedApproval == "Clear" && f.requireFront && f.quietFor == 0.5)
        #expect(try HeadlessClick.askAt(["--click-at", "0.5,12.25", "--prepare", "--json", "--token", Self.key]).get().at
                == CGPoint(x: 0.5, y: 12.25))
    }

    // MARK: - Running

    final class Counter { var pressed = 0, probes = 0, spent = 0, idleReads = 0 }

    static func hands(_ told: HeadlessReadTests.Told, _ n: Counter, windows: [PageSnapshot?] = [window],
                      probes: [HeadlessClick.Probe] = [.hit(clear)], spend: Bool = true, press: Bool = true,
                      idle: TimeInterval = 9) -> HeadlessClick.Hands {
        var hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [nil], windows: windows),
                                        isFront: { _ in true }, spend: { _ in n.spent += 1; return spend },
                                        resolve: { _, _ in .failed(.noPressable, nil) }, idle: { n.idleReads += 1; return idle })
        hands.hitTest = { _, _, _ in
            n.probes += 1
            let probe = probes[min(n.probes - 1, probes.count - 1)]
            return (probe, { n.pressed += 1; return press })
        }
        hands.scale = { _ in 2 }
        return hands
    }

    func run(_ extra: [String], _ hands: HeadlessClick.Hands) -> (Int32, HeadlessClick.Report) {
        var out: [String] = []
        let code = HeadlessClick.runAt(Self.base + extra, hands: hands) { out.append($0) }
        return (code, try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8)))
    }

    func fireArgs(_ t: (String, String)) -> [String] { ["--fire", "--expect", t.0 + "," + t.1] }

    @Test func prepareNeverPressesOrSpends() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(["--prepare"], Self.hands(told, n))
        #expect(code == 0 && r.ok && r.find?.hits.first?.label == "Clear")
        #expect(n.pressed == 0 && n.spent == 0 && n.probes == 1 && told.settles == 1)
    }

    @Test func firePressesOnceAfterProbingAgainPastTheSpend() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(fireArgs(Self.tokens()), Self.hands(told, n))
        #expect(code == 0 && r.pressed == true && n.pressed == 1 && n.spent == 1 && told.settles == 1)
        // Fire's probe, the probe after the spend, and the look afterwards.
        #expect(n.probes == 3)
    }

    @Test func aDifferentControlAfterTheSpendIsNotPressed() {
        var seven = Self.clear
        seven.label = "7"
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(fireArgs(Self.tokens()), Self.hands(told, n, probes: [.hit(Self.clear), .hit(seven)]))
        #expect(code == 6 && r.reason == "control_changed" && r.pressed == false && n.pressed == 0 && n.spent == 1)
    }

    @Test func aPressThatFailsIsControlChanged() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(fireArgs(Self.tokens()), Self.hands(told, n, press: false))
        #expect(code == 6 && r.reason == "control_changed" && r.pressed == false && n.pressed == 1)
    }

    @Test func aUsedTokenNeverPressesAgain() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(fireArgs(Self.tokens()), Self.hands(told, n, spend: false))
        #expect(code == 6 && r.reason == "token_used" && n.pressed == 0)
    }

    @Test func quietForYieldsBeforeSpending() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(fireArgs(Self.tokens()) + ["--quiet-for", "2"], Self.hands(told, n, idle: 0.5))
        #expect(code == 10 && r.reason == "user_active" && n.spent == 0 && n.pressed == 0)
    }

    @Test func aPointOutsideTheWindowIsNeverProbed() {
        let told = HeadlessReadTests.Told(), n = Counter()
        var out: [String] = []
        let code = HeadlessClick.runAt(["--click-at", "601,10", "--app", AnyAppTests.bundle, "--prepare", "--json",
                                        "--token", Self.key], hands: Self.hands(told, n)) { out.append($0) }
        #expect(code == 8 && n.probes == 0)
    }

    @Test func noWindowIsExitThree() {
        let told = HeadlessReadTests.Told(), n = Counter()
        let (code, r) = run(["--prepare"], Self.hands(told, n, windows: [nil]))
        #expect(code == 3 && r.reason == "no_app_window" && n.probes == 0)
    }
}
