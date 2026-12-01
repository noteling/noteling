import AppKit
import Foundation
import Testing
@testable import Familiar

/// Exit 3 says which of two things happened: no browser window was found to read ("no_browser_window"), or a browser
/// was found and its page couldn't be read ("page_not_read": no window answered Accessibility in time, or no page
/// was built under it), with the browser's bundle and whether this call turned its page tree on ("heldNow"). Read as
/// JSON, so this file compiles before the fields exist.
@Suite @MainActor
struct NoPageReasonTests {
    typealias T = HeadlessReadTests

    static func run(_ args: [String], app: Bool = true, fresh: Bool = true, pages: [PageSnapshot?]) throws -> (Int32, [String: Any]) {
        var out: [String] = []
        let code = HeadlessRead.run(args, browser: T.browser(T.Told(), app: app, fresh: fresh, pages: pages)) { out.append($0) }
        let line = try #require(out.first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return (code, json)
    }

    @Test(arguments: [["--read-page", "--json"], ["--find", "Add to cart", "--role", "AXButton", "--json"]])
    func noBrowserWindowIsSaidSo(args: [String]) throws {
        let (code, json) = try Self.run(args, app: false, pages: [T.shop])
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(json["reason"] as? String == "no_browser_window")
        #expect(json["bundle"] == nil && json["heldNow"] == nil)
    }

    @Test(arguments: [true, false])
    func aBrowserWhosePageWasntReadIsSaidSo(fresh: Bool) throws {
        let (code, json) = try Self.run(["--find", "Add to cart", "--json"], fresh: fresh, pages: [nil])
        #expect(code == HeadlessRead.Exit.noWindow.rawValue)
        #expect(json["reason"] as? String == "page_not_read")
        #expect(json["heldNow"] as? Bool == fresh)
        #expect(json["bundle"] as? String == NSRunningApplication.current.bundleIdentifier)
        #expect(json["error"] as? String != nil)
    }

    // Pins: a page that was read carries none of the three, and the other exits don't either.
    @Test func aReadPageCarriesNoReason() throws {
        for (args, pages) in [(["--read-page", "--json"], [T.shop] as [PageSnapshot?]),
                              (["--find", "Checkout", "--json"], [T.shop]),
                              (["--read-page", "--json"], [T.empty])] {
            let (_, json) = try Self.run(args, pages: pages)
            #expect(json["reason"] == nil && json["bundle"] == nil && json["heldNow"] == nil, "\(args)")
        }
        var out: [String] = []
        _ = HeadlessRead.run(["--read-page", "--json"], browser: T.browser(T.Told(), trusted: false, pages: [nil])) { out.append($0) }
        #expect(out.first.map { !$0.contains("\"reason\"") } == true)
    }
}
