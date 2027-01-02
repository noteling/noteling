import AppKit

/// Which window must be the app's main window for posted keys to reach the window a task works in, and whether they
/// would reach it now (#449). Measured in AppKit: a sheet can't become main. Keys go to the app's focused window, and
/// that is the sheet when the window it belongs to is main.
struct KeyWindow<Element> {
    let role: (Element) -> String?
    let subrole: (Element) -> String?
    let parent: (Element) -> Element?
    let minimized: (Element) -> Bool
    /// An Open or Save panel, as a sheet or as a window of its own.
    let filePanel: (Element) -> Bool
    let setMain: (Element) -> Void
    let isMain: (Element) -> Bool
    /// The window the app sends its keys to.
    let focused: () -> Element?
    let same: (Element, Element) -> Bool

    func isSheet(_ window: Element) -> Bool { role(window) == "AXSheet" }

    /// The window under a sheet, or under a sheet on a sheet. Nil when it can't be read, and for an Open or Save panel
    /// or a sheet on one: nobody has measured what keys do there.
    func window(under sheet: Element) -> Element? {
        var node = sheet
        for _ in 0..<8 {
            guard !filePanel(node), let next = parent(node) else { return nil }
            switch role(next) {
            case "AXWindow": return next
            case "AXSheet": node = next
            default: return nil
            }
        }
        return nil
    }

    /// What is directly under a sheet: the next sheet down or the window, also under an Open or Save panel (#454).
    func directlyUnder(_ sheet: Element) -> Element? {
        guard isSheet(sheet), let next = parent(sheet), let role = role(next), ["AXSheet", "AXWindow"].contains(role) else { return nil }
        return next
    }

    /// Makes the window under the sheet main, never the sheet itself. A minimized one stays minimized.
    func makeMain(under sheet: Element) -> Bool {
        guard let window = window(under: sheet), !minimized(window) else { return false }
        setMain(window)
        return isMain(window)
    }

    func takesKeys(_ window: Element) -> Bool { focused().map { same($0, window) } ?? false }

    /// Whether `sheet` is the window a task works in, or a sheet of it. Never an Open or Save panel of it.
    func isSheet(_ sheet: Element, of target: Element) -> Bool {
        same(sheet, target) || window(under: sheet).map { same($0, target) } ?? false
    }

    /// The innermost sheet a control is in.
    func sheet(around control: Element) -> Element? {
        var node = control
        for _ in 0..<32 {
            guard let next = parent(node) else { return nil }
            switch role(next) {
            case "AXSheet": return next
            case "AXWindow": return nil
            default: node = next
            }
        }
        return nil
    }

    /// The sheet `field` is an ordinary single-line text field of, where Return means the sheet's default button.
    /// Only plain containers may lie between them: in a table cell, a web page or anything unknown, Return can mean
    /// something else.
    func sheet(ofOrdinaryField field: Element, info: IrreversibleGuard.ElementInfo) -> Element? {
        guard info.role == "AXTextField", (info.subrole ?? "").isEmpty else { return nil }
        var node = field
        for _ in 0..<32 {
            guard let next = parent(node) else { return nil }
            if isSheet(next) { return next }
            guard let role = role(next), ["AXGroup", "AXScrollArea", "AXSplitGroup", "AXTabGroup"].contains(role),
                  (subrole(next) ?? "").isEmpty else { return nil }
            node = next
        }
        return nil
    }
}

extension KeyWindow where Element == AXUIElement {
    static func live(_ app: AXUIElement) -> Self {
        Self(role: { AX.string($0, kAXRoleAttribute) }, subrole: { AX.string($0, kAXSubroleAttribute) },
             parent: { AX.element($0, kAXParentAttribute) },
             minimized: { bool($0, kAXMinimizedAttribute) ?? false },
             filePanel: { isFilePanel($0) },
             setMain: { AXUIElementSetAttributeValue($0, kAXMainAttribute as CFString, kCFBooleanTrue) },
             isMain: { bool($0, kAXMainAttribute) ?? false },
             focused: { AX.element(app, kAXFocusedWindowAttribute) },
             same: { CFEqual($0, $1) })
    }

    /// The identifiers AppKit gives them, also when the app has set its own title (macOS 26.6, sandboxed or not).
    private static func isFilePanel(_ window: AXUIElement) -> Bool {
        ["open-panel", "save-panel"].contains(AX.string(window, kAXIdentifierAttribute) ?? "")
    }

    private static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.boolValue
    }
}

/// How far typing into a sheet got before its keys stopped going there. Read once the typing has returned.
final class TypedIntoSheet: @unchecked Sendable {
    var characters = 0
    var lost = false
}
