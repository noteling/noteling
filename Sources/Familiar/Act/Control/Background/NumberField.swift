import ApplicationServices
import Foundation

/// A number field on a web page (#484). Chrome gives it the role a Mac stepper has, and a control a page made itself
/// can have too, so the role alone never means that text can be typed. Everything but `isWebField(_:)` is pure.
enum NumberField {
    static let role = "AXIncrementor"
    private static let parentLimit = 128

    /// What tells a web number field from the others: it is on a web page and it has a text selection, as only something
    /// that takes typed text does.
    static func isWebField(role: String?, inPage: () -> Bool, hasTextSelection: () -> Bool) -> Bool {
        role == Self.role && hasTextSelection() && inPage()
    }

    static func isWebField(_ el: AXUIElement, role: String?) -> Bool {
        isWebField(role: role,
                   inPage: { isInPage(el, role: { AX.string($0, kAXRoleAttribute) }, parent: { AX.element($0, kAXParentAttribute) }) },
                   hasTextSelection: { ActionVerifier.range(el, kAXSelectedTextRangeAttribute) != nil })
    }

    /// Whether a web page is around `item`. No, when a parent can't be read.
    static func isInPage<N>(_ item: N, role: (N) -> String?, parent: (N) -> N?) -> Bool {
        var node = item
        for _ in 0..<parentLimit {
            guard let next = parent(node), let r = role(next) else { return false }
            if r == "AXWebArea" { return true }
            node = next
        }
        return false
    }

    /// The number a field takes, written as HTML does: digits, a "." for decimals, a minus sign, an exponent. Nil for
    /// anything else, a space or a line break around it included. Over 30 characters is nil too: `Decimal` would round it.
    static func number(_ text: String) -> Decimal? {
        guard text.utf16.count <= 30, text.wholeMatch(of: #/-?([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][-+]?[0-9]+)?/#) != nil,
              let n = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !n.isNaN else { return nil }
        return n
    }

    /// "6" and "6.0" are the same number; anything that isn't a number is never the same.
    static func same(_ a: String, _ b: String) -> Bool {
        guard let a = number(a), let b = number(b) else { return false }
        return a == b
    }
}
