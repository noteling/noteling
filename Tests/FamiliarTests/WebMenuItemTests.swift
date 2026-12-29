import AppKit
import ApplicationServices
import FamiliarContracts
import Testing
@testable import Familiar

/// #431: ordinary items in a web page's own menu can be pressed, directly or with Return or Space. The Mac's own menus,
/// dropdown options, web menu bars, greyed-out and guarded items, and items that can't be read stay refused.
@Suite
@MainActor
struct WebMenuItemTests {
    typealias G = IrreversibleGuard
    typealias E = IrreversibleGuard.ElementInfo

    private static func item(_ title: String?, web: Bool = true, enabled: Bool? = true, value: String? = nil, domID: String? = nil) -> E {
        E(role: "AXMenuItem", title: title, domID: domID, value: value, inWebMenu: web, menuItemEnabled: enabled)
    }
    private static let search = item("Search by Id")
    private static func classify(_ e: E, declared: [String] = [], warned: [String] = [], ensure: Bool = false) -> G.Classification {
        G.classifyPress(e, inSheet: false, declared: declared, warningNoteLabels: warned, ensure: ensure)
    }

    // MARK: where the item is, from its parents' roles

    /// Parents innermost first, "?" for one whose role can't be read. The item itself is node 0.
    private static func inWebMenu(_ parents: [String]) -> Bool {
        G.isInWebMenu(0, role: { $0 == 0 ? "AXMenuItem" : parents[$0 - 1] == "?" ? nil : parents[$0 - 1] },
                      parent: { $0 < parents.count ? $0 + 1 : nil })
    }

    @Test(arguments: [
        ["AXMenu", "AXGroup", "AXWebArea", "AXGroup", "AXWindow"],                              // read in Chrome 159
        ["AXGroup", "AXMenu", "AXGroup", "AXWebArea"],                                          // in a group in the menu, read in Chrome 159
        ["AXGroup", "AXGroup", "AXMenu", "AXWebArea"],
        ["AXMenu", "AXMenuItem", "AXMenu", "AXGroup", "AXWebArea"],                             // an open submenu
    ])
    func anItemInAWebMenuIsRecognised(parents: [String]) {
        #expect(Self.inWebMenu(parents))
    }

    @Test(arguments: [
        ["AXMenu", "AXMenuBarItem", "AXMenuBar", "AXApplication"],                              // the Mac's menu bar
        ["AXMenu", "AXApplication"],                                                            // a Mac context menu
        ["AXMenu", "AXPopUpButton", "AXGroup", "AXWindow", "AXApplication"],                    // a Mac pop-up button
        ["AXPopUpButton", "AXGroup", "AXWebArea"],                                              // <select>, read in Chrome 159
        ["AXMenu", "AXPopUpButton", "AXGroup", "AXWebArea"],                                    // <select> with its list around the option
        ["AXPopUpButton", "AXMenu", "AXWebArea"],                                               // a dropdown inside a menu
        ["AXMenuBar", "AXGroup", "AXWebArea"],                                                  // a web menu bar's own item
        ["AXMenu", "AXMenuItem", "AXMenuBar", "AXGroup", "AXWebArea"],                          // an item in a menu opened from one, read in Chrome 159
        ["AXMenu", "AXMenuBarItem", "AXWebArea"],
        ["AXGroup", "AXWebArea"],                                                               // no menu around it
        ["AXWebArea", "AXMenu", "AXWebArea"],                                                   // the menu is outside the item's page
        ["?", "AXMenu", "AXWebArea"], ["AXMenu", "?", "AXWebArea"], ["AXMenu", "AXGroup"], [],  // can't be read, or ends early
    ])
    func everyOtherMenuItemIsNot(parents: [String]) {
        #expect(!Self.inWebMenu(parents))
    }

    @Test
    func parentsThatNeverEndAreGivenUpOn() {
        #expect(!G.isInWebMenu(0, role: { _ in "AXGroup" }, parent: { $0 }))
    }

    // MARK: the decision

    @Test
    func plainWebItemsAreSafe() {
        for e in [Self.search, Self.item("Compact view", value: "1"), E(role: "AXMenuItem", title: "", description: "Show all", inWebMenu: true, menuItemEnabled: true)] {
            #expect(Self.classify(e) == .safe, "\(e.label)")
        }
    }

    @Test
    func otherMenuItemsAreForbiddenWithTheReasonTheyHad() {
        #expect(Self.classify(Self.item("Search by Id", web: false)) == .forbidden("menus (AXMenuItem)"))
        #expect(Self.classify(E(role: "AXMenuBarItem", title: "File", inWebMenu: true, menuItemEnabled: true)) == .forbidden("menus (AXMenuBarItem)"))
    }

    /// Forbidden, not asked about: with ask-first off a question would be a press.
    @Test
    func guardedGreyedOutAndUnreadableWebItemsAreForbidden() {
        for e in [Self.item("Delete view"), Self.item("More", value: "Send"), Self.item("More", domID: "delete-view"),
                  Self.item("Search by Id", enabled: false), Self.item("Search by Id", enabled: nil),
                  Self.item(nil), Self.item("", domID: "item-3")] {
            #expect(Self.classify(e).isForbidden, "\(e)")
        }
        #expect(Self.classify(Self.item("Publish list"), declared: ["Publish list"]).isForbidden)
        #expect(Self.classify(Self.item("Rename view"), warned: ["Rename view"]).isForbidden)
    }

    @Test
    func theEnsurePathStillPressesNoMenuItem() {
        #expect(Self.classify(Self.search, ensure: true) == .forbidden("menus (AXMenuItem)"))
    }

    // MARK: a direct press

    @Test
    func aPlainWebItemIsPressedOnce() async {
        let f = Fixture(Self.search)
        let result = await f.ladder.pressElement(f.element)
        #expect(f.presses == 1)
        #expect(f.asked.isEmpty)
        #expect(!result.isError)
    }

    @Test
    func aBatchGoesThroughAWebMenu() async {
        let f = Fixture(Self.search)
        f.ladder.setHitsForTesting([1: f.element])
        let result = await f.ladder.doSteps([["press": 1], ["press": 1]])
        #expect(f.presses == 2)
        #expect(!result.isError)
    }

    @Test(arguments: [true, false])
    func refusedItemsAreNeitherPressedNorAskedAbout(asksFirst: Bool) async {
        for e in [Self.item("Delete view"), Self.item("Search by Id", web: false), Self.item("Search by Id", enabled: false), Self.item(nil)] {
            let f = Fixture(e)
            f.ladder.asksFirst = asksFirst
            let result = await f.ladder.pressElement(f.element)
            #expect(f.presses == 0, "\(e)")
            #expect(f.asked.isEmpty, "\(e)")
            #expect(f.refusals.count == 1, "\(e)")
            #expect(result.isError, "\(e)")
        }
    }

    /// The whole answer and log line, found first as a task does: the release check on a real page reads exactly these.
    @Test(arguments: [true, false])
    func aBatchRefusesAGuardedWebItemWithTheMenuReason(asksFirst: Bool) async {
        let f = Fixture(Self.item("Delete view"))
        f.ladder.asksFirst = asksFirst
        f.ladder.matchOverride = { [unowned f] _, _ in [(f.element, "MenuItem")] }
        _ = f.ladder.find("Delete view")
        let result = await f.ladder.doSteps([["press": 1]])
        #expect(f.logged == ["bg: find q=1 hits=1 empty=0", "bg: do_steps n=1 ran=1 end=refused at=press"])
        #expect(result.content as? String == "1. not done: Not done: menu items that would need approval. Noteling never does that in the background.\nlook")
        #expect(f.presses == 0)
        #expect(f.asked.isEmpty)
        #expect(result.isError)
    }

    /// The menu can redraw while the window is captured, just before the press.
    @Test
    func anItemThatChangesJustBeforeThePressIsNotPressed() async {
        for late in [Self.item("Delete view"), Self.item("Search by Id", enabled: false), Self.item("Search by Id", web: false), E()] {
            let f = Fixture(Self.search)
            f.duringSnapshot = { $0.info = late }
            let result = await f.ladder.pressElement(f.element)
            #expect(f.presses == 0, "\(late)")
            #expect(result.isError, "\(late)")
        }
    }

    /// As #409 for buttons: an id given to a guarded item doesn't press what the item has become.
    @Test
    func anItemThatWasGuardedWhenFoundIsNotPressedUnderItsNewName() async {
        let f = Fixture(Self.item("Delete view"))
        f.ladder.matchOverride = { [unowned f] _, _ in [(f.element, "MenuItem")] }
        _ = f.ladder.find("view")
        f.info = Self.search
        let result = await f.ladder.doSteps([["press": 1]])
        #expect(f.presses == 0)
        #expect(result.isError)
    }

    // MARK: Return and Space on a focused item

    @Test(arguments: [("Return", CGKeyCode(36)), ("space", CGKeyCode(49))])
    func aKeyOnAFocusedWebItemGoesOnce(combo: String, code: CGKeyCode) async {
        let f = Fixture(Self.search)
        let result = await f.ladder.run("key", ["text": combo])
        #expect(f.keys == [code])
        #expect(f.asked.isEmpty)
        #expect(!result.isError)
    }

    @Test(arguments: ["Return", "space"])
    func aKeyOnARefusedItemIsNotSent(combo: String) async {
        for e in [Self.item("Delete view"), Self.item("Search by Id", web: false), Self.item("Search by Id", enabled: false), Self.item(nil)] {
            let f = Fixture(e)
            f.ladder.asksFirst = false
            let result = await f.ladder.run("key", ["text": combo])
            #expect(f.keys.isEmpty, "\(e)")
            #expect(f.asked.isEmpty, "\(e)")
            #expect(result.isError, "\(e)")
        }
    }

    @Test
    func focusThatReachesAGuardedItemJustBeforeTheKeySendsNothing() async {
        let f = Fixture(Self.search)
        f.duringSnapshot = { $0.info = Self.item("Delete view") }
        let result = await f.ladder.run("key", ["text": "Return"])
        #expect(f.keys.isEmpty)
        #expect(result.isError)
    }

    // MARK: the mouse loan

    @Test
    func theMouseLoanFollowsTheSameRule() {
        func click(_ e: E) -> String? { G.foregroundClickRefusal(.control(e, inSheet: false, inner: nil), asksFirst: false) }
        func key(_ e: E) -> String? { G.foregroundKeyRefusal("Return", focus: .field(e, inSheetOrDialog: false), asksFirst: false) }
        #expect(click(Self.search) == nil)
        #expect(key(Self.search) == nil)
        for e in [Self.item("Delete view"), Self.item("Search by Id", web: false), Self.item("Search by Id", enabled: false)] {
            #expect(click(e) != nil, "\(e)")
            #expect(key(e) != nil, "\(e)")
        }
    }

    // MARK: fixture

    @MainActor
    private final class Fixture {
        let ladder: ActionLadder
        let element = AXUIElementCreateApplication(-24311)
        var info: E
        var duringSnapshot: ((Fixture) -> Void)?
        var presses = 0
        var keys: [CGKeyCode] = []
        var asked: [String] = []
        var refusals: [String] = []
        var logged: [String] = []

        init(_ info: E) {
            self.info = info
            let window = AXUIElementCreateApplication(-24310)
            let target = TargetWindow(pid: -24310, bundleID: "test.webmenu", appName: "Fixture", cgWindowID: 0,
                                      axApp: window, axWindow: window, toolkit: .appKit, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 0, y: 0, width: 640, height: 480), title: "Fixture")
            ladder = ActionLadder(target: target, maxLongEdge: 640)
            ladder.refreshWindow = { _ in true }
            ladder.readPressInfo = { [unowned self] _ in self.info }
            ladder.readTypingFocus = { [unowned self] in ActionLadder.TypingFocus(element: element, info: self.info, belongsToTarget: true) }
            ladder.approvalBindingOverride = { _ in true }
            ladder.requestApproval = { [unowned self] in asked.append($0); return .approved }
            ladder.makeMainForTyping = { _ in true }
            ladder.capturePressState = { [unowned self] _ in duringSnapshot?(self); return AXSnapshot() }
            ladder.captureTypingState = { [unowned self] _ in duringSnapshot?(self); return AXSnapshot() }
            ladder.performPress = { [unowned self] _ in presses += 1 }
            ladder.postKey = { [unowned self] _, code, _ in keys.append(code) }
            ladder.verifyOverride = { _ in .confirmed("changed") }
            ladder.clearOverride = { true }
            ladder.finalLook = { .text("look") }
            ladder.onRefused = { [unowned self] in refusals.append($0.line) }
            ladder.logBatch = { [unowned self] in logged.append($0) }
        }
    }
}
