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

    /// The words both names start with (at least ten characters of them) and the words after them in each, by whole
    /// words, lowercased; nil when the names are the same or share less.
    static func differingWords(_ a: String?, _ b: String?) -> (stem: String, a: [String], b: [String])? {
        guard let a = norm(a), let b = norm(b), a != b else { return nil }
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let wa = words(a), wb = words(b)
        var shared = 0
        while shared < wa.count, shared < wb.count, wa[shared] == wb[shared] { shared += 1 }
        let stem = wa.prefix(shared).joined(separator: " ")
        guard stem.count >= 10, shared < wa.count || shared < wb.count else { return nil }
        return (stem, Array(wa.dropFirst(shared)), Array(wb.dropFirst(shared)))
    }

    /// The words are the item's name by this address: all of them in it, and at least 60% of its words of three
    /// letters or more among them. None of them may make the control one that can't be undone.
    static func areTheItemsName(_ words: [String], page: PageKey?) -> Bool {
        let address = addressWords(page)
        guard !words.isEmpty, Set(words).isSubset(of: address) else { return false }
        let long = address.filter { $0.count > 2 }
        guard !long.isEmpty, Double(Set(words.filter { $0.count > 2 }).intersection(long).count) / Double(long.count) >= 0.6
        else { return false }
        return !ConfirmWords.contains(words.joined(separator: " "))
    }

    /// On the hint's own page: the two names differ only by the item's name, added or dropped.
    static func renamedForTheItem(_ hint: String?, _ there: String?, page: PageKey?) -> Bool {
        guard let d = differingWords(hint, there) else { return false }
        return areTheItemsName(d.a + d.b, page: page)
    }

    /// On another page of the kind: both names go on after the shared words with a bullet or a slash and their own
    /// page's item name, the hint's by its address and this one's by this page's.
    static func bulletedForTheItem(_ hint: String?, on hintPage: PageKey?, _ there: String?, on page: PageKey?) -> Bool {
        guard let d = differingWords(hint, there), !d.a.isEmpty, !d.b.isEmpty, let a = norm(hint), let b = norm(there) else { return false }
        func bulleted(_ s: String) -> Bool {
            s.hasPrefix(d.stem) && s.dropFirst(d.stem.count).first { $0 != " " }.map(itemBullets.contains) == true
        }
        return bulleted(a) && bulleted(b) && areTheItemsName(d.a, page: hintPage) && areTheItemsName(d.b, page: page)
    }
}
