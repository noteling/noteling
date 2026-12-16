import AppKit
import ApplicationServices
import Foundation

// FAIL-FIRST STUB (#278 PR 2): the API the tests compile against, with no behaviour yet.
extension HeadlessClick {
    struct LiveField {
        var hadValue: Bool
        var set: (String) -> Bool
        var focused: () -> Bool
        var submit: () -> Bool
    }

    static func decideType(_ page: PageSnapshot, _ ask: Ask, front: Bool) -> (Report, PageElement?) {
        (Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue), nil)
    }

    static func askType(_ args: [String]) -> Result<Ask, Usage> { .failure(Usage(message: "not yet")) }

    static func runType(_ args: [String], hands: Hands = .live, print say: (String) -> Void = { print($0) }) -> Int32 {
        say(json(Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue)))
        return HeadlessRead.Exit.usage.rawValue
    }
}

enum LiveType {
    struct Seen: Equatable {
        var role: String?
        var subrole: String?
        var title: String?
        var description: String?
        var placeholder: String?
        var enabled: Bool?
        var settable: Bool
    }

    static func pick(_ chain: [Seen], for hit: PageElement) -> Int? { nil }
    static func matches(_ actual: String?, _ expected: String) -> Bool { false }
    static func resolve(_ app: NSRunningApplication, _ hit: PageElement) -> HeadlessClick.LiveField? { nil }
}
