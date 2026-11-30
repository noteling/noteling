import Foundation

/// Words in a control's name that mean pressing it probably can't be undone: "Send", "Delete", "Place order". The
/// background guard asks before such a press, and the pen never puts a hint on a control by a name that differs from
/// the hint's in one of them, so the answer lives here.
enum ConfirmWords {
    /// Whole-word matches in a label, value or DOM id that mean the press probably cannot be undone.
    nonisolated static let words: [String] = ["send", "submit", "pay", "purchase", "buy", "checkout", "confirm", "delete", "remove", "discard",
                                              "sign", "approve", "reject", "publish", "post", "transfer", "unsubscribe", "reply all",
                                              // Shops, bookings, giving and plans: each commits money, a booking or a recurring
                                              // charge. Broad words ("order", "give", "trial") are left out so "Order history",
                                              // "Give feedback" and "Clinical trial" stay free; the committing phrases are listed.
                                              "place order", "place your order", "order now", "order it now", "complete order",
                                              "book", "reserve", "rent", "donate", "pledge", "give now", "subscribe",
                                              "free trial", "start trial", "try it free", "try for free", "try free", "upgrade", "renew", "bid", "make offer", "make an offer",
                                              "accept offer", "accept the offer", "accept this offer"]

    /// One regex for all confirm words: no letter, combining mark or number on either side, so "sender", "posted"
    /// and "submit2" pass but snake_case DOM ids ("reserve_btn") match (`\b` would count "_" as part of the word).
    /// Whitespace, "_" or "-" inside phrases, so "Reply  all", "place_order" and "btn-order-now" still match.
    /// Case-insensitive.
    private nonisolated static let regex: NSRegularExpression = {
        let alternatives = words.map { word in
            word.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s_-]+")
        }
        // The word list is a compile-time constant, so a bad pattern is a programming error, not a runtime condition.
        return try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}\\p{N}])(?:" + alternatives.joined(separator: "|") + ")(?![\\p{L}\\p{M}\\p{N}])", options: [.caseInsensitive])
    }()

    /// Whether a name holds one of the words.
    nonisolated static func contains(_ s: String?) -> Bool {
        guard let s, !s.isEmpty else { return false }
        return regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
