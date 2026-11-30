import AppKit
import Foundation
import Testing
@testable import Familiar

/// A click that found nothing with a name at once gets a second look a moment later. A menu item that goes to another
/// page at once leaves that page's control under the spot, so what the second look finds is kept only when the page
/// is still the one clicked on, seen after the click (#85, the portal's menu).
@Suite
struct WatchSecondLookPageTests {
    static let clickedAt = Date(timeIntervalSince1970: 1_000_000)
    static func page(_ url: String?, _ title: String, app: String = "com.google.Chrome", at t: TimeInterval = 0.4) -> ScreenContext {
        ScreenContext(appName: "Google Chrome", bundleID: app, windowTitle: title, url: url, focused: nil,
                      timestamp: clickedAt.addingTimeInterval(t))
    }
    static let accounts = page("https://portal.example.com/accounts", "Accounts – Portal", at: -0.001)
    static let accountsNow = page("https://portal.example.com/accounts", "Accounts – Portal")
    static let reports = page("https://portal.example.com/reports", "Reports – Portal")
    /// The menu item that was clicked, found by the second look while the menu is still open.
    static let export = ShowFinder.Control(role: "AXMenuItem", name: "Export", domID: nil, frame: NSRect(x: 300, y: 500, width: 160, height: 24))
    /// What the next page has at the same spot.
    static let reportsLink = ShowFinder.Control(role: "AXLink", name: "Monthly report", domID: nil, frame: NSRect(x: 290, y: 495, width: 200, height: 30))
    static let group = ShowFinder.Control(role: "AXGroup", name: nil, domID: nil, frame: NSRect(x: 280, y: 490, width: 240, height: 40))

    static func look(first: ShowFinder.Control?, finds: ShowFinder.Control?, now: ScreenContext?, clicked: ScreenContext? = accounts,
                     hasWindow: Bool = true) -> WatchRecorder.SecondLookOutcome {
        WatchRecorder.secondLook(first: first, clicked: clicked, at: clickedAt, control: { finds }, pageNow: { now }, hasWindow: hasWindow)
    }

    static func kept(_ o: WatchRecorder.SecondLookOutcome) -> ShowFinder.Control? {
        if case .keep(let c) = o { return c }
        return nil
    }

    static func changed(_ o: WatchRecorder.SecondLookOutcome) -> Bool {
        if case .pageChanged = o { return true }
        return false
    }

    @Test func onTheClickedPageWhatTheSecondLookFindsIsKept() {
        #expect(Self.kept(Self.look(first: nil, finds: Self.export, now: Self.accountsNow))?.name == "Export")
        #expect(Self.kept(Self.look(first: Self.group, finds: Self.reportsLink, now: Self.accountsNow))?.name == "Monthly report")
        // An app with no address: the same window title is the same page.
        let mail = Self.page(nil, "Inbox", app: "com.apple.mail", at: -0.001)
        #expect(Self.kept(Self.look(first: nil, finds: Self.export, now: Self.page(nil, "Inbox", app: "com.apple.mail"), clicked: mail))?.name == "Export")
    }

    @Test func aControlTheNextPageHasAtTheSameSpotIsNeverKept() {
        // Nothing at first: the step stays missed, for the pen, rather than naming the next page's link.
        let nothing = Self.look(first: nil, finds: Self.reportsLink, now: Self.reports)
        #expect(Self.changed(nothing) && Self.kept(nothing) == nil)
        // A thing without a name at first: it stands (kept by its place), not the link around it on the next page.
        let place = Self.look(first: Self.group, finds: Self.reportsLink, now: Self.reports)
        #expect(Self.changed(place) && Self.kept(place) == nil)
        // Nor is the spot kept, on a page that isn't the one clicked.
        #expect(Self.changed(Self.look(first: nil, finds: nil, now: Self.reports)))
    }

    @Test func anotherPageIsAnotherAddressAnotherTitleOrAnotherApp() {
        let sameAddressNewTitle = Self.page("https://portal.example.com/accounts", "Account 4471 – Portal")
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: sameAddressNewTitle)))
        // A portal whose every page has the same title: the address tells them apart.
        let sameTitleNewAddress = Self.page("https://portal.example.com/reports", "Accounts – Portal")
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: sameTitleNewAddress)))
        let otherApp = Self.page("https://portal.example.com/accounts", "Accounts – Portal", app: "com.apple.Safari")
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: otherApp)))
        // A page that can't be told, then or now, is not taken for the clicked one.
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: nil)))
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: Self.accountsNow, clicked: nil)))
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: nil, clicked: nil)))
    }

    @Test func aViewOfThePageFromBeforeTheClickCantSayWhereTheClickWent() {
        // The watcher's view is up to a second old: it still shows the clicked page after the menu item went on.
        let stale = Self.page("https://portal.example.com/accounts", "Accounts – Portal", at: -0.6)
        #expect(Self.changed(Self.look(first: nil, finds: Self.reportsLink, now: stale)))
        // One taken at the very moment of the click counts.
        let atClick = Self.page("https://portal.example.com/accounts", "Accounts – Portal", at: 0)
        #expect(Self.kept(Self.look(first: nil, finds: Self.export, now: atClick))?.name == "Export")
        #expect(WatchRecorder.onClickedPage(Self.accounts, now: atClick, since: Self.clickedAt))
        #expect(!WatchRecorder.onClickedPage(Self.accounts, now: stale, since: Self.clickedAt))
    }

    @Test func thePageIsAskedForAfterTheControlSoAPageThatLoadsMeanwhileCounts() {
        // The next page arrives while the control under the spot is read: the page is asked for after it, and is the next.
        var read = false
        let o = WatchRecorder.secondLook(first: nil, clicked: Self.accounts, at: Self.clickedAt,
                                         control: { read = true; return Self.reportsLink },
                                         pageNow: { read ? Self.reports : Self.accountsNow }, hasWindow: true)
        #expect(Self.changed(o) && Self.kept(o) == nil)
    }

    @Test func onTheClickedPageNothingFoundKeepsTheSpotAndANamedFirstLookStands() {
        if case .spot = Self.look(first: nil, finds: nil, now: Self.accountsNow) {} else { Issue.record("expected the spot") }
        if case .asFirst = Self.look(first: nil, finds: nil, now: Self.accountsNow, hasWindow: false) {} else { Issue.record("expected the first look") }
        // A thing without a name, and the second look finds only something elsewhere: it stands.
        let elsewhere = ShowFinder.Control(role: "AXMenuItem", name: "Print", domID: nil, frame: NSRect(x: 300, y: 300, width: 160, height: 24))
        if case .asFirst = Self.look(first: Self.group, finds: elsewhere, now: Self.accountsNow) {} else { Issue.record("expected the first look") }
    }
}
