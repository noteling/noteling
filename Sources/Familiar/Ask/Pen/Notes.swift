import AppKit
import ApplicationServices
import Foundation

/// Where a note is stuck. A scene (a page, by its key; or, in notes from before page keys, a site's host and path; or
/// an app's bundle id and window) plus a control on it (the page's own id for it, then its Accessibility role and the
/// label shown on screen). Spots without a label, and circled regions, keep a rectangle relative to the window instead.
struct NoteAnchor: Codable, Equatable {
    var host: String? = nil       // "127.0.0.1:4310" for a site (lowercase, with the port when there is one)
    var path: String? = nil       // URL path; nil or "/" means any page on the host
    var page: PageKey? = nil      // the page, as PageKey names it: when set, the note is on this page only
    var domID: String? = nil      // the page's own id for the control, found again before its role and label
    var bundle: String? = nil     // bundle id for a native app
    var window: String? = nil     // a window-title fragment for a native app (nil for browsers: page titles change)
    var role: String? = nil       // "AXButton"
    var label: String? = nil      // the control's title / description / placeholder as shown
    var rect: [Double]? = nil     // x, y, w, h as fractions of the window frame, top-left origin
    /// Pages like the one it was left on, as `PagePattern` text ("www.walmart.com/ip/*/*"): the hint is met on every
    /// page of the kind. Without it, a note with a page is on that page only.
    var pattern: String? = nil
    /// For a control with no name of its own: a named control near it, and where it sits from that one.
    var near: NoteNear? = nil
    /// The page's class names for the control, the steady ones, to tell it from its neighbours on the next page.
    var classes: [String]? = nil
    /// For a hint guessed at its spot: whether the page was at its top when the hint was kept. Nil when that wasn't
    /// known (no page in view, a window too big to look through, a hint kept before this was), and the page alone says.
    var atTop: Bool? = nil

    var isRegion: Bool { label == nil && rect != nil }

    /// Where a hint on a page is met: this page, pages like it, or the whole site. Nil for a window in an app.
    var scope: HintScope? {
        if let pattern { return .pages(PagePattern(pattern, host: host)?.pathAndQuery ?? pattern) }
        if page != nil { return .page }
        if host != nil { return path == nil || path == "/" ? .site : .page }
        return nil
    }

    /// `button “Save page” on 127.0.0.1:4310`, or `a spot in “Untitled” (com.apple.TextEdit)`.
    var summary: String {
        let place = pattern ?? page?.description ?? host.map { $0 + (path.map { $0 == "/" ? "" : $0 } ?? "") } ?? window.map { "“\($0)”" } ?? bundle ?? "?"
        if let label { return "\(Self.roleWord(role)) “\(label)” on \(place)" }
        return "a circled spot on \(place)"
    }

    /// The control alone: `button “Save page”`, or `a circled spot`.
    var controlSummary: String {
        if let label { return "\(Self.roleWord(role)) “\(label)”" }
        return "a circled spot"
    }

    /// A context that stands for the scene, so pack match rules can be applied to it.
    var sceneContext: ScreenContext {
        ScreenContext(appName: "", bundleID: bundle ?? "", windowTitle: window ?? "",
                      url: host.map { "http://\($0)\(path ?? "/")" }, focused: nil, timestamp: Date())
    }

    static func roleWord(_ role: String?) -> String {
        guard let role, !role.isEmpty else { return "control" }
        return role.replacingOccurrences(of: "AX", with: "")
            .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    }

    /// Lowercased, whitespace collapsed; nil when empty.
    static func norm(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return t.isEmpty ? nil : t
    }

    static func hostKey(_ url: String?) -> String? {
        guard let url, let c = URLComponents(string: url), let h = c.host?.lowercased(), !h.isEmpty else { return nil }
        return c.port.map { "\(h):\($0)" } ?? h
    }

    static func pathKey(_ url: String?) -> String {
        guard let url, let c = URLComponents(string: url) else { return "/" }
        return c.path.isEmpty ? "/" : c.path
    }

    func matchesScene(_ ctx: ScreenContext) -> Bool { matchesScene(ctx, page: ctx.url.flatMap(PageKey.of)) }

    /// On this scene: a note for pages of a kind is on every page of the kind; one with a page key is on that page
    /// only, so a site that serves every page from one path no longer shows every page's notes everywhere.
    func matchesScene(_ ctx: ScreenContext, page current: PageKey?) -> Bool {
        if let pattern, let kind = PagePattern(pattern, host: host) { return current.map(kind.matches) ?? false }
        if let page { return page == current }
        if let host {
            guard Self.hostKey(ctx.url) == host.lowercased() else { return false }
            if let path, !path.isEmpty, path != "/" { return Self.pathKey(ctx.url) == path }
            return true
        }
        if let bundle {
            guard ctx.bundleID == bundle else { return false }
            if let w = Self.norm(window) { return Self.norm(ctx.windowTitle)?.contains(w) ?? false }
            return true
        }
        return false
    }

    /// An id a page generates as it loads (ember412, :r5:, ext-gen12, mat-input-3, ui-id-4, long hex), which can name
    /// another control on the next load, so a note is never stuck by one.
    static func isSteadyID(_ id: String?) -> Bool { GeneratedID.isSteady(id) }

    func matchesElement(role r: String?, label l: String?) -> Bool {
        guard let label, roleAgrees(r), let want = Self.norm(label), let have = Self.norm(l) else { return false }
        return want == have
    }

    /// The same control on another page of the kind, where its name carries the item's own ("Add to cart - Great
    /// Value Milk" there, "Add to cart - Bananas" here): the same role, and the names share their first words.
    func isLikeElement(role r: String?, label l: String?) -> Bool {
        guard let label, roleAgrees(r) else { return false }
        return Self.alike(label, l)
    }

    /// The control's role is the hint's; or the hint was kept by an older pen on the words inside a control (the
    /// text's role with the control's name), and the control is of a kind whose words are its name, which is how the
    /// page reader lists such a control, never its text.
    func roleAgrees(_ r: String?) -> Bool {
        guard let role, let r else { return false }
        return role == r || (role == "AXStaticText" && PageWalk.atomic.contains(r))
    }

    /// A name that is the item's own (its title, its picture, its brand): most of its words are in a part of the
    /// address the pattern made `*` (the slug `better-homes-gardens-13-in-green-velvet-…`). Such a name is not met
    /// again on another page of the kind, so a hint on it is found there by the control beside it, or where it was.
    /// A digit or a price alone does not make a name the item's: "Size 10", "Qty 1" or "4.5 out of 5 stars" is a
    /// control of the kind's pages, left out when it is not there, as any named control is.
    static func namesTheItem(_ label: String?, page: PageKey?) -> Bool {
        let words = itemWords(label, page: page)
        return words.all >= 2 && Double(words.inAddress) / Double(words.all) >= 0.6
    }

    /// The different words of a name, those of one or two letters left out (or only those), and how many of them are
    /// in the parts of the address that name the item.
    static func itemWords(_ label: String?, page: PageKey?, short: Bool = false) -> (inAddress: Int, all: Int) {
        guard let label = norm(label), let page else { return (0, 0) }
        let words = Set(label.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { ($0.count <= 2) == short })
        return (words.intersection(addressWords(page)).count, words.count)
    }

    /// The words of the parts of a page's address that name its item (the slug `green-velvet-table-lamp`), lowercased.
    static func addressWords(_ page: PageKey?) -> Set<String> {
        guard let page else { return [] }
        return Set(PagePattern.segments(of: page.path).filter(PagePattern.looksLikeASlug)
            .flatMap { $0.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) })
    }

    /// The roles of what is there to be read. Anything else (a button, a link, a role not listed here, none at all) is
    /// taken to act.
    static let rolesForReading: Set<String> = ["AXHeading", "AXImage", "AXStaticText"]

    static func isForReading(_ role: String?) -> Bool { role.map(rolesForReading.contains) ?? false }

    /// A hint for pages of a kind on the item's own name, its title or its picture: kept with a named neighbour and its
    /// spot, by which it is found on the other pages of the kind. A control that acts is never that, whatever its
    /// name: "Write a review for" one item and "Remove" another are both named by an item, and nothing in the names
    /// and the addresses tells such controls from each other ("Track my recent order", "Cancel my recent order").
    var isOnTheItemsName: Bool { pattern != nil && Self.isForReading(role) && Self.namesTheItem(label, page: page) }

    /// Found by the named control beside it: a hint on a control with no name, or on the item's own name. Any other
    /// hint is on its own control or none, whatever neighbour it carries (a title's hint, changed from pages like
    /// this to this page, keeps its neighbour for when it is changed back).
    var goesByItsNeighbour: Bool { label == nil || isOnTheItemsName }

    /// What sets an item's own name apart from a control's: "Add to cart - Bananas", "Add to list: Milk".
    static let itemSeparators: Set<Character> = ["-", "–", "—", ":", "|", ",", "("]

    /// Two names of one control across pages: equal; or the same whole words at the start, at least ten characters
    /// of them, followed in each name by a separator and the item's own name, or by nothing ("Add to cart" and
    /// "Add to cart – Bananas"). Without the separator the words after are another control's: "Sign in with Google"
    /// and "Sign in with Apple", "Delete this item" and "Delete this item now", "Delete message" and "Delete messages".
    static func alike(_ a: String?, _ b: String?) -> Bool {
        guard let a = norm(a), let b = norm(b) else { return false }
        if a == b { return true }
        let shared = String(zip(a, b).prefix { $0 == $1 }.map(\.0))
        let short = a.count <= b.count ? a : b, long = a.count <= b.count ? b : a
        // The shared whole words: all of the shorter name when the longer goes on with a new word or a separator
        // ("add to list" and "add to list: milk"), else back to the last whole word, so "save changes" and
        // "save draft" share only "save".
        let next = long.dropFirst(short.count).first
        let stem = shared.count == short.count && (next == " " || next.map(itemSeparators.contains) == true)
            ? short : shared.split(separator: " ", omittingEmptySubsequences: false).dropLast().joined(separator: " ")
        let words = stem.trimmingCharacters(in: CharacterSet(charactersIn: " " + String(itemSeparators)))
        guard words.count >= 10 else { return false }
        if let last = stem.last, itemSeparators.contains(last) { return true }   // "add to list:" then the items
        func after(_ s: String) -> Character? { s.dropFirst(stem.count).first { $0 != " " } }
        return [after(a), after(b)].compactMap { $0 }.allSatisfy(itemSeparators.contains)
    }

    /// The rect anchor as a screen rect inside `windowFrame` (AppKit coordinates).
    func screenRect(in windowFrame: NSRect) -> NSRect? {
        guard let r = rect, r.count == 4, windowFrame.width > 0, windowFrame.height > 0 else { return nil }
        let w = windowFrame.width * r[2], h = windowFrame.height * r[3]
        let x = windowFrame.minX + windowFrame.width * r[0]
        let top = windowFrame.maxY - windowFrame.height * r[1]
        return NSRect(x: x, y: top - h, width: w, height: h)
    }

    /// Where the control was in the window, as a rectangle in this window, in Accessibility's top-left coordinates
    /// (the page reader's): the place of a hint with no name to go by; and of several controls by one name, or
    /// several named neighbours, the hint's is the one nearest it.
    func spot(in window: CGRect?) -> CGRect? {
        guard let window, let r = rect, r.count == 4 else { return nil }
        return CGRect(x: window.minX + window.width * r[0], y: window.minY + window.height * r[1],
                      width: window.width * r[2], height: window.height * r[3])
    }

    static func fractions(of rect: NSRect, in windowFrame: NSRect) -> [Double] {
        guard windowFrame.width > 0, windowFrame.height > 0 else { return [0, 0, 0, 0] }
        let x = (rect.minX - windowFrame.minX) / windowFrame.width
        let top = (windowFrame.maxY - rect.maxY) / windowFrame.height
        return [x, top, rect.width / windowFrame.width, rect.height / windowFrame.height]
            .map { (Double(min(max($0, 0), 1)) * 10000).rounded() / 10000 }
    }
}

/// A script from the tools folder that tests what a note claims, run as the person who reads the note: the note
/// "you need role Y" with a script that reads your roles. Its fixed arguments go to the script as they are.
struct NoteCheck: Codable, Equatable {
    var script: String                    // the tool id, "pack__script"
    var args: [String: String]? = nil
}

/// A named control near one that has no name of its own (a price block), and where the unnamed one sits from it: how
/// a hint on the block finds it on the next page of the kind, where the block's place in the window differs but its
/// place beside "Add to cart" does not. Offsets and sizes are points, in Accessibility's top-left coordinates.
struct NoteNear: Codable, Equatable {
    var role: String
    var label: String
    var dx: Double
    var dy: Double
    var width: Double
    var height: Double

    /// Where the control is, from where the named one is now.
    func rect(from named: CGRect) -> CGRect { CGRect(x: named.minX + dx, y: named.minY + dy, width: width, height: height) }

    /// Named controls whose name is steady across pages of a kind: short, no number, no price; buttons, links and
    /// fields first, headings and text (which may be the item's own name) only when nothing else is near.
    static func tier(of element: PageElement) -> Int? {
        guard let label = element.label?.trimmingCharacters(in: .whitespacesAndNewlines), label.count <= 40, PageWalk.isAName(label) else { return nil }
        switch element.role {
        case "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTab", "AXTextField", "AXComboBox": return 1
        case "AXHeading", "AXStaticText": return 2
        default: return nil
        }
    }

    /// The best named neighbour of a control on the page, in the control's document, within reach: by the gap
    /// between them, controls within 320 points before text within 200.
    static func of(control: CGRect, in page: PageSnapshot, reach: (CGFloat, CGFloat) = (320, 200)) -> NoteNear? {
        var best: (PageElement, CGRect, Int, CGFloat)?
        for element in page.elements {
            guard let tier = tier(of: element), let frame = element.frame, frame.width > 0, frame.height > 0, frame != control else { continue }
            let gap = Self.gap(control, frame)
            guard gap <= (tier == 1 ? reach.0 : reach.1) else { continue }
            if let b = best, (b.2, b.3) <= (tier, gap) { continue }
            best = (element, frame, tier, gap)
        }
        guard let (element, frame, _, _) = best, let label = element.label else { return nil }
        return NoteNear(role: element.role, label: String(label.prefix(80)), dx: control.minX - frame.minX, dy: control.minY - frame.minY,
                        width: control.width, height: control.height)
    }

    /// The distance between two rectangles' edges; zero when they touch or overlap.
    static func gap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX)), dy = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// Where a hint on a page is met, as the paper offers it.
enum HintScope: Equatable {
    /// This page only, by its key.
    case page
    /// Pages like this: a `PagePattern`'s part after the host, as the paper shows it ("/ip/*/*").
    case pages(String)
    /// Every page of the site.
    case site
}

/// One sticky note, kept one file each in the notes store (once in a pack's `notes.json`).
struct StickyNote: Codable, Identifiable, Equatable {
    var id: String
    var anchor: NoteAnchor
    var kind: String          // "tip" | "warning"
    var text: String
    var by: String
    var at: String            // yyyy-MM-dd
    var confirmed: String     // yyyy-MM-dd, last time someone said it still holds
    var check: NoteCheck? = nil

    var isWarning: Bool { kind == "warning" }
    var byline: String { "\(by) · \(confirmed)" }

    /// No one has said it still holds for this long: it may be out of date, and says so.
    static let oldAfterDays = 90

    /// Whole days since someone last said it holds, or nil when the date can't be read.
    func daysSinceConfirmed(at now: Date = Date()) -> Int? {
        guard let date = NoteStore.day.date(from: confirmed) else { return nil }
        return max(0, Calendar(identifier: .gregorian).dateComponents([.day], from: date, to: now).day ?? 0)
    }

    func isOld(at now: Date = Date()) -> Bool { (daysSinceConfirmed(at: now) ?? 0) > Self.oldAfterDays }

    /// "confirmed today", "confirmed 3 days ago", "confirmed 2 wk ago", "confirmed 8 mo ago".
    func confirmedWords(at now: Date = Date()) -> String {
        guard let days = daysSinceConfirmed(at: now) else { return "confirmed \(confirmed)" }
        switch days {
        case 0: return "confirmed today"
        case 1: return "confirmed yesterday"
        case ..<14: return "confirmed \(days) days ago"
        case ..<60: return "confirmed \(days / 7) wk ago"
        case ..<730: return "confirmed \(days / 30) mo ago"
        default: return "confirmed \(days / 365) yr ago"
        }
    }

    /// How the pad and the model see who said it: "PEOPLE SAY · Ana · confirmed 3 days ago", and, when old,
    /// "· no one since in 8 months".
    func peopleSay(at now: Date = Date()) -> String {
        "PEOPLE SAY · \(by) · \(confirmedWords(at: now))" + (isOld(at: now) ? " · may be out of date" : "")
    }
}

/// What the pen hands over when a note is written: enough to build a `StickyNote`, and the frame to stick it at.
struct NoteDraft {
    var existingID: String?
    var anchor: NoteAnchor
    var kind: String
    var text: String
    var frame: NSRect          // where the sticker goes on screen, AppKit global coordinates
    var found: Bool = true     // the frame is its control's
    var check: NoteCheck? = nil
}

/// `notes.json` in a pack folder: `{"notes": [...]}`.
enum NoteStore {
    static let fileName = "notes.json"
    private struct File: Codable { var notes: [StickyNote] }
    static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    /// The pack's notes, or an error when the file is there but can't be read, so nothing treats it as empty.
    static func read(packDir: URL) throws -> [StickyNote] {
        try JSONDecoder().decode(File.self, from: Data(contentsOf: packDir.appendingPathComponent(fileName))).notes
    }

    static func load(packDir: URL) -> [StickyNote] {
        let url = packDir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return [] }
        do { return try JSONDecoder().decode(File.self, from: data).notes }
        catch { Log.info("notes: cannot read \(url.path): \(error.localizedDescription)"); return [] }
    }

    static func save(_ notes: [StickyNote], packDir: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(File(notes: notes)).write(to: packDir.appendingPathComponent(fileName), options: .atomic)
    }

    /// Who signs a pen note: the author set in Settings first, then the name the person confirmed on the About-you
    /// page, then the macOS full name.
    static func author(_ config: Config, confirmedName: String? = nil) -> String {
        let n = config.noteAuthor.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { return n }
        if let name = confirmedName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return full.isEmpty ? NSUserName() : full
    }

    static func make(_ d: NoteDraft, by: String, date: Date = Date()) -> StickyNote {
        let when = day.string(from: date)
        return StickyNote(id: d.existingID ?? UUID().uuidString.lowercased(), anchor: d.anchor,
                          kind: d.kind == "warning" ? "warning" : "tip",
                          text: d.text.trimmingCharacters(in: .whitespacesAndNewlines), by: by, at: when, confirmed: when, check: d.check)
    }

    /// The scene half of an anchor: host and path for a page in a browser, bundle and window for anything else.
    static func sceneAnchor(bundleID: String?, windowTitle: String?, url: String?) -> NoteAnchor {
        var a = NoteAnchor()
        if let b = bundleID, ContextWatcher.browserBundles.contains(b), let host = NoteAnchor.hostKey(url) {
            a.host = host
            a.path = NoteAnchor.pathKey(url)
            a.page = url.flatMap(PageKey.of)
        } else {
            a.bundle = bundleID
            let t = windowTitle?.trimmingCharacters(in: .whitespaces) ?? ""
            a.window = t.isEmpty ? nil : String(t.prefix(80))
        }
        return a
    }

    /// Folder name for a scene that has no pack yet: the host or the app's name, as a slug.
    static func packSlug(for anchor: NoteAnchor, appName: String?) -> String {
        let base = anchor.host ?? appName ?? anchor.bundle?.split(separator: ".").last.map(String.init) ?? "notes"
        let s = PackWriter.slug(base)
        return s.isEmpty ? "notes" : s
    }

    /// Creates a minimal pack (a SKILL.md with a match rule) so the note has a home, in `dirName` when given, else
    /// in a folder named for the scene. Returns the pack folder.
    @discardableResult
    static func ensurePack(for anchor: NoteAnchor, appName: String?, root: URL, dirName: String? = nil) throws -> URL {
        let dir = root.appendingPathComponent(dirName ?? packSlug(for: anchor, appName: appName))
        let skill = dir.appendingPathComponent("SKILL.md")
        guard !FileManager.default.fileExists(atPath: skill.path) else { return dir }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (anchor.host ?? appName ?? dir.lastPathComponent).replacingOccurrences(of: "\n", with: " ")
        var s = "---\nname: \(name)\ndescription: Notes left with the pen.\nmatch:\n"
        if let host = anchor.host { s += "  urls: [\(host)]\n" }
        if let bundle = anchor.bundle { s += "  bundles: [\(bundle)]\n" }
        s += "---\nNotes left by people who use this. See notes.json; each note is stuck to a control by its role and label.\n"
        try s.write(to: skill, atomically: true, encoding: .utf8)
        Log.info("notes: created pack \(dir.lastPathComponent) for \(anchor.summary)")
        return dir
    }
}

/// A walk of the frontmost app's focused window: labelled controls with their frames, for placing stickers and for
/// naming what sits inside a circled region.
enum AXScan {
    struct Item {
        let role: String
        let label: String?
        let frame: NSRect      // AppKit global coordinates
        /// The page it is on, in a browser: 0 for the page's own document, more for a frame inside it; nil outside.
        var document: Int? = nil
        var summary: String { label.map { "\(NoteAnchor.roleWord(role)) “\($0.prefix(60))”" } ?? NoteAnchor.roleWord(role) }
    }
    struct Result {
        var bundleID: String?
        var windowFrame: NSRect?
        var items: [Item] = []
        /// The page's own document in a browser window, where it is (AppKit global coordinates); nil when none.
        var page: NSRect? = nil
        /// Every node of the window was looked at; false when the walk stopped at its cap.
        var complete = true

        /// Whether the page was at its top: fewer than `PageReference.fewest` named things of the page's own document
        /// on or above the top of the part of it in view (Chrome puts what scrolled away there). Nil with no page. A
        /// walk stopped short of the whole window (big pages hit its cap) says "not at its top" when the things it did
        /// walk already have enough there, and nil otherwise: what wasn't walked could hold more (#224).
        var atTop: Bool? {
            guard let window = windowFrame, let page else { return nil }
            let area = window.intersection(page)
            guard !area.isNull, !area.isEmpty else { return nil }
            // AppKit's y goes up: the top edge is the area's maxY.
            let above = items.filter { $0.document == 0 && $0.label?.isEmpty == false && $0.frame.maxY >= area.maxY - PageReference.edgeTolerance }
            if above.count >= PageReference.fewest { return false }
            return complete ? true : nil
        }
    }

    static let structural: Set<String> = ["AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXWebArea", "AXList", "AXTable", "AXOutline"]

    static func frontmostWindow(maxNodes: Int = 2500) -> Result {
        var out = Result()
        guard Permissions.accessibilityGranted,
              let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return out }
        out.bundleID = app.bundleIdentifier
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1)
        guard let win = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute) else { return out }
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        out.windowFrame = ScreenHitTester.axFrame(of: win, primaryMaxY: primaryMaxY)
        walk(Node(element: win), primaryMaxY: primaryMaxY, maxNodes: maxNodes, into: &out)
        return out
    }

    /// The window's labelled controls, and its page's own document: each node with the document it is in (none above
    /// the first page, 0 for that page, more for frames inside it), until `maxNodes` were looked at.
    static func walk<N: PageNode>(_ window: N, primaryMaxY: CGFloat, maxNodes: Int, into out: inout Result) {
        func appKit(_ f: CGRect) -> NSRect { NSRect(x: f.minX, y: primaryMaxY - f.maxY, width: f.width, height: f.height) }
        var stack: [(N, Int?)] = [(window, nil)]
        var visited = 0, documents = 0
        while visited < maxNodes, let (el, inDocument) = stack.popLast() {
            visited += 1
            let role = el.string(kAXRoleAttribute) ?? "AXUnknown"
            var document = inDocument
            if role == "AXWebArea" {
                if inDocument == nil, out.page == nil {
                    document = 0
                    out.page = el.frame.map(appKit)
                } else {
                    documents += 1
                    document = documents
                }
            }
            if !structural.contains(role), let frame = el.frame.map(appKit), frame.width > 0, frame.height > 0 {
                // Plain text goes by its own words, when they can be a name, as the page reader lists it.
                let label = role == "AXStaticText" ? PageWalk.nameOfText(el.string(kAXValueAttribute))
                    : [el.string(kAXTitleAttribute), el.string(kAXDescriptionAttribute), el.string(kAXPlaceholderValueAttribute)]
                        .compactMap { $0 }.first { !$0.isEmpty }
                out.items.append(Item(role: role, label: label, frame: frame, document: document))
            }
            for k in el.children.reversed() { stack.append((k, document)) }
        }
        out.complete = stack.isEmpty
    }

    /// An element of the front window as the scan reads it, under the app's own time limit.
    struct Node: PageNode {
        let element: AXUIElement
        func string(_ attribute: String) -> String? { AX.string(element, attribute) }
        func number(_ attribute: String) -> Int? { nil }
        func flag(_ attribute: String) -> Bool? { nil }
        var frame: CGRect? {
            var position: CFTypeRef?, size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero, extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &point)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: point, size: extent)
        }
        var children: [Node] { AX.children(element).map(Node.init) }
    }
}
