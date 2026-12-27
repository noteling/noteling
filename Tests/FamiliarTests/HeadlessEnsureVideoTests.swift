import AppKit
import Foundation
import Testing
@testable import Familiar

/// `--ensure video` (#410): on, off or unknown, from Zoom's Meeting menu and any visible video button of the bound window.
/// One look: it never presses, waits or spends a token. Menu and button names are from live reads (f3, z2).
@Suite @MainActor
struct HeadlessEnsureVideoTests {
    typealias T = HeadlessEnsureTests
    typealias H = HeadlessEnsureLeaveHiddenTests

    /// The bound window with its buttons showing, among them these video buttons.
    static func shown(_ video: [String]) -> HeadlessEnsure.Window {
        T.window(77, ["Mute my audio", "Leave"] + video)
    }
    static func world(_ w: HeadlessEnsure.Window, menu: Bool?) -> (T.World, String) {
        let (world, b) = H.boundThenHidden(w)
        world.videoItem = menu
        return (world, b)
    }
    static func ask(_ world: T.World, _ b: String) -> (Int32, HeadlessEnsure.Report, String) {
        T.run(world, ["--ensure", "video", "--profile", "zoom", "--json", "--baseline", b])
    }
    /// Every answer: the read ran, names its window, and touched nothing.
    static func expect(_ world: T.World, _ b: String, _ state: String, _ detail: String?) {
        let clock = world.clock, spent = world.spent, pressed = world.pressed
        let (code, r, printed) = ask(world, b)
        #expect(code == 0 && r.ok && r.exit == 0 && r.pressed == false)
        #expect(r.video_state == state && r.video_detail == detail && r.reason == nil)
        #expect(r.pid == 501 && r.pid_started == 1_000_000 && r.window_id == 77 && r.binding == "token-only")
        #expect(world.clock == clock && world.spent == spent && world.pressed == pressed)
        #expect(!printed.contains("Self view"))
    }

    @Test(arguments: [true, false])
    func withHiddenButtonsTheMenuCanSayOnButNeverOff(on: Bool) {
        let (world, b) = Self.world(H.hidden(), menu: on)
        Self.expect(world, b, on ? "on" : "unknown", on ? nil : "menu_only")
    }

    /// The same with the other buttons showing but no video button among them.
    @Test func offNeedsAVisibleVideoButton() {
        let (world, b) = Self.world(Self.shown([]), menu: false)
        Self.expect(world, b, "unknown", "menu_only")
    }

    @Test(arguments: [true, false])
    func aVisibleButtonThatAgreesIsFine(on: Bool) {
        let (world, b) = Self.world(Self.shown([on ? "Stop video (⇧⌘V)" : "Start video (⇧⌘V)"]), menu: on)
        Self.expect(world, b, on ? "on" : "off", nil)
    }

    /// z2 at 7.4 s: the button said "Start video" while the menu already said "Stop video". Neither is trusted.
    @Test(arguments: [true, false])
    func aVisibleButtonThatDisagreesIsUnknown(menu: Bool) {
        let (world, b) = Self.world(Self.shown([menu ? "Start video" : "Stop video"]), menu: menu)
        Self.expect(world, b, "unknown", "disagree")
    }

    @Test func bothButtonsAtOnceAreUnknown() {
        let (world, b) = Self.world(Self.shown(["Start video", "Stop video"]), menu: false)
        Self.expect(world, b, "unknown", "disagree")
    }

    /// A button alone never says off: without the one menu item it is unknown, buttons hidden or not.
    @Test(arguments: [true, false])
    func noSingleMenuItemIsUnknown(hidden: Bool) {
        let (world, b) = Self.world(hidden ? H.hidden() : Self.shown(["Start video"]), menu: nil)
        Self.expect(world, b, "unknown", "no_item")
    }

    @Test func anotherWindowThatCouldBeTheMeetingIsUnknown() {
        let (world, b) = Self.world(H.hidden(), menu: false)
        var other = H.hidden(); other.id = 78
        world.windows.append(other)
        Self.expect(world, b, "unknown", "windows")
    }

    @Test func aReadCutShortIsUnknown() {
        var w = H.hidden(); w.truncated = true
        let (world, b) = Self.world(w, menu: false)
        Self.expect(world, b, "unknown", "read_truncated")
    }

    /// Hidden buttons and no running meeting helper: nothing says the meeting is still on.
    @Test(arguments: [Int?.none, 0])
    func hiddenButtonsWithoutHelpersAreUnknown(helpers: Int?) {
        let (world, b) = Self.world(H.hidden(), menu: false)
        world.helpers = helpers
        Self.expect(world, b, "unknown", "no_helpers")
    }

    /// Binding failures keep their exits and never carry a video state.
    @Test func aLostWindowKeepsItsExit() {
        let (world, b) = Self.world(H.hidden(), menu: false)
        world.windows.removeAll { $0.id == 77 }
        let (code, r, _) = Self.ask(world, b)
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && !r.ok && r.video_state == nil)
    }

    @Test func anotherIdentityIsNotRead() {
        var w = H.hidden(); w.identifier = "another-window"
        let (world, b) = Self.world(w, menu: false)
        let (code, r, _) = Self.ask(world, b)
        #expect(code == HeadlessRead.Exit.noWindow.rawValue && !r.ok && r.video_state == nil)
    }

    @Test func itNeedsABaselineButNoTokenAndTakesNoMicOnly() {
        let world = T.World()
        let none = T.run(world, ["--ensure", "video", "--profile", "zoom", "--json"])
        #expect(none.0 == HeadlessEnsure.Exit.ambiguous.rawValue && none.1.reason == "no_baseline")
        let mic = T.run(world, ["--ensure", "video", "--profile", "zoom", "--json", "--mic-only"])
        #expect(mic.0 == HeadlessRead.Exit.usage.rawValue)
        #expect(!HeadlessEnsure.acts(HeadlessEnsure.Ask(state: .video)))
    }

    // MARK: The menu read

    static func bar(_ items: [String], menu: String = "Meeting", role: String = "AXMenuItem") -> FakeNode {
        FakeNode("AXMenuBar", [:], [
            FakeNode("AXMenuBarItem", [kAXTitleAttribute: "zoom.us"], [FakeNode("AXMenu", [:], [])]),
            FakeNode("AXMenuBarItem", [kAXTitleAttribute: menu], [FakeNode("AXMenu", [:], items.map { FakeNode(role, [kAXTitleAttribute: $0]) })]),
        ])
    }

    @Test func theVideoItemIsReadByItsExactName() {
        #expect(HeadlessEnsure.videoItem(in: Self.bar(["Mute audio", "Stop video", "Switch camera"])) == true)
        #expect(HeadlessEnsure.videoItem(in: Self.bar(["Start video"])) == false)
        for items in [["Stop video", "Start video"], ["Stop video", "Stop video"], ["Stop video for everyone"], []] {
            #expect(HeadlessEnsure.videoItem(in: Self.bar(items)) == nil)
        }
        #expect(HeadlessEnsure.videoItem(in: Self.bar(["Stop video"], menu: "Window")) == nil)
        #expect(HeadlessEnsure.videoItem(in: Self.bar(["Stop video"], role: "AXButton")) == nil)
        let one = Self.bar(["Stop video"])
        #expect(HeadlessEnsure.videoItem(in: FakeNode("AXMenuBar", [:], one.children + one.children)) == nil)
    }
}
