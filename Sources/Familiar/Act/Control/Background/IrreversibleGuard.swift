import Carbon.HIToolbox
import Foundation

/// Decides which background actions run freely, which need the human's word first, and which never run.
/// Everything here is pure so the rules are unit-tested; the session applies them before each AX press,
/// key combo and typed string. The bias is towards asking: a missed "Send" costs more than an extra question.
enum IrreversibleGuard {
    enum Classification: Equatable {
        case safe, confirm(String), forbidden(String)
        var needsApproval: Bool { if case .confirm = self { true } else { false } }
        var isForbidden: Bool { if case .forbidden = self { true } else { false } }
    }

    struct ElementInfo: Equatable {
        var role: String?; var subrole: String?; var title: String?; var description: String?; var domID: String?; var value: String?
        var isDefaultButton = false; var isSecure = false
        /// A menu item in a web page's own menu (`isInWebMenu`, #431). False for every other menu item.
        var inWebMenu = false
        /// Whether that item can be used, not greyed out. Read only for web menu items; nil when unreadable.
        var menuItemEnabled: Bool?
        /// A number field on a web page, which takes typed text (`NumberField`, #484). False for a stepper.
        var isWebNumberField = false
        /// Where the control is when an Open or Save panel is involved, nil otherwise. Read only on the mouse loan (#493).
        var filePanel: FilePanelPlace?
        /// The name the human would use for the control. AX often reports an empty title on web buttons, so empty
        /// strings fall through to the next source rather than hiding a description that says "Submit".
        var label: String { [title, description, domID].compactMap { $0 }.first { !$0.isEmpty } ?? "" }
    }

    enum FilePanelPlace {
        case inside
        /// A button in a panel that doesn't say which button is its default, and not its known Cancel: it may be Save.
        case insideUnnamed
        /// The Cancel button of a sheet on the panel ("Replace the file?"), and everything else there.
        case cancelOnTop, onTop
    }

    /// Whole-word matches in a label, value or DOM id that mean the press probably cannot be undone (`ConfirmWords`).
    static var confirmWords: [String] { ConfirmWords.words }

    /// Forbidden combos keyed by canonical spelling ("cmd+shift+w": modifiers sorted, one spelling each).
    private static let forbiddenCombos: [String: String] = [
        "cmd+q": "cmd+q quits the app",
        "cmd+w": "cmd+w closes the window",
        "cmd+shift+w": "cmd+shift+w closes the window",
        "cmd+option+w": "cmd+option+w closes every window of the app",
        "cmd+h": "cmd+h hides the app",
        "cmd+m": "cmd+m minimizes the window",
    ]

    /// Window chrome and menus: closing, minimizing or zooming the target loses the session's only window, and the
    /// Mac's own menus act on the whole app. Ordinary items in a web page's menu are let through (`classifyWebMenuItem`).
    private static let forbiddenSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
    private static let forbiddenRoles: Set<String> = ["AXMenuBarItem", "AXMenuItem"]

    /// Phrases that end a call for everyone (Zoom's "End meeting for all", #297). Kept out of `ConfirmWords` on purpose:
    /// the pen's renamed-hint check shares that list, and these only matter for a press. Narrow phrases only, so
    /// "Leave meeting", "Extend" and "Weekend meetings" stay free; matched like confirm words (whole words,
    /// case-insensitive, whitespace, "_" or "-" between words).
    static let endForAllPhrases: [String] = ["end meeting for all", "end for all", "end meeting"]

    private static let endForAllRegex: NSRegularExpression = {
        let alternatives = endForAllPhrases.map { phrase in
            phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s_-]+")
        }
        // A compile-time constant list, so a bad pattern is a programming error.
        return try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}\\p{N}])(?:" + alternatives.joined(separator: "|") + ")(?![\\p{L}\\p{M}\\p{N}])",
                                        options: [.caseInsensitive])
    }()

    private static func containsConfirmWord(_ s: String?) -> Bool {
        if ConfirmWords.contains(s) { return true }
        guard let s, !s.isEmpty else { return false }
        return endForAllRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Pure. cmd+q, cmd+w, cmd+shift+w, cmd+option+w, cmd+h, cmd+m (any spelling/order of modifiers, case-insensitive) → forbidden; every other combo → safe.
    static func classifyKey(_ combo: String) -> Classification {
        guard let canonical = canonicalCombo(combo), let reason = forbiddenCombos[canonical] else { return .safe }
        return .forbidden(reason)
    }

    /// "Shift + Command + W" → "cmd+shift+w". Nil when a modifier token is not one we know, since the combo then
    /// is not posted at all (the key is always the last token).
    private static func canonicalCombo(_ combo: String) -> String? {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let key = parts.last, let flags = ComputerController.modifiers(parts.dropLast()) else { return nil }
        let names: [(CGEventFlags, String)] = [(.maskCommand, "cmd"), (.maskControl, "ctrl"), (.maskAlternate, "option"), (.maskShift, "shift")]
        return (names.filter { flags.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
    }

    /// Pure. Forbidden: subrole AXCloseButton/AXMinimizeButton/AXZoomButton/AXFullScreenButton, role AXMenuBarItem/AXMenuItem
    /// (except an ordinary item in a web page's menu, #431).
    /// Confirm: label/value/domID matches a confirm word or an end-for-all phrase as a whole word (case-insensitive), or isDefaultButton inside a sheet,
    /// or anything but Cancel in a sheet on an Open or Save panel (#493),
    /// or NoteAnchor.norm(label) equals a normalised `declared` entry, or `warningNoteLabels` contains it. Else safe.
    /// The confirm payload is the label the session should ask about (falls back to value, then domID, when the
    /// control has no label of its own).
    ///
    /// `ensure` (#298 generic path, Quill scope r2): a look-and-act step of `--ensure`/`recover`. Window controls and
    /// menus keep their reasons; then the `ensureNeverDo` list, an unlabelled control outside a dialog, and whatever
    /// would ask elsewhere (nobody can approve a press there) are forbidden. The one gate for that path, not a second one.
    static func classifyPress(_ el: ElementInfo, inSheet: Bool, declared: [String], warningNoteLabels: [String],
                              ensure: Bool = false) -> Classification {
        if let subrole = el.subrole, forbiddenSubroles.contains(subrole) { return .forbidden("window controls (\(subrole))") }
        if let role = el.role, forbiddenRoles.contains(role) {
            guard role == "AXMenuItem", el.inWebMenu, !ensure else { return .forbidden("menus (\(role))") }
            return classifyWebMenuItem(el, inSheet: inSheet, declared: declared, warningNoteLabels: warningNoteLabels)
        }
        guard ensure else { return classifyLabelledPress(el, inSheet: inSheet, declared: declared, warningNoteLabels: warningNoteLabels) }
        let name = [el.label, el.value ?? "", el.domID ?? ""].first { !$0.isEmpty } ?? ""
        if let category = ensureNeverDoCategory(el) { return .forbidden("never in --ensure: \(category) (“\(name)”)") }
        if name.isEmpty && !inSheet { return .forbidden("never in --ensure: an unlabelled control outside a dialog") }
        switch classifyLabelledPress(el, inSheet: inSheet, declared: declared, warningNoteLabels: warningNoteLabels) {
        case .confirm(let label): return .forbidden("never in --ensure: “\(label)” needs a person's approval")
        case let other: return other
        }
    }

    /// #298 generic path: what an `--ensure` look-and-act step never presses, whatever the model asks (Quill scope r2).
    /// Matched in the label, value and DOM id like confirm words: whole words, case-insensitive, whitespace, "_" or "-"
    /// between the words of a phrase. Leave and mute stay with the strict D1-D3 path, so the generic loop only clears
    /// blockers.
    static let ensureNeverDo: [(category: String, phrases: [String])] = [
        ("ends the meeting", ["end meeting", "end meeting for all", "end for all"]),
        ("money", ["buy", "purchase", "upgrade", "subscribe", "subscription", "plan", "plans", "pricing", "payment", "pay",
                   "billing", "checkout"]),
        ("account changes", ["sign in", "sign out", "sign up", "log in", "log out", "login", "logout", "switch account", "sso",
                             "profile", "account"]),
        ("sends or posts", ["send", "post", "invite", "invitation", "share invite", "copy invite link"]),
        ("shares, records or turns on the camera", ["share", "share screen", "record", "recording", "start video",
                                                    "join with video", "camera"]),
        ("leave and mute are the strict path's", ["leave", "leave meeting", "mute", "unmute"]),
    ]

    private static let ensureNeverDoRegexes: [(category: String, regex: NSRegularExpression)] = ensureNeverDo.map { entry in
        let alternatives = entry.phrases.map { phrase in
            phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s_-]+")
        }
        // A compile-time constant list, so a bad pattern is a programming error.
        let regex = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}\\p{N}])(?:" + alternatives.joined(separator: "|") + ")(?![\\p{L}\\p{M}\\p{N}])",
                                             options: [.caseInsensitive])
        return (entry.category, regex)
    }

    /// The never-do category the control's label, value or DOM id falls in; nil when none.
    static func ensureNeverDoCategory(_ el: ElementInfo) -> String? {
        for text in [el.label, el.value ?? "", el.domID ?? ""] where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            if let hit = ensureNeverDoRegexes.first(where: { $0.regex.firstMatch(in: text, range: range) != nil }) { return hit.category }
        }
        return nil
    }

    /// Everything after window controls and menus: confirm words, a sheet's default button, declared and warned labels.
    private static func classifyLabelledPress(_ el: ElementInfo, inSheet: Bool, declared: [String], warningNoteLabels: [String]) -> Classification {
        let label = el.label
        let name = [label, el.value ?? "", el.domID ?? ""].first { !$0.isEmpty } ?? ""
        if containsConfirmWord(label) || containsConfirmWord(el.value) || containsConfirmWord(el.domID) { return .confirm(name) }
        if el.isDefaultButton && inSheet && el.filePanel != .cancelOnTop { return .confirm(name.isEmpty ? "the default button" : name) }
        // "Replace" isn't a confirm word and may not be the default button, but it overwrites a file.
        if el.filePanel == .onTop || el.filePanel == .insideUnnamed { return .confirm(name.isEmpty ? "a button without a name" : name) }
        if let n = NoteAnchor.norm(label) {
            if declared.contains(where: { NoteAnchor.norm($0) == n }) { return .confirm(label) }
            if warningNoteLabels.contains(where: { NoteAnchor.norm($0) == n }) { return .confirm(label) }
        }
        return .safe
    }

    static let passwordReason = "a password field"

    /// Pure. isSecure → forbidden with `passwordReason`; else safe.
    static func classifyType(into el: ElementInfo) -> Classification {
        el.isSecure ? .forbidden(passwordReason) : .safe
    }

    /// Pure. As `classifyType`, for one key: forbidden in a password field when it types, pastes or, as a Return, could
    /// sign in. That is the person's own step.
    static func classifyPasswordKey(_ combo: String, into el: ElementInfo) -> Classification {
        typesOrSubmits(combo) ? classifyType(into: el) : .safe
    }

    /// Pure. Any Return, Command+V, and every key that types. With Command or Control the others are shortcuts. A
    /// character without a key code goes in as typed text, which `classifyType` checks.
    static func typesOrSubmits(_ combo: String) -> Bool {
        guard let (code, modifiers) = ComputerController.parseCombo(combo) else { return false }
        if [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(code)) { return true }
        if modifiers.contains(.maskCommand) { return Int(code) == kVK_ANSI_V }
        return !modifiers.contains(.maskControl) && !typeNothing.contains(Int(code))
    }

    private static let typeNothing: Set<Int> = [
        kVK_Tab, kVK_Escape, kVK_Delete, kVK_ForwardDelete,
        kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
    ]

    // MARK: Return in a composer (#333, Quill ruling A + amendments 1-6)

    /// Why a Return was refused in a field that has text, as the reason the session logs and counts. The message
    /// box reason never names the address bar's way out, and the other way round.
    static let composerReturnReason = "Return in a message box with text"
    static let addressBarReturnReason = "Return in the address bar"
    static let numberFieldReturnReason = "Return in a number field with a value"

    /// Whether `why` is one of the reasons above, so the model reads `composerReturnMessage`.
    static func isReturnReason(_ why: String) -> Bool {
        [composerReturnReason, addressBarReturnReason, numberFieldReturnReason].contains(why)
    }

    /// What the model reads after a refused Return: only Shift+Return (a new line), send_message (send), open_url
    /// (the address bar) and the page's own button (a number field) are named.
    static func composerReturnMessage(_ reason: String) -> String {
        switch reason {
        case addressBarReturnReason: "Not done: \(reason) was not pressed. To go to an address, use open_url."
        case numberFieldReturnReason: "Not done: \(reason) was not pressed, because it can send the form. To send the form, press the page's own button instead."
        default: "Not done: \(reason) was not pressed, because it can send what is typed. To send, use send_message (it shows the person the message first). For a new line, use Shift+Return."
        }
    }

    private static func returnReason(_ el: ElementInfo) -> String {
        if el.isWebNumberField { return numberFieldReturnReason }
        return isAddressBar(el) ? addressBarReturnReason : composerReturnReason
    }

    /// Pure. A focused, non-secure AXTextField or AXTextArea, or a web page's number field (#484), outside a sheet or
    /// dialog, where Return can send or submit. AXSearchField is exempt (Return searches); AXComboBox isn't covered.
    static func isComposer(_ el: ElementInfo, inSheetOrDialog: Bool) -> Bool {
        guard el.role == "AXTextField" || el.role == "AXTextArea" || el.isWebNumberField else { return false }
        return !el.isSecure && !inSheetOrDialog
    }

    /// An unreadable value counts as text: the guard can't tell an empty composer from a full one.
    private static func hasText(_ value: String?) -> Bool { value.map { !$0.isEmpty } ?? true }

    /// The address bar by its accessibility name (Chrome: "Address and search bar"). Only picks the way out named
    /// in the refusal; a Return there is refused like any other filled field.
    static func isAddressBar(_ el: ElementInfo) -> Bool {
        for text in [el.title, el.description] {
            guard let t = text?.lowercased(), !t.isEmpty else { continue }
            if t.contains("address and search") || t.contains("address bar") || t == "address" || t.contains("smart search field") { return true }
        }
        return false
    }

    /// Pure. Return / Enter / keypad Enter, alone or with any modifier other than exactly Shift (Cmd+Return,
    /// Ctrl+Return, Option+Return, an unknown modifier). Shift+Return alone is a new line and is allowed.
    static func isSendingReturn(_ combo: String) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let key = parts.last, ["return", "enter", "kp_enter"].contains(key) else { return false }
        return ComputerController.modifiers(parts.dropLast()) != .maskShift
    }

    /// Pure. classifyKey's forbidden combos first; then a Return that can send in a filled composer is forbidden with
    /// `composerReturnReason` (or the address bar's or number field's reason). `focused` is nil when no text
    /// field of the target has focus.
    static func classifyKey(_ combo: String, focused: ElementInfo?, inSheetOrDialog: Bool) -> Classification {
        let plain = classifyKey(combo)
        if case .forbidden = plain { return plain }
        guard let f = focused, isComposer(f, inSheetOrDialog: inSheetOrDialog), isSendingReturn(combo), hasText(f.value) else { return plain }
        return .forbidden(returnReason(f))
    }

    /// Pure. Text typed with posted key events: each "\n" / "\r" becomes a Return (`PidEvents.type`). Forbidden in a
    /// composer when the field already has text or any newline has typed text before it. A password field keeps its
    /// own reason. An Accessibility insert posts no Return, so `ActionLadder` may still insert newlines into an
    /// AXTextArea that way (amendment 2).
    static func classifyTypedReturn(_ text: String, into el: ElementInfo, inSheetOrDialog: Bool) -> Classification {
        let plain = classifyType(into: el)
        if case .forbidden = plain { return plain }
        let isReturn: (Character) -> Bool = { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        guard isComposer(el, inSheetOrDialog: inSheetOrDialog), let last = text.lastIndex(where: isReturn) else { return plain }
        // Any Return with something typed before it (in the field or in this text) can send.
        guard hasText(el.value) || text[..<last].contains(where: { !isReturn($0) }) else { return plain }
        return .forbidden(returnReason(el))
    }

    // MARK: Menu items in web pages (#431)

    private static let menuParentLimit = 128

    /// Whether the menu item `item` is in a web page's own menu, from the roles of its parents: a menu, and a web area
    /// above it. A dropdown or a menu bar on the way (a `<select>`'s options are menu items too), a parent that can't
    /// be read, or no web area means no.
    static func isInWebMenu<N>(_ item: N, role: (N) -> String?, parent: (N) -> N?) -> Bool {
        var node = item, inMenu = false
        for _ in 0..<menuParentLimit {
            guard let next = parent(node), let r = role(next) else { return false }
            switch r {
            case "AXWebArea": return inMenu
            case "AXPopUpButton", "AXMenuBar", "AXMenuBarItem": return false
            case "AXMenu": inMenu = true
            default: break
            }
            node = next
        }
        return false
    }

    /// Safe only for a named item that isn't greyed out and that a direct press wouldn't ask about. A guarded one is
    /// forbidden rather than asked about, so it isn't pressed with ask-first off either.
    private static func classifyWebMenuItem(_ el: ElementInfo, inSheet: Bool, declared: [String], warningNoteLabels: [String]) -> Classification {
        guard [el.title, el.description].contains(where: { !($0 ?? "").isEmpty }) else { return .forbidden("menu items without a name") }
        guard let enabled = el.menuItemEnabled else { return .forbidden("menu items that can't be read") }
        guard enabled else { return .forbidden("greyed-out menu items") }
        switch classifyLabelledPress(el, inSheet: inSheet, declared: declared, warningNoteLabels: warningNoteLabels) {
        case .confirm: return .forbidden("menu items that would need approval")
        case let other: return other
        }
    }

    // MARK: Space and Return on a focused control (#427)

    /// Roles Space and Return don't press when they have focus: text fields (the composer rules above cover those) and
    /// the page, window or scroll area around the controls, where Space scrolls.
    private static let notPressedByKeys: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField",
        "AXWebArea", "AXScrollArea", "AXWindow", "AXSheet", "AXApplication",
    ]

    /// Pure. Space, Return, Enter or keypad Enter, alone or with any modifiers.
    static func isPressingKey(_ combo: String) -> Bool {
        let last = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        return last.map { ["space", "return", "enter", "kp_enter"].contains($0) } ?? false
    }

    /// Pure. Whether a pressing key on this focused element presses it, so it gets `classifyPress`'s decision.
    static func pressedByKeys(_ el: ElementInfo) -> Bool { !notPressedByKeys.contains(el.role ?? "") }

    // MARK: Return and a window's default button (#429)

    /// Pure. Whether this key can press the window's default button while `focused` has focus (nil: nothing has). Read
    /// from the key as it is posted, so not for one with an unknown modifier, which isn't posted. Measured in AppKit: Return
    /// alone or with Shift, and keypad Enter with any modifier. A multi-line text area keeps them all as a new line,
    /// except Cmd+keypad Enter, which is a key equivalent and goes to the window's buttons first.
    static func reachesDefaultButton(_ combo: String, from focused: ElementInfo?) -> Bool {
        guard let (code, modifiers) = ComputerController.parseCombo(combo) else { return false }
        let inTextArea = focused?.role == "AXTextArea"
        switch Int(code) {
        case kVK_Return: return !inTextArea && modifiers.isSubset(of: .maskShift)
        case kVK_ANSI_KeypadEnter: return !inTextArea || modifiers.contains(.maskCommand)
        default: return false
        }
    }

    /// Pure. Whether this key from a field answers the field's sheet or dialog, so it isn't refused as one that can send a
    /// message. In a sheet (#433) only when it reaches the sheet's enabled default button, whose own check then decides:
    /// any other Return there could send with nothing checking it.
    static func returnAnswersDialog(_ combo: String, from field: ElementInfo, inSheetOrDialog: Bool, inSheet: Bool,
                                    sheetHasDefaultButton: Bool) -> Bool {
        guard inSheet else { return inSheetOrDialog }
        return sheetHasDefaultButton && reachesDefaultButton(combo, from: field)
    }

    // MARK: Keys while the human lends the mouse (#354)

    /// What has keyboard focus system-wide when a key is posted on the mouse loan. `unreadable` is an Accessibility
    /// error other than "no focused element": the guard can't see the field, so it is treated as a filled message box.
    /// `inSheet` and `inner` are for a focused control, as in `PointPress`.
    enum ForegroundFocus: Equatable {
        case none, unreadable
        case field(ElementInfo, inSheetOrDialog: Bool, inSheet: Bool = false, inner: ElementInfo? = nil)
    }

    /// The field assumed when focus can't be read: a text field whose value is unknown, so a Return that can send is refused.
    static let unreadableFocus = ElementInfo(role: "AXTextField")

    private static func resolved(_ focus: ForegroundFocus) -> ElementInfo? {
        switch focus {
        case .none: return nil
        case .unreadable: return unreadableFocus
        case .field(let el, _, _, _): return el
        }
    }

    private static func returnAnswersDialog(_ combo: String, _ focus: ForegroundFocus, defaultButton: PointPress?) -> Bool {
        guard case .field(let el, let inSheetOrDialog, let inSheet, _) = focus else { return false }
        var found = false
        if case .control(_, inSheet: true, _) = defaultButton { found = true }
        return returnAnswersDialog(combo, from: el, inSheetOrDialog: inSheetOrDialog, inSheet: inSheet, sheetHasDefaultButton: found)
    }

    /// Pure. Why a key or held key is refused on the mouse loan, or nil when it may be posted: a key that types or
    /// signs in from a password field, then the forbidden combos,
    /// then a Return that can send in a filled (or unreadable) message box, as in the background lane, then Space or
    /// Return on a focused control that a click would be refused on (#427), then a Return whose window has such a
    /// default button (#429). `single` is false for a held or repeated key.
    static func foregroundKeyRefusal(_ combo: String, focus: ForegroundFocus, defaultButton: PointPress? = nil,
                                     single: Bool = true, asksFirst: Bool = true,
                                     declared: [String] = [], warningNoteLabels: [String] = []) -> String? {
        let f = resolved(focus)
        if let el = f, case .forbidden(let why) = classifyPasswordKey(combo, into: el) { return why }
        if case .forbidden(let why) = classifyKey(combo, focused: f, inSheetOrDialog: returnAnswersDialog(combo, focus, defaultButton: defaultButton)) { return why }
        guard isPressingKey(combo) else { return nil }
        if let why = focusedPressRefusal(focus, single: single, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels) { return why }
        return defaultButtonRefusal(defaultButton, combo: combo, focus: focus, single: single, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels)
    }

    /// Pure. The refusal for a Return that can press the window's default button (#429).
    private static func defaultButtonRefusal(_ button: PointPress?, combo: String, focus: ForegroundFocus, single: Bool, asksFirst: Bool,
                                             declared: [String], warningNoteLabels: [String]) -> String? {
        guard case .control(let el, let inSheet, let inner) = button, reachesDefaultButton(combo, from: resolved(focus)) else { return nil }
        return keyPressRefusal(el, inSheet: inSheet, inner: inner, single: single, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels)
    }

    /// Pure. `foregroundClickRefusal` for the control that has focus.
    private static func focusedPressRefusal(_ focus: ForegroundFocus, single: Bool, asksFirst: Bool, declared: [String],
                                            warningNoteLabels: [String]) -> String? {
        guard case .field(let el, _, let inSheet, let inner) = focus, pressedByKeys(el) else { return nil }
        return keyPressRefusal(el, inSheet: inSheet, inner: inner, single: single, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels)
    }

    /// Pure. `foregroundClickRefusal` for a control that a key would press. With asking first off a guarded control may
    /// be pressed, but only by one single key.
    private static func keyPressRefusal(_ el: ElementInfo, inSheet: Bool, inner: ElementInfo?, single: Bool, asksFirst: Bool,
                                        declared: [String], warningNoteLabels: [String]) -> String? {
        let at = PointPress.control(el, inSheet: inSheet, inner: inner)
        if let why = foregroundClickRefusal(at, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels) { return why }
        guard !single, foregroundClickRefusal(at, asksFirst: true, declared: declared, warningNoteLabels: warningNoteLabels) != nil else { return nil }
        return "a held or repeated key on “\([el.label, inner?.label ?? "", el.value ?? ""].first { !$0.isEmpty } ?? "the default button")”"
    }

    /// Pure. Why typed text is refused on the mouse loan, or nil. Posted keys turn each newline into Return, so a
    /// newline that can send a filled composer is refused, and so is any typing into a password field. A space or
    /// newline typed while a control has focus presses it, so it follows the key rule (#427), and a newline can
    /// press the window's default button (#429). `single` is false when the text is a repeated key.
    static func foregroundTypeRefusal(_ text: String, focus: ForegroundFocus, defaultButton: PointPress? = nil, single: Bool = true, asksFirst: Bool = true,
                                      declared: [String] = [], warningNoteLabels: [String] = []) -> String? {
        if let el = resolved(focus),
           case .forbidden(let why) = classifyTypedReturn(text, into: el, inSheetOrDialog: returnAnswersDialog("Return", focus, defaultButton: defaultButton)) { return why }
        let presses = text.filter { $0 == " " || $0.isNewline }.count
        guard presses > 0 else { return nil }
        if let why = focusedPressRefusal(focus, single: single && presses == 1, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels) { return why }
        let returns = text.filter(\.isNewline).count
        guard returns > 0 else { return nil }
        return defaultButtonRefusal(defaultButton, combo: "Return", focus: focus, single: single && returns == 1, asksFirst: asksFirst, declared: declared, warningNoteLabels: warningNoteLabels)
    }

    // MARK: Clicks while the human lends the mouse (#357)

    /// What a click at a point would press on the mouse loan: nothing pressable (`nothing`), an Accessibility error
    /// (`unreadable`, refused: the guard can't see what the click would hit), or the first pressable element up from
    /// the hit element, with the hit element itself when it is a label or picture inside it (a web "Send" button often
    /// carries its name only on its text child).
    enum PointPress: Equatable {
        case nothing, unreadable, control(ElementInfo, inSheet: Bool, inner: ElementInfo?)

        /// The same control as its window's default button, whatever the control's own reading says (#429).
        var asDefaultButton: PointPress {
            guard case .control(var el, let inSheet, let inner) = self else { return self }
            el.isDefaultButton = true
            return .control(el, inSheet: inSheet, inner: inner)
        }
    }

    /// Why the point can't be read, as the session logs and counts it.
    static let unreadablePointReason = "the control under the click can't be read"

    /// Pure. Why a click is refused on the mouse loan, or nil when it may be posted, by the background lane's press
    /// rules: window controls and menus never; a press that would ask there (confirm words, a sheet's default button)
    /// is refused while `asksFirst` is on, as the loan has no approval screen, and goes ahead when it is off, as a
    /// background press does in smooth mode.
    static func foregroundClickRefusal(_ at: PointPress, asksFirst: Bool, declared: [String] = [],
                                       warningNoteLabels: [String] = []) -> String? {
        switch at {
        case .nothing: return nil
        case .unreadable: return unreadablePointReason
        case .control(let el, let inSheet, let inner):
            for info in [el] + (inner.map { [$0] } ?? []) {
                switch classifyPress(info, inSheet: inSheet, declared: declared, warningNoteLabels: warningNoteLabels) {
                case .safe: continue
                case .forbidden(let why): return why
                case .confirm(let label): if asksFirst { return (info.filePanel == nil ? "" : filePanelReason) + "“\(label)” needs the user's approval" }
                }
            }
            return nil
        }
    }

    /// Pure. The keys that open what is selected in a file list, with any further modifiers (#493).
    static func opensSelectedFile(_ combo: String) -> Bool {
        guard let (code, modifiers) = ComputerController.parseCombo(combo) else { return false }
        return modifiers.contains(.maskCommand) && [kVK_DownArrow, kVK_ANSI_O].contains(Int(code))
    }

    /// Starts the reason of a press in an Open or Save panel that only the user may make (#493).
    private static let filePanelReason = "in an Open or Save panel, "

    /// What the model reads after a refusal on the mouse loan.
    static func foregroundRefusalMessage(_ why: String) -> String {
        if why.hasPrefix(filePanelReason) {
            return "Not done: \(why). Only the user may press that button. When the right file, folder or name is chosen, call give_the_mouse_back and ask the user to press it."
        }
        return isReturnReason(why)
            ? composerReturnMessage(why)
            : "Not done: \(why). Noteling never does that on its own, even with the mouse."
    }

    /// The human said yes to one press (or a few) of one control, for a little while.
    struct Confirmation: Equatable { var label: String; var expires: Date; var usesLeft: Int }

    /// Pure. A pending confirmation that matches (normalised label equality) and is not expired consumes one use.
    /// Expired or exhausted confirmations are cleared so a stale yes never covers a later, unrelated press.
    static func consume(_ c: inout Confirmation?, label: String, now: Date) -> Bool {
        guard let pending = c else { return false }
        if now >= pending.expires || pending.usesLeft <= 0 { c = nil; return false }
        guard let n = NoteAnchor.norm(label), n == NoteAnchor.norm(pending.label) else { return false }
        c?.usesLeft -= 1
        if c?.usesLeft == 0 { c = nil }
        return true
    }

    /// Message for the model when a press needs confirming.
    static func confirmMessage(label: String) -> String {
        "This looks irreversible (button “\(label)”). Ask the user and end your reply with `Suggestions: \(label) it | Don't`"
    }
}
