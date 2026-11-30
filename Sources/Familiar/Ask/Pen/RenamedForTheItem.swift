import Foundation

/// A control whose name gained or lost the item's own name: "Add to cart" on the hint, "Add to cart - Green Velvet Table
/// Lamp" on the page (and back), or "Add to cart • <this item>" on another page of the kind. The words that differ have
/// to be the item's name as the page's address gives it, most of it, never one word of it: "Write a review for lamp"
/// and "… for chair" tell nothing apart from "Sign in with Google" and "… with Apple", so they stay apart. Nor is the
/// control taken when the words that differ would make it one that can't be undone ("Account settings" and "Account
/// settings - delete your account forever"): a hint is left out rather than put on such a control.
extension NoteAnchor {
    /// The bullets and the slash that may set an item's name apart on pages of a kind, but only when what follows is the
    /// item's own name: "Filter by brand • Google" and "Sort by price / low to high" are followed by a value.
    static let itemBullets: Set<Character> = ["•", "·", "/"]

    /// The first ten characters of a name, as `norm` has them, are those of `hint` (already as `norm` has it). Read from
    /// the start of the name only, unless that much of it is mostly spaces.
    static func startsAlike(_ label: String, _ hint: String) -> Bool {
        // A shortcut that can't change the answer: `norm` drops the spaces `isWhitespace` finds and lowers the case of
        // each character on its own, so the first character of `norm(label)` is the first other character of `label`
        // in lower case. If `hint` doesn't start with that, its first ten characters can't be the name's.
        guard let first = label.first(where: { !$0.isWhitespace }), hint.hasPrefix(String(first).lowercased()) else { return false }
        guard let head = norm(String(label.prefix(40))) else { return false }
        if head.count < 10 { return norm(label).map { $0.prefix(10) == hint.prefix(10) } ?? false }
        return head.prefix(10) == hint.prefix(10)
    }

    /// What a hint's name is checked against, worked out once for a page: its name, its words, and both addresses' words.
    struct Renaming {
        let hint: String, words: [String], own: Bool
        let hintAddress: Set<String>, address: Set<String>

        /// On the hint's own page (`own`), or on another page of the kind; nil for a hint with no name.
        init?(_ hint: String?, on hintPage: PageKey?, page: PageKey?, own: Bool) {
            guard let hint = NoteAnchor.norm(hint) else { return nil }
            self.hint = hint
            words = Renaming.words(hint)
            self.own = own
            address = NoteAnchor.addressWords(page)
            hintAddress = own ? address : NoteAnchor.addressWords(hintPage)
        }

        static func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }

        /// The other name is the hint's but for the item's own name: on its own page, added or dropped; on another
        /// page of the kind, after a bullet or a slash in both, each the item's of its own page.
        func fits(_ label: String?) -> Bool {
            // The shared words are ten characters or more, so the names start alike: what costs least first, the start
            // of the name alone, then all of it.
            guard let label, label.utf8.count >= 10, NoteAnchor.startsAlike(label, hint) else { return false }
            guard let there = NoteAnchor.norm(label), there != hint, there.prefix(10) == hint.prefix(10) else { return false }
            let other = Renaming.words(there)
            var shared = 0
            while shared < words.count, shared < other.count, words[shared] == other[shared] { shared += 1 }
            let stem = words.prefix(shared).joined(separator: " ")
            guard stem.count >= 10 else { return false }
            let a = Array(words.dropFirst(shared)), b = Array(other.dropFirst(shared))
            if own { return Renaming.areTheItemsName(a + b, address: address) }
            func bulleted(_ s: String) -> Bool {
                s.hasPrefix(stem) && s.dropFirst(stem.count).first { $0 != " " }.map(NoteAnchor.itemBullets.contains) == true
            }
            return !a.isEmpty && !b.isEmpty && bulleted(hint) && bulleted(there)
                && Renaming.areTheItemsName(a, address: hintAddress) && Renaming.areTheItemsName(b, address: address)
        }

        /// The words are the item's name by this address: all of them in it, and at least 60% of its words of three
        /// letters or more among them. None of them may make the control one that can't be undone.
        static func areTheItemsName(_ words: [String], address: Set<String>) -> Bool {
            guard !words.isEmpty, Set(words).isSubset(of: address) else { return false }
            let long = address.filter { $0.count > 2 }
            guard !long.isEmpty, Double(Set(words.filter { $0.count > 2 }).intersection(long).count) / Double(long.count) >= 0.6
            else { return false }
            return !ConfirmWords.contains(words.joined(separator: " "))
        }
    }
}
