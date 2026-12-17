import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--click` (Synthetics' approved, named click): made-up pages and stand-in hands, so no test presses anything.
@Suite @MainActor
struct HeadlessClickTests {
    static let key = String(repeating: "ab", count: 32)
    static let cart = HeadlessReadTests.element("AXButton", "Add to cart", CGRect(x: 10, y: 10, width: 80, height: 30))
    static func shop(_ elements: [PageElement] = [cart], url: String = "https://shop.example/ip/milk/1") -> PageSnapshot {
        HeadlessReadTests.page(url, elements)
    }

    static func prepare(_ page: PageSnapshot, name: String = "Add to cart", role: String? = nil) -> HeadlessClick.Report {
        HeadlessClick.decide(page, HeadlessClick.Ask(name: name, role: role, key: key), front: true).0
    }

    static func fire(_ page: PageSnapshot, expect: (String, String), name: String = "Add to cart", named: String? = nil,
                     front: Bool = true, requireFront: Bool = true) -> (HeadlessClick.Report, PageElement?) {
        HeadlessClick.decide(page, HeadlessClick.Ask(name: name, role: nil, key: key, fire: true, expect: expect,
                                                     namedApproval: named ?? name, requireFront: requireFront), front: front)
    }

    // MARK: - Prepare

    @Test func prepareGivesTokensHostAndNoPageWords() throws {
        let r = Self.prepare(Self.shop())
        #expect(r.ok && r.exit == 0 && r.guard == "safe" && r.host == "shop.example")
        #expect(HeadlessClick.isToken(r.page_token) && HeadlessClick.isToken(r.hit_token))
        let out = HeadlessClick.json(r)
        #expect(!out.contains("milk") && !out.contains("/ip/"))
        #expect(r.pressed == nil)
    }

    @Test func tokensAreStableAndKeyed() {
        let a = Self.prepare(Self.shop()), b = Self.prepare(Self.shop())
        #expect(a.page_token == b.page_token && a.hit_token == b.hit_token)
        let other = HeadlessClick.decide(Self.shop(), HeadlessClick.Ask(name: "Add to cart", role: nil,
                                                                        key: String(repeating: "cd", count: 32)), front: true).0
        #expect(other.page_token != a.page_token && other.hit_token != a.hit_token)
        #expect(Self.prepare(Self.shop(url: "https://shop.example/ip/eggs/2")).page_token != a.page_token)
    }

    @Test func onlyAnExactUniqueVisibleEnabledControl() {
        let alike = Self.shop([HeadlessReadTests.element("AXButton", "Add to cart – Bananas", CGRect(x: 0, y: 0, width: 9, height: 9))])
        let rAlike = Self.prepare(alike)
        #expect(rAlike.exit == 8 && rAlike.reason == "not_exact" && rAlike.find?.hits.isEmpty == true)
        #expect(!HeadlessClick.json(rAlike).contains("Bananas"))
        let two = Self.shop([Self.cart, HeadlessReadTests.element("AXButton", "Add to cart", CGRect(x: 0, y: 90, width: 9, height: 9))])
        #expect(Self.prepare(two).exit == 8 && Self.prepare(two).reason == "not_unique")
        let hidden = Self.shop([HeadlessReadTests.element("AXButton", "Add to cart", CGRect(x: 0, y: 0, width: 9, height: 9), visible: false)])
        #expect(Self.prepare(hidden).reason == "not_visible" && Self.prepare(hidden).exit == 8)
        let off = Self.shop([HeadlessReadTests.element("AXButton", "Add to cart", CGRect(x: 0, y: 0, width: 9, height: 9), enabled: false)])
        #expect(Self.prepare(off).reason == "disabled" && Self.prepare(off).exit == 8)
        #expect(Self.prepare(Self.shop(), name: "Checkout").exit == 1)
        #expect(Self.prepare(Self.shop(), role: "link").exit == 1)
    }

    @Test func guardWordsAreReported() {
        let order = Self.shop([HeadlessReadTests.element("AXButton", "Buy now", CGRect(x: 0, y: 0, width: 9, height: 9))])
        let r = Self.prepare(order, name: "Buy now")
        #expect(r.ok && r.guard == "confirm")
        let menu = Self.shop([HeadlessReadTests.element("AXMenuItem", "Help", CGRect(x: 0, y: 0, width: 9, height: 9), kind: "menu item")])
        #expect(Self.prepare(menu, name: "Help").exit == 7 && Self.prepare(menu, name: "Help").guard == "forbidden")
        var sheet = Self.shop()
        sheet.sheet = "Print"
        #expect(Self.prepare(sheet).exit == 7 && Self.prepare(sheet).reason == "sheet_open")
    }

    @Test func zoomEndMeetingForAllAsksAndLeaveMeetingDoesNot() {
        // #297: a real Zoom window will be in front of --click (North star); ending the meeting for all needs the name.
        let frame = CGRect(x: 0, y: 0, width: 9, height: 9)
        for name in ["End meeting for all", "End Meeting", "End for all"] {
            let page = Self.shop([HeadlessReadTests.element("AXButton", name, frame)])
            let r = Self.prepare(page, name: name)
            #expect(r.ok && r.guard == "confirm", Comment(rawValue: name))
            let tokens = (r.page_token!, r.hit_token!)
            let refused = Self.fire(page, expect: tokens, name: name, named: "Leave Meeting")
            #expect(refused.0.exit == 7 && refused.1 == nil, Comment(rawValue: name))
        }
        for name in ["Leave Meeting", "Extend"] {
            let page = Self.shop([HeadlessReadTests.element("AXButton", name, frame)])
            #expect(Self.prepare(page, name: name).guard == "safe", Comment(rawValue: name))
        }
        let send = Self.shop([HeadlessReadTests.element("AXButton", "Send", frame)])
        #expect(Self.prepare(send, name: "Send").guard == "confirm")
    }

    // MARK: - Fire

    func expect(_ page: PageSnapshot) -> (String, String) {
        let r = Self.prepare(page)
        return (r.page_token!, r.hit_token!)
    }

    @Test func fireOnTheSamePageAndControlMayPress() {
        let (r, hit) = Self.fire(Self.shop(), expect: expect(Self.shop()))
        #expect(r.ok && r.exit == 0 && hit?.label == "Add to cart")
    }

    @Test func fireRefusesAnotherPageOrAReplacedControl() {
        let tokens = expect(Self.shop())
        let other = Self.fire(Self.shop(url: "https://shop.example/ip/eggs/2"), expect: tokens)
        #expect(other.0.exit == 6 && other.0.reason == "page_changed" && other.1 == nil)
        var renamed = Self.cart
        renamed.domID = "add-to-cart-2"
        let replaced = Self.fire(Self.shop([renamed]), expect: tokens)
        #expect(replaced.0.exit == 6 && replaced.0.reason == "control_changed" && replaced.1 == nil)
        var sheet = Self.shop()
        sheet.sheet = "Sign in"
        #expect(Self.fire(sheet, expect: tokens).0.exit == 6)
    }

    @Test func fireNeedsTheBrowserInFront() {
        let tokens = expect(Self.shop())
        #expect(Self.fire(Self.shop(), expect: tokens, front: false).0.exit == 9)
        #expect(Self.fire(Self.shop(), expect: tokens, front: false, requireFront: false).0.exit == 0)
    }

    @Test func confirmClassNeedsTheNameInTheApproval() {
        let page = Self.shop([HeadlessReadTests.element("AXButton", "Buy now", CGRect(x: 0, y: 0, width: 9, height: 9))])
        let r = Self.prepare(page, name: "Buy now")
        let tokens = (r.page_token!, r.hit_token!)
        #expect(Self.fire(page, expect: tokens, name: "Buy now", named: "Add to cart").0.exit == 7)
        #expect(Self.fire(page, expect: tokens, name: "Buy now", named: "buy NOW").0.exit == 0)
    }

    @Test func aValueThatTurnsTheControlConfirmBetweenPrepareAndFireIsControlChanged() {
        // Vesper's #136 L1: the guard reads the AX value, so the hit token must cover it. Synthetics always passes
        // --named-approval = the name, so without this a safe control that gains a confirm word would be pressed.
        let tokens = expect(Self.shop())
        var flipped = Self.cart
        flipped.value = "Place order"
        let r = Self.fire(Self.shop([flipped]), expect: tokens)
        #expect(r.0.exit == 6 && r.0.reason == "control_changed" && r.1 == nil)
        var plain = Self.cart
        plain.value = "Two in basket"
        #expect(Self.fire(Self.shop([plain]), expect: tokens).0.reason == "control_changed")
        #expect(HeadlessClick.hitToken(flipped, key: Self.key) != HeadlessClick.hitToken(Self.cart, key: Self.key))
    }

    // MARK: - Arguments and running

    static let prepareArgs = ["--click", "Add to cart", "--prepare", "--json", "--token", key]

    @Test(arguments: [
        ["--click", "Add to cart", "--json", "--token", key],                                  // neither form
        ["--click", "Add to cart", "--prepare", "--fire", "--json", "--token", key],           // both
        ["--click", "Add to cart", "--prepare", "--token", key],                               // no --json
        ["--click", "Add to cart", "--prepare", "--json", "--token", "ABC"],                   // bad token
        ["--click", "Add to cart", "--fire", "--json", "--token", key],                        // fire without --expect
        ["--click", "Add to cart", "--fire", "--json", "--token", key, "--expect", "x,y"],
        ["--click", "Add to cart", "--prepare", "--json", "--token", key, "--expect", key + "," + key],
        ["--click", "--prepare", "--json", "--token", key],
    ])
    func usageMistakesExitTwoAndLetTheBrowserGo(args: [String]) {
        let told = HeadlessReadTests.Told()
        var pressed = 0
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [Self.shop()]),
                                        isFront: { _ in true }, spend: { _ in true }, resolve: { _, _ in .pressing { pressed += 1; return true } })
        var out: [String] = []
        #expect(HeadlessClick.run(args, hands: hands) { out.append($0) } == 2)
        #expect(told.settles == 1 && pressed == 0 && out.count == 1)
    }

    final class Pressed { var count = 0 }

    func runFire(spend: Bool = true, press: Bool = true, pages: [PageSnapshot?]) -> (Int32, HeadlessClick.Report, Int, Int) {
        let told = HeadlessReadTests.Told()
        let pressed = Pressed()
        let tokens = expect(Self.shop())
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: pages),
                                        isFront: { _ in true }, spend: { _ in spend },
                                        resolve: { _, _ in .pressing { pressed.count += 1; return press } })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", "Add to cart", "--fire", "--json", "--token", Self.key,
                                      "--expect", tokens.0 + "," + tokens.1, "--named-approval", "Add to cart",
                                      "--require-front"], hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, pressed.count, told.settles)
    }

    @Test func firePressesOnceAndSaysWhetherThePageChanged() {
        let gone = Self.shop([])
        let (code, report, pressed, settles) = runFire(pages: [Self.shop(), gone])
        #expect(code == 0 && report.pressed == true && report.changed == true && pressed == 1 && settles == 1)
        let same = runFire(pages: [Self.shop(), Self.shop()])
        #expect(same.0 == 0 && same.1.changed == false)
    }

    @Test func aUsedTokenNeverPressesAgain() {
        let (code, report, pressed, _) = runFire(spend: false, pages: [Self.shop()])
        #expect(code == 6 && report.reason == "token_used" && report.pressed == false && pressed == 0)
    }

    @Test func aControlThatMovedUnderThePressIsNotPressed() {
        let (code, report, pressed, _) = runFire(press: false, pages: [Self.shop()])
        #expect(code == 6 && report.reason == "control_changed" && report.pressed == false && pressed == 1)
    }

    // MARK: - --quiet-for: don't press while the person is using the mouse or keyboard

    final class Counts { var resolved = false, spent = 0, pressed = 0, idleReads = 0 }

    /// A `--fire` with `extra` flags; `idle` stands in for the seconds since the person's last input.
    func runQuiet(_ extra: [String], idle: TimeInterval, later: TimeInterval? = nil, spend: Bool = true, named: String = "Add to cart",
                  page given: PageSnapshot? = nil) -> (Int32, HeadlessClick.Report, Counts, Int) {
        let page = given ?? Self.shop()
        let told = HeadlessReadTests.Told()
        let n = Counts()
        let r = Self.prepare(page, name: page.elements.first?.label ?? "Add to cart")
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, fresh: false, pages: [page, page]),
                                        isFront: { _ in true }, spend: { _ in n.spent += 1; return spend },
                                        resolve: { _, _ in
                                            n.resolved = n.spent == 1
                                            return .pressing { n.pressed += 1; return true }
                                        },
                                        idle: { n.idleReads += 1; return n.resolved ? (later ?? idle) : idle })
        var out: [String] = []
        let code = HeadlessClick.run(["--click", page.elements.first?.label ?? "Add to cart", "--fire", "--json",
                                      "--token", Self.key, "--expect", r.page_token! + "," + r.hit_token!,
                                      "--named-approval", named, "--require-front"] + extra, hands: hands) { out.append($0) }
        let report = try! JSONDecoder().decode(HeadlessClick.Report.self, from: Data(out[0].utf8))
        return (code, report, n, told.settles)
    }

    @Test func aPersonStillUsingTheMouseOrKeysIsNotPressedAndTheTokenIsKept() {
        let (code, report, n, settles) = runQuiet(["--quiet-for", "2"], idle: 0.3)
        #expect(code == 10 && report.exit == 10 && !report.ok && report.reason == "user_active" && report.pressed == false)
        #expect(n.pressed == 0 && n.spent == 0 && n.idleReads == 1 && settles == 1)
    }

    @Test func inputAfterSpendStopsThePressButDoesNotGiveTheTokenBack() {
        let (code, report, n, settles) = runQuiet(["--quiet-for", "0.5"], idle: 2, later: 0.4)
        #expect(code == 6 && report.exit == 6 && !report.ok)
        #expect(report.reason == "user_active_after_spend" && report.pressed == false)
        #expect(n.spent == 1 && n.pressed == 0 && n.idleReads == 2 && settles == 1)
    }

    @Test func onceThePersonIsQuietLongEnoughTheSameTokenPresses() {
        let (code, report, n, _) = runQuiet(["--quiet-for", "2"], idle: 2.0)
        #expect(code == 0 && report.ok && report.pressed == true && n.pressed == 1 && n.spent == 1)
        #expect(runQuiet(["--quiet-for", "1.5"], idle: 1.4).0 == 10)
    }

    @Test func fractionalSecondsCompareExactlyWithNoRounding() {
        // 0.5 must stay 0.5: rounding up to 1 would refuse at idle 0.7, truncating to 0 would press at idle 0.3.
        let busy = runQuiet(["--quiet-for", "0.5"], idle: 0.3)
        #expect(busy.0 == 10 && busy.1.reason == "user_active" && busy.2.pressed == 0 && busy.2.spent == 0)
        let quiet = runQuiet(["--quiet-for", "0.5"], idle: 0.7)
        #expect(quiet.0 == 0 && quiet.1.pressed == true && quiet.2.pressed == 1 && quiet.2.spent == 1)
    }

    @Test func withoutQuietForIdleIsNeverRead() {
        let (code, report, n, _) = runQuiet([], idle: 0)
        #expect(code == 0 && report.pressed == true && n.pressed == 1 && n.idleReads == 0)
    }

    @Test func theOldRefusalsComeFirstAndUnchanged() {
        // A used token is still exit 6 "token_used" when the person is quiet; guards refuse before idle is read.
        let used = runQuiet(["--quiet-for", "2"], idle: 9, spend: false)
        #expect(used.0 == 6 && used.1.reason == "token_used" && used.2.pressed == 0)
        let buy = Self.shop([HeadlessReadTests.element("AXButton", "Buy now", CGRect(x: 0, y: 0, width: 9, height: 9))])
        let confirm = runQuiet(["--quiet-for", "2"], idle: 0, named: "Add to cart", page: buy)
        #expect(confirm.0 == 7 && confirm.1.reason == "guard_confirm" && confirm.2.idleReads == 0 && confirm.2.spent == 0)
    }

    @Test(arguments: [
        ["--quiet-for"],                 // no value
        ["--quiet-for", "soon"],
        ["--quiet-for", "0"],
        ["--quiet-for", "-1"],
        ["--quiet-for", "nan"],
        ["--quiet-for", "inf"],
        ["--quiet-for", "-inf"],
        ["--quiet-for", "-0.5"],
    ])
    func quietForTakesAPositiveNumberOfSeconds(extra: [String]) {
        let (code, report, n, settles) = runQuiet(extra, idle: 9)
        #expect(code == 2 && report.error != nil && n.pressed == 0 && n.spent == 0 && settles == 1)
    }

    @Test func quietForGoesWithFireOnly() {
        let told = HeadlessReadTests.Told()
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [Self.shop()]),
                                        isFront: { _ in true }, spend: { _ in true }, resolve: { _, _ in .pressing { true } },
                                        idle: { 9 })
        #expect(HeadlessClick.run(Self.prepareArgs + ["--quiet-for", "2"], hands: hands) { _ in } == 2)
    }

    @Test func prepareNeverPresses() {
        let told = HeadlessReadTests.Told()
        var pressed = 0, spent = 0
        let hands = HeadlessClick.Hands(browser: HeadlessReadTests.browser(told, pages: [Self.shop()]),
                                        isFront: { _ in true }, spend: { _ in spent += 1; return true },
                                        resolve: { _, _ in .pressing { pressed += 1; return true } })
        #expect(HeadlessClick.run(Self.prepareArgs, hands: hands) { _ in } == 0)
        #expect(pressed == 0 && spent == 0 && told.settles == 1)
    }

    @Test func usedTokensAreKeptOwnerOnlyAndOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("click-used-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("click-used.json")
        #expect(UsedTokens.spend(Self.key, at: file))
        #expect(!UsedTokens.spend(Self.key, at: file))
        #expect(UsedTokens.spend(String(repeating: "cd", count: 32), at: file))
        #expect(UsedTokens.spend(Self.key, at: file, now: Date().addingTimeInterval(8 * 86_400)))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains(Self.key))
    }

    @Test func anUnreadableUsedFileRefusesInsteadOfForgetting() throws {
        // Vesper's #136 L2: an unreadable or corrupt file must not decode as "nothing used" (fail closed).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("click-used-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("click-used.json")
        try Data("not json".utf8).write(to: file)
        #expect(!UsedTokens.spend(Self.key, at: file))
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
        try FileManager.default.removeItem(at: file)
        #expect(UsedTokens.spend(Self.key, at: file))
    }

    @Test func concurrentSpendsOfOneTokenLetOnlyOneThrough() throws {
        // Vesper's #136 L2: spend is read-modify-write on one file; without a lock two fires could both win.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("click-used-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("click-used.json")
        final class Wins: @unchecked Sendable { let lock = NSLock(); var n = 0 }
        for round in 0..<8 {
            let k = String(repeating: String(format: "%02x", round), count: 32)
            let wins = Wins()
            DispatchQueue.concurrentPerform(iterations: 16) { _ in
                if UsedTokens.spend(k, at: file) { wins.lock.lock(); wins.n += 1; wins.lock.unlock() }
            }
            #expect(wins.n == 1, "round \(round)")
        }
    }
}
