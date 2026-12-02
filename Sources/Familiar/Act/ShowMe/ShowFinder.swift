import AppKit
import ApplicationServices

/// Finds a step's control on the live screen the way a person would look for it: the page's own id for it first, then
/// its kind and name, then its name alone, and a control with no name by where it was in the window. The text inside a
/// button stands for the button. Works on any Accessibility tree, so it is tested on made-up ones.
enum ShowFinder {
    /// How sure the match is, weakest first.
    enum How: Int, Comparable {
        case place = 1, partOfName, nameButNumbers, name, kindAndName, id
        static func < (a: How, b: How) -> Bool { a.rawValue < b.rawValue }
    }

    struct Found<N> {
        var node: N
        /// Accessibility's top-left global coordinates; nil for a control the page has but doesn't place, such as one
        /// scrolled far out of view.
        let frame: CGRect?
        let how: How
        /// Inside the part of the window that shows; false when it is scrolled out of view.
        let visible: Bool
        /// Whether it takes a click now: false for a greyed-out control, which the page enables once something is done.
        var enabled: Bool = true
        /// That part of the window: a browser's page area, else the window.
        var area: CGRect? = nil
        /// Found by where it was alone, and not shown to be the step: the best guess, not a sure match. Why, as a code
        /// for the log (never the page's words).
        var guess: Guess? = nil
        var unsure: Bool { guess != nil }
    }

    /// Why a match by place alone is only a guess.
    enum Guess: String {
        /// The card and the thing found each have words to go by, and they share none.
        case saysOther = "says-other"
        /// The thing found has a name, but it or the card has no words to check it by ("Next", "Click here").
        case noWordsToCheck = "no-words-to-check"
    }

    /// Roles a person clicks. Text inside one of these is taken for the control itself.
    static let controls: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXRadioButton",
                                        "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField",
                                        "AXSearchField", "AXTextArea", "AXDisclosureTriangle", "AXRow", "AXCell", "AXSwitch"]

    /// `skipping` names roles whose subtrees are not looked in: the web areas, when the step is in the browser's own
    /// part of the window.
    static func find<N: PageNode>(_ step: ShowStep, in window: N, visibleArea: CGRect?, windowFrame: CGRect? = nil,
                                  skipping: Set<String> = [], budget: Int = 8_000, seconds: TimeInterval = 1.5,
                                  now: () -> Date = Date.init) -> Found<N>? {
        let deadline = now().addingTimeInterval(seconds)
        let want = NoteAnchor.norm(step.label)
        let wantID = isControlID(step.domID) ? step.domID : nil
        // Where it was and how big, for a control without a name, and to choose between two with the same name. A
        // rect without a size is a spot: a click that could not be resolved to a control when it was recorded.
        let wasRect: CGRect? = {
            guard let r = step.rect, r.count == 4, let w = windowFrame, r[2] >= 0, r[3] >= 0 else { return nil }
            return CGRect(x: w.minX + w.width * r[0], y: w.minY + w.height * r[1], width: w.width * r[2], height: w.height * r[3])
        }()
        let was = wasRect.map { CGPoint(x: $0.midX, y: $0.midY) }
        // A browser's own toolbar is laid out the same on every page, and its buttons are named for their state
        // ("New download available" today, "Downloads" tomorrow): there, a named step is also its place.
        let placeForNamed = inBrowsersOwnUI(step)
        // A step named by the text inside a group of plain parts (a row that says "Billing") is that group again.
        let heldRole = step.role.flatMap { want != nil && !controls.contains($0) && $0 != "AXStaticText" ? $0 : nil }
        var best: (found: Found<N>, rank: Double, at: Int)?
        // Every node seen and the one it is inside, by index: to climb from a text to the group around it, and to go
        // from a thing to the ones beside it.
        var seen: [(node: N, parent: Int?)] = []
        var stack: [(node: N, owner: Int?, parent: Int?)] = [(window, nil, nil)]
        var visited = 0
        while let (node, owner, parent) = stack.popLast() {
            if visited >= budget || (visited % 64 == 63 && now() > deadline) { break }
            visited += 1
            let role = node.string(kAXRoleAttribute) ?? ""
            if skipping.contains(role) { continue }
            let me = seen.count
            seen.append((node, parent))
            let isControl = controls.contains(role)
            if var how = match(node, role: role, want: want, wantRole: step.role, wantID: wantID, was: wasRect, isControl: isControl,
                               placeForNamed: placeForNamed) {
                // The text inside a control stands for it, unless the "control" is a whole row of a table.
                var at = me, targetIsControl = isControl
                if !isControl, let owner, let frame = seen[owner].node.frame, let inner = node.frame,
                   frame.width * frame.height <= max(inner.width * inner.height * 12, 6_000) {
                    at = owner
                    targetIsControl = true
                } else if let heldRole, how == .name, role == "AXStaticText",
                          let holder = holder(of: me, in: seen, role: heldRole, was: wasRect) {
                    // The text is the name of the group of the step's kind around it: its kind and its name.
                    at = holder
                    targetIsControl = true
                    how = .kindAndName
                }
                let target = seen[at].node
                let frame = target.frame.flatMap { $0.width >= 2 && $0.height >= 2 ? $0 : nil }
                // A spot is never the page around it: a click once recorded as the page's root must find nothing. And a
                // step of a control's kind is never plain text or a group that merely has its name: a heading "Search"
                // is not the "SEARCH" button, however alike.
                let tooBig = how == .place && frame.map { f in visibleArea.map { f.width * f.height > $0.width * $0.height * 0.4 } ?? false } ?? false
                let wrongKind = how < .kindAndName && step.role.map { controls.contains($0) } == true && !targetIsControl
                if tooBig || wrongKind {
                    stack.append(contentsOf: node.children.reversed().map { ($0, isControl ? me : owner, me) })
                    continue
                }
                let visible = frame.map { frame in visibleArea.map { $0.intersects(frame) } ?? true } ?? false
                var rank = Double(how.rawValue) * 10 + (visible ? 5 : 0) + (targetIsControl ? 2 : 0) + (frame == nil ? -1 : 0)
                if let was, let frame { rank -= min(3, hypot(frame.midX - was.x, frame.midY - was.y) / 400) }
                if how == .place, let frame { rank -= Double(frame.width * frame.height) / 1_000_000 }   // the smallest that holds the spot
                if best == nil || rank > best!.rank {
                    best = (Found(node: target, frame: frame, how: how, visible: visible, enabled: target.flag("AXEnabled") ?? true), rank, at)
                }
            }
            let next = isControl ? me : owner
            stack.append(contentsOf: node.children.reversed().map { ($0, next, me) })
        }
        guard let best else { return nil }
        guard best.found.how == .place, want == nil else { return best.found }
        return checked(best.found, at: best.at, in: seen, say: step.say, was: was, visibleArea: visibleArea)
    }

    /// The group of `role` around the text at `index`, a few levels up at most: the one of about the recorded size
    /// when the step says where it was, else the nearest that is still small next to the text.
    private static func holder<N: PageNode>(of index: Int, in seen: [(node: N, parent: Int?)], role: String, was: CGRect?) -> Int? {
        guard let text = seen[index].node.frame else { return nil }
        let textArea = max(text.width * text.height, 1)
        var at = seen[index].parent
        for _ in 0..<4 {
            guard let i = at else { return nil }
            let node = seen[i].node
            if node.string(kAXRoleAttribute) == role, let f = node.frame, f.contains(CGPoint(x: text.midX, y: text.midY)) {
                let area = f.width * f.height
                if let was, was.width * was.height > 0 {
                    let wasArea = was.width * was.height
                    if area >= wasArea / 4, area <= wasArea * 4 { return i }
                } else if area <= max(textArea * 25, 20_000) {
                    return i
                }
            }
            at = seen[i].parent
        }
        return nil
    }

    /// A step with no name, kept only by where it was, checked against what its card says. A thing at the spot with no
    /// name either is the step: nothing tells them apart. One that has a name is the step only if it says something the
    /// card says; in a window of another size the spot can hold another control (#233). Beside it, one of its kind and
    /// shape that does say what the card says is the neighbour of a page that moved: that one is the step. When none
    /// does, the thing at the spot is still the best guess, and said to be a guess.
    private static func checked<N: PageNode>(_ found: Found<N>, at index: Int, in seen: [(node: N, parent: Int?)], say: String,
                                             was: CGPoint?, visibleArea: CGRect?) -> Found<N> {
        let text = textOf(found.node)
        guard NoteAnchor.norm(text) != nil else { return found }
        let card = keyWords(say)
        let own = keyWords(text)
        guard own.isDisjoint(with: card) else { return found }
        var guess = found
        guess.guess = card.isEmpty || own.isEmpty ? .noWordsToCheck : .saysOther
        guard !card.isEmpty, let frame = found.frame else { return guess }
        let role = found.node.string(kAXRoleAttribute)
        // Beside it: the others in what holds it, and, for rows each wrapped in a part of their own, in what holds that.
        var beside: [N] = []
        if let parent = seen[index].parent {
            beside = seen[parent].node.children
            if let grand = seen[parent].parent { beside += seen[grand].node.children.flatMap(\.children) }
        }
        let alike = beside.compactMap { node -> (N, CGRect)? in
            guard node.string(kAXRoleAttribute) == role, let f = node.frame, f != frame,
                  abs(f.width - frame.width) <= frame.width * 0.25, abs(f.height - frame.height) <= frame.height * 0.25,
                  !keyWords(textOf(node)).isDisjoint(with: card) else { return nil }
            return (node, f)
        }
        let spot = was ?? CGPoint(x: frame.midX, y: frame.midY)
        guard let (node, f) = alike.min(by: { hypot($0.1.midX - spot.x, $0.1.midY - spot.y) < hypot($1.1.midX - spot.x, $1.1.midY - spot.y) }) else {
            return guess
        }
        let visible = visibleArea.map { $0.intersects(f) } ?? true
        return Found(node: node, frame: f, how: .place, visible: visible, enabled: node.flag("AXEnabled") ?? true)
    }

    /// What a thing says: its name, else the text inside it.
    static func textOf<N: PageNode>(_ node: N) -> String? {
        name(node, role: node.string(kAXRoleAttribute) ?? "") ?? PageWalk.contentName(node)
    }

    /// The words of a text that tell one thing from another: not the ones every instruction has ("Click", "the",
    /// "menu"), not numbers, and without a plural's s, so "Expand Billing in the left menu" is {billing}.
    static func keyWords(_ text: String?) -> Set<String> {
        guard let text else { return [] }
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.compactMap { word in
            guard word.count >= 3, word.contains(where: \.isLetter), !commonWords.contains(word) else { return nil }
            return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        })
    }

    static let commonWords: Set<String> = [
        "the", "and", "for", "with", "your", "you", "this", "that", "from", "into", "onto", "then", "its", "our", "all",
        "any", "new", "now", "here", "there", "click", "tap", "press", "open", "select", "choose", "pick", "expand",
        "collapse", "go", "find", "use", "enter", "type", "show", "view", "see", "menu", "button", "link", "tab", "page",
        "left", "right", "top", "bottom", "side", "sidebar", "list", "item", "row", "section", "panel", "field", "box",
        "icon", "next", "back", "card", "option", "one", "under", "above", "below", "screen", "window",
    ]

    /// Ids that name the page, not a control: a React or Vue mount, Next's root, the document's main. A step never
    /// goes by one, so a click once recorded as the page's root can't ring the whole page.
    static let rootIDs: Set<String> = ["app", "root", "__next", "__nuxt", "main", "body", "content", "page", "wrapper",
                                       "container", "layout", "application", "react-root", "root-container", "site"]

    /// A page's own id for a control that will be the same next time, and is a control's: see `rootIDs`.
    static func isControlID(_ id: String?) -> Bool {
        guard let id, NoteAnchor.isSteadyID(id) else { return false }
        return !rootIDs.contains(id.lowercased())
    }

    private static func match<N: PageNode>(_ node: N, role: String, want: String?, wantRole: String?, wantID: String?,
                                           was: CGRect?, isControl: Bool, placeForNamed: Bool = false) -> How? {
        if let wantID, node.string("AXDOMIdentifier") == wantID { return .id }
        if let want, let have = NoteAnchor.norm(name(node, role: role)) {
            if have == want { return role == wantRole ? .kindAndName : .name }
            if role == wantRole || wantRole == nil {
                // "Inbox 3" is the same control as "Inbox 1" was: a count after the name changes, the name doesn't.
                if let name = withoutCount(want), name == withoutCount(have) { return .nameButNumbers }
                // "Show report-1793038791953.xlsx in Finder" is "Show … in Finder" with today's file in it.
                if let stable = stablePart(want), stable == (stablePart(have) ?? have) { return .nameButNumbers }
            }
            // Part of a name: the control says a little more than was recorded ("Create agent token…"), or most of
            // it. Never a short word that merely appears in a longer name, such as "Settings".
            if isControl, want.count >= 4, have.count <= want.count * 3,
               contains(have, want) || (contains(want, have) && have.count * 10 >= want.count * 6) {
                return .partOfName
            }
        }
        // A control without a name is found by where it was, and only then: the one at that spot of about that size,
        // so a card built from plain groups is the card again, not a group around it or inside it. A spot without a
        // size (a click that resolved to no control when it was recorded) is the smallest control that holds it.
        if want == nil || placeForNamed, isControl || role == wantRole, let was, let frame = node.frame, frame.contains(CGPoint(x: was.midX, y: was.midY)) {
            let area = frame.width * frame.height, wasArea = was.width * was.height
            if wasArea == 0 { return isControl ? .place : nil }
            if area >= wasArea / 4, area <= wasArea * 4 { return .place }
        }
        return nil
    }

    /// Whether `inner`'s words appear together, as whole words, in `outer`: "Page 1" is not in "Page 12".
    static func contains(_ outer: String, _ inner: String) -> Bool {
        let words = { (s: String) in s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let o = words(outer), i = words(inner)
        guard !i.isEmpty, i.count <= o.count else { return false }
        return (0...(o.count - i.count)).contains { Array(o[$0..<($0 + i.count)]) == i }
    }

    /// A name without the count at its end ("Inbox 3", "Notifications (12)"), or nil when it has none or too little is
    /// left to tell controls apart. Numbers inside a name ("Q3 2026 report", "Page 2 of 5") are part of the name.
    static func withoutCount(_ name: String) -> String? {
        guard let count = name.range(of: #"[\s(\[]*\d+[)\]]?\s*$"#, options: .regularExpression) else { return nil }
        let rest = name[..<count.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.count >= 5 ? rest : nil
    }

    /// A name without the words in it that are another thing's next time: a file name, a long number such as a
    /// timestamp or an id, a slug with digits in it ("Show Price-Changes-8f3a-1793038791953.xlsx in Finder" → "Show in
    /// Finder"). Nil when the name has none of those, or too little is left to tell controls apart. Short numbers stay:
    /// "Q3 2026 report" is a name, not a changing one.
    static func stablePart(_ name: String) -> String? {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let kept = words.filter { !isUnstable($0) }
        guard kept.count < words.count else { return nil }
        let rest = kept.joined(separator: " ")
        return rest.count >= 5 ? rest : nil
    }

    static func isUnstable(_ word: String) -> Bool {
        if word.range(of: #"\d{6,}"#, options: .regularExpression) != nil { return true }                      // a timestamp, an id
        if word.range(of: #"^\S+\.[A-Za-z0-9]{2,5}$"#, options: .regularExpression) != nil, word.contains(where: \.isLetter) { return true }   // a file name
        if word.count >= 8, word.contains("-") || word.contains("_"), word.contains(where: \.isNumber), word.contains(where: \.isLetter) { return true }   // a slug id
        return false
    }

    /// What a person would call it: its title, description or placeholder; a text's own words; a control's inner text.
    static func name<N: PageNode>(_ node: N, role: String) -> String? {
        let own = [node.string(kAXTitleAttribute), node.string(kAXDescriptionAttribute), node.string(kAXPlaceholderValueAttribute)]
            .lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        if let own { return own }
        if role == "AXStaticText" {
            let text = node.string(kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        if PageWalk.atomic.contains(role) || role == "AXRow" || role == "AXCell" { return PageWalk.contentName(node) }
        return nil
    }

    // MARK: - On the live screen

    /// The control under a point (AppKit global coordinates), climbing from the text or picture under it to the control
    /// around it: what a click there pressed. For Watch Me's clicks.
    struct Control {
        let role: String
        let name: String?
        let domID: String?
        let frame: NSRect   // AppKit global coordinates
        /// Whether it is on a web page, as against the browser's own toolbar, tab strip or bubbles. True when the
        /// climb from the click didn't reach either, which is the page in any browser worth the name.
        var inPage = true
    }

    /// `app` asks that app alone what is at the point, past whatever is above it: the pen's own overlay, while it
    /// points at what a click meant. Without it the system answers, as for a click, menus and all.
    @MainActor
    static func control(at point: NSPoint, app: pid_t? = nil) -> Control? {
        guard Permissions.accessibilityGranted else { return nil }
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let asked = app.map(AXUIElementCreateApplication) ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(asked, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(asked, Float(point.x), Float(primaryMaxY - point.y), &hit) == .success,
              let hit else { return nil }
        // The climb from what was clicked up to the page (or window) around it, where it ends.
        var chain = [AXPageNode(element: hit)]
        var around: CGRect?
        var rootChild = false
        var inPage = true
        var element = hit
        for _ in 0..<12 {
            guard let parent = AX.element(element, kAXParentAttribute) else { break }
            let role = AX.string(parent, kAXRoleAttribute) ?? ""
            if role == kAXApplicationRole { break }
            if role == kAXWindowRole || role == "AXWebArea" {
                around = AXPageNode(element: parent).frame
                rootChild = true
                inPage = role == "AXWebArea"
                break
            }
            chain.append(AXPageNode(element: parent))
            element = parent
        }
        guard let picked = pick(chain, around: around, rootChild: rootChild),
              let frame = ScreenHitTester.axFrame(of: picked.node.element, primaryMaxY: primaryMaxY) else { return nil }
        let id = picked.node.string("AXDOMIdentifier").flatMap { $0.isEmpty ? nil : $0 }
        return Control(role: picked.node.string(kAXRoleAttribute) ?? "AXUnknown", name: picked.label, domID: isControlID(id) ? id : nil,
                       frame: frame, inPage: inPage)
    }

    /// Which element on the climb from what was clicked stands for the control, and what to call it: the first with a
    /// control's role; else, for something built from plain groups (a card), the nearest named thing around the click
    /// that is still small next to the page, such as the clicked text itself; else the nearest such thing that says
    /// one name inside it (a row's "Billing", clicked on its icon or its padding); else what was clicked, found again
    /// by where it was. Never the page's root or anything that fills most of the page: a click on a card is the card,
    /// not the page around it, and a click on the page's background is no control at all. `around` is the page's (or
    /// window's) frame; `rootChild` says the chain's last element sits right under it.
    static func pick<N: PageNode>(_ chain: [N], around: CGRect?, rootChild: Bool) -> (node: N, label: String?)? {
        guard let hit = chain.first else { return nil }
        let pageArea = around.map { $0.width * $0.height }
        let hitArea = hit.frame.map { $0.width * $0.height } ?? 0
        func fillsThePage(_ n: N) -> Bool {
            guard let f = n.frame, let pageArea else { return false }
            return f.width * f.height > pageArea * 0.4
        }
        guard !fillsThePage(hit) else { return nil }
        for node in chain {
            if fillsThePage(node) { break }
            let role = node.string(kAXRoleAttribute) ?? ""
            if controls.contains(role) { return (node, name(node, role: role)) }
        }
        for (i, node) in chain.enumerated() {
            if fillsThePage(node) || (rootChild && chain.count > 1 && i == chain.count - 1) { break }
            if let f = node.frame, f.width * f.height > max(hitArea * 25, 20_000) { break }
            if let label = name(node, role: node.string(kAXRoleAttribute) ?? "") { return (node, label) }
        }
        // A row or card of plain groups has no name of its own, but says one: kept by where it was alone, a page that
        // moves it one row down rings its neighbour.
        for (i, node) in chain.enumerated() {
            if fillsThePage(node) || (rootChild && chain.count > 1 && i == chain.count - 1) { break }
            if let f = node.frame, f.width * f.height > max(hitArea * 25, 20_000) { break }
            if let label = textInside(node) { return (node, label) }
        }
        return (hit, nil)
    }

    /// The name a thing built from plain groups says inside it, as one of its texts, so the text is found again where
    /// the thing is: its only text (a count beside it aside, as on a row with a badge), or the one clearly larger than
    /// the rest (a card's title over its details). Nil when it says several things alike, nothing, more than a short
    /// name, or something secret.
    static func textInside<N: PageNode>(_ node: N) -> String? {
        var texts: [(text: String, height: CGFloat)] = []
        var stack: [(N, Int)] = [(node, 0)]
        var visited = 0
        while let (current, depth) = stack.popLast() {
            visited += 1
            if visited > 60 { return nil }   // too much inside to be one thing
            if current.string(kAXRoleAttribute) == "AXStaticText" {
                if let text = current.string(kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !isCount(text) {
                    texts.append((text, current.frame?.height ?? 0))
                }
                continue
            }
            if depth < 4 { stack.append(contentsOf: current.children.reversed().map { ($0, depth + 1) }) }
        }
        guard let tallest = texts.indices.max(by: { texts[$0].height < texts[$1].height }) else { return nil }
        let others = texts.indices.filter { $0 != tallest }
        guard others.allSatisfy({ texts[$0].height * 1.3 <= texts[tallest].height }) else { return nil }
        let text = texts[tallest].text
        guard text.count <= 60, !PageWalk.looksLikeSecretValue(text) else { return nil }
        return text
    }

    /// A count shown beside a name: "3", "(12)", "99+".
    static func isCount(_ text: String) -> Bool {
        text.range(of: #"^[\s(\[]*[\d.,:%]+\+?[)\]]?\s*$"#, options: .regularExpression) != nil
    }

    /// The window a step is looked for in: the focused window of the app in front, or of `fallback` (the app the person
    /// asked from) while Noteling's own pad is in front.
    static func window(fallback bundleID: String?) -> (app: NSRunningApplication, window: AXUIElement)? {
        let own = Bundle.main.bundleIdentifier
        var app = NSWorkspace.shared.frontmostApplication
        if app == nil || app?.bundleIdentifier == own || app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            app = bundleID.flatMap { RunningApp.named($0) }
        }
        guard let app, Permissions.accessibilityGranted else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        guard let window = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute) else { return nil }
        return (app, window)
    }

    /// Looks for a step in the window in front. Call it off the main thread: a page's tree is read one call at a time.
    static func findOnScreen(_ step: ShowStep, app: NSRunningApplication, window: AXUIElement, theOne: Bool = false) -> Found<AXPageNode>? {
        let root = AXPageNode(element: window)
        // A browser's page: what shows is the page's own area, not the window with its toolbars.
        let page = PageWalk.page(among: PageWalk.webAreas(under: root, limit: 800).areas)
        return findInWindow(step, window: root, page: page, inBrowser: ContextWatcher.browserBundles.contains(app.bundleIdentifier ?? ""),
                            theOne: theOne)
    }

    /// Looks for a step where `scopes` says, and says what shows of that: the page's own area for a control on the page,
    /// the window for one in the browser's own part of it (its toolbar, its bubbles) or in any other app. The window
    /// pass in a browser leaves the page out: it is the rest of the window. `theOne`: only the one control of the step's
    /// kind and name will do (`findTheOne`).
    static func findInWindow<N: PageNode>(_ step: ShowStep, window: N, page: N?, inBrowser: Bool, theOne: Bool = false) -> Found<N>? {
        let frame = window.frame
        let pageArea = page?.frame.flatMap { area in frame.map { $0.intersection(area) } ?? area }
        for scope in scopes(for: step, window: window, page: page, inBrowser: inBrowser) {
            let area = scope.isPage ? pageArea ?? frame : frame
            let skipping: Set<String> = inBrowser && !scope.isPage ? ["AXWebArea"] : []
            let looked = theOne ? findTheOne(step, in: scope.node, visibleArea: area, skipping: skipping)
                                : find(step, in: scope.node, visibleArea: area, windowFrame: frame, skipping: skipping)
            guard var found = looked else { continue }
            found.area = area
            return found
        }
        return nil
    }

    /// A step recorded in a browser but not on a page: its toolbar, tab strip or a bubble, which every page has.
    static func inBrowsersOwnUI(_ step: ShowStep) -> Bool {
        step.url == nil && ShowStep.browsers.contains(step.app ?? "")
    }

    /// Where a step is looked for, in order. One recorded on a web page is on the page: the browser's own tab strip and
    /// toolbar are never it (a "Search tabs" button is not the page's "Search"), and a page still loading has nothing
    /// to find yet. One recorded in the browser's own part of the window is looked for there first, then on the page;
    /// one named for the screen now on the page first, then in the rest of the window. In any other app, the window.
    static func scopes<N: PageNode>(for step: ShowStep, window: N, page: N?, inBrowser: Bool) -> [(node: N, isPage: Bool)] {
        guard inBrowser else { return [(window, false)] }
        if step.url != nil { return page.map { [($0, true)] } ?? [] }
        let inPage = page.map { [($0, true)] } ?? []
        return inBrowsersOwnUI(step) ? [(window, false)] + inPage : inPage + [(window, false)]
    }

    /// Whether the window in front shows the page (or window) a step was recorded on: its address without the part after
    /// #, or for an app, its window's title. A step in a browser's own part of the window is at its place in any window
    /// of a browser. A step that says neither is anywhere.
    static func samePlace(_ step: ShowStep, app: NSRunningApplication, window: AXUIElement) -> Bool {
        if let recorded = step.url {
            let page = PageWalk.page(among: PageWalk.webAreas(under: AXPageNode(element: window), limit: 800).areas)
            guard let address = page?.string("AXURL") else { return false }
            return PageWalk.safeAddress(address) == PageWalk.safeAddress(recorded)
        }
        if inBrowsersOwnUI(step) { return ContextWatcher.browserBundles.contains(app.bundleIdentifier ?? "") }
        if let title = NoteAnchor.norm(step.title) { return NoteAnchor.norm(AX.string(window, kAXTitleAttribute)) == title }
        return true
    }

    /// Whether the window in front shows the page a step was recorded on, by host and path (the page with another item
    /// selected is still the page), read from the browser's address bar when the page's tree isn't built yet; for a
    /// step from an app, whether the window has its title; for one in a browser's own part of the window, whether `app`
    /// is a browser. A step that says neither is anywhere.
    static func onPage(_ step: ShowStep, window: AXUIElement, app: NSRunningApplication? = nil) -> Bool {
        if let recorded = step.url {
            guard let address = ContextWatcher.browserURL(window: window), !address.isEmpty else { return false }
            return samePage(address, recorded)
        }
        if inBrowsersOwnUI(step) { return app.map { ContextWatcher.browserBundles.contains($0.bundleIdentifier ?? "") } ?? false }
        if let title = NoteAnchor.norm(step.title) { return NoteAnchor.norm(AX.string(window, kAXTitleAttribute)) == title }
        return true
    }

    /// Whether two addresses are the same page: the same host and path, whatever the scheme, "www.", a trailing slash,
    /// the query or the fragment. The page a way starts on with another item selected is still that page.
    static func samePage(_ a: String, _ b: String) -> Bool {
        func key(_ address: String) -> String? {
            guard let c = URLComponents(string: address), var host = c.host?.lowercased() else { return nil }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            var path = c.path
            while path.hasSuffix("/") { path.removeLast() }
            return host + (c.port.map { ":\($0)" } ?? "") + path
        }
        guard let a = key(a), let b = key(b) else { return false }
        return a == b
    }

    /// Whether there is anything to look in yet. A browser's page can read as empty for a while after it is told
    /// someone is listening, and "not found" then means "not readable yet", not "not on this page".
    static func readable(app: NSRunningApplication, window: AXUIElement) -> Bool {
        guard BrowserAccessibility.needs(app) else { return true }
        guard let page = PageWalk.page(among: PageWalk.webAreas(under: AXPageNode(element: window), limit: 800).areas) else { return false }
        return hasContent(page)
    }

    /// More than an empty group or two under the page: the tree has been built.
    static func hasContent<N: PageNode>(_ page: N, atLeast: Int = 8) -> Bool {
        var queue = page.children, index = 0
        while index < queue.count, queue.count < atLeast {
            queue.append(contentsOf: queue[index].children)
            index += 1
        }
        return queue.count >= atLeast
    }
}

// MARK: - The suggestion for what was typed

extension ShowFinder {
    /// What a suggestion step is this run, from what the person has just typed into the way's field step (`today`, nil
    /// when it couldn't be read). The step as recorded when it isn't one, when nothing was read, or when the same was
    /// typed again. Otherwise the row of the same kind whose text is the recorded label with today's value in the
    /// recorded one's place, and only that row (`theOne`): "Search for “5520”" for "Search for “4471”", never
    /// "5520 – Acme Corp", which opens an account rather than searching. Nil, the step is missing, when the label was
    /// the value alone and today's is too short to tell a suggestion from a page number.
    static func suggestion(_ step: ShowStep, today: String?) -> (step: ShowStep, theOne: Bool)? {
        guard let recorded = step.typed, let label = step.label, let today = NoteAnchor.norm(today), today != recorded,
              let (before, after) = around(recorded, in: label) else { return (step, false) }
        if before.isEmpty, after.isEmpty, today.count < 3 { return nil }
        var mine = step
        mine.label = before + today + after
        mine.domID = nil
        mine.rect = nil
        return (mine, true)
    }

    /// The label's words before and after `value`, in their compared form (lower case, spaces collapsed): nil unless the
    /// value is in it exactly once, as whole words.
    static func around(_ value: String, in label: String) -> (before: String, after: String)? {
        guard let value = NoteAnchor.norm(value), let label = NoteAnchor.norm(label) else { return nil }
        let isWord: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        var found: Range<String.Index>?
        var from = label.startIndex
        while let r = label.range(of: value, range: from..<label.endIndex) {
            let startsWord = r.lowerBound == label.startIndex || !isWord(label[label.index(before: r.lowerBound)])
            let endsWord = r.upperBound == label.endIndex || !isWord(label[r.upperBound])
            if startsWord, endsWord {
                guard found == nil else { return nil }
                found = r
            }
            from = label.index(after: r.lowerBound)
        }
        guard let found else { return nil }
        return (String(label[..<found.lowerBound]), String(label[found.upperBound...]))
    }

    /// The one control of the step's kind whose name is the step's label, as compared: the text inside a control or a
    /// group of the step's kind stands for it. Nil when there are none, two or more, or the page is too big to tell in
    /// the time given.
    static func findTheOne<N: PageNode>(_ step: ShowStep, in window: N, visibleArea: CGRect?, skipping: Set<String> = [],
                                        budget: Int = 8_000, seconds: TimeInterval = 1.5, now: () -> Date = Date.init) -> Found<N>? {
        guard let want = NoteAnchor.norm(step.label), let wantRole = step.role else { return nil }
        let deadline = now().addingTimeInterval(seconds)
        let groupRole = !controls.contains(wantRole) && wantRole != "AXStaticText"
        var seen: [(node: N, parent: Int?)] = []
        var targets: [Int] = []
        var stack: [(node: N, owner: Int?, parent: Int?)] = [(window, nil, nil)]
        while let (node, owner, parent) = stack.popLast() {
            if seen.count >= budget || (seen.count % 64 == 63 && now() > deadline) { return nil }
            let role = node.string(kAXRoleAttribute) ?? ""
            if skipping.contains(role) { continue }
            let me = seen.count
            seen.append((node, parent))
            let isControl = controls.contains(role)
            if NoteAnchor.norm(name(node, role: role)) == want {
                var at: Int?
                if role == wantRole {
                    at = me
                } else if !isControl, let owner, seen[owner].node.string(kAXRoleAttribute) == wantRole {
                    at = owner
                } else if groupRole, role == "AXStaticText" {
                    at = holder(of: me, in: seen, role: wantRole, was: nil)
                }
                if let at, !targets.contains(at) { targets.append(at) }
            }
            let next = isControl ? me : owner
            stack.append(contentsOf: node.children.reversed().map { ($0, next, me) })
        }
        guard targets.count == 1, let at = targets.first else { return nil }
        let target = seen[at].node
        let frame = target.frame.flatMap { $0.width >= 2 && $0.height >= 2 ? $0 : nil }
        let visible = frame.map { frame in visibleArea.map { $0.intersects(frame) } ?? true } ?? false
        return Found(node: target, frame: frame, how: .kindAndName, visible: visible, enabled: target.flag("AXEnabled") ?? true)
    }
}
